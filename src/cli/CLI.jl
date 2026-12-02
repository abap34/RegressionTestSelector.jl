"""
The command line of the selector: one test job of a CI service (`test_job`),
and the key under which a job of GitHub Actions keeps its recordings
(`cache_prefix`).

    julia -m RegressionTestSelector.CLI ci <package directory> --recording=<directory> [options]
    julia -m RegressionTestSelector.CLI prefix --key=<key>

The GitHub Action of this repository (`action.yml`) runs them.  Nothing of
the selector depends on this module.
"""
module CLI

using ..RegressionTestSelector: ENV_MODE, ENV_REPORT, ENV_TRACE, IgnoredPaths, MODE_RECORD, MODE_SELECT, REPORT_ITEM,
    REPORT_RUN, REPORT_SCOPE, TRACE_VERSION, Tag, changed_file, ignored, read_digests, sha256, trace_version, unfield,
    unfollowed_files, write_digests

# The commands and their options, as they are written on the command line.
const COMMAND = "ci"
const PREFIX_COMMAND = "prefix"
const RECORDING = "--recording"
const IGNORE = "--ignore"                   # may be given more than once
const RECORD = "--record"
const DEFAULT_BRANCH = "--default-branch"
const KEY = "--key"

# When a job records every test item, whatever the recording it finds.
const RECORD_AUTO = "auto"
const RECORD_ALWAYS = "always"
const RECORD_NEVER = "never"
const RECORD_POLICIES = (RECORD_AUTO, RECORD_ALWAYS, RECORD_NEVER)

const USAGE = """
    usage: julia -m RegressionTestSelector.CLI $COMMAND <package directory> $RECORDING=<directory>
               [$RECORD=$(join(RECORD_POLICIES, '|'))] [$DEFAULT_BRANCH=<branch>] [$IGNORE=<pattern>]...
           julia -m RegressionTestSelector.CLI $PREFIX_COMMAND $KEY=<key>

    $COMMAND tests the package.  With a recording in the directory that is of
    this version and was made from the same files that the tests do not
    follow, it runs the test items that the change can affect; otherwise it
    runs and records every test item.  $RECORD=$RECORD_ALWAYS records in
    every job; $RECORD=$RECORD_AUTO (the default) also records in a scheduled
    run of GitHub Actions and on a push to the default branch ($DEFAULT_BRANCH);
    $RECORD=$RECORD_NEVER records only when it cannot select.  Files that
    match an $IGNORE pattern (relative to the package directory; `*` is any
    characters but `/`, `**` any characters) are taken to be read by no test;
    a change of any other file runs every test item, but of the Julia files
    under src, ext and test and of the files of the environments, which the
    tests follow.  The exit code is 0 when no test fails, 2 for a wrong
    command.

    $PREFIX_COMMAND writes the prefix of the keys under which a job of GitHub
    Actions keeps its recordings, for the jobs that test the package as
    <key> says.
    """

"""
    JobOptions

What the command line asks `test_job` for.
"""
struct JobOptions
    pkgdir::String
    recording::String
    # One of `RECORD_POLICIES`, and the branch whose pushes record with `RECORD_AUTO`.
    record::String
    default_branch::String
    ignore::Vector{String}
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
        elseif name in (RECORDING, RECORD, DEFAULT_BRANCH)
            haskey(values, name) && usage_error("$name is given twice")
            values[name] = value
        else
            usage_error("unknown option $name")
        end
    end
    length(positional) == 1 || usage_error("give one package directory")
    recording = get(values, RECORDING, "")
    isempty(recording) && usage_error("give the directory of the recording with $RECORDING")
    record = get(values, RECORD, RECORD_AUTO)
    record in RECORD_POLICIES || usage_error("$RECORD is one of $(join(RECORD_POLICIES, ", "))")
    return JobOptions(abspath(only(positional)), abspath(recording), record, get(values, DEFAULT_BRANCH, ""), ignore)
end

