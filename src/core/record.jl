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
    Timing

The seconds that a recording spent on each of its phases, in the order in
which they began; a phase that is timed again adds to its seconds.
"""
struct Timing
    phases::Vector{Pair{String,Float64}}
end

Timing() = Timing(Pair{String,Float64}[])

function add_time!(t::Timing, phase::String, seconds::Float64)
    i = findfirst(p -> first(p) == phase, t.phases)
    i === nothing ? push!(t.phases, phase => seconds) : (t.phases[i] = phase => last(t.phases[i]) + seconds)
    return t
end

# `f()`, whose seconds are added to `phase` of `t`.
function timed!(f, t::Timing, phase::String)
    started = time()
    x = f()
    add_time!(t, phase, time() - started)
    return x
end

"""
    Baseline(t, assume=())

What the package under test was when the tests began, which a recording
keeps: the packages that were loaded, its definitions that are not methods
and what the names of its top-level code meant, where the code that ran
when it loaded is found (`load_roots`), and its methods with the digests of
their code.  `assume` is what the recording assumes (`Assumption`).
"""
struct Baseline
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
end

function Baseline(t::Target, assume::Tuple{Vararg{Assumption}}=())
    # What loading the package and declaring the tests dispatched is no test
    # item's: it is among where the code that ran when the package loaded is
    # found.  It is taken before the sources are read, whose macros run here
    # when they are expanded (`ASSUME_MACROS`), not when the package loaded.
    own = own_methods(t)
    called = called_roots(t, own)
    compiled = compiled_roots(t)
    sources = package_sources(t, assume)
    definitions = with_type_names(t, sources.definitions)
    bound = bindings(t, sources.names)
    names = Names(t)
    digests = IdDict{Method,String}(m => method_digest(names, m) for m in own)
    # What reading the sources and digesting the methods dispatched is neither.
    take_dispatched!(t)
    take_invoked!(own)
    return Baseline(t, assume, Set(keys(Base.loaded_modules)), definitions, bound, called, compiled, own, digests)
end

"""
    Recorder(baseline, timing)

What a recording run keeps while the test items run: what the package was
when the tests began (`Baseline`), what each test item dispatched, in which
module each ran (`item_module`), and what each left in the process
(`ProcessWatch`), from which a recording finds the flows between them
(`found_flows`); with the seconds spent on each (`timing`).
"""
struct Recorder
    baseline::Baseline
    dispatched::Vector{Dispatched}
    modules::Vector{Module}
    watch::ProcessWatch
    timing::Timing
end

Recorder(baseline::Baseline, timing::Timing=Timing()) = Recorder(baseline, Dispatched[], Module[], ProcessWatch(), timing)

# What this process dispatched before a test item begins is no test item's,
# and is taken and dropped: what the runner did since the test item before
# ended (`end_item!`), or since the tests began (`Baseline`), and the module
# that it made for this one (`item_module`), whose `using` dispatches calls
# that take a module, which `take_dispatched!` takes.
function begin_item!(r::Recorder)
    b = r.baseline
    timed!(r.timing, "walking the dispatch cache") do
        take_dispatched!(b.target)
        take_invoked!(b.own)
    end
    return nothing
end

# What a test item dispatched is taken when it ends (`begin_item!` took what
# came before it).  `m` is the module in which the test item ran
# (`item_module`), in which the recording reads its code when it is done
# (`found_flows`).
function end_item!(r::Recorder, m::Module)
    b = r.baseline
    timed!(r.timing, "walking the dispatch cache") do
        d = take_dispatched!(b.target)
        append!(d.instances, take_invoked!(b.own))
        push!(r.dispatched, d)
    end
    push!(r.modules, m)
    timed!(() -> observe!(r.watch), r.timing, "watching the process")
    return nothing
end

"""
    SignatureTable(names)

Recorded call signatures (`RecordedSignature`), each once by its expression
(`signature_expr`), as `names` names them; with the types already named, by
identity.
"""
struct SignatureTable
    names::Names
    signatures::Vector{RecordedSignature}
    id_of_signature::Dict{Expr,Int}
    id_of_type::IdDict{Any,Int}
end

SignatureTable(names::Names) = SignatureTable(names, RecordedSignature[], Dict{Expr,Int}(), IdDict{Any,Int}())

# The index of the recorded signature `s` in the table, which it joins if no
# signature of its expression is there.
function signature_id!(table::SignatureTable, s::RecordedSignature)
    get!(table.id_of_signature, s.signature) do
        push!(table.signatures, s)
        length(table.signatures)
    end
end

# The index of the signature `sig` in the table: each type is named once,
# and two types with the same expression are one signature.
type_id!(table::SignatureTable, @nospecialize(sig)) =
    memo!(sig -> signature_id!(table, RecordedSignature(table.names, sig)), table.id_of_type, sig)

# The indices of the signatures `sigs`, sorted, each once.
type_ids!(table::SignatureTable, sigs) = sort!(unique!(Int[type_id!(table, sig) for sig in sigs]))

"""
    RecordedRun

