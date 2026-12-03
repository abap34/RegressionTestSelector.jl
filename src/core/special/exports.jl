"""
    Exports

The names that the modules of the package export or declare public: a
change reaches the test items whose code finds the name through `using`
(`CodeNames`), and what asks of the names of modules (`Reflection`).
"""
struct Exports <: Handler end

"""
    ExportsRecord

What the code of each recorded test item finds through `using`
(`CodeNames`), by index, and whether its code could be read at all.
"""
struct ExportsRecord
    implicit::Vector{Vector{String}}
    known::BitVector
end

record(::Exports, run) = ExportsRecord([n.implicit for n in run.meanings], BitVector([!unknown_code(n.refs) for n in run.meanings]))

"""
    changed_exports(trace, now) -> Vector{String}

The names whose declarations as public differ from the recording's: a
module exports a name that it did not, no longer exports it, or makes an
exported name only `public`.  Each module counts on its own: a submodule that
exports the name too does not hide that the parent no longer does.
"""
changed_exports(trace::Trace, now::Vector{Definition}) =
    sort!(unique!([String(p.name) for p in symdiff(public_names(recorded_definitions(trace)), public_names(now))]))

# Whether one of `names`, of a module of the package, is a type alias (`const
# V = Vector{Float64}`), or no longer exists, which `show` may print a type by.
function exports_alias(t::Target, names::Vector{String})
    for name in Symbol.(names), m in own_modules(t)
        isdefinedglobal(m, name) || continue
        isconst(m, name) || continue
        v = getglobal(m, name)
        v isa Type || continue
        v isa Union{DataType,UnionAll} && nameof(v) === name && continue
        return true
    end
    return any(name -> !any(m -> isdefinedglobal(m, Symbol(name)), own_modules(t)), names)
end

# -------------------------------------------------------------------- the changes

"""
    ExportChanges

The names whose export changed (`changed_exports`), and whether one of them
is a type alias, which `show` may print a type by (`exports_alias`).
"""
struct ExportChanges
    exported::Vector{String}
    alias::Bool
end

function change(::Exports, ctx::Comparison)
    exported = changed_exports(ctx.trace, ctx.now)
    isempty(exported) && return nothing
    return ExportChanges(exported, exports_alias(ctx.t, exported))
end

function reason(::Exports, c::ExportChanges, trace::Trace, k::Int)
    e = recorded(trace, Exports())::ExportsRecord
    (!e.known[k] || any(in(c.exported), e.implicit[k])) || return nothing
    return "its code names a name whose export changed"
end

shown(::Exports, c::ExportChanges, ::Trace) = [Shown("exports", ShownRow[row(name, "its export changed") for name in c.exported])]

function item_rows(::Exports, c::ExportChanges, trace::Trace, k::Int)
    found = String[n for n in (recorded(trace, Exports())::ExportsRecord).implicit[k] if n in c.exported]
    return isempty(found) ? ShownRow[] : [row(string("names ", join(found, ", ")), "whose export changed")]
end

# ------------------------------------------------------------------- the rows

const EXPORTS_TAG = "U"
const IMPLICIT_ROW = "implicit"
const UNKNOWN_ROW = "unknown"

handler_tag(::Exports) = EXPORTS_TAG

function rows(::Exports, e::ExportsRecord)
    out = Vector{String}[[IMPLICIT_ROW, string(k), list_field(names)] for (k, names) in enumerate(e.implicit) if !isempty(names)]
    append!(out, [[UNKNOWN_ROW, string(k)] for k in eachindex(e.known) if !e.known[k]])
    return out
end

function from_rows(::Exports, rows::Vector{Vector{String}}, trace)
    e = ExportsRecord([String[] for _ in trace.items], trues(length(trace.items)))
    for f in rows
        f[1] == IMPLICIT_ROW && (e.implicit[parse(Int, f[2])] = read_list_field(f[3]))
        f[1] == UNKNOWN_ROW && (e.known[parse(Int, f[2])] = false)
    end
    return e
end