# The files of a recording directory: the recording, and the digests of the
# files that the test process does not follow when it was made.
const TRACE_FILE = "trace.tsv"
const FILES_FILE = "files.tsv"
# Where a recording is written before it replaces the one that was there.
const NEXT_SUFFIX = ".next"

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

# The directories of the package that hold the recording, relative to it.
function recording_inside(o::JobOptions)
    own = relpath(o.recording, o.pkgdir)
    return own == "." || startswith(own, "..") ? String[] : [own]
end

# The variables that GitHub Actions sets for every step: the event that
# started the workflow, and the branch or tag of the run (`refs/heads/main`).
const GITHUB_EVENT_NAME = "GITHUB_EVENT_NAME"
const GITHUB_REF = "GITHUB_REF"
const SCHEDULE_EVENT = "schedule"
const PUSH_EVENT = "push"
const BRANCH_REF = "refs/heads/"

"""
    forced_record(options, env) -> Union{Nothing,String}

Why the job records whatever recording it finds, or nothing: always with
`RECORD_ALWAYS`; with `RECORD_AUTO`, in a scheduled run (GitHub Actions runs
it on the default branch, and gives no branch in its event) and on a push to
the default branch, so that the jobs of other branches select against a
recording of the default branch.
"""
function forced_record(o::JobOptions, env)
    o.record == RECORD_ALWAYS && return "asked to record"
    o.record == RECORD_AUTO || return nothing
    event = get(env, GITHUB_EVENT_NAME, "")
    event == SCHEDULE_EVENT && return "a scheduled run records"
    if event == PUSH_EVENT && !isempty(o.default_branch) && get(env, GITHUB_REF, "") == BRANCH_REF * o.default_branch
        return "a push to the default branch records"
    end
    return nothing
end

# Why the job records instead of selecting, or nothing.  `now` are the
# digests of the files that the tests do not follow; the recorded ones are
# compared without the files that are ignored now.
function record_reason(o::JobOptions, now::Dict{String,String}, ignore::IgnoredPaths, env=ENV)
    forced = forced_record(o, env)
    forced === nothing || return forced
    trace = joinpath(o.recording, TRACE_FILE)
    version = trace_version(trace)
    version === nothing && return "no recording"
    version == TRACE_VERSION || return "the recording is of version $version, not $TRACE_VERSION"
    files = joinpath(o.recording, FILES_FILE)
    isfile(files) || return "the recording has no list of files"
    changed = changed_file(filter(((path, _),) -> !ignored(path, ignore), read_digests(files)), now)
    changed === nothing || return "a file that the tests do not follow changed: $changed"
    return nothing
end

# Runs the tests of the package with the environment variables `env`, once
# its dependencies are installed; whether they passed.
function run_tests(julia::Cmd, pkgdir::String, env::Pair{String,String}...)
    cmd = `$julia --startup-file=no --project=$pkgdir -e 'using Pkg; Pkg.instantiate(); Pkg.test()'`
    return success(pipeline(addenv(cmd, env...); stdout, stderr))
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
    test_job(options; julia=Base.julia_cmd(), env=ENV) -> JobReport

