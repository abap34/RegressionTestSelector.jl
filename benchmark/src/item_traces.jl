# What a recording says that the run of each test item did, in a form that
# two recordings of one package can be compared by.

"""
    ItemTrace

What a recording says of the run of one test item: whether it passed
(`passed`); the methods of the package that it used, each with the digest
of its code (`methods`, by key); the call signatures that it made
(`signatures`); the code that it ran, with the snippets that it names
(`code`); and what it asked of the method tables and of the names of
modules (`queries`).  A deterministic test item that uses the same
definitions in two runs has equal traces in them (`same_trace`).
"""
struct ItemTrace
    passed::Bool
    methods::Dict{String,String}
    signatures::Set{String}
    code::String
    queries::Set{String}
end

query_text(q::RTS.Query) = join(RTS.query_strings([q]), ' ')

"""
    item_traces(trace) -> Dict{String,ItemTrace}

The trace of each test item of the recording `trace`, by name.
"""
function item_traces(trace::RTS.Trace)
    out = Dict{String,ItemTrace}()
    for (k, r) in enumerate(trace.items)
        methods = Dict(trace.methods[i].key => trace.methods[i].digest for i in r.methods)
        signatures = Set(trace.signatures[i].text for i in r.signatures)
        queries = Set(query_text(q) for q in RTS.item_queries(trace, k))
        out[r.name] = ItemTrace(RTS.passed(r.outcome), methods, signatures, RTS.item_code(trace, r), queries)
    end
    return out
end

"""
    same_trace(a, b) -> Bool

Whether the traces `a` and `b` say that the runs did the same, whatever
their outcomes.
"""
same_trace(a::ItemTrace, b::ItemTrace) =
    a.methods == b.methods && a.signatures == b.signatures && a.code == b.code && a.queries == b.queries

# The marks of what a difference adds, takes away, or changes.
const ADDED_MARK = "+"
const GONE_MARK = "-"
const CHANGED_MARK = "~"

# What `difference` calls each part of a trace.
const METHOD_PART = "method"
const SIGNATURE_PART = "call"
const CODE_PART = "code"
const QUERY_PART = "query"
const OUTCOME_PART = "outcome"

function set_difference!(out::Vector{String}, part::String, before, now)
    foreach(x -> push!(out, string(ADDED_MARK, part, " ", x)), sort!(collect(setdiff(now, before))))
    foreach(x -> push!(out, string(GONE_MARK, part, " ", x)), sort!(collect(setdiff(before, now))))
    return out
end

"""
    difference(before, now) -> Vector{String}

What differs from the trace `before` to the trace `now`, one line each: a
method, call signature or query that is added (`+method area(::Square)`),
gone (`-call ...`), or a method whose digest changed (`~method ...`), and
whether the code or the outcome changed.
"""
function difference(before::ItemTrace, now::ItemTrace)
    out = String[]
    before.passed == now.passed || push!(out, string(CHANGED_MARK, OUTCOME_PART, " ", now.passed ? "passes" : "fails"))
    before.code == now.code || push!(out, string(CHANGED_MARK, CODE_PART))
    set_difference!(out, METHOD_PART, keys(before.methods), keys(now.methods))
    for key in sort!(collect(intersect(keys(before.methods), keys(now.methods))))
        before.methods[key] == now.methods[key] || push!(out, string(CHANGED_MARK, METHOD_PART, " ", key))
    end
    set_difference!(out, SIGNATURE_PART, before.signatures, now.signatures)
    set_difference!(out, QUERY_PART, before.queries, now.queries)
    return out
end
