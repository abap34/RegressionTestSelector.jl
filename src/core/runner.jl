const ENV_MODE = "RTS_MODE"
const ENV_TRACE = "RTS_TRACE"
const ENV_REPORT = "RTS_REPORT"
# Set to one of `EXPLAIN_ON`, a selection writes for a person, before the
# test items run, what changed and what each test item used (`explain`).
const ENV_EXPLAIN = "RTS_EXPLAIN"
const EXPLAIN_ON = ("1", "true")

const MODE_RECORD = "record"
const MODE_SELECT = "select"
const MODE_PLAN = "plan"

# The report of a selection (`RTS_REPORT`): a line of its scope, then a line
# for each test item, separated by tabs:
#
#   scope  <scope> <reason> <seconds>
#   item   <name> run|skip <why>
const REPORT_SCOPE = "scope"
const REPORT_ITEM = "item"
const REPORT_RUN = "run"
const REPORT_SKIP = "skip"

const NO_HOOK = () -> nothing

# Runs `items` in one outer test set, which reports and throws at its end
# when one of them failed; `before` and `after` run around every test item.
# The outcomes are filled in as the items run, also when the set throws.
function run_items!(outcomes::Vector{Outcome}, items::Vector{Item}, package::Module; before=NO_HOOK, after=NO_HOOK)
    @testset "$(nameof(package))" begin
        for item in items
            before()
            outcome = run_item(item, package)
            after()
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

Run the test items that the test files declared (`@testitem`), in order,
each in a module of its own that uses `Test` and the package under test
(`package_under_test`).  With the environment variables of the mode (see
`ENV_MODE`), record them, or run only what a change since the recording can
affect, after writing why when `ENV_EXPLAIN` asks for it.  Whether no test
item that ran failed.

The test files do not call it: it runs when the process that declared the
test items exits (`run_at_exit`).  An interactive session, which does not run
them when it exits, calls it.
"""
function run_declared()
    items = copy(declared_items())
    isempty(items) && return true
    package = package_under_test(items)
    mode = get(ENV, ENV_MODE, "")
    outcomes = Outcome[]
    try
        if mode == MODE_RECORD
            started = time()
            recorder = Recorder(Target(package))
            prepared = time()
            try
                run_items!(outcomes, items, package; after=() -> end_item!(recorder))
            finally
                if length(outcomes) == length(items)
                    ran = time()
                    trace = recorded_trace(recorder, items, outcomes)
                    pushfirst!(trace.timing, "preparing" => prepared - started,
                        "running the test items" => ran - prepared, "finishing" => time() - ran)
                    write_trace(ENV[ENV_TRACE], trace)
                end
            end
        elseif mode == MODE_SELECT || mode == MODE_PLAN
            started = time()
            trace = read_trace(ENV[ENV_TRACE])
            target = Target(package)
            changes = changes_since(trace, target)
            selection = select(trace, changes, items)
            seconds = time() - started
            report = get(ENV, ENV_REPORT, "")
            isempty(report) || write_report(report, selection, items, seconds)
            get(ENV, ENV_EXPLAIN, "") in EXPLAIN_ON && explain(stdout, trace, target, items, changes, selection)
            mode == MODE_PLAN && return true
            chosen = Item[item for item in items if selection.decisions[item.name].run]
            @info "RegressionTestSelector: $(length(chosen)) of $(length(items)) test items run" selection.scope selection.reason
            isempty(chosen) || run_items!(outcomes, chosen, package)
        else
            run_items!(outcomes, items, package)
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
        run_declared()
    catch err
        @error "RegressionTestSelector: the test items could not run" exception = (err, catch_backtrace())
        false
    end
    passed || exit(1)
    return nothing
end
