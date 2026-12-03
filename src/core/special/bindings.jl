"""
    Bindings

What the names of the top-level code of the package mean in its modules
(`Binding`, recorded by `bindings`): a name that means another global now
runs every test item.
"""
struct Bindings <: Handler end

"""
    Binding

The module whose binding a name means in a module of the package
(`binding_owner`).
"""
struct Binding
    mod::String
    name::Symbol
    owner::String
end

record(::Bindings, run) = run.bindings

"""
    bindings(t, names) -> Vector{Binding}

The module that each of `names` means in each module of the package, where
it means something.
"""
function bindings(t::Target, names)
    out = Binding[]
    for mod in own_modules(t), name in sort!(collect(names))
        owner = binding_owner(GlobalRef(mod, name))
        owner == UNDEFINED_BINDING || push!(out, Binding(string(mod), name, owner))
    end
    return out
end

"""
    changed_binding(trace, t) -> Union{Nothing,String}

The first recorded binding that means another global now (`binding_owner`),
described, or nothing.
"""
function changed_binding(trace::Trace, t::Target)
    modules = Dict(string(m) => m for m in own_modules(t))
    for b in recorded(trace, Bindings())::Vector{Binding}
        mod = get(modules, b.mod, nothing)
        now = mod === nothing ? UNDEFINED_BINDING : binding_owner(GlobalRef(mod, b.name))
        now == b.owner || return "$(b.mod).$(b.name) meant $(b.owner) and means $now now"
    end
    return nothing
end

# ------------------------------------------------------------------- the rows

const BINDINGS_TAG = "B"

handler_tag(::Bindings) = BINDINGS_TAG

rows(::Bindings, bindings::Vector{Binding}) = [[field(b.mod), field(String(b.name)), field(b.owner)] for b in bindings]

from_rows(::Bindings, rows::Vector{Vector{String}}, _) =
    Binding[Binding(unfield(f[1]), Symbol(unfield(f[2])), unfield(f[3])) for f in rows]

# -------------------------------------------------------------------- the changes

function change(::Bindings, ctx::Comparison)
    binding = changed_binding(ctx.trace, ctx.t)
    return binding === nothing ? nothing : RunAll("a name of the package means something else: $binding")
end
