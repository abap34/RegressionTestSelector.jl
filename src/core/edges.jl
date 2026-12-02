const CC = Base.Compiler

function code_instances(mi::Core.MethodInstance)
    out = Core.CodeInstance[]
    isdefined(mi, :cache) || return out
    ci = mi.cache
    while true
        push!(out, ci)
        isdefined(ci, :next) || break
        ci = ci.next
    end
    return out
end

"""
    EdgeGraph

Method instances and bare methods, with the edges of their compiled code,
decoded when a closure first reaches them.
"""
struct EdgeGraph
    target::Target
    index::IdDict{Any,Int}
    nodes::Vector{Any}                   # Core.MethodInstance or Method
    out::Vector{Vector{Int}}
    signatures::Vector{Vector{Any}}      # involved signatures that the node's code resolved
    decoded::BitVector
    # Specializations of generated functions of the package whose
    # generators have not run again yet.
    pending::Vector{Int}
end

EdgeGraph(t::Target) = EdgeGraph(t, IdDict{Any,Int}(), Any[], Vector{Int}[], Vector{Any}[], BitVector(), Int[])

function graph_node!(g::EdgeGraph, @nospecialize(x))
    get!(g.index, x) do
        push!(g.nodes, x)
        push!(g.out, Int[])
        push!(g.signatures, Any[])
        push!(g.decoded, false)
        length(g.nodes)
    end
end

function note_signature!(g::EdgeGraph, node::Int, @nospecialize(sig))
    sig isa Type && involved(g.target, sig) && push!(g.signatures[node], sig)
    return
end

# An edge to what a lookup of `sig` (or an `invoke`) matched.  A bare method
# is a match that inference did not infer: a call of it that runs is
# dispatched, and so is a root of the test item that makes it.  The method
# itself stays among what the test item depends on.
function edge_target!(g::EdgeGraph, from::Int, @nospecialize(x))
    if x isa Core.CodeInstance
        push!(g.out[from], graph_node!(g, Base.get_ci_mi(x)))
    elseif x isa Core.MethodInstance || x isa Method
        push!(g.out[from], graph_node!(g, x))
    end
    return
end

# The edges of one code instance, decoded as `Compiler.verify_method` decodes
# them in this version of Julia: a callee; an integer n, a signature and n
# methods that a lookup matched (n < 0: the lookup did not cover the
# signature); a signature and the target of an `invoke` (the method table
# instead of a target: a lookup that did not cover the signature).  A
# `Core.PossiblyAmbiguous` marks the next item, and a `Core.Binding` is a
# global binding, which the selection does not follow.
function decode_edges!(g::EdgeGraph, from::Int, edges::Core.SimpleVector)
    j = 1
    while j <= length(edges)
        e = edges[j]
        if e isa Core.PossiblyAmbiguous || e isa Core.Binding
            j += 1
        elseif e isa Core.CodeInstance || e isa Core.MethodInstance || e isa Method
            edge_target!(g, from, e)
            j += 1
        elseif e isa Int
            n = abs(e)
            note_signature!(g, from, edges[j + 1])
            for k in 1:n
                edge_target!(g, from, edges[j + 1 + k])
            end
            j += 2 + n
        elseif e isa Type
            target = edges[j + 1]
            note_signature!(g, from, e)
            target isa Core.MethodTable || edge_target!(g, from, target)
            j += 2
        else
            # A kind of item that this reading does not know: not an edge.
            j += 1
        end
    end
    return
end

# The method of a node: the node itself, or the method of the method instance.
graph_method(@nospecialize(x)) = x isa Method ? x : (x.def isa Method ? x.def::Method : nothing)

