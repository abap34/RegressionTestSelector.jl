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

const NO_HOOK = Returns(nothing)

# Runs `items` in one outer test set, which reports and throws at its end
# when one of them failed; `before` runs before every test item, once its
# module (`item_module`) is made, and `after` after it, with the test item and
# its module.  The outcomes are filled in as the items run, also when the set
# throws.
function run_items!(outcomes::Vector{Outcome}, items::Vector{Item}, package::Module; before=NO_HOOK, after=NO_HOOK)
    @testset "$(nameof(package))" begin
        for item in items
            m = item_module(item, package)
            before()
            outcome = run_item(item, package, m)
            after(item, m)
            push!(outcomes, outcome)
        end
    end
    return outcomes
end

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
        p = project_toml(dir)
        pkg, uuid = get(p, "name", nothing), get(p, "uuid", nothing)
        (pkg isa String && uuid isa String) && return Base.require(Base.PkgId(Base.UUID(uuid), pkg))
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
    vars = read_env(ENV)
    ordered = run_order(items, vars.shuffle, vars.seed)
    (vars.shuffle == SHUFFLE_OFF || vars.mode == MODE_PLAN) ||
        @info "RegressionTestSelector: the test items run in a random order; $ENV_SHUFFLE=$(vars.seed) runs them in it again"
    try
        if vars.mode == MODE_RECORD
            record_items(ordered, package, vars.assume)
        elseif vars.mode == MODE_SELECT || vars.mode == MODE_PLAN
            select_items(items, ordered, package, vars)
        else
            run_items!(Outcome[], ordered, package)
        end
    catch err
        # The outer test set throws at its end when a test item failed, which it reported.
        err isa Test.TestSetException || rethrow()
        return false
    end
    return true
end

# Runs `ordered`, the test items in the order in which they run, and records
# them (`MODE_RECORD`): the recording and the flows between them are files of
# the package.  A run that does not finish leaves no recording.
function record_items(ordered::Vector{Item}, package::Module, assume::Tuple{Vararg{Assumption}})
    dir = pkgdir(package)
    timing = Timing()
    recorder = Recorder(timed!(() -> Baseline(Target(package), assume), timing, "preparing"), timing)
    outcomes = Outcome[]
    try
        # The test items define methods and load packages: what follows them
        # runs in the newest world, where those are.
        timed!(timing, "running the test items") do
            run_items!(outcomes, ordered, package; before=() -> Base.invokelatest(begin_item!, recorder),
                after=(_, m) -> Base.invokelatest(end_item!, recorder, m))
        end
    finally
        length(outcomes) == length(ordered) && write_recording(dir, recorder, ordered, outcomes)
    end
    return nothing
end

# Writes the recording of the run of `ordered`, whose outcomes are `outcomes`,
# and the flows between the test items, in the package directory `dir`.
function write_recording(dir::String, recorder::Recorder, ordered::Vector{Item}, outcomes::Vector{Outcome})
    # The phases of the trace are those of `recorder.timing`, which this one ends.
    trace, flows = timed!(recorder.timing, "finishing") do
        Base.invokelatest(recorded_trace, recorder, ordered, outcomes)
    end
    trace_file = recording_file(dir, TRACE_FILE)
    mkpath(dirname(trace_file))
    write_trace(trace_file, trace)
    write_flows(recording_file(dir, FLOWS_FILE), flows)
    isempty(flows) || @warn flows_message(flows)
    return nothing
end

# Selects the test items of `items` that a change since the recording can
# affect (`MODE_SELECT`, `MODE_PLAN`), writes the report of the selection, and
# runs them in the order of `ordered` unless `vars` asks only for the plan.
function select_items(items::Vector{Item}, ordered::Vector{Item}, package::Module, vars::EnvVars)
    dir = pkgdir(package)
    started = time()
    trace_file = recording_file(dir, TRACE_FILE)
    isfile(trace_file) || error("no recording in ", trace_file, ": record with ", ENV_MODE, "=", MODE_VALUES[MODE_RECORD])
    trace = read_trace(trace_file)
    changes = changes_since(trace, Target(package), items)
    selection = select(trace, changes, items)
    write_report(recording_file(dir, REPORT_FILE), selection, items, time() - started)
    vars.explain == EXPLAIN_ON && explain(stdout, trace, items, changes, selection)
    vars.mode == MODE_PLAN && return nothing
    chosen = Item[item for item in ordered if selection.decisions[item.name].run]
    @info "RegressionTestSelector: $(length(chosen)) of $(length(items)) test items run" scope = SCOPE_VALUES[selection.scope] selection.reason
    isempty(chosen) || run_items!(Outcome[], chosen, package)
    return nothing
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
