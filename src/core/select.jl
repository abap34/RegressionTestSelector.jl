"""
    Decision

Whether a test item runs, and why: for the reason `why`, which the handler
`by` gave, or nothing (a new test item, or one that does not run).
"""
struct Decision
    run::Bool
    why::String
    by::Union{Nothing,Handler}
end

Decision(run::Bool, why::String) = Decision(run, why, nothing)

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
`SCOPE_ALL`, which the handler `by` gave) or why none does (with
`SCOPE_NONE`), and one decision for every test item, by name (`decisions`).
"""
struct Selection
    scope::SelectionScope
    reason::String
    decisions::Dict{String,Decision}
    by::Union{Nothing,Handler}
end

Selection(scope::SelectionScope, reason::String, decisions::Dict{String,Decision}) =
    Selection(scope, reason, decisions, nothing)

select_all(items::Vector{Item}, reason::String, by::Union{Nothing,Handler}=nothing) =
    Selection(SCOPE_ALL, reason, Dict(i.name => Decision(true, reason, by) for i in items), by)

"""
    Changes

What each of `HANDLERS` found changed since the recording (`found`, in
their order; nothing where one found nothing), when no change is one that
the selection does not follow (`RunAll`).
"""
struct Changes
    found::Vector{Any}
end

"""
    Changes(found...)

What the handlers in `found` found (`handler => change`); the other
handlers found nothing.
"""
function Changes(found::Pair{<:Handler}...)
    by_handler = Dict{Handler,Any}(found)
    return Changes(Any[get(by_handler, h, nothing) for h in HANDLERS])
end

"""
    changed(c, h) -> Union{Nothing,change_type(h)}

What the handler `h` found changed (`change`), or nothing.
"""
changed(c::Changes, h::Handler) = c.found[handler_index(h)]::Union{Nothing,change_type(h)}

# Whether the `k`th recorded test item runs: the first reason that a handler
# gives, with the handler; or no decision to run it.
function decide(trace::Trace, c::Changes, k::Int)
    for (h, change) in zip(HANDLERS, c.found)
        change === nothing && continue
        why = reason(h, change, trace, k)
        why === nothing || return Decision(true, why, h)
    end
    return Decision(false, "")
end

"""
    changes_since(trace, t, items) -> Union{Changes,RunAll}

What changed in the package as it is loaded now, and in the test items
declared now (`items`), since the recording `trace`: what each of
`HANDLERS` finds, in order (`Comparison`).  The first change that the
selection does not follow ends it (`RunAll`).
"""
function changes_since(trace::Trace, t::Target, items::Vector{Item})
    ctx = Comparison(trace, t, items)
    for h in HANDLERS
        found = change(h, ctx)
        found isa RunAll && return RunAll(found.reason, h)
        push!(ctx.found, found)
    end
    return Changes(ctx.found)
end

# Why a test item that the recording does not have runs.
const NEW_ITEM_REASON = "new test item"

"""
    select(trace, changes, items) -> Selection

Which of `items` a run of the package as it is loaded now has to run, given
the recording `trace` and what changed since it (`changes_since`): every
one, when a change is one that the selection does not follow (`RunAll`).
"""
select(::Trace, changes::RunAll, items::Vector{Item}) = select_all(items, changes.reason, changes.by)

function select(trace::Trace, changes::Changes, items::Vector{Item})
    recorded = Dict(r.name => k for (k, r) in enumerate(trace.items))
    decisions = Dict{String,Decision}()
    for item in items
        k = get(recorded, item.name, nothing)
        decisions[item.name] = k === nothing ? Decision(true, NEW_ITEM_REASON) : decide(trace, changes, k)
    end
    scope = any(d -> d.run, values(decisions)) ? SCOPE_SOME : SCOPE_NONE
    return Selection(scope, scope == SCOPE_NONE ? "nothing that the test items used changed" : "", decisions)
end
