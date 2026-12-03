"""
    run_order(items, shuffle, seed) -> Vector{Item}

`items` in the order in which they run (`Shuffle`): as they are with
`SHUFFLE_OFF`; with `SHUFFLE_ON`, shuffled by `Xoshiro(seed)`, the same with
the same Julia.  The global generator is left as it is.
"""
function run_order(items::Vector{Item}, shuffle::Shuffle, seed::UInt64)
    shuffle == SHUFFLE_ON && return Random.shuffle(Random.Xoshiro(seed), items)
    return copy(items)
end

# What the selector keeps in the directory `RECORDING_DIR` of the package
# under test: the recording (`TRACE_FILE`), which `MODE_RECORD` writes and
# `MODE_SELECT` and `MODE_PLAN` read; the report of the last selection
# (`REPORT_FILE`, see `write_report`); the flows between the test items that
# the recording found (`FLOWS_FILE`, see `write_flows`); and the digests of
# the files that the tests do not follow when the recording was made
# (`FILES_FILE`), which the command line of a job writes.
const RECORDING_DIR = ".rts"
const TRACE_FILE = "trace.tsv"
const REPORT_FILE = "report.tsv"
const FLOWS_FILE = "flows.tsv"
const FILES_FILE = "files.tsv"

# The file `name` of `RECORDING_DIR` of the package in the directory `pkgdir`.
recording_file(pkgdir::AbstractString, name::AbstractString) = joinpath(pkgdir, RECORDING_DIR, name)

# The report of a selection (`REPORT_FILE`): a line of its scope, then a line
# for each test item, separated by tabs:
#
#   scope  <scope> <reason> <seconds>
#   item   <name> run|skip <why>
const REPORT_SCOPE = "scope"
const REPORT_ITEM = "item"
const REPORT_RUN = "run"
const REPORT_SKIP = "skip"

const NO_HOOK = Returns(nothing)

# Runs `items` in one outer test set, which reports and throws at its end
# when one of them failed; `before` runs before every test item, and `after`
# after it, with the test item and its module (`item_module`).  The outcomes
# are filled in as the items run, also when the set throws.
function run_items!(outcomes::Vector{Outcome}, items::Vector{Item}, package::Module; before=NO_HOOK, after=NO_HOOK)
    @testset "$(nameof(package))" begin
        for item in items
            before()
            m = item_module(item, package)
            outcome = run_item(item, package, m)
            after(item, m)
            push!(outcomes, outcome)
        end
    end
    return outcomes
end

function write_report(path::AbstractString, s::Selection, items::Vector{Item}, seconds::Float64)
    open(path, "w") do io
        println(io, REPORT_SCOPE, '\t', s.scope, '\t', field(s.reason), '\t', seconds)
        for item in items
            d = s.decisions[item.name]
            println(io, REPORT_ITEM, '\t', field(item.name), '\t', d.run ? REPORT_RUN : REPORT_SKIP, '\t', field(d.why))
        end
    end
    return path
end

# The files that name a package, in the order that Julia reads them.
const PROJECT_FILES = ("JuliaProject.toml", "Project.toml")

"""
    package_under_test(items) -> Module

The package whose tests declared `items`: the nearest directory, from the
one of the file of the first of them (or the current directory, when that
file is not known) up, whose project file names a package.  It is loaded
when it is not yet.
"""
function package_under_test(items::Vector{Item})
    file = first(items).file
    start = isabspath(file) ? dirname(file) : pwd()
    dir = start
    while true
        for name in PROJECT_FILES
            project = joinpath(dir, name)
            isfile(project) || continue
            p = Base.parsed_toml(project)
            pkg, uuid = get(p, "name", nothing), get(p, "uuid", nothing)
            (pkg isa String && uuid isa String) && return Base.require(Base.PkgId(Base.UUID(uuid), pkg))
        end
        parent = dirname(dir)
        parent == dir && error("no package in $start or above it: the test items test a package")
        dir = parent
    end
end

