"""
The command line of the selector: one test job of a CI service (`test_job`),
and the key under which a job of GitHub Actions keeps its recordings
(`cache_prefix`).

    julia -m RegressionTestSelector.CLI ci <package directory> [options]
    julia -m RegressionTestSelector.CLI prefix [--project=<package directory>] [--key=<key>]

The GitHub Action of this repository (`action.yml`) runs them.  Nothing of
the selector depends on this module.
"""
module CLI

using ..RegressionTestSelector: ASSUME_VALUES, Assumption, BRANCH_REF, EnvVars, FILES_FILE, FLOWS_FILE, GitHubVars,
    IgnoredPaths, MODE_RECORD, MODE_SELECT, PUSH_EVENT, RECORDING_DIR, REPORT_FILE, REPORT_ITEM, REPORT_RUN,
    REPORT_SCOPE, SCHEDULE_EVENT, TRACE_FILE, TRACE_VERSION, Tag, assumptions_text, changed_file, env_pairs,
    flow_text, ignored, parse_assumptions, read_digests, read_flows, read_github, recording_file, sha256,
    trace_assumptions, trace_version, unfield, unfollowed_files, write_digests

# The commands and their options, as they are written on the command line.
const COMMAND = "ci"
const PREFIX_COMMAND = "prefix"
const IGNORE = "--ignore"                   # may be given more than once
const DEFAULT_BRANCH = "--default-branch"
const ASSUME = "--assume"
const PROJECT = "--project"
const KEY = "--key"

# The package directory of `prefix` when none is given.
const DEFAULT_PROJECT = "."

const USAGE = """
    usage: julia -m RegressionTestSelector.CLI $COMMAND <package directory>
               [$DEFAULT_BRANCH=<branch>] [$IGNORE=<pattern>]... [$ASSUME=<assumption>,...]
           julia -m RegressionTestSelector.CLI $PREFIX_COMMAND [$PROJECT=<package directory>] [$KEY=<key>]

    $COMMAND tests the package.  With a recording in the directory
    $RECORDING_DIR of the package that is of this version and was made from
    the same files that the tests do not follow, it runs the test items that
    the change can affect; otherwise it runs and records every test item.  It
    also records in a scheduled run of GitHub Actions and on a push to the
    default branch ($DEFAULT_BRANCH).  Files that
    match an $IGNORE pattern (relative to the package directory; `*` is any
    characters but `/`, `**` any characters) are taken to be read by no test;
    a change of any other file runs every test item, but of the Julia files
    under src, ext and test and of the files of the environments, which the
    tests follow.  The exit code is 0 when no test fails, 2 for a wrong
    command.  $ASSUME lets a recording assume what it cannot check, so that
    selections run fewer test items: $(join(sort!(collect(values(ASSUME_VALUES))), ", ")) (see the
    documentation of `RegressionTestSelector.Assumption`).  A recording that
    assumed something that the job does not records again.

    $PREFIX_COMMAND writes the prefix of the keys under which a job of GitHub
    Actions keeps its recordings: of the system, the build of Julia, the job
    of the workflow, the package directory ($DEFAULT_PROJECT when none is
    given) and <key>, which sets apart the runs of one job that test the
    package differently (the test groups of a matrix).
    """

"""
    JobOptions

What the command line asks `test_job` for.
"""
struct JobOptions
    pkgdir::String
    # The branch whose pushes record.
    default_branch::String
    ignore::Vector{String}
    # What a recording assumes (`Assumption`).
    assume::Tuple{Vararg{Assumption}}
end

usage_error(problem::String) = throw(ArgumentError(string(problem, "\n\n", USAGE)))

