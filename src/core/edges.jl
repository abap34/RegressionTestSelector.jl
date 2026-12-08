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
    lookups::Vector{Vector{Any}}         # abstract lookups that inference made for the node's code (`note_lookup!`)
    globals::Vector{Vector{GlobalRef}}   # the globals that the node's code reads or writes
    decoded::BitVector
    # Specializations of generated functions of the package whose
    # generators have not run again yet.
    pending::Vector{Int}
    # What each method that is not of the package asks of the method tables (`table_query`).
    table_queries::IdDict{Method,Union{Nothing,Query}}
    # The callees that the package extends (`extended_callees`), and whether
    # an abstract lookup of a callee is kept (`lookup_kept`).
    extended::Vector{Any}
    kept::IdDict{Any,Bool}
end

EdgeGraph(t::Target) =
    EdgeGraph(t, IdDict{Any,Int}(), Any[], Vector{Int}[], Vector{Any}[], Vector{Any}[], Vector{GlobalRef}[], BitVector(),
        Int[], IdDict{Method,Union{Nothing,Query}}(), extended_callees(t, own_methods(t)), IdDict{Any,Bool}())

function graph_node!(g::EdgeGraph, @nospecialize(x))
    get!(g.index, x) do
        push!(g.nodes, x)
        push!(g.out, Int[])
        push!(g.signatures, Any[])
        push!(g.lookups, Any[])
        push!(g.globals, GlobalRef[])
        push!(g.decoded, false)
        length(g.nodes)
    end
end

function note_signature!(g::EdgeGraph, node::Int, @nospecialize(sig))
    sig isa Type && involved(g.target, sig) && push!(g.signatures[node], sig)
    return
end

"""
    note_lookup!(g, node, sig)

Keep the signature `sig` of a lookup that inference made for the code of
`node`: among its signatures when it involves the package (`involved`);
among its lookups when it is abstract and its callee is one that the
package may extend (`lookup_kept`).  A method added for a type of the
package may match an abstract lookup that names no type of the package
(`ndims(::AbstractVector{Int})` matches `ndims(::Box)` when
`Box <: AbstractVector{Int}`) and change what inference found for it, which
code may use (the element type of an empty `map`).  A concrete lookup that
names no type of the package it matches only when it can be called without
a type of the package (`Piracy`).  A lookup that matched too many methods
left no edge: inference gave up on it, and a method added keeps it so.
"""
function note_lookup!(g::EdgeGraph, node::Int, @nospecialize(sig))
    sig isa Type || return
    if involved(g.target, sig)
        push!(g.signatures[node], sig)
    elseif !Base.isdispatchtuple(sig) && memo!(c -> lookup_kept(g.extended, c), g.kept, callee_type(sig))
        push!(g.lookups[node], sig)
    end
    return
end

