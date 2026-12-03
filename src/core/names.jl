const JuliaLowering = Base.JuliaLowering

# ------------------------------------------------------------- types as values

"""
    type_names(t, T) -> Vector{String}

The types and functions of the package that the type `T` names, as
`Module.name`, read from the type itself: the types that it is made of, and
the function `f` of a `typeof(f)` in it.  `Tuple{typeof(P.f), Vector{P.T}}`
names `P.f` and `P.T`.
"""
type_names(t::Target, @nospecialize(T)) = sort!(collect(type_names!(Set{String}(), t, T)))

function type_names!(out::Set{String}, t::Target, @nospecialize(T))
    any_datatype(T) do D
        if D <: Function && isdefined(D, :instance)
            function_name!(out, t, D.instance)
        elseif own_module(t, D.name.module) && !made_up(D.name.name)
            push!(out, qualified_name(D))
        end
        foreach(p -> held_names!(out, t, p), D.parameters)
        false
    end
    return out
end

function function_name!(out::Set{String}, t::Target, f::Function)
    mod, name = parentmodule(f), nameof(f)
    own_module(t, mod) && !made_up(name) && push!(out, string(mod, '.', name))
    return out
end

# The types and functions of the package that the value `v` is: a type, or a function.
function held_names!(out::Set{String}, t::Target, @nospecialize(v))
    v isa Type && return type_names!(out, t, v)
    v isa Function && return function_name!(out, t, v)
    return out
end

# ------------------------------------------------------ the code of a test item

"""
    CodeNames

The globals that the code of a test item means, read from its syntax with
its macros expanded and its scopes resolved (`JuliaLowering`), not from its
text: a local variable is none of them, and a string is no name.

- `refs`: the globals of the package, as `Module.name` where they are
  defined.  An import is followed to its owner (`U` of `using P: T as U` is
  `P.T`); a constant that holds a type or function of the package adds it
  (`const S = P.T`), as does a type or function that a macro wrote into the
  code as a value.
- `implicit`: the names that it finds through `using`, whose meaning an
  export changes (`f` of `!f(x)` under `using P`).

`refs` is `[UNKNOWN_REFS]` when the code could not be read: then every
change counts (`unknown_code`).
"""
struct CodeNames
    refs::Vector{String}
    implicit::Vector{String}
end

const UNKNOWN_NAMES = CodeNames([UNKNOWN_REFS], String[])

"""
    code_names(t, m, item) -> CodeNames

What the code of `item`, and of the snippets that it names, means in the
module `m` in which it ran (`CodeNames`): its body in a scope of its own, as
`@testset` runs it, each statement of a snippet at the top of `m`.
"""
function code_names(t::Target, m::Module, item::Item)
    refs, implicit = Set{String}(), Set{String}()
    codes = Any[Expr(:let, Expr(:block), item.code)]
    for name in item.setup
        s = get(DECLARED_SNIPPETS, name, nothing)
        s === nothing || append!(codes, s.code.args)
    end
    for ex in codes
        ex isa Union{Expr,Symbol} || continue
        names!(refs, implicit, t, m, ex) || return UNKNOWN_NAMES
    end
    return CodeNames(sort!(collect(refs)), sort!(collect(implicit)))
end

# Adds what `ex` means in `m`; false when it cannot be read.
function names!(refs::Set{String}, implicit::Set{String}, t::Target, m::Module, @nospecialize(ex))
    resolved, bindings = try
        resolved_syntax(m, ex)
    catch
        return false
    end
    world = Base.get_world_counter()
    for b in bindings.info
        (b.kind === :global && b.mod !== nothing) || continue
        global_names!(refs, implicit, t, GlobalRef(b.mod, Symbol(b.name)), world)
    end
    value_names!(refs, implicit, t, bindings, resolved, world)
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

function global_names!(refs::Set{String}, implicit::Set{String}, t::Target, ref::GlobalRef, world::UInt)
    kind = Base.binding_kind(Base.lookup_binding_partition(world, ref))
    Base.is_some_implicit(kind) && push!(implicit, String(ref.name))
    isdefinedglobal(ref.mod, ref.name) || return
    owner = owner_ref(ref)
    owner === nothing && return
    value = constant_of(owner.mod, owner.name)
    # A module is no global that a change of the package changes.
    value isa Module && return
    own_module(t, owner.mod) && !made_up(owner.name) && push!(refs, string(owner.mod, '.', owner.name))
    held_names!(refs, t, value)
    return
end

# Adds the values in `st` (what a macro wrote into the code) and the globals
# that it reads of a module (`M.x`, which `getproperty` reads).
function value_names!(refs::Set{String}, implicit::Set{String}, t::Target, bindings, st::Base.Syntax, world::UInt)
    if st.head === :value
        held_names!(refs, t, st.value)
    elseif is_property(st)
        mod = module_of(bindings, st.children[2])
        name = st.children[3]
        mod === nothing || name.head !== :symbol ||
            global_names!(refs, implicit, t, GlobalRef(mod, Symbol(name.value::String)), world)
    end
    st.children === nothing || foreach(c -> value_names!(refs, implicit, t, bindings, c, world), st.children)
    return
end

# `getproperty(x, :name)`, as lowering writes `x.name`.
is_property(st::Base.Syntax) = st.head === :call && length(st.children) == 3 && st.children[1].head === :top &&
    st.children[1].value == "getproperty"

# The module that `st` is: a constant global, a value, or such a module's constant global.
function module_of(bindings, st::Base.Syntax)
    v = if st.head === :value
        st.value
    elseif st.head === :bindingid
        b = JuliaLowering.get_binding(bindings, st)
        b.kind === :global && b.mod !== nothing ? constant_of(b.mod, Symbol(b.name)) : nothing
    elseif is_property(st) && st.children[3].head === :symbol
        outer = module_of(bindings, st.children[2])
        outer === nothing ? nothing : constant_of(outer, Symbol(st.children[3].value::String))
    else
        nothing
    end
    return v isa Module ? v : nothing
end

constant_of(mod::Module, name::Symbol) = isdefinedglobal(mod, name) && isconst(mod, name) ? getglobal(mod, name) : nothing
