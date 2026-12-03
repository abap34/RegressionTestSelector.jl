const NO_WORLD = UInt(0)

function each_entry(f::F, cache::Core.MethodCache) where {F}
    leaves = cache.leafcache::Memory{Any}
    for i in eachindex(leaves)
        isassigned(leaves, i) || continue
        each_typemap_entry(f, leaves[i])
    end
    each_typemap_entry(f, cache.cache)
    return
end

function each_typemap_entry(f::F, @nospecialize(x)) where {F}
    if x isa Core.TypeMapEntry
        while x isa Core.TypeMapEntry
            f(x)
            x = x.next
        end
    elseif x isa Core.TypeMapLevel
        for m in (x.targ, x.arg1, x.tname, x.name1)
            m isa Memory{Any} && each_in_memory(f, m)
        end
        each_typemap_entry(f, x.list)
        each_typemap_entry(f, x.any)
    end
    return
end

# Slot 1 holds the index; keys and values alternate, values on the odd slots from 3.
function each_in_memory(f::F, e::Memory{Any}) where {F}
    for i in 3:2:length(e)
        isassigned(e, i) || continue
        ei = e[i]
        if ei isa Memory{Any}
            for j in 3:2:length(ei)
                isassigned(ei, j) || continue
                each_typemap_entry(f, ei[j])
            end
        else
            each_typemap_entry(f, ei)
        end
    end
    return
end

"""
    Dispatched

What some code dispatched: the method instances of the entries, and the
argument types of the calls where they are narrower than the instance's.
"""
struct Dispatched
    instances::Vector{Core.MethodInstance}
    signatures::Vector{Any}
end

Dispatched() = Dispatched(Core.MethodInstance[], Any[])

function Base.append!(d::Dispatched, other::Dispatched)
    append!(d.instances, other.instances)
    append!(d.signatures, other.signatures)
    return d
end

"""
    take_dispatched!(t) -> Dispatched

Take every involved entry of the dispatch cache that is valid in some world,
and retire it.  An entry of types of other modules alone cannot lead to a
method of the package without type piracy, which is not followed.  An entry
of a call that takes a module (`mentions_module`), but of this package, is
taken too: what it reaches may ask what the module holds (`table_query`).
"""
function take_dispatched!(t::Target)
    taken = Dispatched()
    each_entry(Core.methodtable.cache) do entry
        entry.max_world == NO_WORLD && return
        mi = entry.func
        is_involved = involved(t, entry.sig)
        is_involved || (mentions_module(entry.sig) && !own_code(mi)) || return
        if mi isa Core.MethodInstance
            push!(taken.instances, mi)
            is_involved && entry.sig !== mi.specTypes && push!(taken.signatures, entry.sig)
        end
        setfield!(entry, :max_world, NO_WORLD, :release)
        return
    end
    return taken
end

# Whether `mi` is code of this package, which the runner calls between test items.
own_code(@nospecialize(mi)) =
    mi isa Core.MethodInstance && mi.def isa Method && Base.moduleroot(mi.def.module) === @__MODULE__

"""
    take_invoked!(methods) -> Vector{Core.MethodInstance}

Take every valid entry of the caches of `invoke` of `methods`, and retire
it: what `invoke` called since, which leaves no entry in the dispatch cache
(`take_dispatched!`).  `jl_gf_invoke_by_method` looks these caches up in
world 1, and its entries are valid from world 1 to world 1.
"""
function take_invoked!(methods::Vector{Method})
    taken = Core.MethodInstance[]
    for m in methods
        invokes = m.invokes
        invokes === nothing && continue
        each_typemap_entry(invokes) do entry
            entry.max_world == NO_WORLD && return
            mi = entry.func
            mi isa Core.MethodInstance && push!(taken, mi)
            setfield!(entry, :max_world, NO_WORLD, :release)
            return
        end
    end
    return taken
end

"""
    retire_dispatch_cache!()

Retire every entry, involved or not.  After the last test item, a walk then
finds valid only what was dispatched since: what the generators that run
again dispatch.
"""
function retire_dispatch_cache!()
    each_entry(Core.methodtable.cache) do entry
        entry.max_world == NO_WORLD || setfield!(entry, :max_world, NO_WORLD, :release)
        return
    end
    return
end
