"""
    Exports

The names that the modules of the package export or declare public, as the
bindings of the loaded package say (`PublicName`): a change reaches the test
items whose code finds the name through `using` of the module that changed
(`CodeNames`), and what asks of the names of modules (`Reflection`).
"""
struct Exports <: Handler end

"""
    PublicName

A name that a module of the package exports or declares public, as its
binding says: the module, the name, whether it is exported (`using` brings
in the exported names only, and only those of the module that it names),
and the global that it means (`binding_meaning`).
"""
struct PublicName
    mod::ModulePath
    name::Symbol
    exported::Bool
    meaning::BindingMeaning
end

"""
    public_names(t) -> Vector{PublicName}

The names that the modules of the package `t`, as it is loaded, export or
declare public, read from their bindings: also those that a macro or `eval`
declared, which the text of the package does not show.
"""
function public_names(t::Target)
    out = PublicName[]
    for m in own_modules(t), name in names(m)
        push!(out, PublicName(fullname(m), name, Base.isexported(m, name), binding_meaning(GlobalRef(m, name))))
    end
    return sort!(out; by=p -> (p.mod, p.name))
end

"""
    ExportsRecord

The names that the modules of the package exported or declared public
(`public_names`), and for each recorded test item, by index: what its code
finds through `using`, the modules of the package that its module used
(`CodeNames`), and whether its code could be read at all.
"""
struct ExportsRecord
    public::Vector{PublicName}
    implicit::Vector{Vector{Symbol}}
    used::Vector{Vector{ModulePath}}
    known::BitVector
end

record(::Exports, run) = ExportsRecord(public_names(run.target), [n.implicit for n in run.meanings],
    [n.used for n in run.meanings], BitVector([n.refs !== nothing for n in run.meanings]))

# -------------------------------------------------------------------- the changes

"""
    changed_public_names(before, now) -> Vector{Symbol}

The names whose declaration as public differs (`PublicName`): a module
exports a name that it did not, no longer exports it, makes an exported name
only `public`, or declares public a name that means another global.  Each
module counts on its own: a submodule that exports the name too does not
hide that the parent no longer does.
"""
changed_public_names(before::Vector{PublicName}, now::Vector{PublicName}) =
    sort!(unique!([p.name for p in symdiff(before, now)]))

# What `using` a module brings in, by the name in the module: the global
# that each name that the module exports means.
using_meanings(public::Vector{PublicName}) =
    Dict{QualifiedName,BindingMeaning}(QualifiedName(p.mod, p.name) => p.meaning for p in public if p.exported)

"""
    changed_through_using(before, now) -> Vector{QualifiedName}

The names that `using` their module brings in differently (`M.x`): exported
then and not now, or now and not then, or exported as another global.
"""
function changed_through_using(before::Vector{PublicName}, now::Vector{PublicName})
    b, n = using_meanings(before), using_meanings(now)
    changed = QualifiedName[q for q in union(keys(b), keys(n)) if get(b, q, nothing) != get(n, q, nothing)]
    return sort!(changed; by=q -> (q.path, q.name))
end

# Whether one of `names`, of a module of the package, is a type alias (`const
# V = Vector{Float64}`), or no longer exists, which `show` may print a type by.
function exports_alias(t::Target, names::Vector{Symbol})
    for name in names, m in own_modules(t)
        isdefinedglobal(m, name) || continue
        isconst(m, name) || continue
        v = getglobal(m, name)
        v isa Type || continue
        v isa Union{DataType,UnionAll} && nameof(v) === name && continue
        return true
    end
    return any(name -> !any(m -> isdefinedglobal(m, name), own_modules(t)), names)
end

"""
    ExportChanges

The names whose declaration as public changed (`changed_public_names`), those
that `using` their module brings in differently (`changed_through_using`),
and whether one of the names is a type alias, which `show` may print a type
by (`exports_alias`).
"""
struct ExportChanges
    exported::Vector{Symbol}
    through_using::Vector{QualifiedName}
    alias::Bool
end

function change(::Exports, ctx::Comparison)
    before = (recorded(ctx.trace, Exports())::ExportsRecord).public
    now = public_names(ctx.t)
    exported = changed_public_names(before, now)
    isempty(exported) && return nothing
    return ExportChanges(exported, changed_through_using(before, now), exports_alias(ctx.t, exported))
end

# The names that `using` brings in differently that the `k`th recorded test
# item may find: of a module that its module used, by a name that its code
# finds through `using`, or by any name when its code could not be read.
function found_through_using(c::ExportChanges, e::ExportsRecord, k::Int)
    return QualifiedName[q for q in c.through_using if q.path in e.used[k] && (!e.known[k] || q.name in e.implicit[k])]
end

function reason(::Exports, c::ExportChanges, trace::Trace, k::Int)
    e = recorded(trace, Exports())::ExportsRecord
    found = found_through_using(c, e, k)
    isempty(found) && return nothing
    e.known[k] || return string("its code could not be read, and the export of a module that it uses changed: ",
        name_text(first(found)))
    return string("its code finds ", name_text(first(found)), " through `using`, whose export changed")
end

shown(::Exports, c::ExportChanges, ::Trace) =
    [Shown("exports", ShownRow[row(String(name), "its export changed") for name in c.exported])]

function item_rows(::Exports, c::ExportChanges, trace::Trace, k::Int)
    e = recorded(trace, Exports())::ExportsRecord
    e.known[k] || return ShownRow[]
    found = found_through_using(c, e, k)
    return isempty(found) ? ShownRow[] : [row(string("finds ", join(name_text.(found), ", ")), "through `using`, whose export changed")]
end

# ------------------------------------------------------------------- the rows

const EXPORTS_TAG = "U"
const PUBLIC_ROW = "public"
const IMPLICIT_ROW = "implicit"
const USED_ROW = "used"
const UNKNOWN_ROW = "unknown"

handler_tag(::Exports) = EXPORTS_TAG

function rows(::Exports, e::ExportsRecord)
    out = Vector{String}[[PUBLIC_ROW, path_field(p.mod), field(String(p.name)), string(p.exported), meaning_fields(p.meaning)...]
                         for p in e.public]
    append!(out, [[IMPLICIT_ROW, string(k), list_field(names)] for (k, names) in enumerate(e.implicit) if !isempty(names)])
    append!(out, [[USED_ROW, string(k), path_field(path)] for (k, paths) in enumerate(e.used) for path in paths])
    append!(out, [[UNKNOWN_ROW, string(k)] for k in eachindex(e.known) if !e.known[k]])
    return out
end

function from_rows(::Exports, rows::Vector{Vector{String}}, trace)
    e = ExportsRecord(PublicName[], [Symbol[] for _ in trace.items], [ModulePath[] for _ in trace.items], trues(length(trace.items)))
    for f in rows
        f[1] == PUBLIC_ROW && push!(e.public, PublicName(read_path_field(f[2]), Symbol(unfield(f[3])), parse(Bool, f[4]),
            read_meaning(f[5], f[6])))
        f[1] == IMPLICIT_ROW && (e.implicit[parse(Int, f[2])] = Symbol.(read_list_field(f[3])))
        f[1] == USED_ROW && push!(e.used[parse(Int, f[2])], read_path_field(f[3]))
        f[1] == UNKNOWN_ROW && (e.known[parse(Int, f[2])] = false)
    end
    return e
end