Test the package as one job of a CI service.  When the recording directory
holds a recording of this version, made from the same files that the test
process does not follow (`unfollowed_files`), the test items that the change
can affect run (`ENV_MODE` is `select`).  Otherwise, and when the job must
record (`forced_record`; `env` holds the variables of GitHub Actions), every
test item runs and is recorded; the recording and the digests of those
files replace the ones in the directory once the run finishes, also when a
test item fails: it runs again until it passes.
"""
function test_job(o::JobOptions; julia::Cmd=Base.julia_cmd(), env=ENV)
    started = time()
    mkpath(o.recording)
    ignore = IgnoredPaths(o.ignore)
    now = unfollowed_files(o.pkgdir; ignore, exclude=recording_inside(o))
    trace = joinpath(o.recording, TRACE_FILE)
    reason = record_reason(o, now, ignore, env)
    if reason !== nothing
        next = trace * NEXT_SUFFIX
        rm(next; force=true)
        passed = run_tests(julia, o.pkgdir, ENV_MODE => MODE_RECORD, ENV_TRACE => next)
        updated = isfile(next)
        if updated
            mv(next, trace; force=true)
            write_digests(joinpath(o.recording, FILES_FILE), now)
        end
        items = updated ? count_items(trace) : nothing
        warning = updated ? version_warning(trace) : nothing
        return JobReport(:recorded, passed, updated, reason, items, items, time() - started, warning)
    end
    report = tempname()
    try
        passed = run_tests(julia, o.pkgdir, ENV_MODE => MODE_SELECT, ENV_TRACE => trace, ENV_REPORT => report)
        r = read_report(report)
        r === nothing && return JobReport(:selected, passed, false, "the tests did not select", nothing, nothing,
            time() - started, nothing)
        return JobReport(r.ran == 0 ? :skipped : :selected, passed, false, r.reason, r.ran, r.items, time() - started,
            nothing)
    finally
        rm(report; force=true)
    end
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

# What a step of GitHub Actions hands to the steps after it, and shows on the
# page of the run.  The keys are the outputs of `action.yml`.
const GITHUB_OUTPUT = "GITHUB_OUTPUT"
const GITHUB_STEP_SUMMARY = "GITHUB_STEP_SUMMARY"
# Set to "true" in GitHub Actions, where a line `::warning::<message>` of the
# output shows as a warning of the run.
const GITHUB_ACTIONS = "GITHUB_ACTIONS"

warning_line(message::AbstractString, env=ENV) =
    get(env, GITHUB_ACTIONS, "") == "true" ? string("::warning::", message) : string("Warning: ", message)

"""
    cache_prefix(key) -> String

The prefix of the keys under which a job of GitHub Actions keeps its
recordings: the system, the build of Julia (a recording says nothing to
another one) and a hash of `key`, which sets apart the jobs that test the
package differently.  The hash has one length, so that no key is the start
of another one.
"""
cache_prefix(key::AbstractString) = string("rts-", Sys.KERNEL, "-", Sys.ARCH, "-", VERSION, "-",
    Base.GIT_VERSION_INFO.commit_short, "-", bytes2hex(sha256(key))[1:16], "-")

# The key of `prefix`, from its command line.
function prefix_key(args::Vector{String})
    (length(args) == 2 && args[1] == PREFIX_COMMAND && startswith(args[2], KEY * "=")) ||
        usage_error("give the key: `$PREFIX_COMMAND $KEY=<key>`")
    return String(split(args[2], '='; limit=2)[2])
end

# Writes the prefix as the output `prefix` of the step.
function prefix_to_github(prefix::AbstractString, env=ENV)
    output = get(env, GITHUB_OUTPUT, "")
    isempty(output) || open(io -> println(io, "prefix=", prefix), output, "a")
    return
end

function report_to_github(r::JobReport, env=ENV)
    output = get(env, GITHUB_OUTPUT, "")
    isempty(output) || open(output, "a") do io
        println(io, "mode=", r.mode)
        println(io, "updated=", r.updated)
        println(io, "passed=", r.passed)
    end
    summary = get(env, GITHUB_STEP_SUMMARY, "")
    isempty(summary) || open(summary, "a") do io
        println(io, "### RegressionTestSelector\n\n```")
        show(io, MIME"text/plain"(), r)
        println(io, "\n```")
    end
    return
end

function (@main)(args::Vector{String})
    # The key of `prefix`, or the options of `ci`.
    parsed = try
        !isempty(args) && args[1] == PREFIX_COMMAND ? prefix_key(args) : JobOptions(args)
    catch err
        err isa ArgumentError || rethrow()
        println(stderr, err.msg)
        return 2
    end
    if parsed isa String
        prefix = cache_prefix(parsed)
        println(prefix)
        prefix_to_github(prefix)
        return 0
    end
    report = test_job(parsed)
    show(stdout, MIME"text/plain"(), report)
    println()
    report.warning === nothing || println(warning_line(report.warning))
    report_to_github(report)
    return report.passed ? 0 : 1
end

end # module CLI
