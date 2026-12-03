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
when the tests began (the packages that were loaded, its definitions that
are not methods, what the names of its top-level code meant, and where the
code that ran when it loaded is found, `load_roots`), what each test item
dispatched, in which module each ran (`item_module`), and what each left in
the process (`ProcessWatch`), from which a recording finds the flows
between them (`found_flows`).  `assume` is what the recording assumes (`Assumption`).
"""
struct Recorder
    target::Target
    assume::Tuple{Vararg{Assumption}}
    # The packages that were loaded when the tests began: the others were
    # loaded by the test items (`LOADED_BY_ITEMS`).
    before::Set{Base.PkgId}
    definitions::Vector{Definition}
    bindings::Vector{Binding}
    # Where the code that ran when the package loaded is found
    # (`load_roots`): what was called in this process, and the compiled code.
    load_called::Dispatched
    load_compiled::Dispatched
    # The methods of the package when the tests began, whose caches of
    # `invoke` are taken with the dispatch cache (`take_invoked!`), and the
    # digests of their code then (`method_digest`): code may hold values
    # that the test items change (a cache in a `let` around a function),
    # and a selection digests the code as it is when the package loaded.
    own::Vector{Method}
    digests::IdDict{Method,String}
    dispatched::Vector{Dispatched}
    # Seconds spent walking the dispatch cache at the boundaries.
    walking::Base.RefValue{Float64}
    modules::Vector{Module}
    watch::ProcessWatch
    # Seconds spent reading what the test items left in the process (`observe!`).
    watching::Base.RefValue{Float64}
    # The flows between the test items, found with the recording (`recorded_trace`).
    flows::Vector{Flow}
end

function Recorder(t::Target, assume::Tuple{Vararg{Assumption}}=())
    # What loading the package and declaring the tests dispatched is no test
    # item's: it is among where the code that ran when the package loaded is
    # found.  It is taken before the sources are read, whose macros run here
    # when they are expanded (`ASSUME_MACROS`), not when the package loaded.
    own = own_methods(t)
    called = called_roots(t, own)
    compiled = compiled_roots(t)
    sources = package_sources(t, assume)
    definitions = with_type_names(t, sources.definitions)
    meanings = bindings(t, sources.names)
    names = Names(t)
    digests = IdDict{Method,String}(m => method_digest(names, m) for m in own)
    # What reading the sources and digesting the methods dispatched is neither.
    take_dispatched!(t)
    take_invoked!(own)
    return Recorder(t, assume, Set(keys(Base.loaded_modules)), definitions, meanings, called, compiled, own, digests,
        Dispatched[], Ref(0.0), Module[], ProcessWatch(), Ref(0.0), Flow[])
end

# What a test item dispatched is taken when it ends.  Between test items, the
# runner dispatches only calls of `Base`, `Test` and this package, which are
# not involved: nothing needs to be taken when the next one begins.  `m` is
# the module in which the test item ran (`item_module`), in which the
# recording reads its code when it is done (`found_flows`).
function end_item!(r::Recorder, m::Module)
    started = time()
    d = take_dispatched!(r.target)
    append!(d.instances, take_invoked!(r.own))
    push!(r.dispatched, d)
    r.walking[] += time() - started
    push!(r.modules, m)
    started = time()
    observe!(r.watch)
    r.watching[] += time() - started
    return nothing
end

"""
    RecordedRun

What a recording run found, which each handler keeps what it needs of
(`record`): the package (`target`), the packages that were loaded when the
tests began, what the recording assumed, the definitions of the package
that are not methods and what the names of its top-level code meant (read
when the tests began), the methods of the package (`methods`, by the index
of the recording), the test items and what each reached (`uses`), what the
code of each means (`CodeNames`), and the recorded methods and call
signatures that the code that ran when the package loaded may have run.
"""
struct RecordedRun
    target::Target
    before::Set{Base.PkgId}
    assume::Tuple{Vararg{Assumption}}
    definitions::Vector{Definition}
    bindings::Vector{Binding}
    methods::Vector{Method}
    items::Vector{Item}
    uses::Vector{Uses}
    meanings::Vector{CodeNames}
    loaded_methods::Vector{Int}
    loaded_calls::Vector{Int}
end

"""
    recorded_trace(recorder, items, outcomes) -> Trace

