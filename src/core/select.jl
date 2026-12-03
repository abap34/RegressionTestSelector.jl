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
    # The methods added or gone, by name, each with the names of the types
    # and functions of the package that it names (`package_names`): what
    # changes the answers to the questions of `table_query` and
    # `named_queries` with `exported` (see `QueryClass`).
    added_or_gone::Vector{Pair{String,Vector{String}}}
    # The names of the top modules of the package (`own_module_names`).
    package::Vector{String}
    # The extensions whose code that ran when they loaded may have called a
    # method that changed (`extensions_with_load_code`), when one did.
    extension_load::Vector{String}
    # Whether a name whose export changed is a type alias (`exports_alias`).
    alias_exported::Bool
end

"""
    unfollowed(reason) -> Changes

A change that the selection does not follow, for `reason`: every test item runs.
"""
unfollowed(reason::String) = Changes(reason, TypeChanges(), MethodChanges(Set{Int}(), Pair{String,Method}[]), Set{Int}(),
    Touched(), String[], nothing, Pair{String,Vector{String}}[], String[], String[], false)

# Why the test item runs, or "".
function why_runs(trace::Trace, r::Union{Nothing,RecordedItem}, item::Item, code::String, c::Changes)
    r === nothing && return "new test item"
    code == item_code(trace, r) || return "its code changed"
    passed(r.outcome) || return "failed in the recorded run"
    item.noskip && return "@noskip"
    asked = asked_why(trace, r, code, c)
    isempty(asked) || return asked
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

# The methods added or gone since the recording, by name, with the names of
# the package (under its modules `roots`) that each names.
function added_or_gone(trace::Trace, methods::MethodChanges, by_key::Dict{String,Vector{Method}}, roots::Vector{String})
    keys = sort!([first.(methods.added); [trace.methods[id].key for id in methods.changed if !haskey(by_key, trace.methods[id].key)]])
    return Pair{String,Vector{String}}[key => unique!(reduce(vcat, (package_names(key, r) for r in roots))) for key in keys]
end

# Whether the text `text` holds `name` (a name, or a qualified name) as a whole word.
names_word(text::AbstractString, name::AbstractString) =
    occursin(Regex(string("(?<![A-Za-z0-9_!.])", replace(name, "." => "\\."), "(?![A-Za-z0-9_!])")), text)

# Whether the test item names the qualified name `name` of the package: its
# code by the whole name, or by its last part (it may have imported it), or a
# call that it made by the whole name.
function names_in_item(trace::Trace, r::RecordedItem, code::String, name::String)
    (names_word(code, name) || names_word(code, last(split(name, '.')))) && return true
    return any(id -> names_word(trace.signatures[id].text, name), r.signatures)
end

# Whether one of `names`, of a module of the package, is a type alias (`const
# V = Vector{Float64}`), or no longer exists, which `show` may print a type by.
function exports_alias(t::Target, names::Vector{String})
    for name in Symbol.(names), m in own_modules(t)
        isdefinedglobal(m, name) || continue
        isconst(m, name) || continue
        v = getglobal(m, name)
        v isa Type || continue
        v isa Union{DataType,UnionAll} && nameof(v) === name && continue
        return true
    end
    return any(name -> !any(m -> isdefinedglobal(m, Symbol(name)), own_modules(t)), names)
end

# Whether the test item may print the name `name` (unqualified): its code
# names it, or a call that it made or a method that it used, also qualified.
function printed_in_item(trace::Trace, r::RecordedItem, code::String, name::String)
    word = Regex(string("(?<![A-Za-z0-9_!])\\Q", name, "\\E(?![A-Za-z0-9_!])"))
    occursin(word, code) && return true
    any(id -> occursin(word, trace.signatures[id].text), r.signatures) && return true
    return any(id -> occursin(word, trace.methods[id].key), r.methods)
end

# Why the test item runs for what it asks of the method tables or the names
# of modules (`QueryClass`), or "".
function asked_why(trace::Trace, r::RecordedItem, code::String, c::Changes)
    for q in r.queries
        class = query_class(q)
        if class == WHOLE_TABLE
            isempty(c.added_or_gone) && continue
            return string("it asks of ", q, ", and a method was added or is gone: ", call_text(first(first(c.added_or_gone))))
        elseif class == SOME_METHODS
            for (key, names) in c.added_or_gone
                # What code of Base asks of the methods is about functions of
                # Base, for the types of the values of the test item: a method
                # of a function of the package answers none of it.
                reached_query(q) && own_callee(key, c.package) && continue
                any(name -> names_in_item(trace, r, code, name), names) || continue
                return string("it asks of ", q, ", and a method that it may ask about was added or is gone: ", call_text(key))
            end
        elseif class == MODULE_NAMES
            isempty(c.exported) && continue
            return string("it asks of ", q, ", and the export of a name changed: ", first(c.exported))
        elseif class == PRINTED_NAMES
            # `show` prints a type by a visible alias of it.
            c.alias_exported && return string("it asks of ", q, ", and the export of a type alias changed")
            i = findfirst(name -> printed_in_item(trace, r, code, name), c.exported)
            i === nothing && continue
            return string("it asks of ", q, ", and the export of a name that it may print changed: ", c.exported[i])
        end
    end
    return ""
end