function JobOptions(args::Vector{String})
    (!isempty(args) && args[1] == COMMAND) || usage_error("the command is `$COMMAND` or `$PREFIX_COMMAND`")
    positional = String[]
    values = Dict{String,String}()
    ignore = String[]
    for arg in args[2:end]
        if !startswith(arg, "--")
            push!(positional, arg)
            continue
        end
        occursin('=', arg) || usage_error("unknown option $arg")
        name, value = split(arg, '='; limit=2)
        if name == IGNORE
            isempty(value) && usage_error("$IGNORE needs a pattern")
            push!(ignore, value)
        elseif name in (DEFAULT_BRANCH, ASSUME)
            haskey(values, name) && usage_error("$name is given twice")
            values[name] = value
        else
            usage_error("unknown option $name")
        end
    end
    length(positional) == 1 || usage_error("give one package directory")
    assume = try
        parse_assumptions(get(values, ASSUME, ""))
    catch err
        err isa ErrorException ? usage_error("$ASSUME is a list of $(join(sort!(collect(Base.values(ASSUME_VALUES))), ", "))") :
            rethrow()
    end
    return JobOptions(abspath(only(positional)), get(values, DEFAULT_BRANCH, ""), ignore, assume)
end

"""
    JobReport

What a test job did: `mode` is `:recorded` (every test item ran and was
recorded), `:selected` (the test items that the change can affect ran) or
`:skipped` (none can be affected, so none ran); `updated` says whether the
job wrote a recording; `ran` of `items` test items ran, when the test
process said so.
"""
struct JobReport
    mode::Symbol
    passed::Bool
    updated::Bool
    reason::String
    ran::Union{Nothing,Int}
    items::Union{Nothing,Int}
    seconds::Float64
    warning::Union{Nothing,String}
end

"""
    forced_record(options, github) -> Union{Nothing,String}

Why the job records whatever recording it finds, or nothing: in a scheduled
run (GitHub Actions runs it on the default branch, and gives no branch in its
event) and on a push to the default branch, so that the jobs of other
branches select against a recording of the default branch.  `github` is what
GitHub Actions tells the job.
"""
function forced_record(o::JobOptions, github::GitHubVars)
    github.event == SCHEDULE_EVENT && return "a scheduled run records"
    if github.event == PUSH_EVENT && !isempty(o.default_branch) && github.ref == BRANCH_REF * o.default_branch
        return "a push to the default branch records"
    end
    return nothing
end

# Why the job records instead of selecting, or nothing.  `now` are the
# digests of the files that the tests do not follow; the recorded ones are
# compared without the files that are ignored now.
function record_reason(o::JobOptions, now::Dict{String,String}, ignore::IgnoredPaths, github::GitHubVars)
    forced = forced_record(o, github)
    forced === nothing || return forced
    trace = recording_file(o.pkgdir, TRACE_FILE)
    version = trace_version(trace)
    version === nothing && return "no recording"
    version == TRACE_VERSION || return "the recording is of version $version, not $TRACE_VERSION"
    assumed = filter(a -> !(a in o.assume), trace_assumptions(trace))
    isempty(assumed) || return "the recording assumes $(assumptions_text(assumed)), which this job does not"
    files = recording_file(o.pkgdir, FILES_FILE)
    isfile(files) || return "the recording has no list of files"
    changed = changed_file(filter(((path, _),) -> !ignored(path, ignore), read_digests(files)), now)
    changed === nothing || return "a file that the tests do not follow changed: $changed"
    return nothing
end

# Runs the tests of the package with the environment variables that ask for
# `vars`, once its dependencies are installed; whether they passed.
function run_tests(julia::Cmd, pkgdir::String, vars::EnvVars)
    cmd = `$julia --startup-file=no --project=$pkgdir -e 'using Pkg; Pkg.instantiate(); Pkg.test()'`
    return success(pipeline(addenv(cmd, env_pairs(vars)...); stdout, stderr))
end

