"""
The command line of RegressionTestSelector, the app `rts` (`[apps]` of its
`Project.toml`): one test job of a CI service (`test_job`), and the key under
which a job of GitHub Actions keeps its recordings (`cache_prefix`).

    rts ci <package directory> [--default-branch=<branch>] [--ignore=<pattern>]... [--assume=<assumption>,...]
    rts prefix [--project=<package directory>] [--key=<key>]

`julia --project=<this directory> -m RegressionTestSelectorCLI` runs it
without installing the app.  The GitHub Action of the repository
(`action.yml`) runs it.  The selector does not depend on this package.
"""
module RegressionTestSelectorCLI

using ArgParse: ArgParse, ArgParseError, ArgParseSettings, add_arg_table!, parse_args
using RegressionTestSelector: ASSUME_VALUES, Assumption, EnvVars, FILES_FILE, FLOWS_FILE, IgnoredPaths,
    MODE_RECORD, MODE_SELECT, RECORDING_DIR, REPORT_FILE, REPORT_ITEM, REPORT_RUN, REPORT_SCOPE, SCOPE_VALUES, TRACE_FILE,
    TRACE_VERSION, assumptions_text, changed_file, enum_of, env_pairs, flow_text, ignored, parse_assumptions,
    read_digests, read_flows, recording_file, sha256, trace_assumptions, trace_item_count, trace_version, unfield,
    unfollowed_files, write_digests

# The name of the app, and its commands, arguments and options as they are
# written on the command line.
const APP = "rts"
const CI_COMMAND = "ci"
const PREFIX_COMMAND = "prefix"
const PACKAGE = "package"
const IGNORE = "--ignore"                   # may be given more than once
const DEFAULT_BRANCH = "--default-branch"
const ASSUME = "--assume"
const PROJECT = "--project"
const KEY = "--key"

# Where `parse_args` tells which command was given.
const COMMAND_KEY = "%COMMAND%"

# The package directory of `prefix` when none is given.
const DEFAULT_PROJECT = "."

# What to read after a wrong command line.
const HELP_HINT = "See `$APP --help` and `$APP <command> --help`."

# Where `parse_args` puts the value of an option: under its name without the dashes.
value_key(option::String) = String(lstrip(option, '-'))

# The names of the variables of `GitHubVars`, which GitHub Actions sets for
# every step.
const GITHUB_ACTIONS = "GITHUB_ACTIONS"
const GITHUB_EVENT_NAME = "GITHUB_EVENT_NAME"
const GITHUB_REF = "GITHUB_REF"
const GITHUB_JOB = "GITHUB_JOB"
const GITHUB_OUTPUT = "GITHUB_OUTPUT"
const GITHUB_STEP_SUMMARY = "GITHUB_STEP_SUMMARY"

# The value of `GITHUB_ACTIONS` in GitHub Actions.
const GITHUB_ACTIONS_ON = "true"

# The outputs of the step (`action.yml`), and how a line of the output of a
# step shows as a warning of the run.
const OUTPUT_MODE = "mode"
const OUTPUT_UPDATED = "updated"
const OUTPUT_PASSED = "passed"
const OUTPUT_PREFIX = "prefix"
const WARNING_COMMAND = "::warning::"

# How every key under which a job keeps its recordings begins (`cache_prefix`).
const CACHE_KEY_START = "rts"

"""
    GitHubEvent

The event that started a workflow of GitHub Actions (`GITHUB_EVENT_NAME`), as
far as a job tells them apart: a push (`PUSH_EVENT`), a scheduled run
(`SCHEDULE_EVENT`), or another one (`OTHER_EVENT`, also outside GitHub
Actions).
"""
@enum GitHubEvent OTHER_EVENT PUSH_EVENT SCHEDULE_EVENT

# The value of `GITHUB_EVENT_NAME` for each event but `OTHER_EVENT`.
const EVENT_VALUES = Dict(PUSH_EVENT => "push", SCHEDULE_EVENT => "schedule")

# The start of `GITHUB_REF` for a branch: `refs/heads/main`.
const BRANCH_REF = "refs/heads/"

