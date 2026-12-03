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

other_text(d::Definition) = string(d.file, ": ", d.text)
other_texts(definitions::Vector{Definition}) = [other_text(d) for d in definitions if d.kind == OTHER_KIND]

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

"""
    methods_by_key(t, names) -> Dict{String,Vector{Method}}

The methods of the package `t` as it is loaded now, by name
(`method_key`): two methods may have the same name.
"""
function methods_by_key(t::Target, names::Names)
    out = Dict{String,Vector{Method}}()
    foreach(m -> push!(get!(Vector{Method}, out, method_key(names, m)), m), own_methods(t))
    return out
end

# How the methods `now`, by name, differ from the recorded ones.
function method_changes(trace::Trace, names::Names, now::Dict{String,Method})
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

Everything that changed since the recording that a test item may depend on:
the types (`types`) and what they touch in the recording (`touched`); the
methods, and the recorded call signatures that an added method may take
over (`reached`); the names whose export changed (`exported`), with a
pattern for the code of a test item that names one (`exports`).  `reason`
is set, and the rest is empty, when a change is one that the selection does
not follow: every test item runs (`unfollowed`).
"""
struct Changes
    reason::Union{Nothing,String}
    types::TypeChanges
    methods::MethodChanges
    reached::Set{Int}
    touched::Touched
    exported::Vector{String}
    exports::Union{Nothing,Regex}
    # The extensions whose code that ran when they loaded may have called a
    # method that changed (`extensions_with_load_code`), when one did.
    extension_load::Vector{String}
end

"""
    unfollowed(reason) -> Changes

A change that the selection does not follow, for `reason`: every test item runs.
"""
unfollowed(reason::String) = Changes(reason, TypeChanges(), MethodChanges(Set{Int}(), Pair{String,Method}[]), Set{Int}(),
    Touched(), String[], nothing, String[])

# Why the test item runs, or "".
function why_runs(trace::Trace, r::Union{Nothing,RecordedItem}, item::Item, code::String, c::Changes)
    r === nothing && return "new test item"
    code == item_code(trace, r) || return "its code changed"
    passed(r.outcome) || return "failed in the recorded run"
    item.noskip && return "@noskip"
    if !isempty(c.extension_load)
        i = findfirst(id -> extension_of(trace.methods[id], c.extension_load) !== nothing, r.methods)
        i === nothing || return string("uses the extension ", extension_of(trace.methods[r.methods[i]], c.extension_load),
            ", whose code that ran when it loaded may have called a method that changed")
    end
    i = findfirst(in(c.methods.changed), r.methods)
    if i !== nothing
        m = trace.methods[r.methods[i]]
        return string("uses a changed method: ", call_text(m.key), " (", m.file, ":", m.line, ")")
    end
    any(in(c.reached), r.signatures) && return "its calls may reach an added method"
    i = findfirst(in(c.touched.methods), r.methods)
    i === nothing || return string("uses a method that reads a changed type or constant: ", call_text(trace.methods[r.methods[i]].key))
    any(in(c.touched.signatures), r.signatures) && return "its calls involve a changed type"
    names_type = c.touched.code
    names_type !== nothing && occursin(names_type, code) && return "its code names a name that a changed type or constant reaches"
    names_export = c.exports
    names_export !== nothing && occursin(names_export, code) && return "its code names a name whose export changed"
    return ""
end

"""
    run_all_reason(trace, t) -> Union{Nothing,String}

Why every test item runs, or nothing: a change that the selection does not
follow.
"""
function run_all_reason(trace::Trace, t::Target)
    trace.julia == julia_version() || return "another Julia: $(trace.julia) was recorded"
    loaded = environment(t)
    differing = first_missing(loaded, trace.environment)
    differing === nothing || return "another environment: $differing"
    gone = first_missing(trace.environment, loaded)
    gone === nothing || return "another environment: $gone is not loaded"
    binding = changed_binding(trace, t)
    binding === nothing || return "a name of the package means something else: $binding"
    return nothing
end

# Whether the text `text` holds `name` (a name, or a qualified name) as a whole word.
names_word(text::AbstractString, name::AbstractString) =
    occursin(Regex(string("(?<![A-Za-z0-9_!.])", replace(name, "." => "\\."), "(?![A-Za-z0-9_!])")), text)

"""
    changes_since(trace, t) -> Changes

What changed in the package as it is loaded now since the recording
`trace`.  When a change is one that the selection does not follow, only
why (`unfollowed`).
"""
function changes_since(trace::Trace, t::Target)
    now = with_type_names(t, package_sources(t).definitions)
    reason = run_all_reason(trace, t)
    reason === nothing || return unfollowed(reason)
    types = type_changes(trace, t, now)
    types.reason === nothing || return unfollowed(types.reason)
    constants = constant_changes(trace, t, now)
    constants isa String && return unfollowed(constants)
    names = Names(t)
    by_key = methods_by_key(t, names)
    clash = findfirst(ms -> length(ms) > 1, by_key)
    clash === nothing || return unfollowed("two methods of the package have the signature $clash")
    methods = method_changes(trace, names, Dict(key => only(ms) for (key, ms) in by_key))
    # A method of an extension that is not loaded yet is not gone: unchanged
    # when the files of the extension are, else changed, and no piracy below.
    unloaded = unloaded_extensions(trace, t)
    pending = Set{Int}()
    for id in collect(methods.changed)
        r = trace.methods[id]
        haskey(by_key, r.key) && continue
        name = extension_of(r, keys(unloaded))
        name === nothing && continue
        unloaded[name] ? push!(pending, id) : delete!(methods.changed, id)
    end
    # A changed constant reaches the test items as a changed type does.
    touch = touched(trace, TypeChanges(types.changed, union(types.names, constants), nothing))
    for id in trace.loaded
        (id in methods.changed || id in touch.methods) || continue
        return unfollowed("a method that may have run when the package loaded changed or reads a changed type: " *
                          call_text(trace.methods[id].key))
    end
    for (key, m) in methods.added
        always_involved(t, m.sig) ||
            return unfollowed("a method that can be called without a type of the package was added: " * call_text(key))
    end
    if !isempty(trace.dependents) && !(ASSUME_DEPENDENTS in trace.assume) &&
       !(isempty(methods.changed) && isempty(methods.added) && isempty(constants))
        return unfollowed(string("the tests load packages that depend on the package (", join(trace.dependents, ", "),
            "), whose code that ran when they were precompiled may have used a method that changed or a method that was added (",
            ENV_ASSUME, "=", ASSUME_VALUES[ASSUME_DEPENDENTS], " assumes it did not)"))
    end
    reached = reached_signatures(trace, names, methods.added)
    for id in trace.loaded_calls
        id in reached || continue
        return unfollowed("a method was added that may take a call made when the package loaded: " *
                          call_text(trace.signatures[id].text))
    end
    exported = changed_exports(trace, now)
    return Changes(nothing, types, methods, reached, touch, exported, isempty(exported) ? nothing : names_pattern(exported, false),
        isempty(methods.changed) && isempty(methods.added) && isempty(constants) ? String[] : extensions_with_load_code(t, now))
end

"""
    select(trace, changes, items) -> Selection

Which of `items` a run of the package as it is loaded now has to run, given
the recording `trace` and what changed since it (`changes_since`): every
one, when a change is one that the selection does not follow.
"""
function select(trace::Trace, changes::Changes, items::Vector{Item})
    changes.reason === nothing || return select_all(items, changes.reason)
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