"""
    version_warning(trace) -> Union{Nothing,String}

What to warn of when the tests wrote the recording `trace` with a version of
the selector whose recordings this one does not read: every job would record
again, and none would select.
"""
function version_warning(trace::AbstractString)
    version = trace_version(trace)
    (version === nothing || version == TRACE_VERSION) && return nothing
    return string("the tests recorded with a version of RegressionTestSelector whose recordings are of version ",
        version, ", and this one reads version ", TRACE_VERSION, ": every job will record again.  ",
        "Test with the version of RegressionTestSelector that the action runs.")
end

# The count of the test items of a recording.
count_items(trace::AbstractString) = count(line -> startswith(line, Tag.ITEM * "\t"), eachline(trace))

"""
    read_report(path) -> Union{Nothing,NamedTuple}

The scope (`"none"`, `"some"` or `"all"`), its reason, and the counts of the
test items that ran and of all of them, from the report of a selection; or
nothing when the test process wrote none.
"""
function read_report(path::AbstractString)
    isfile(path) || return nothing
    scope, reason, ran, items = "", "", 0, 0
    for line in eachline(path)
        f = split(line, '\t')
        if f[1] == REPORT_SCOPE
            scope, reason = String(f[2]), unfield(f[3])
        elseif f[1] == REPORT_ITEM
            items += 1
            f[3] == REPORT_RUN && (ran += 1)
        end
    end
    return (; scope, reason, ran, items)
end

"""
    test_job(options; julia=Base.julia_cmd(), github=read_github(ENV)) -> JobReport

Test the package as one job of a CI service.  When the package holds a
recording (`RECORDING_DIR`) of this version, made from the same files that
the test process does not follow (`unfollowed_files`), the test items that
the change can affect run (`MODE_SELECT`).  Otherwise, and when the job must
record (`forced_record`; `github` is what GitHub Actions tells the job),
every test item runs and is recorded (`MODE_RECORD`), with the digests of
those files, once the run finishes, also when a test item fails: it runs
again until it passes.  A run that does not finish leaves no recording.
"""
function test_job(o::JobOptions; julia::Cmd=Base.julia_cmd(), github::GitHubVars=read_github(ENV))
    started = time()
    ignore = IgnoredPaths(o.ignore)
    now = unfollowed_files(o.pkgdir; ignore, exclude=[RECORDING_DIR])
    trace = recording_file(o.pkgdir, TRACE_FILE)
    files = recording_file(o.pkgdir, FILES_FILE)
    reason = record_reason(o, now, ignore, github)
    if reason !== nothing
        rm(trace; force=true)
        rm(files; force=true)
        rm(recording_file(o.pkgdir, FLOWS_FILE); force=true)
        passed = run_tests(julia, o.pkgdir, EnvVars(; mode=MODE_RECORD, assume=o.assume))
        updated = isfile(trace)
        updated && write_digests(files, now)
        items = updated ? count_items(trace) : nothing
        warning = updated ? version_warning(trace) : nothing
        return JobReport(:recorded, passed, updated, reason, items, items, time() - started, warning)
    end
    report = recording_file(o.pkgdir, REPORT_FILE)
    rm(report; force=true)
    passed = run_tests(julia, o.pkgdir, EnvVars(; mode=MODE_SELECT))
    r = read_report(report)
    r === nothing && return JobReport(:selected, passed, false, "the tests did not select", nothing, nothing,
        time() - started, nothing)
    return JobReport(r.ran == 0 ? :skipped : :selected, passed, false, r.reason, r.ran, r.items, time() - started,
        nothing)
end

function Base.show(io::IO, ::MIME"text/plain", r::JobReport)
    if r.mode === :recorded
        println(io, "Every test item was run and recorded (", r.reason, ").")
        println(io, r.updated ? "The recording was written." : "The run did not finish: the recording was not written.")
    elseif r.mode === :skipped
        println(io, "No test item was run: ", r.reason, ".")
    else
        println(io, "The test items that the change can affect were run",
            isempty(r.reason) ? "" : string(": ", r.reason), ".")
        r.ran === nothing || println(io, r.ran, " of ", r.items, " test items ran.")
    end
    r.warning === nothing || println(io, "Warning: ", r.warning)
    print(io, r.passed ? "Passed" : "Failed", " in ", round(r.seconds; digits=1), " s.")