"""
    run_declared() -> Bool

Run the test items that the test files declared (`@testitem`), in order or
in a random order, each in a module of its own that uses `Test` and the
package under test (`package_under_test`).  The environment variables
(`EnvVars`) may ask to record them, or to run only what a change since the
recording can affect, after writing why; those run in the order that all of
them would run in.  The recording and the report of a selection are files
of the package (`RECORDING_DIR`).  Whether no test item that ran failed.

The test files do not call it: it runs when the process that declared the
test items exits (`run_at_exit`).  An interactive session, which does not run
them when it exits, calls it.
"""
function run_declared()
    items = copy(declared_items())
    isempty(items) && return true
    package = package_under_test(items)
    dir = pkgdir(package)
    trace_file = recording_file(dir, TRACE_FILE)
    vars = read_env(ENV)
    ordered = run_order(items, vars.shuffle, vars.seed)
    (vars.shuffle == SHUFFLE_OFF || vars.mode == MODE_PLAN) ||
        @info "RegressionTestSelector: the test items run in a random order; $ENV_SHUFFLE=$(vars.seed) runs them in it again"
    outcomes = Outcome[]
    try
        if vars.mode == MODE_RECORD
            started = time()
            recorder = Recorder(Target(package), vars.assume)
            prepared = time()
            try
                # The test items define methods and load packages: what
                # follows them runs in the newest world, where those are.
                run_items!(outcomes, ordered, package;
                    after=(_, m) -> Base.invokelatest(end_item!, recorder, m))
            finally
                if length(outcomes) == length(ordered)
                    ran = time()
                    trace = Base.invokelatest(recorded_trace, recorder, ordered, outcomes)
                    pushfirst!(trace.timing, "preparing" => prepared - started,
                        "running the test items" => ran - prepared, "finishing" => time() - ran)
                    mkpath(dirname(trace_file))
                    write_trace(trace_file, trace)
                    write_flows(recording_file(dir, FLOWS_FILE), recorder.flows)
                    isempty(recorder.flows) || @warn flows_message(recorder.flows)
                end
            end
        elseif vars.mode == MODE_SELECT || vars.mode == MODE_PLAN
            started = time()
            isfile(trace_file) ||
                error("no recording in ", trace_file, ": record with ", ENV_MODE, "=", MODE_VALUES[MODE_RECORD])
            trace = read_trace(trace_file)
            target = Target(package)
            changes = changes_since(trace, target)
            selection = select(trace, changes, items)
            seconds = time() - started
            write_report(recording_file(dir, REPORT_FILE), selection, items, seconds)
            vars.explain == EXPLAIN_ON && explain(stdout, trace, target, items, changes, selection)
            vars.mode == MODE_PLAN && return true
            chosen = Item[item for item in ordered if selection.decisions[item.name].run]
            @info "RegressionTestSelector: $(length(chosen)) of $(length(items)) test items run" selection.scope selection.reason
            isempty(chosen) || run_items!(outcomes, chosen, package)
        else
            run_items!(outcomes, ordered, package)
        end
    catch err
        # The outer test set throws at its end when a test item failed, which it reported.
        err isa Test.TestSetException || rethrow()
        return false
    end
    return true
end

# Whether the test items run when the process exits.
const RUN_AT_EXIT = Ref(false)

"""
    schedule_run!()

Make the declared test items run when the process exits (`run_at_exit`),
once.  Not in an interactive session: it may declare test items, by
`include`ing the test files, long before it exits.
"""
function schedule_run!()
    (RUN_AT_EXIT[] || isinteractive()) && return nothing
    RUN_AT_EXIT[] = true
    atexit(run_at_exit)
    return nothing
end

"""
    run_at_exit(code)

What the process that declared test items does when it exits: when the test
files were read without an error (`code`, the exit code, is 0), it runs the
test items (`run_declared`), and exits with 1 when one of them failed or
they could not run.  Hooks of `atexit` run last registered first: one that a
package registers after the first test item is declared runs before them.
"""
function run_at_exit(code::Integer)
    code == 0 || return nothing
    passed = try
        # A hook of `atexit` runs in the world in which it was registered:
        # the methods that the test items defined or loaded are newer.
        Base.invokelatest(run_declared)
    catch err
        @error "RegressionTestSelector: the test items could not run" exception = (err, catch_backtrace())
        false
    end
    passed || exit(1)
    return nothing
end
