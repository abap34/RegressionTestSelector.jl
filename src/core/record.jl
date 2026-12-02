# Whether code of `mi`, or code that was inferred through `mi`, is valid in some world.
in_use(ci::Core.CodeInstance) = ci.max_world != NO_WORLD

function has_live_code(mi::Core.MethodInstance)
    any(in_use, code_instances(mi)) && return true
    isdefined(mi, :backedges) || return false
    return any(b -> b isa Core.CodeInstance && in_use(b), mi.backedges)
end

function method_instances(m::Method)
    mis = Core.MethodInstance[mi for mi in Base.specializations(m)]
    isdefined(m, :unspecialized) && push!(mis, m.unspecialized)
    return mis
end

"""
    Recorder(t)

What a recording run keeps while the test items run: what the package was
when the tests began (its environment, its definitions that are not
methods, what the names of its top-level code meant, and its methods that
had compiled code, which may have run while it was precompiled or loaded),
and what each test item dispatched.
"""
struct Recorder
    target::Target
    environment::Vector{String}
    definitions::Vector{Definition}
    bindings::Vector{Binding}
    loaded::Vector{Method}
    dispatched::Vector{Dispatched}
    # Seconds spent walking the dispatch cache at the boundaries.
    walking::Base.RefValue{Float64}
end

function Recorder(t::Target)
    loaded = Method[m for m in own_methods(t) if any(has_live_code, method_instances(m))]
    sources = package_sources(t)
    definitions = with_type_names(t, sources.definitions)
    meanings = bindings(t, sources.names)
    # What loading the package, declaring the tests and reading its sources
    # dispatched is no test item's.
    take_dispatched!(t)
    return Recorder(t, environment(t), definitions, meanings, loaded, Dispatched[], Ref(0.0))
end

# What a test item dispatched is taken when it ends.  Between test items, the
# runner dispatches only calls of `Base`, `Test` and this package, which are
# not involved: nothing needs to be taken when the next one begins.
function end_item!(r::Recorder)
    started = time()
    push!(r.dispatched, take_dispatched!(r.target))
    r.walking[] += time() - started
    return nothing
end

"""
    recorded_trace(recorder, items, outcomes) -> Trace

The recording of a run of `items`, whose outcomes are `outcomes`.
"""
function recorded_trace(r::Recorder, items::Vector{Item}, outcomes::Vector{Outcome})
    t = r.target
    timing = Pair{String,Float64}["walking the dispatch cache" => r.walking[]]
    timed(f, phase) = (started = time(); x = f(); push!(timing, phase => time() - started); x)
    uses = timed(() -> attribute(t, r.dispatched), "following the edges")
    names = timed(() -> Names(t), "naming")
    methods = own_methods(t)
    id = IdDict{Method,Int}(m => i for (i, m) in enumerate(methods))
    recorded = timed("digesting the methods") do
        RecordedMethod[RecordedMethod(method_key(names, m), method_digest(names, m), String(m.file), m.line,
                           value_refs(t, m)) for m in methods]
    end
    # Each type is named once; two types with the same text are one signature.
    signatures = RecordedSignature[]
    id_of_text = Dict{String,Int}()
    id_of_type = IdDict{Any,Int}()
    function signature_id(@nospecialize(sig))
        s = RecordedSignature(names, sig)
        return get!(id_of_text, s.text) do
            push!(signatures, s)
            length(signatures)
        end
    end
    signature_ids(sigs) = sort!(unique!(Int[memo!(signature_id, id_of_type, sig) for sig in sigs]))
    sigs = timed(() -> [signature_ids(u.signatures) for u in uses], "naming the signatures")
    snippets, bodies = timed(() -> (snippet_texts(items), [located_text(item.code) for item in items]),
        "reading the code of the test items")
    recorded_items = RecordedItem[]
    for (item, outcome, u, s, body) in zip(items, outcomes, uses, sigs, bodies)
        # The methods by id, each with how the edges first reached it.
        reached = sort!([id[m] => r for (m, r) in u.methods if haskey(id, m)]; by=first)
        parents = Int[r.from === nothing ? 0 : get(id, r.from, 0) for (_, r) in reached]
        push!(recorded_items, RecordedItem(item.name, item.file, item.line, item.noskip, outcome, first.(reached),
            parents, Int[r.through for (_, r) in reached], s, item.setup, body))
    end
    loaded = sort!(Int[id[m] for m in r.loaded if haskey(id, m)])
    return Trace(julia_version(), r.environment, r.definitions, r.bindings, recorded, loaded, signatures, snippets,
        recorded_items, timing)
end
