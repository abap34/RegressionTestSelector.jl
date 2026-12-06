"""
    ItemState

The code of a test item and of the snippets that it names, its outcome in
the recorded run, and `@noskip`: a test item whose code changed, that
failed, or that is `@noskip` runs; one that was not recorded runs as new
(`select`).
"""
struct ItemState <: Handler end

# -------------------------------------------------------------------- the changes

"""
    ItemChanges

Why each recorded test item that is declared now runs, by its index, for
its code, its outcome or `@noskip`; and what changed in the code of each
(`item_rows`), by its index.
"""
struct ItemChanges
    reasons::Dict{Int,String}
    rows::Dict{Int,Vector{ShownRow}}
end

function change(::ItemState, ctx::Comparison)
    trace = ctx.trace
    snippets = ctx.snippets
    recorded = Dict(r.name => k for (k, r) in enumerate(trace.items))
    reasons = Dict{Int,String}()
    rows = Dict{Int,Vector{ShownRow}}()
    for item in ctx.items
        k = get(recorded, item.name, nothing)
        k === nothing && continue
        r = trace.items[k]
        body = located_text(item.code)
        code = item_code(snippets, item.setup, body)
        why = code != item_code(trace, r) ? "its code changed" : !passed(r.outcome) ? "failed in the recorded run" :
              item.noskip ? "@noskip" : nothing
        why === nothing || (reasons[k] = why)
        rows[k] = code_changes(trace, r, item, snippets, body)
    end
    return ItemChanges(reasons, rows)
end

change_type(::ItemState) = ItemChanges

reason(::ItemState, c::ItemChanges, ::Trace, k::Int) = get(c.reasons, k, nothing)

item_rows(::ItemState, c::ItemChanges, ::Trace, k::Int) = get(c.rows, k, ShownRow[])

# What changed in the code of the test item `item` since its recording `r`:
# its setup, a snippet that it names in both, its body.  `snippets` are the
# codes of the snippets now (`snippet_texts`), and `body` its body now.
function code_changes(trace::Trace, r::RecordedItem, item::Item, snippets::Dict{Symbol,String}, body::String)
    out = ShownRow[]
    r.setup == item.setup ||
        push!(out, row("its setup", string("changed from [", join(r.setup, ", "), "] to [", join(item.setup, ", "), "]")))
    for s in item.setup
        s in r.setup && get(trace.snippets, s, "") != get(snippets, s, "") && push!(out, row("the snippet $s", "changed"))
    end
    r.body == body || push!(out, row("its body", "changed"))
    return out
end
