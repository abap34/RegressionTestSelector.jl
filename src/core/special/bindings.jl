"""
    Bindings

What the names of the top-level code of the package mean in its modules
(`Binding`, recorded by `bindings`): a name that means another global now
runs every test item.
"""
struct Bindings <: Handler end

"""
    Binding

What a name means in a module of the package (`binding_meaning`).
"""
struct Binding
    mod::ModulePath
    name::Symbol
    owner::BindingMeaning
end

record(::Bindings, run) = run.bindings

"""
    bindings(t, names) -> Vector{Binding}

What each of `names` means in each module of the package, where it means
something.
"""
function bindings(t::Target, names)
    out = Binding[]
    for mod in own_modules(t), name in sort!(collect(names))
        owner = binding_meaning(GlobalRef(mod, name))
        owner == UNDEFINED_BINDING || push!(out, Binding(fullname(mod), name, owner))
    end
    return out
end

"""
    changed_binding(trace, t) -> Union{Nothing,String}

The first recorded binding that means another global now (`binding_meaning`),
described, or nothing.
"""
function changed_binding(trace::Trace, t::Target)
    modules = Dict(fullname(m) => m for m in own_modules(t))
    for b in recorded(trace, Bindings())::Vector{Binding}
        mod = get(modules, b.mod, nothing)
        now = mod === nothing ? UNDEFINED_BINDING : binding_meaning(GlobalRef(mod, b.name))
        now == b.owner && continue
        return string(name_text(QualifiedName(b.mod, b.name)), " meant ", meaning_text(b.owner), " and means ",
            meaning_text(now), " now")
    end
    return nothing
end

# ------------------------------------------------------------------- the rows

const BINDINGS_TAG = "B"

handler_tag(::Bindings) = BINDINGS_TAG

# What a name means as two fields: the global (`name_list`), or the state of
# a name that means none (`BindingState`), the other empty; and back.
meaning_fields(q::QualifiedName) = (field(name_list(q)), "")
meaning_fields(s::BindingState) = ("", string(Int(s)))
read_meaning(global_field::AbstractString, state::AbstractString) =
    isempty(state) ? read_name_list(unfield(global_field)) : BindingState(parse(Int, state))

rows(::Bindings, bindings::Vector{Binding}) =
    [[path_field(b.mod), field(String(b.name)), meaning_fields(b.owner)...] for b in bindings]

from_rows(::Bindings, rows::Vector{Vector{String}}, _) =
    Binding[Binding(read_path_field(f[1]), Symbol(unfield(f[2])), read_meaning(f[3], f[4])) for f in rows]

# -------------------------------------------------------------------- the changes

function change(::Bindings, ctx::Comparison)
    binding = changed_binding(ctx.trace, ctx.t)
    return binding === nothing ? nothing : RunAll("a name of the package means something else: $binding")
end
