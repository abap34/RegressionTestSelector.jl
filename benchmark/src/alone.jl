# Recordings of one test item alone, which tell whether a change changed
# what that test item does by itself.  In a run of every test item, the trace
# of one may differ because of what the others ran: the code that they
# compiled, the generators that they made run, the state that they left.  A
# test item that a selection did not choose, whose outcome or trace changed,
# is recorded alone without the change and with it.
#
# The test items run alone from a second copy of the package (`alone_copy`),
# whose test file declares every test item and then keeps the one that the
# variable `ALONE_ITEM` names.

const ALONE_ITEM = "RTS_BENCHMARK_ITEM"

# The test file of a package, and where a copy that runs one test item
# alone keeps it.
const TEST_FILE = joinpath(TEST_DIRECTORY, "runtests.jl")
const EVERY_ITEM_FILE = joinpath(TEST_DIRECTORY, "every_item.jl")

const ALONE_TEST_FILE = """
    # Declares every test item of the package, and keeps the one that $ALONE_ITEM names.
    include($(repr(basename(EVERY_ITEM_FILE))))
    import RegressionTestSelector
    let name = ENV[$(repr(ALONE_ITEM))]
        filter!(item -> item.name == name, RegressionTestSelector.declared_items())
    end
    """

"""
    alone_copy(pkg, dest) -> String

A copy of the package at `pkg` at `dest` (`copy_package`) that runs only
the test item that the variable `ALONE_ITEM` names.
"""
function alone_copy(pkg::AbstractString, dest::AbstractString)
    copy_package(pkg, dest)
    every = joinpath(dest, EVERY_ITEM_FILE)
    ispath(every) && error("the tests of $pkg have a file $EVERY_ITEM_FILE, where a copy that runs one test item ",
        "alone keeps its test file")
    mv(joinpath(dest, TEST_FILE), every)
    write(joinpath(dest, TEST_FILE), ALONE_TEST_FILE)
    return dest
end

# A modification of the package as the copy that runs one test item alone makes it.
in_alone_copy(e::Edit) = e.file == TEST_FILE ? Edit(EVERY_ITEM_FILE, e.bytes, e.text) : e
in_alone_copy(r::Rewrite) = r.file == TEST_FILE ? Rewrite(EVERY_ITEM_FILE, r.text) : r

"""
    Alone

What the recordings of a test item alone say, without the change and with
it: its outcome changed (`ALONE_OUTCOME`), only its trace changed
(`ALONE_TRACE`), neither (`ALONE_SAME`: the difference came from the other
test items), or one recording was not written (`ALONE_NO_RECORDING`); or it
was not recorded alone, past the limit of a change (`ALONE_UNCHECKED`).
"""
@enum Alone ALONE_OUTCOME ALONE_TRACE ALONE_SAME ALONE_NO_RECORDING ALONE_UNCHECKED

const ALONE_VALUES = Dict(ALONE_OUTCOME => "outcome-changed", ALONE_TRACE => "trace-changed", ALONE_SAME => "same",
    ALONE_NO_RECORDING => "no-recording", ALONE_UNCHECKED => "unchecked")

function alone_verdict(before::Union{Nothing,ItemTrace}, now::Union{Nothing,ItemTrace})
    (before === nothing || now === nothing) && return ALONE_NO_RECORDING
    before.passed != now.passed && return ALONE_OUTCOME
    return same_trace(before, now) ? ALONE_SAME : ALONE_TRACE
end

"""
    AloneRuns

The copy that runs one test item alone (`pkg`), the directory of its
recordings (`dir`), and the trace of each test item alone without a change
that was recorded so far (nothing when it was not written).
"""
struct AloneRuns
    pkg::String
    dir::String
    base::Dict{String,Union{Nothing,ItemTrace}}
end

AloneRuns(pkg::AbstractString, dir::AbstractString) =
    AloneRuns(pkg, mkpath(dir), Dict{String,Union{Nothing,ItemTrace}}())

"""
    record_alone(runs, item, label, logs, limits, assume) -> Union{Nothing,ItemTrace}

Record the test item `item` alone in the copy of `runs` as it is now, and
its trace; the recording and the log are named by `label`.
"""
function record_alone(runs::AloneRuns, item::String, label::String, logs::AbstractString, limits::Limits,
                      assume::Tuple{Vararg{RTS.Assumption}})
    k = length(readdir(runs.dir)) + 1
    path = joinpath(runs.dir, "$label-$k.tsv")
    r = record(runs.pkg, path, joinpath(logs, "alone-$label-$k.log"), limits, assume; env=(ALONE_ITEM => item,))
    r.path === nothing && return nothing
    return get(item_traces(RTS.read_trace(path)), item, nothing)
end

"""
    check_alone!(runs, items, modifications, label, logs, limits, assume) -> Dict{String,Tuple{Alone,Vector{String}}}

Record each of `items` alone without the modifications (once for every
change) and with them, and say for each what the two recordings say
(`Alone`), with how they differ (`difference`).
"""
function check_alone!(runs::AloneRuns, items::Vector{String}, modifications::Vector{Modification}, label::String,
                      logs::AbstractString, limits::Limits, assume::Tuple{Vararg{RTS.Assumption}})
    for item in items
        haskey(runs.base, item) || (runs.base[item] = record_alone(runs, item, "base", logs, limits, assume))
    end
    now = with_edits(runs.pkg, Modification[in_alone_copy(m) for m in modifications]) do
        Dict(item => record_alone(runs, item, label, logs, limits, assume) for item in items)
    end
    return Dict(item => begin
        before, after = runs.base[item], now[item]
        (alone_verdict(before, after), before === nothing || after === nothing ? String[] : difference(before, after))
    end for item in items)
end