# The lookup that a callee alone stands for: one that matched one method and
# covered its signature, which is the types of the callee.  An abstract one
# is a lookup that inference made for an abstract call (`note_lookup!`); a
# concrete one is among the signatures of the callee (`decode!`).  The types
# of a specialization that is wider than the call (`@nospecialize`) are not
# a lookup: they come with the n methods of one.
function note_callee_lookup!(g::EdgeGraph, from::Int, @nospecialize(x))
    mi = x isa Core.CodeInstance ? Base.get_ci_mi(x) : x isa Core.MethodInstance ? x : nothing
    mi === nothing || Base.isdispatchtuple(mi.specTypes) || note_lookup!(g, from, mi.specTypes)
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
# them in this version of Julia: a callee, which is all that a lookup that
# matched one method and covered its signature leaves (the signature is the
# callee's: `decode!`); an integer n, a signature and n methods that a lookup
# matched (n < 0: the lookup did not cover the signature); a signature and
# the target of an `invoke` (the method table instead of a target: a lookup
# that did not cover the signature, which a method added may cover).  A
# `Core.PossiblyAmbiguous` marks the next item, and a `Core.Binding` is a
# global binding, which the selection does not follow (`Crossing` keeps it).
function decode_edges!(g::EdgeGraph, from::Int, edges::Core.SimpleVector)
    j = 1
    while j <= length(edges)
        e = edges[j]
        if e isa Core.PossiblyAmbiguous
            j += 1
        elseif e isa Core.Binding
            push!(g.globals[from], e.globalref)
            j += 1
        elseif e isa Core.CodeInstance || e isa Core.MethodInstance || e isa Method
            note_callee_lookup!(g, from, e)
            edge_target!(g, from, e)
            j += 1
        elseif e isa Int
            n = abs(e)
            note_lookup!(g, from, edges[j + 1])
            for k in 1:n
                edge_target!(g, from, edges[j + 1 + k])
            end
            j += 2 + n
        elseif e isa Type
            target = edges[j + 1]
            if target isa Core.MethodTable
                note_lookup!(g, from, e)
            else
                note_signature!(g, from, e)
                edge_target!(g, from, target)
            end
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
# Every entry of the dispatch cache is retired first, so every call that a
# generator makes leaves an entry, and what this process dispatched since
# the last test item (a field of a specialization of a type of the package,
# read by the recording) is no generator's.
function regenerated(g::EdgeGraph, mis::Vector{Core.MethodInstance})
    take_dispatched!(g.target)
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
    closure(g, roots) -> Vector{Pair{Int,Int}}

The nodes that `roots` reach over the edges, nearest first, each with the
node from which the edges first reached it (0 for a root).
"""
function closure(g::EdgeGraph, roots::Vector{Core.MethodInstance})
    from = Dict{Int,Int}()
    order = Pair{Int,Int}[]
    for mi in roots
        i = graph_node!(g, mi)
        haskey(from, i) || (from[i] = 0; push!(order, i => 0))
    end
    k = 0
    while k < length(order)
        k += 1
        i = first(order[k])
        decode!(g, i)
        for j in g.out[i]
            haskey(from, j) || (from[j] = i; push!(order, j => i))
        end
    end
    return order
end

"""
    Reached

How a test item reached a method of the package: from the code of the
method of the package `from`, over the edges, past `through` nodes of other
modules in between; or, when `from` is nothing, from its own code or what
its run dispatched, past `through` such nodes.
"""
struct Reached
    from::Union{Nothing,Method}
    through::Int
end

"""
    Uses

What a test item uses: the methods of the package that its closure reaches,
with how it reached each, the involved signatures that its code resolved,
and the abstract lookups that inference made for it (`note_lookup!`).
"""
struct Uses
    methods::IdDict{Method,Reached}
    # By identity: comparing types for equality would ask the subtyping
    # algorithm, which is most of the time of a recording.
    signatures::Base.IdSet{Any}
    lookups::Base.IdSet{Any}
    # What the code that it reaches asks of the method tables (`table_query`).
    queries::Vector{Query}
    # What it reaches besides the package (`Crossing`).
    crossing::Crossing
end

# Whether a node of the graph (a method instance, a method, or the module
# of top-level code) is code of the tests.
is_test_node(@nospecialize(_)) = false
is_test_node(mi::Core.MethodInstance) = is_test_node(mi.def)
is_test_node(m::Method) = test_module(m.module)
is_test_node(m::Module) = test_module(m)

# The method of the node `i` when it is a method of the package, or nothing.
function own_node_method(g::EdgeGraph, i::Int)
    m = graph_method(g.nodes[i])
    return m !== nothing && own_method(g.target, m) ? m : nothing
end

# The nodes of other modules between the node `i` and what the run
# dispatched, up the nodes `from` which the closure first reached each; a
# method of the package or the code of the tests ends the way up.
function outside_nodes(g::EdgeGraph, from::Dict{Int,Int}, i::Int)
    n = 0
    p = from[i]
    while p != 0 && own_node_method(g, p) === nothing && !is_test_node(g.nodes[p])
        n += 1
        p = from[p]
    end
    return n
end

# Whether `m` is `p` or one that `p` was placed under, in `placed`.
function placed_above(placed::IdDict{Method,Reached}, m::Method, p::Method)
    while true
        p === m && return true
        r = get(placed, p, nothing)
        (r === nothing || r.from === nothing) && return false
        p = something(r.from)
    end
end

"""
    reached_methods(g, order) -> IdDict{Method,Reached}

