# What a global name means: the global that it is bound to, followed
# through imports, or that it means none.

"""
    BindingState

What a global name means when it means no global: nothing
(`UNDEFINED_BINDING`), or a name that two modules that are used both export
(`AMBIGUOUS_BINDING`).
"""
@enum BindingState UNDEFINED_BINDING AMBIGUOUS_BINDING

# What a global name means (`binding_meaning`).
const BindingMeaning = Union{QualifiedName,BindingState}

meaning_text(q::QualifiedName) = name_text(q)
meaning_text(s::BindingState) = s == UNDEFINED_BINDING ? "nothing" : "two globals"

"""
    binding_meaning(ref) -> BindingMeaning

The global that the global name `ref` means: its module and its name there,
also through an import that renames it (`using Base: sum as total` means
`Base.sum`).
"""
function binding_meaning(ref::GlobalRef)
    isdefinedglobal(ref.mod, ref.name) || return UNDEFINED_BINDING
    owner = owner_ref(ref)
    return owner === nothing ? AMBIGUOUS_BINDING : QualifiedName(owner)
end

# The global that `ref` means, followed through explicit imports, which may
# rename it, to the module that has it; nothing when the name is ambiguous.
function owner_ref(ref::GlobalRef)
    world = Base.get_world_counter()
    for _ in 1:MAX_IMPORTS
        bpart = Base.lookup_binding_partition(world, convert(Core.Binding, ref))
        Base.is_some_explicit_imported(Base.binding_kind(bpart)) || break
        from = Base.partition_restriction(bpart)
        from isa Core.Binding || break
        ref = from.globalref
    end
    owner = owner_module(ref.mod, ref.name)
    return owner === nothing ? nothing : GlobalRef(owner, ref.name)
end

# How many explicit imports of an import `owner_ref` follows.
const MAX_IMPORTS = 16

function owner_module(mod::Module, s::Symbol)
    try
        return Base.binding_module(mod, s)
    catch err
        rethrow_interrupt(err)
        return nothing
    end
end