function decode!(g::EdgeGraph, i::Int)
    g.decoded[i] && return
    g.decoded[i] = true
    x = g.nodes[i]
    x isa Core.MethodInstance || return
    m = graph_method(x)
    m === nothing && return
    # A specialization of a generated function of the package is among the
    # signatures of whoever used it, whatever types it involves.
    generated = isdefined(m, :generator)
    generated && own_method(g.target, m) ? push!(g.signatures[i], x.specTypes) : note_signature!(g, i, x.specTypes)
    for ci in code_instances(x)
        # Only the native compiler's code runs; other owners are other interpreters.
        ci.owner === nothing && isdefined(ci, :edges) && decode_edges!(g, i, ci.edges)
    end
    # The generator of any generated function may call the package, also one
    # of another package: it runs again for this specialization.
    generated && CC.may_invoke_generator(x) && push!(g.pending, i)
    return
end

# What the generators dispatch for the specializations `mis`, run again.
# Every entry of the dispatch cache is retired when this runs, so every call
# that a generator makes leaves an entry.
function regenerated(g::EdgeGraph, mis::Vector{Core.MethodInstance})
    world = Base.get_world_counter()
    foreach(mi -> generate(mi, world), mis)
    return take_dispatched!(g.target)
end

# Runs the generators of the pending specializations again, one function at a
# time, and adds what they dispatched as edges.  Whether any ran.
function regenerate!(g::EdgeGraph)
    isempty(g.pending) && return false
    by_method = IdDict{Method,Vector{Int}}()
    for i in g.pending
        push!(get!(Vector{Int}, by_method, (g.nodes[i]::Core.MethodInstance).def::Method), i)
    end
    empty!(g.pending)
    for nodes in values(by_method)
        d = regenerated(g, Core.MethodInstance[g.nodes[i] for i in nodes])
        targets = Int[graph_node!(g, callee) for callee in d.instances]
        for i in nodes
            append!(g.out[i], targets)
            for sig in d.signatures
                note_signature!(g, i, sig)
            end
        end
    end
    return true
end

"""
    closure(g, roots) -> Set{Int}

The nodes that `roots` reach over the edges.
"""
function closure(g::EdgeGraph, roots::Vector{Core.MethodInstance})
    seen = Set{Int}()
    work = Int[]
    for mi in roots
        i = graph_node!(g, mi)
        i in seen || (push!(seen, i); push!(work, i))
    end
    while !isempty(work)
        i = pop!(work)
        decode!(g, i)
        for j in g.out[i]
            j in seen || (push!(seen, j); push!(work, j))
        end
    end
    return seen
end

"""
    Uses

What a test item uses: the methods of the package that its closure reaches,
and the involved signatures that its code resolved.
"""
struct Uses
    methods::Set{Method}
    # By identity: comparing types for equality would ask the subtyping
    # algorithm, which is most of the time of a recording.
    signatures::Base.IdSet{Any}
end

Uses() = Uses(Set{Method}(), Base.IdSet{Any}())

"""
    uses(g, dispatched) -> Uses

What the calls in `dispatched` lead to over the edges.
"""
function uses(g::EdgeGraph, d::Dispatched)
    u = Uses()
    for i in closure(g, d.instances)
        union!(u.signatures, g.signatures[i])
        m = graph_method(g.nodes[i])
        m !== nothing && own_method(g.target, m) && push!(u.methods, m)
    end
    for sig in d.signatures
        involved(g.target, sig) && push!(u.signatures, sig)
    end
    return u
end

"""
    attribute(t, dispatched) -> Vector{Uses}

What each of `dispatched` (one per test item) leads to.  The generators of
the generated functions that some closure reaches run again first, until
they lead to no other specialization.
"""
function attribute(t::Target, dispatched::Vector{Dispatched})
    # What was dispatched after the last test item is nobody's.  Retiring it
    # also lets a generator that runs again leave an entry for every call.
    retire_dispatch_cache!()
    g = EdgeGraph(t)
    every_root = Core.MethodInstance[]
    foreach(d -> append!(every_root, d.instances), dispatched)
    closure(g, every_root)
    while regenerate!(g)
        closure(g, every_root)
    end
    return Uses[uses(g, d) for d in dispatched]
end