How a test item reached each method of the package among the nodes `order`
of its closure (`closure`).  A method is reached from the nearest method of
the package whose code leads to it over the edges, past nodes of other
modules but not code of the tests; else from the test item.  The dispatch
cache also holds the calls that compiled code makes, so that the edges
place under its caller a method that the run seems to have dispatched.  A
method is placed under another only where that makes no cycle, the methods
farthest from what the run dispatched first.
"""
function reached_methods(g::EdgeGraph, order::Vector{Pair{Int,Int}})
    own = Dict{Int,Method}()
    position = IdDict{Method,Int}()       # where each method first appears in `order`
    for (k, (i, _)) in enumerate(order)
        m = own_node_method(g, i)
        m === nothing && continue
        own[i] = m
        haskey(position, m) || (position[m] = k)
    end
    # Every other node that a method of the package leads to, with the
    # nearest such method's node and the nodes of other modules up to it.
    label = Dict{Int,Pair{Int,Int}}()
    queue = Int[i for (i, _) in order if haskey(own, i)]
    k = 0
    while k < length(queue)
        k += 1
        i = queue[k]
        source, n = get(label, i, i => 0)
        for j in g.out[i]
            (haskey(own, j) || haskey(label, j) || is_test_node(g.nodes[j])) && continue
            label[j] = source => n + 1
            push!(queue, j)
        end
    end
    # The methods whose code leads to each method, with the nodes between.
    callers = IdDict{Method,Vector{Pair{Method,Int}}}()
    for (i, _) in order
        source, n = haskey(own, i) ? (i => 0) : get(label, i, 0 => 0)
        source == 0 && continue
        for j in g.out[i]
            m = get(own, j, nothing)
            (m === nothing || m === own[source]) && continue
            push!(get!(Vector{Pair{Method,Int}}, callers, m), own[source] => n)
        end
    end
    from = Dict(order)
    placed = IdDict{Method,Reached}()
    for m in sort!(collect(keys(position)); by=m -> position[m], rev=true)
        candidates = sort!(get(callers, m, Pair{Method,Int}[]); by=c -> (last(c), position[first(c)]))
        c = findfirst(c -> !placed_above(placed, m, first(c)), candidates)
        placed[m] = c === nothing ? Reached(nothing, outside_nodes(g, from, first(order[position[m]]))) :
                    Reached(first(candidates[c]), last(candidates[c]))
    end
    return placed
end

"""
    crossing(g, dispatched, order) -> Crossing

What the closure `order` of what `dispatched` holds reaches besides the
package (`Crossing`): the methods of the code of the tests among its nodes
and the globals of their code; the types of test items in what was
dispatched, the calls through which a value of another test item reaches
compiled code.
"""
function crossing(g::EdgeGraph, d::Dispatched, order::Vector{Pair{Int,Int}})
    c = Crossing()
    for (i, _) in order
        m = graph_method(g.nodes[i])
        if m isa Method && test_module(m.module)
            m in c.methods || push!(c.methods, m)
        end
        append!(c.globals, g.globals[i])
    end
    foreach(mi -> note_types!(c, mi.specTypes), d.instances)
    foreach(sig -> note_types!(c, sig), d.signatures)
    unique!(c.globals)
    return c
end

"""
    uses(g, dispatched) -> Uses