"""
    GitHubVars

What GitHub Actions tells a step in its environment, which a job reads
(`test_job`):

- `actions`: whether the step runs in GitHub Actions (`GITHUB_ACTIONS` is
  `GITHUB_ACTIONS_ON`), where a line `::warning::<message>` of the output
  shows as a warning of the run.
- `event`: the event that started the workflow (`GITHUB_EVENT_NAME`, see
  `GitHubEvent`).
- `ref`: the branch or tag of the run, as `refs/heads/main` (`GITHUB_REF`).
- `job`: the id of the job in its workflow (`GITHUB_JOB`), or "".
- `output`: the file of what the step hands to the steps after it
  (`GITHUB_OUTPUT`), or "".
- `step_summary`: the file of what the page of the run shows
  (`GITHUB_STEP_SUMMARY`), or "".
"""
@kwdef struct GitHubVars
    actions::Bool = false
    event::GitHubEvent = OTHER_EVENT
    ref::String = ""
    job::String = ""
    output::String = ""
    step_summary::String = ""
end

"""
    read_github(env) -> GitHubVars

What GitHub Actions tells a step in the environment variables `env` (`ENV`,
or a dictionary of them).  Outside GitHub Actions, none is set.
"""
function read_github(env::AbstractDict)
    event = something(enum_of(EVENT_VALUES, get(env, GITHUB_EVENT_NAME, "")), OTHER_EVENT)
    return GitHubVars(; actions=get(env, GITHUB_ACTIONS, "") == GITHUB_ACTIONS_ON, event,
        ref=get(env, GITHUB_REF, ""), job=get(env, GITHUB_JOB, ""), output=get(env, GITHUB_OUTPUT, ""),
        step_summary=get(env, GITHUB_STEP_SUMMARY, ""))
end

"""
    command_settings() -> ArgParseSettings

The commands of the app and their arguments, for `parse_args`, which throws
an `ArgParseError` for a wrong command line and returns nothing after it
shows the help that `--help` asks for.
"""
function command_settings()
    s = ArgParseSettings(; prog=APP, exc_handler=ArgParse.debug_handler, exit_after_help=false,
        description="Run the test items of a Julia package that a change can affect, against a recording.")
    assumptions = join(sort!(collect(values(ASSUME_VALUES))), ", ")
    add_arg_table!(s,
        CI_COMMAND, Dict(:action => :command, :help => string(
            "test the package: with a recording in its directory $RECORDING_DIR that is of this version and was ",
            "made from the same files that the tests do not follow, run the test items that the change can ",
            "affect, else run and record every test item.  The exit code is 0 when no test fails, 2 for a wrong ",
            "command line.")),
        PREFIX_COMMAND, Dict(:action => :command, :help => string(
            "write the prefix of the keys under which a job of GitHub Actions keeps its recordings: of the ",
            "system, the build of Julia, the job of the workflow, the package directory and the key")))
    add_arg_table!(s[CI_COMMAND],
        PACKAGE, Dict(:required => true, :help => "the directory of the package"),
        DEFAULT_BRANCH, Dict(:default => "", :help => string(
            "the branch whose pushes record, as a scheduled run of GitHub Actions does")),
        IGNORE, Dict(:action => :append_arg, :arg_type => String, :help => string(
            "a pattern of the files that no test reads, relative to the package directory (`*` is any characters ",
            "but `/`, `**` any characters).  A change of any other file runs every test item, but of the Julia ",
            "files under src, ext and test and of the files of the environments, which the tests follow")),
        ASSUME, Dict(:default => "", :help => string(
            "what a recording may assume, so that selections run fewer test items, separated by commas: ",
            assumptions, " (see `RegressionTestSelector.Assumption`).  A recording that assumed something that ",
            "the job does not records again")))
    add_arg_table!(s[PREFIX_COMMAND],
        PROJECT, Dict(:default => DEFAULT_PROJECT, :help => "the package directory, as the job names it"),
        KEY, Dict(:default => "", :help => string(
            "what sets apart the runs of one job that test the package differently (the test groups of a matrix)")))
    return s
end

