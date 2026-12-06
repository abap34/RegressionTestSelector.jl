const JuliaLowering = Base.JuliaLowering

# ------------------------------------------------------------- types as values

"""
    type_names(t, T) -> Vector{QualifiedName}

The types and functions of the package that the type `T` names, read from
the type itself: the types that it is made of, and the function `f` of a
`typeof(f)` in it.  `Tuple{typeof(P.f), Vector{P.T}}` names `P.f` and `P.T`.
"""
type_names(t::Target, @nospecialize(T)) = sorted_names(type_names!(Set{QualifiedName}(), t, T))

function type_names!(out::Set{QualifiedName}, t::Target, @nospecialize(T))
    any_datatype(T) do D
        if D <: Function && isdefined(D, :instance)
            function_name!(out, t, D.instance)
        elseif own_module(t, D.name.module) && !made_up(D.name.name)
            push!(out, QualifiedName(D))
        end
        foreach(p -> held_names!(out, t, p), D.parameters)
        false
    end
    return out
end

function function_name!(out::Set{QualifiedName}, t::Target, f::Function)
    mod, name = parentmodule(f), nameof(f)
    own_module(t, mod) && !made_up(name) && push!(out, QualifiedName(mod, name))
    return out
end

# The types and functions of the package that the value `v` is: a type, or a function.
function held_names!(out::Set{QualifiedName}, t::Target, @nospecialize(v))
    v isa Type && return type_names!(out, t, v)
    v isa Function && return function_name!(out, t, v)
    return out
end

# ------------------------------------------------------ the code of a test item

"""
    using_modules(t, m) -> Vector{ModulePath}

The modules of the package that the module `m` uses (`using`), in which
the runtime resolves the names that `m` finds through `using`.  No function
of `Base` lists them: the runtime's own list is read.
"""
using_modules(t::Target, m::Module) =
    sort!(ModulePath[fullname(u) for u in ccall(:jl_module_usings, Any, (Any,), m)::Vector{Any} if u isa Module && own_module(t, u)])

# What `CodeNames` is collected in, for the package `t` in the world `world`.
struct Meanings
    t::Target
    world::UInt
    refs::Set{QualifiedName}
    implicit::Set{Symbol}
    queries::Set{Query}
end

Meanings(t::Target) = Meanings(t, Base.get_world_counter(), Set{QualifiedName}(), Set{Symbol}(), Set{Query}())

"""
    code_names(t, m, item) -> CodeNames

What the code of `item`, and of the snippets that it names, means in the
module `m` in which it ran (`CodeNames`): its body in a scope of its own, as
`@testset` runs it, each statement of a snippet at the top of `m`.
"""
function code_names(t::Target, m::Module, item::Item)
    found = Meanings(t)
    used = using_modules(t, m)
    codes = Any[Expr(:let, Expr(:block), item.code)]
    for name in item.setup
        s = get(DECLARED_SNIPPETS, name, nothing)
        s === nothing || append!(codes, s.code.args)
    end
    for ex in codes
        ex isa Union{Expr,Symbol} || continue
        names!(found, m, ex) || return unknown_names(used)
    end
    return CodeNames(sorted_names(found.refs), sort!(collect(found.implicit)), used, sort!(collect(found.queries); by=query_order))
end

# Adds what `ex` means in `m`; false when it cannot be read.
function names!(found::Meanings, m::Module, @nospecialize(ex))
    resolved, bindings = try
        resolved_syntax(m, ex)
    catch err
        rethrow_interrupt(err)
        return false
    end
    for b in bindings.info
        (b.kind === :global && b.mod !== nothing) || continue
        global_names!(found, GlobalRef(b.mod, Symbol(b.name)))
    end
    syntax_names!(found, bindings, resolved)
    return true
end

# `ex` as syntax in `m`, with its macros expanded and its names bound
# (`resolve_scopes`), and the table of its bindings.
function resolved_syntax(m::Module, @nospecialize(ex))
    world = Base.get_world_counter()
    st = JuliaLowering.rebase_layers(Base.expr_to_syntax(ex), m)
    expanded = JuliaLowering.expand_forms_1(st, world, true)
    ctx, desugared = JuliaLowering.expand_forms_2(expanded, world)
    ctx, resolved = JuliaLowering.resolve_scopes(ctx, desugared, false, false)
    return resolved, ctx.bindings
end

function global_names!(found::Meanings, ref::GlobalRef)
    kind = Base.binding_kind(Base.lookup_binding_partition(found.world, ref))
    Base.is_some_implicit(kind) && push!(found.implicit, ref.name)
    isdefinedglobal(ref.mod, ref.name) || return
    owner = owner_ref(ref)
    owner === nothing && return
    query = named_query(owner)
    query === nothing || push!(found.queries, query)
    value = constant_value(owner)
    # A module is no global that a change of the package changes.
    value isa Module && return
    own_module(found.t, owner.mod) && !made_up(owner.name) && push!(found.refs, QualifiedName(owner))
    held_names!(found.refs, found.t, value)
    return
end

# Adds what `st` holds besides its bindings: the values that a macro wrote
# into the code, the globals that it reads of a module (`M.x`, which
# `getproperty` reads), and `@isdefined`.
function syntax_names!(found::Meanings, bindings, st::Base.Syntax)
    if st.head === :value
        value_names!(found, st.value)
    elseif st.head === :isdefined
        push!(found.queries, ISDEFINED_QUERY)
    elseif is_property(st)
        mod = syntax_module(bindings, st.children[2])
        name = st.children[3]
        mod === nothing || name.head !== :symbol || global_names!(found, GlobalRef(mod, Symbol(name.value::String)))
    end
    st.children === nothing || foreach(c -> syntax_names!(found, bindings, c), st.children)
    return
end

# A value in the code: a type or function of the package, or a function or
# type that asks a question (`MethodError`), by its name where it is defined.
function value_names!(found::Meanings, @nospecialize(v))
    held_names!(found.refs, found.t, v)
    named = v isa DataType ? GlobalRef(v.name.module, v.name.name) :
            v isa Function && isdefined(typeof(v), :instance) ? GlobalRef(parentmodule(v), nameof(v)) : nothing
    named === nothing && return
    query = named_query(named)
    query === nothing || push!(found.queries, query)
    return
end

# `getproperty(x, :name)`, as lowering writes `x.name`.
is_property(st::Base.Syntax) = st.head === :call && length(st.children) == 3 && st.children[1].head === :top &&
    st.children[1].value == "getproperty"

# The module that the syntax `st` is: a constant global, a value, or such a module's constant global.
function syntax_module(bindings, st::Base.Syntax)
    v = if st.head === :value
        st.value
    elseif st.head === :bindingid
        b = JuliaLowering.get_binding(bindings, st)
        b.kind === :global && b.mod !== nothing ? constant_value(b.mod, Symbol(b.name)) : nothing
    elseif is_property(st) && st.children[3].head === :symbol
        outer = syntax_module(bindings, st.children[2])
        outer === nothing ? nothing : constant_value(outer, Symbol(st.children[3].value::String))
    else
        nothing
    end
    return v isa Module ? v : nothing
end
