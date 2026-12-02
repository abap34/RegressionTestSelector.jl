"""
    Decision

Whether a test item runs, and why.
"""
struct Decision
    run::Bool
    why::String
end

"""
    Selection

`scope` is `:none`, `:some` or `:all` (every test item runs, for `reason`);
`decisions` has one decision for every test item, by name.
"""
struct Selection
    scope::Symbol
    reason::String
    decisions::Dict{String,Decision}
end

select_all(items::Vector{Item}, reason::String) =
    Selection(:all, reason, Dict(i.name => Decision(true, reason) for i in items))

# The first element of `a` that is not in `b`, or nothing.
first_missing(a, b) = (s = Set(b); i = findfirst(x -> !(x in s), a); i === nothing ? nothing : a[i])

function changed_definition(recorded::Vector{String}, current::Vector{String})
    recorded == current && return nothing
    return something(first_missing(current, recorded), first_missing(recorded, current), Some("their order"))
end

other_texts(definitions::Vector{Definition}) = [string(d.file, ": ", d.text) for d in definitions if d.kind == OTHER_KIND]

"""
    MethodChanges

How the methods of the changed package differ from the recorded ones: the
ids of the recorded methods whose code differs now or that are gone, and the
methods that were added, by name.
"""
struct MethodChanges
    changed::Set{Int}
    added::Vector{Pair{String,Method}}
end

function method_changes(trace::Trace, t::Target, names::Names)
    now = Dict{String,Method}()
    for m in own_methods(t)
        key = method_key(names, m)
        haskey(now, key) && return "two methods of the package have the signature $key"
        now[key] = m
    end
    changed = Set{Int}()
    for (id, r) in enumerate(trace.methods)
        m = get(now, r.key, nothing)
        if m === nothing
            push!(changed, id)
        else
            digest = method_digest(names, m)
            (isempty(digest) || digest != r.digest) && push!(changed, id)
        end
    end
    recorded = Set(r.key for r in trace.methods)
    added = Pair{String,Method}[key => m for (key, m) in now if !(key in recorded)]
    return MethodChanges(changed, added)
end

# The ids of the recorded signatures that one of the added methods may take over.
function reached_signatures(trace::Trace, names::Names, added::Vector{Pair{String,Method}})
    reached = Set{Int}()
    isempty(added) && return reached
    reader = TypeReader(names)
    for (id, call) in enumerate(trace.signatures)
        any(((key, m),) -> may_reach(reader, m, key, call), added) && push!(reached, id)
    end
    return reached
end

"""
    Touched

What a change of the package's types touches in the recording: the methods
that read a changed type or name one in their signature, the call
signatures that name one, and a pattern for the code of a test item that
names one.
"""
struct Touched
    methods::Set{Int}
    signatures::Set{Int}
    code::Union{Nothing,Regex}
end

Touched() = Touched(Set{Int}(), Set{Int}(), nothing)

function touched(trace::Trace, types::TypeChanges)
    isempty(types.names) && return Touched()
    qualified = names_pattern(types.names, true)
    methods = Set{Int}(id for (id, m) in enumerate(trace.methods)
                       if UNKNOWN_REFS in m.refs || any(in(types.names), m.refs) || occursin(qualified, m.key))
    signatures = Set{Int}(id for (id, s) in enumerate(trace.signatures) if occursin(qualified, s.text))
    return Touched(methods, signatures, names_pattern(unique!(map(last_part, collect(types.names))), false))
end

"""
    Changes

Everything that changed since the recording that a test item may depend on.
"""
struct Changes
    methods::MethodChanges
    reached::Set{Int}
    touched::Touched
    exports::Union{Nothing,Regex}
end

# Why the test item runs, or "".
function why_runs(trace::Trace, r::Union{Nothing,RecordedItem}, item::Item, code::String, c::Changes)
    r === nothing && return "new test item"
    code == item_code(trace, r) || return "its code changed"
    passed(r.outcome) || return "failed in the recorded run"
    item.noskip && return "@noskip"
    i = findfirst(in(c.methods.changed), r.methods)
    if i !== nothing
        m = trace.methods[r.methods[i]]
        return string("uses a changed method: ", m.key, " (", m.file, ":", m.line, ")")
    end
    any(in(c.reached), r.signatures) && return "its calls may reach an added method"
    i = findfirst(in(c.touched.methods), r.methods)
    i === nothing || return string("uses a method that reads a changed type: ", trace.methods[r.methods[i]].key)
    any(in(c.touched.signatures), r.signatures) && return "its calls involve a changed type"
    names_type = c.touched.code
    names_type !== nothing && occursin(names_type, code) && return "its code names a name that a changed type reaches"
    names_export = c.exports
    names_export !== nothing && occursin(names_export, code) && return "its code names a name whose export changed"
    return ""
end

"""
    run_all_reason(trace, t, now) -> Union{Nothing,String}

Why every test item runs, or nothing: a change that the selection does not
follow.  `now` are the definitions of the package as it is.
"""
function run_all_reason(trace::Trace, t::Target, now::Vector{Definition})
    trace.julia == julia_version() || return "another Julia: $(trace.julia) was recorded"
    loaded = environment(t)
    differing = first_missing(loaded, trace.environment)
    differing === nothing || return "another environment: $differing"
    gone = first_missing(trace.environment, loaded)
    gone === nothing || return "another environment: $gone is not loaded"
    other = changed_definition(other_texts(trace.definitions), other_texts(now))
    other === nothing || return "a definition that is not a method changed: $other"
    binding = changed_binding(trace, t)
    binding === nothing || return "a name of the package means something else: $binding"
    return nothing
end

"""
    select(trace, t, items) -> Selection

Which of `items` a run of the package as it is loaded now has to run, given
the recording `trace`.
"""
function select(trace::Trace, t::Target, items::Vector{Item})
    now = with_type_names(t, package_sources(t.dir).definitions)
    reason = run_all_reason(trace, t, now)
    reason === nothing || return select_all(items, reason)
    types = type_changes(trace, t, now)
    types.reason === nothing || return select_all(items, types.reason)
    names = Names(t)
    methods = method_changes(trace, t, names)
    methods isa String && return select_all(items, methods)
    touch = touched(trace, types)
    for id in trace.loaded
        (id in methods.changed || id in touch.methods) || continue
        return select_all(items, "a method that may have run when the package loaded changed or reads a changed type: $(trace.methods[id].key)")
    end
    for (key, m) in methods.added
        always_involved(t, m.sig) || return select_all(items, "a method that can be called without a type of the package was added: $key")
    end
    exported = changed_exports(trace, now)
    changes = Changes(methods, reached_signatures(trace, names, methods.added), touch,
        isempty(exported) ? nothing : names_pattern(exported, false))
    snippets = snippet_texts(items)
    recorded = Dict(r.name => r for r in trace.items)
    decisions = Dict{String,Decision}()
    for item in items
        code = item_code(snippets, item.setup, located_text(item.code))
        why = why_runs(trace, get(recorded, item.name, nothing), item, code, changes)
        decisions[item.name] = Decision(!isempty(why), why)
    end
    scope = any(d -> d.run, values(decisions)) ? :some : :none
    return Selection(scope, scope === :none ? "nothing that the test items used changed" : "", decisions)
end
