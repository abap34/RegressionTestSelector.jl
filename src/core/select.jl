"""
    Decision

Whether a test item runs, and why.
"""
struct Decision
    run::Bool
    why::String
end

"""
    SelectionScope

How many test items a selection runs: none (`SCOPE_NONE`), some
(`SCOPE_SOME`), or every one, for a change that the selection does not
follow (`SCOPE_ALL`).
"""
@enum SelectionScope SCOPE_NONE SCOPE_SOME SCOPE_ALL

# How the report of a selection writes each (`REPORT_FILE`).
const SCOPE_VALUES = Dict(SCOPE_NONE => "none", SCOPE_SOME => "some", SCOPE_ALL => "all")

"""
    Selection

How many test items run (`scope`), why every one does (`reason`, with
`SCOPE_ALL`) or why none does (with `SCOPE_NONE`), and one decision for
every test item, by name (`decisions`).
"""
struct Selection
    scope::SelectionScope
    reason::String
    decisions::Dict{String,Decision}
end

select_all(items::Vector{Item}, reason::String) =
    Selection(SCOPE_ALL, reason, Dict(i.name => Decision(true, reason) for i in items))

"""
    Changes

What each of `HANDLERS` found changed since the recording (`found`, in
their order; nothing where one found nothing).  `reason` is set, and
`found` is empty, when a change is one that the selection does not follow:
every test item runs (`unfollowed`).
"""
struct Changes
    reason::Union{Nothing,String}
    found::Vector{Any}
end

"""
    Changes(found...)

What the handlers in `found` found (`handler => change`); the other
handlers found nothing.
"""
function Changes(found::Pair{<:Handler}...)
    by_handler = Dict{Handler,Any}(found)
    return Changes(nothing, Any[get(by_handler, h, nothing) for h in HANDLERS])
end

"""
    unfollowed(reason) -> Changes

A change that the selection does not follow, for `reason`: every test item runs.
"""
unfollowed(reason::String) = Changes(reason, Any[])

"""
    changed(c, h) -> Any

What the handler `h` found changed (`change`), or nothing.
"""
changed(c::Changes, h::Handler) = isempty(c.found) ? nothing : c.found[handler_index(h)]

# Why the `k`th recorded test item runs, or "": the first reason that a handler gives.
function why_runs(trace::Trace, c::Changes, k::Int)
    for (h, change) in zip(HANDLERS, c.found)
        change === nothing && continue
        why = reason(h, change, trace, k)
        why === nothing || return why
    end
    return ""
end

"""
    changes_since(trace, t, items) -> Changes

What changed in the package as it is loaded now, and in the test items
declared now (`items`), since the recording `trace`: what each of
`HANDLERS` finds, in order (`Comparison`).  When a change is one that the
selection does not follow, only why (`unfollowed`).
"""
function changes_since(trace::Trace, t::Target, items::Vector{Item})
    ctx = Comparison(trace, t, items)
    for h in HANDLERS
        found = change(h, ctx)
        found isa RunAll && return unfollowed(found.reason)
        push!(ctx.found, found)
    end
    return Changes(nothing, ctx.found)
end

"""
    select(trace, changes, items) -> Selection

Which of `items` a run of the package as it is loaded now has to run, given
the recording `trace` and what changed since it (`changes_since`): every
one, when a change is one that the selection does not follow.
"""
function select(trace::Trace, changes::Changes, items::Vector{Item})
    changes.reason === nothing || return select_all(items, changes.reason)
    recorded = Dict(r.name => k for (k, r) in enumerate(trace.items))
    decisions = Dict{String,Decision}()
    for item in items
        k = get(recorded, item.name, nothing)
        why = k === nothing ? "new test item" : why_runs(trace, changes, k)
        decisions[item.name] = Decision(!isempty(why), why)
    end
    scope = any(d -> d.run, values(decisions)) ? SCOPE_SOME : SCOPE_NONE
    return Selection(scope, scope == SCOPE_NONE ? "nothing that the test items used changed" : "", decisions)
end