What a recording run found, which each handler keeps what it needs of
(`record`): the package (`target`), the packages that were loaded when the
tests began, what the recording assumed, the definitions of the package
that are not methods and what the names of its top-level code meant (read
when the tests began), the methods of the package (`methods`, by the index
of the recording), the test items and what each reached (`uses`), the
recorded methods and call signatures that the code that ran when the
package loaded may have run, with the abstract lookups that inference made
for it (`loaded_lookups`); and the names of this process.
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
    loaded_methods::Vector{Int}
    loaded_calls::Vector{Int}
    loaded_lookups::Vector{RecordedSignature}
    names::Names
end

"""
    recorded_trace(recorder, items, outcomes) -> Tuple{Trace,Vector{Flow}}

The recording of a run of `items`, whose outcomes are `outcomes`, and the
flows between them that it found (`found_flows`).
"""
function recorded_trace(r::Recorder, items::Vector{Item}, outcomes::Vector{Outcome})
    b = r.baseline
    t = b.target
    timing = r.timing
    uses = timed!(() -> attribute(t, [r.dispatched; b.load_called; b.load_compiled]), timing, "following the edges")
    compiled_uses = pop!(uses)
    called_uses = pop!(uses)
    flows = timed!(timing, "finding the flows") do
        found_flows(r.watch, items, r.modules, uses, t.dir, [own_modules(t); Main])
    end
    names = timed!(() -> Names(t), timing, "naming")
    methods = own_methods(t)
    id = IdDict{Method,Int}(m => i for (i, m) in enumerate(methods))
    recorded = timed!(timing, "digesting the methods") do
        RecordedMethod[RecordedMethod(method_key(names, m), shown_type(m.sig), get(() -> method_digest(names, m), b.digests, m),
                           String(m.file), m.line, fullname(m.module), type_names(t, m.sig), own_callee(t, m.sig), m.name)
                       for m in methods]
    end
    table = SignatureTable(names)
    sigs = timed!(() -> [type_ids!(table, u.signatures) for u in uses], timing, "naming the signatures")
    snippets, bodies = timed!(timing, "reading the code of the test items") do
        snippet_texts(items), [located_text(item.code) for item in items]
    end
    meanings = timed!(timing, "resolving the names of the code of the test items") do
        [code_names(t, m, item) for (item, m) in zip(items, r.modules)]
    end
    recorded_items = RecordedItem[]
    for (item, outcome, u, s, body, meaning) in zip(items, outcomes, uses, sigs, bodies, meanings)
        # The methods by id, each with how the edges first reached it.
        reached = sort!([id[m] => r for (m, r) in u.methods if haskey(id, m)]; by=first)
        parents = Int[r.from === nothing ? 0 : get(id, r.from, 0) for (_, r) in reached]
        push!(recorded_items, RecordedItem(item.name, item.file, item.line, item.noskip, outcome, first.(reached),
            parents, Int[r.through for (_, r) in reached], s, item.setup, body, meaning))
    end
    loaded = timed!(timing, "finding what ran when the package loaded") do
        # Assuming workloads, the compiled code is what loading the package
        # without them compiled, in another process; what the code of the
        # tests called here is kept.
        called = loaded_code(t, names, called_uses)
        without = ASSUME_WORKLOADS in b.assume && has_workloads(t) ? loaded_without_workloads(t) : nothing
        combined(called, without === nothing ? loaded_code(t, names, compiled_uses) : without)
    end
    id_of_key = Dict(m.key => i for (i, m) in enumerate(recorded))
    loaded_methods = sort!(Int[id_of_key[key] for key in loaded.methods if haskey(id_of_key, key)])
    loaded_calls = sort!(unique!(Int[signature_id!(table, s) for s in loaded.signatures]))
    run = RecordedRun(t, b.before, b.assume, b.definitions, b.bindings, methods, items, uses, loaded_methods, loaded_calls,
        loaded.lookups, names)
    records = timed!(() -> Any[record(h, run) for h in HANDLERS], timing, "keeping what the handlers need")
    trace = Trace(b.assume, recorded, table.signatures, snippets, recorded_items, extension_digests(t), timing.phases,
        records)
    return trace, flows
end