The recording of a run of `items`, whose outcomes are `outcomes`.
"""
function recorded_trace(r::Recorder, items::Vector{Item}, outcomes::Vector{Outcome})
    t = r.target
    timing = Pair{String,Float64}["walking the dispatch cache" => r.walking[], "watching the process" => r.watching[]]
    timed(f, phase) = (started = time(); x = f(); push!(timing, phase => time() - started); x)
    uses = timed(() -> attribute(t, [r.dispatched; r.load_called; r.load_compiled]), "following the edges")
    compiled_uses = pop!(uses)
    called_uses = pop!(uses)
    timed(() -> append!(r.flows, found_flows(r.watch, items, r.modules, uses, t.dir, [own_modules(t); Main])),
        "finding the flows")
    names = timed(() -> Names(t), "naming")
    methods = own_methods(t)
    id = IdDict{Method,Int}(m => i for (i, m) in enumerate(methods))
    recorded = timed("digesting the methods") do
        RecordedMethod[RecordedMethod(method_key(names, m), get(() -> method_digest(names, m), r.digests, m),
                           String(m.file), m.line, fullname(m.module), type_names(t, m.sig), own_callee(t, m.sig))
                       for m in methods]
    end
    # Each type is named once; two types with the same text are one signature.
    signatures = RecordedSignature[]
    id_of_text = Dict{String,Int}()
    id_of_type = IdDict{Any,Int}()
    recorded_signature_id(s::RecordedSignature) = get!(id_of_text, s.text) do
        push!(signatures, s)
        length(signatures)
    end
    signature_id(@nospecialize(sig)) = recorded_signature_id(RecordedSignature(names, sig))
    signature_ids(sigs) = sort!(unique!(Int[memo!(signature_id, id_of_type, sig) for sig in sigs]))
    sigs = timed(() -> [signature_ids(u.signatures) for u in uses], "naming the signatures")
    snippets, bodies = timed(() -> (snippet_texts(items), [located_text(item.code) for item in items]),
        "reading the code of the test items")
    meanings = timed(() -> [code_names(t, m, item) for (item, m) in zip(items, r.modules)],
        "resolving the names of the code of the test items")
    recorded_items = RecordedItem[]
    for (item, outcome, u, s, body) in zip(items, outcomes, uses, sigs, bodies)
        # The methods by id, each with how the edges first reached it.
        reached = sort!([id[m] => r for (m, r) in u.methods if haskey(id, m)]; by=first)
        parents = Int[r.from === nothing ? 0 : get(id, r.from, 0) for (_, r) in reached]
        push!(recorded_items, RecordedItem(item.name, item.file, item.line, item.noskip, outcome, first.(reached),
            parents, Int[r.through for (_, r) in reached], s, item.setup, body))
    end
    loaded = timed("finding what ran when the package loaded") do
        # Assuming workloads, the compiled code is what loading the package
        # without them compiled, in another process; what the code of the
        # tests called here is kept.
        called = loaded_code(t, called_uses)
        without = ASSUME_WORKLOADS in r.assume && has_workloads(t) ? loaded_without_workloads(t) : nothing
        combined(called, without === nothing ? loaded_code(t, compiled_uses) : without)
    end
    id_of_key = Dict(m.key => i for (i, m) in enumerate(recorded))
    loaded_methods = sort!(Int[id_of_key[key] for key in loaded.methods if haskey(id_of_key, key)])
    loaded_calls = sort!(unique!(Int[recorded_signature_id(s) for s in loaded.signatures]))
    run = RecordedRun(t, r.before, r.assume, r.definitions, r.bindings, methods, items, uses, meanings, loaded_methods,
        loaded_calls)
    records = timed(() -> Any[record(h, run) for h in HANDLERS], "keeping what the handlers need")
    return Trace(r.assume, recorded, signatures, snippets, recorded_items, extension_digests(t), timing, records)
end
