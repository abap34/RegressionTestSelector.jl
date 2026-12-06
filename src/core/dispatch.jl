"""
    Dispatch

What the run of a test item reached of the package: the methods that it
dispatched, found in the dispatch cache and followed over the edges of the
compiled code, with generators run again; and the call signatures that it
made that involve the package (`involved`).  A changed method runs the test
items that used it, and an added method the test items whose calls it may
take over (`may_reach`); two methods with one signature run every test item.
"""
struct Dispatch <: Handler end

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

MethodChanges() = MethodChanges(Set{Int}(), Pair{String,Method}[])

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
            (digest == UNKNOWN_DIGEST || digest != r.digest) && push!(changed, id)
        end
    end
    recorded = Set(r.key for r in trace.methods)
    added = Pair{String,Method}[key => m for (key, m) in now if !(key in recorded)]
    return MethodChanges(changed, added)
end

# The ids of the recorded signatures that one of the added methods may take over.
function reached_signatures(trace::Trace, reader::TypeReader, added::Vector{Pair{String,Method}})
    reached = Set{Int}()
    isempty(added) && return reached
    for (id, call) in enumerate(trace.signatures)
        any(((key, m),) -> may_reach(reader, m, key, call), added) && push!(reached, id)
    end
    return reached
end

# Why the recorded method `r`, which counts as changed, is changed, given the
# methods of its key now (`methods_by_key`): it is gone, or its code differs,
# or one of its digests is empty (`method_digest`: its code has no text that
# two processes agree on), which counts as changed.
function change_note(r::RecordedMethod, now::Vector{Method}, names::Names)
    isempty(now) && return "gone"
    (r.digest == UNKNOWN_DIGEST || method_digest(names, only(now)) == UNKNOWN_DIGEST) && return "its code cannot be compared"
    return "its code changed"
end

# -------------------------------------------------------------------- the changes

"""
    DispatchChanges

How the methods of the package differ from the recorded ones (`methods`),
with the methods now by key (`by_key`), the recorded methods of extensions
that are not loaded now and whose files changed (`pending`: no piracy), the
recorded call signatures that an added method may take over (`reached`), a
reader of recorded types, and the names of this process.
"""
struct DispatchChanges
    methods::MethodChanges
    by_key::Dict{String,Vector{Method}}
    pending::Set{Int}
    reached::Set{Int}
    reader::TypeReader
    names::Names
end

function change(::Dispatch, ctx::Comparison)
    trace, t = ctx.trace, ctx.t
    by_key = methods_by_key(t, ctx.names)
    clash = findfirst(ms -> length(ms) > 1, by_key)
    clash === nothing || return RunAll("two methods of the package have the signature $clash")
    compared = method_changes(trace, ctx.names, Dict(key => only(ms) for (key, ms) in by_key))
    # A method of an extension that is not loaded yet is not gone: unchanged
    # when the files of the extension are, else changed, and no piracy (`Piracy`).
    unloaded = unloaded_extensions(trace, t)
    pending, unchanged = Set{Int}(), Set{Int}()
    for id in compared.changed
        r = trace.methods[id]
        haskey(by_key, r.key) && continue
        name = extension_of(r, keys(unloaded))
        name === nothing && continue
        push!(unloaded[name] ? pending : unchanged, id)
    end
    methods = MethodChanges(setdiff(compared.changed, unchanged), compared.added)
    reader = TypeReader(ctx.names)
    return DispatchChanges(methods, by_key, pending, reached_signatures(trace, reader, methods.added), reader, ctx.names)
end

change_type(::Dispatch) = DispatchChanges

function reason(::Dispatch, c::DispatchChanges, trace::Trace, k::Int)
    r = trace.items[k]
    i = findfirst(in(c.methods.changed), r.methods)
    if i !== nothing
        m = trace.methods[r.methods[i]]
        return string("uses a changed method: ", call_text(m.key), " (", relative_to(m.file, c.names.target.dir), ":", m.line,
            ")")
    end
    any(in(c.reached), r.signatures) && return "its calls may reach an added method"
    return nothing
end

# The recorded methods that changed, each with why (`change_note`).
changed_method_notes(c::DispatchChanges, trace::Trace) =
    Pair{Int,String}[id => change_note(trace.methods[id], get(c.by_key, trace.methods[id].key, Method[]), c.names)
                     for id in sort!(collect(c.methods.changed))]

function shown(::Dispatch, c::DispatchChanges, trace::Trace)
    changed = changed_method_notes(c, trace)
    added = ShownRow[]
    for (key, m) in sort(c.methods.added; by=first)
        push!(added, row(call_text(key), "added"; location=Location((String(m.file), m.line))))
        taken = taken_over(c, trace, key, m)
        isempty(taken) && push!(added, row("which takes over no recorded call"))
        for (j, id) in enumerate(taken)
            push!(added, row(string(j == 1 ? "which may take over " : "                    ",
                call_text(trace.signatures[id].text))))
        end
    end
    return [Shown("methods", ShownRow[], changed, Pair{Int,String}[]), Shown("added", added)]
end

function notes(::Dispatch, c::DispatchChanges, trace::Trace)
    methods = changed_method_notes(c, trace)
    signatures = Pair{Int,String}[id => "an added method may take it over: " * call_text(key)
                                  for (key, m) in c.methods.added for id in taken_over(c, trace, key, m)]
    return (methods, signatures)
end

# The recorded call signatures that the added method `m` (of key `key`) may take over.
taken_over(c::DispatchChanges, trace::Trace, key::String, m::Method) =
    Int[id for id in sort!(collect(c.reached)) if may_reach(c.reader, m, key, trace.signatures[id])]