end

# A line of the output that warns of `message`: in GitHub Actions, as a
# warning of the run.
warning_line(message::AbstractString, github::GitHubVars) =
    github.actions ? string("::warning::", message) : string("Warning: ", message)

"""
    PrefixOptions

What the command line asks `cache_prefix` for: the package directory, as
the job names it, and the key that sets apart the runs of one job that test
the package differently.
"""
struct PrefixOptions
    project::String
    key::String
end

function PrefixOptions(args::Vector{String})
    (!isempty(args) && args[1] == PREFIX_COMMAND) || usage_error("the command is `$COMMAND` or `$PREFIX_COMMAND`")
    values = Dict{String,String}()
    for arg in args[2:end]
        name, value = occursin('=', arg) ? split(arg, '='; limit=2) : (arg, "")
        name in (PROJECT, KEY) && occursin('=', arg) || usage_error("unknown option $arg")
        haskey(values, name) && usage_error("$name is given twice")
        values[name] = value
    end
    return PrefixOptions(get(values, PROJECT, DEFAULT_PROJECT), get(values, KEY, ""))
end

"""
    cache_prefix(options, job) -> String

The prefix of the keys under which a job of GitHub Actions keeps its
recordings: the system, the build of Julia (a recording says nothing to
another one) and a hash of the job of the workflow (`job`), of the package
directory (relative to the current one, so that `lib/A/` and `./lib/A` are
one) and of the key, which set apart the jobs that test packages
differently.  The hash has one length, so that no prefix is the start of
another one.
"""
function cache_prefix(o::PrefixOptions, job::AbstractString)
    apart = join((job, relpath(abspath(o.project)), o.key), '\0')
    return string("rts-", Sys.KERNEL, "-", Sys.ARCH, "-", VERSION, "-", Base.GIT_VERSION_INFO.commit_short, "-",
        bytes2hex(sha256(apart))[1:16], "-")
end

# Writes the prefix as the output `prefix` of the step.
function prefix_to_github(prefix::AbstractString, github::GitHubVars)
    isempty(github.output) || open(io -> println(io, "prefix=", prefix), github.output, "a")
    return
end

# Writes the outputs of the step (the outputs of `action.yml`), and the report
# to the page of the run.
function report_to_github(r::JobReport, github::GitHubVars)
    isempty(github.output) || open(github.output, "a") do io
        println(io, "mode=", r.mode)
        println(io, "updated=", r.updated)
        println(io, "passed=", r.passed)
    end
    isempty(github.step_summary) || open(github.step_summary, "a") do io
        println(io, "### RegressionTestSelector\n\n```")
        show(io, MIME"text/plain"(), r)
        println(io, "\n```")
    end
    return
end

function (@main)(args::Vector{String})
    # The options of `prefix` or of `ci`.
    parsed = try
        !isempty(args) && args[1] == PREFIX_COMMAND ? PrefixOptions(args) : JobOptions(args)
    catch err
        err isa ArgumentError || rethrow()
        println(stderr, err.msg)
        return 2
    end
    github = read_github(ENV)
    if parsed isa PrefixOptions
        prefix = cache_prefix(parsed, github.job)
        println(prefix)
        prefix_to_github(prefix, github)
        return 0
    end
    report = test_job(parsed; github)
    show(stdout, MIME"text/plain"(), report)
    println()
    report.warning === nothing || println(warning_line(report.warning, github))
    # The flows between the test items that the recording found, as warnings of the run.
    if report.updated
        foreach(f -> println(warning_line(flow_text(f), github)), read_flows(recording_file(parsed.pkgdir, FLOWS_FILE)))
    end
    report_to_github(report, github)
    return report.passed ? 0 : 1
end

end # module CLI