What the calls in `dispatched` lead to over the edges.
"""
function uses(g::EdgeGraph, d::Dispatched)
    order = closure(g, d.instances)
    signatures = Base.IdSet{Any}()
    lookups = Base.IdSet{Any}()
    for (i, _) in order
        union!(signatures, g.signatures[i])
        union!(lookups, g.lookups[i])
    end
    for sig in d.signatures
        involved(g.target, sig) && push!(signatures, sig)
    end
    queries = Set{Query}()
    # What code that is not of Base or Core reaches (`reached_from_other_code`);
    # what the roots reach without lowering code (`reached_avoiding`), and
    # without printing names either: each when it is needed.
    other = nothing
    plain = nothing
    unprinted = nothing
    for (i, _) in order
        m = graph_method(g.nodes[i])
        m isa Method && !own_method(g.target, m) || continue
        q = table_query(g, m)
        q === nothing && continue
        # Evaluating `using M`, and lowering the code that a generator
        # returns, ask for names themselves, in Base: what `using` imports is
        # followed by the names that the code finds through it (`CodeNames`), and a
        # call of `names(M)` in the code is one that it means (`CodeNames`).  A
        # question about names counts when other code asked it.
        if q.class == MODULE_NAMES
            other === nothing && (other = reached_from_other_code(g, order))
            i in other || continue
        end
        plain === nothing && (plain = reached_avoiding(j -> is_lowering(g, j), g, order))
        i in plain || continue
        if q.class == MODULE_NAMES
            # `show` asks whether a name that it prints is visible, to
            # qualify it or not, and which type alias names a type.
            unprinted === nothing && (unprinted = reached_avoiding(j -> is_lowering(g, j) || is_printing(g, j), g, order))
            i in unprinted || (q = with_class(q, PRINTED_NAMES))
        end
        push!(queries, q)
    end
    return Uses(reached_methods(g, order), signatures, lookups, sort!(collect(queries); by=query_order),
        crossing(g, d, order))
end

# The modules that lower code.  When a generated function is first called
# for some types, Julia lowers the code that its generator returns, and
# lowering asks the method tables for the methods of the macros in it: that
# is not what the test item asks (a macro of the package that it expands is
# dispatched).
const LOWERING_MODULES = (Base.JuliaLowering, Base.JuliaSyntax)

function is_lowering(g::EdgeGraph, i::Int)
    m = graph_method(g.nodes[i])
    m isa Method || return false
    mod = m.module
    while true
        mod in LOWERING_MODULES && return true
        parentmodule(mod) === mod && return false
        mod = parentmodule(mod)
    end
end

# The methods with which `show` asks of the names of modules what it prints:
# whether a name is visible, which type alias names a type, whether the
# function of a signature or an undefined name is exported.
const PRINTING_METHODS = ((Base, :isvisible), (Base, :make_typealias), (Base, :make_typealiases),
    (Base, :show_signature_function), (Base, :_UndefVarError_warnfor))

function is_printing(g::EdgeGraph, i::Int)
    m = graph_method(g.nodes[i])
    return m isa Method && (m.module, m.name) in PRINTING_METHODS
end

# The nodes that the roots of `order` (`closure`) reach over the edges
# without passing through a node that `avoid` says (`is_lowering`).
reached_avoiding(avoid, g::EdgeGraph, order::Vector{Pair{Int,Int}}) =
    reached_from(g, Int[j for (j, from) in order if from == 0 && !avoid(j)], avoid)

# The nodes that `starts` reach over the edges, themselves included, without
# passing through a node that `avoid` says.
function reached_from(g::EdgeGraph, starts::Vector{Int}, avoid)
    queue = copy(starts)
    seen = Set{Int}(queue)
    k = 0
    while k < length(queue)
        k += 1
        for n in g.out[queue[k]]
            (n in seen || avoid(n)) && continue
            push!(seen, n)
            push!(queue, n)
        end
    end
    return seen
end

# The nodes of `order` (`closure`) that a method that is not of Base or Core
# reaches over the edges, itself included.
function reached_from_other_code(g::EdgeGraph, order::Vector{Pair{Int,Int}})
    other(j) = (m = graph_method(g.nodes[j]); m isa Method && !(Base.moduleroot(m.module) in BASE_AND_CORE))
    return reached_from(g, Int[j for (j, _) in order if other(j)], _ -> false)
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