"""
    parse_command(args) -> Union{JobOptions,PrefixOptions,Nothing}

What the command line `args` asks for; nothing after the help that it asks
for is shown.  A wrong command line is an `ArgParseError`.
"""
function parse_command(args::Vector{String})
    parsed = parse_args(args, command_settings())
    parsed === nothing && return nothing
    command = parsed[COMMAND_KEY]
    o = parsed[command]
    command == PREFIX_COMMAND && return PrefixOptions(o[value_key(PROJECT)], o[value_key(KEY)])
    ignore = Vector{String}(o[value_key(IGNORE)])
    any(isempty, ignore) && throw(ArgParseError("$IGNORE needs a pattern"))
    assume = try
        parse_assumptions(o[value_key(ASSUME)])
    catch err
        err isa ErrorException || rethrow()
        throw(ArgParseError("$ASSUME is a list of $(join(sort!(collect(values(ASSUME_VALUES))), ", "))"))
    end
    return JobOptions(abspath(o[PACKAGE]), o[value_key(DEFAULT_BRANCH)], ignore, assume)
end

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

"""
    JobMode

What a test job did: every test item ran and was recorded (`JOB_RECORDED`),
the test items that the change can affect ran (`JOB_SELECTED`), or none can
be affected, so none ran (`JOB_SKIPPED`).
"""
@enum JobMode JOB_RECORDED JOB_SELECTED JOB_SKIPPED

# The value of the output `OUTPUT_MODE` for each (`action.yml`).
const JOB_MODE_VALUES = Dict(JOB_RECORDED => "recorded", JOB_SELECTED => "selected", JOB_SKIPPED => "skipped")

"""
    JobReport

What a test job did (`mode`, see `JobMode`); `updated` says whether the job
wrote a recording; `ran` of `items` test items ran, when the test process
said so.
"""
struct JobReport
    mode::JobMode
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

"""
    read_report(path) -> Union{Nothing,NamedTuple}

The scope (`SelectionScope`), its reason, and the counts of the
test items that ran and of all of them, from the report of a selection; or
nothing when the test process wrote none.
"""
function read_report(path::AbstractString)
    isfile(path) || return nothing
    scope, reason, ran, items = nothing, "", 0, 0
    for line in eachline(path)
        f = split(line, '\t')
        if f[1] == REPORT_SCOPE
            scope, reason = enum_of(SCOPE_VALUES, f[2]), unfield(f[3])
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
        items = updated ? trace_item_count(trace) : nothing
        warning = updated ? version_warning(trace) : nothing
        return JobReport(JOB_RECORDED, passed, updated, reason, items, items, time() - started, warning)
    end
    report = recording_file(o.pkgdir, REPORT_FILE)
    rm(report; force=true)
    passed = run_tests(julia, o.pkgdir, EnvVars(; mode=MODE_SELECT))
    r = read_report(report)
    r === nothing && return JobReport(JOB_SELECTED, passed, false, "the tests did not select", nothing, nothing,
        time() - started, nothing)
    return JobReport(r.ran == 0 ? JOB_SKIPPED : JOB_SELECTED, passed, false, r.reason, r.ran, r.items, time() - started,
        nothing)
end

function Base.show(io::IO, ::MIME"text/plain", r::JobReport)
    if r.mode == JOB_RECORDED
        println(io, "Every test item was run and recorded (", r.reason, ").")
        println(io, r.updated ? "The recording was written." : "The run did not finish: the recording was not written.")
    elseif r.mode == JOB_SKIPPED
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
    github.actions ? string(WARNING_COMMAND, message) : string("Warning: ", message)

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
    return string(CACHE_KEY_START, "-", Sys.KERNEL, "-", Sys.ARCH, "-", VERSION, "-", Base.GIT_VERSION_INFO.commit_short, "-",
        bytes2hex(sha256(apart))[1:16], "-")
end

# Writes the prefix as the output `prefix` of the step.
function prefix_to_github(prefix::AbstractString, github::GitHubVars)
    isempty(github.output) || open(io -> println(io, OUTPUT_PREFIX, "=", prefix), github.output, "a")
    return
end

# Writes the outputs of the step (the outputs of `action.yml`), and the report
# to the page of the run.
function report_to_github(r::JobReport, github::GitHubVars)
    isempty(github.output) || open(github.output, "a") do io
        println(io, OUTPUT_MODE, "=", JOB_MODE_VALUES[r.mode])
        println(io, OUTPUT_UPDATED, "=", r.updated)
        println(io, OUTPUT_PASSED, "=", r.passed)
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
        parse_command(args)
    catch err
        err isa ArgParseError || rethrow()
        println(stderr, err.text, "\n", HELP_HINT)
        return 2
    end
    parsed === nothing && return 0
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

end # module RegressionTestSelectorCLI