"""
    recorded_always_involved(t, reader, key) -> Bool

Whether every call of the recorded method named `key`, which is gone, involves
a type of the package (`always_involved`): its signature read here, where a
part that no longer exists is any type, or else its callee, which the text
of `key` names as a function or type of a module of the package.
"""
function recorded_always_involved(t::Target, reader::TypeReader, key::String)
    sig = read_type(reader, key)
    sig !== nothing && always_involved(t, sig) && return true
    return own_callee(key, own_module_names(t))
end

# Whether the text `key` of a signature calls a function or type of one of
# the modules `names` of the package.
own_callee(key::AbstractString, names::Vector{String}) =
    any(name -> any(prefix -> startswith(key, string(prefix, name, '.')), CALLEE_PREFIXES), names)

# How the text of a signature begins before the name of its callee: a
# function, a type, or a callable object.
const CALLEE_PREFIXES = ("Tuple{typeof(", "Tuple{Type{", "Tuple{")

"""
    macro_reason(trace, methods, by_key, now) -> Union{Nothing,String}

Why every test item runs when a macro of the package changed, was added or
is gone (`methods`), or nothing: top-level code of the package that is not
a method (`now`) calls it, and what it expands to may have changed.  When
code of the package names it (`@m` in code that a macro returns), any
macro of the package that such code calls counts.  Where top-level code
that calls a macro only defines methods, it is followed by them
(`ASSUME_MACROS`), and a test item that calls a macro dispatches it.
"""
function macro_reason(trace::Trace, methods::MethodChanges, by_key::Dict{String,Vector{Method}}, now::Vector{Definition})
    keys = filter!(key -> occursin(MACRO_KEY, key), [[trace.methods[id].key for id in methods.changed]; first.(methods.added)])
    isempty(keys) && return nothing
    changed = Set{Symbol}(macro_name(key) for key in keys)
    own = [m for ms in values(by_key) for m in ms]
    named = any(m -> !(m.name in changed) && names_any(m, changed), own)
    calls = named ? Set{Symbol}(m.name for m in own if startswith(String(m.name), '@')) : changed
    for d in now
        (d.kind == OTHER_KIND && any(in(calls), d.uses)) || continue
        return string("a macro of the package changed (", call_text(first(keys)),
                      ") and top-level code calls ", named ? "a macro of the package that may expand to it" : "it",
                      ": ", other_text(d))
    end
    return nothing
end

# The name of the macro of a method whose key has `MACRO_KEY` (`@m`).
macro_name(key::AbstractString) = Symbol(match(MACRO_NAME, key).captures[1])
const MACRO_NAME = r"var\"#(@[^\"]+)\""

# Whether the lowered code of `m` has one of `names`, also quoted.
function names_any(m::Method, names::Set{Symbol})
    code = try
        Base.uncompressed_ir(m).code
    catch
        return true
    end
    return any(st -> has_symbol(st, names), code)
end

function has_symbol(@nospecialize(x), names::Set{Symbol})
    x isa Symbol && return x in names
    x isa QuoteNode && return has_symbol(x.value, names)
    x isa GlobalRef && return x.name in names
    x isa Expr && return any(a -> has_symbol(a, names), x.args)
    return false
end

"""
    changes_since(trace, t) -> Changes

What changed in the package as it is loaded now since the recording
`trace`.  When a change is one that the selection does not follow, only
why (`unfollowed`).
"""
function changes_since(trace::Trace, t::Target)
    now = with_type_names(t, package_sources(t, trace.assume).definitions)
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
    # A call of such a method is not followed (`involved`), so a change of it
    # or its removal runs every test item, as its addition does.
    reader = TypeReader(names)
    for id in sort!(collect(methods.changed))
        id in pending && continue
        key = trace.methods[id].key
        current = get(by_key, key, nothing)
        piracy = current === nothing ? !recorded_always_involved(t, reader, key) : !always_involved(t, only(current).sig)
        piracy || continue
        return unfollowed("a method that can be called without a type of the package changed or is gone: " *
                          call_text(key))
    end
    if !isempty(trace.dependents) && !(ASSUME_DEPENDENTS in trace.assume) &&
       !(isempty(methods.changed) && isempty(methods.added) && isempty(constants))
        return unfollowed(string("the tests load packages that depend on the package (", join(trace.dependents, ", "),
            "), whose code that ran when they were precompiled may have used a method that changed or a method that was added (",
            ENV_ASSUME, "=", ASSUME_VALUES[ASSUME_DEPENDENTS], " assumes it did not)"))
    end
    reason = macro_reason(trace, methods, by_key, now)
    reason === nothing || return unfollowed(reason)
    reached = reached_signatures(trace, names, methods.added)
    for id in trace.loaded_calls
        id in reached || continue
        return unfollowed("a method was added that may take a call made when the package loaded: " *
                          call_text(trace.signatures[id].text))
    end
    exported = changed_exports(trace, now)
    return Changes(nothing, types, methods, reached, touch, exported, isempty(exported) ? nothing : names_pattern(exported, false),
        added_or_gone(trace, methods, by_key, own_module_names(t)), own_module_names(t),
        isempty(methods.changed) && isempty(methods.added) && isempty(constants) ? String[] : extensions_with_load_code(t, now),
        exports_alias(t, exported))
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
