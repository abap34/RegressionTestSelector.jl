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

record_type(::Bindings) = Vector{Binding}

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
    changed_binding(trace, t) -> Union{Nothing,RunAll}

Every test item runs when a recorded binding means another global now
(`binding_meaning`), for the first such one; else nothing.
"""
function changed_binding(trace::Trace, t::Target)
    modules = Dict(fullname(m) => m for m in own_modules(t))
    for b in recorded(trace, Bindings())
        mod = get(modules, b.mod, nothing)
        now = mod === nothing ? UNDEFINED_BINDING : binding_meaning(GlobalRef(mod, b.name))
        now == b.owner && continue
        return RunAll(string("a name of the package means something else: ", name_text(QualifiedName(b.mod, b.name)),
            " meant ", meaning_text(b.owner), " and means ", meaning_text(now), " now"))
    end
    return nothing
end

# ------------------------------------------------------------------ no run

unrecorded(::Bindings, _) = Binding[]

# -------------------------------------------------------------------- the changes

change(::Bindings, ctx::Comparison) = changed_binding(ctx.trace, ctx.t)
