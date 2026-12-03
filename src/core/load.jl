# The code that ran when the package loaded: its top-level code, which ran
# while it was precompiled, and its `__init__`.  No test item ran it, but
# what it computed (`const TABLE = [square(i) for i in 1:10]`) is there for
# every test item to read, so a change that reaches it runs every test item.

"""
    LoadedCode

What the code that ran when the package loaded may have run: the methods of
the package, by key (`method_key`), and the involved call signatures that it
resolved.
"""
struct LoadedCode
    methods::Vector{String}
    signatures::Vector{RecordedSignature}
end

"""
    load_roots(t) -> Dispatched

Where the code that ran when the package loaded is found: the
specializations that have compiled code, of the methods of the package and
of other methods for its types, and the involved entries of the dispatch
cache and the entries of the caches of `invoke` of the methods of the
package, which it takes.  Code that ran left compiled code of what it called
(also of a call that was inlined, among the edges of its caller); what an
interpreted top-level statement called was compiled when it was called.
"""
function load_roots(t::Target, own::Vector{Method}=own_methods(t))
    return append!(called_roots(t, own), compiled_roots(t))
end

# What was called in this process since the package loaded (its `__init__`,
# and the code of the tests that declares the test items, also what it
# expanded): the entries of the dispatch cache and of the caches of
# `invoke`, which it takes.
function called_roots(t::Target, own::Vector{Method})
    roots = take_dispatched!(t)
    append!(roots.instances, take_invoked!(own))
    return roots
end

# The specializations that have compiled code, of the methods of the package
# and of other methods for its types: also what ran when the package was
# precompiled, in another process, and its workloads.
function compiled_roots(t::Target)
    roots = Dispatched()
    Base.visit(Core.methodtable) do m
        is_own = own_method(t, m)
        for mi in method_instances(m)
            has_live_code(mi) && (is_own || involved(t, mi.specTypes)) && push!(roots.instances, mi)
        end
    end
    return roots
end

"""
    loaded_code(t, uses) -> LoadedCode

What the code of `uses`, the closure of `load_roots`, may have run.
"""
function loaded_code(t::Target, uses::Uses)
    names = Names(t)
    methods = sort!([method_key(names, m) for m in keys(uses.methods) if own_method(t, m)])
    signatures = unique!(s -> s.text, [RecordedSignature(names, sig) for sig in uses.signatures])
    return LoadedCode(methods, signatures)
end

# What either of `a` and `b` may have run.
combined(a::LoadedCode, b::LoadedCode) =
    LoadedCode(sort!(unique!([a.methods; b.methods])), unique!(s -> s.text, [a.signatures; b.signatures]))

