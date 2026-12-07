"""
    Dispatch

What the run of a test item reached of the package: the methods that it
dispatched, found in the dispatch cache and followed over the edges of the
compiled code, with generators run again; and the call signatures that it
made that involve the package (`involved`), with the abstract lookups that
inference made for its code (`note_lookup!`).  A changed method runs the
test items that used it, and an added method the test items whose calls or
lookups it may take over (`may_reach`); two methods with one signature run
every test item.
"""
struct Dispatch <: Handler end

"""
    DispatchRecord

The abstract lookups that inference made for the code that the test items
reached, and for the code that ran when the package loaded, which do not
involve the package (`note_lookup!`): each once (`lookups`), by index for
each test item (`items`) and for the code that ran when the package loaded
(`loaded`); with the callees that the package extended (`extended_callees`,
by text), of which the lookups were kept (`lookup_kept`).
"""
struct DispatchRecord
    lookups::Vector{RecordedSignature}
    items::Vector{Vector{Int}}
    loaded::Vector{Int}
    extended::Vector{String}
end

function record(::Dispatch, run)
    table = SignatureTable(run.names)
    items = [type_ids!(table, u.lookups) for u in run.uses]
    loaded = sort!(unique!(Int[text_id!(table, s) for s in run.loaded_lookups]))
    extended = String[part_text(run.names, c) for c in extended_callees(run.target, run.methods)]
    return DispatchRecord(table.signatures, items, loaded, extended)
end

record_type(::Dispatch) = DispatchRecord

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

# The ids of the recorded signatures `signatures` that one of the added
# methods may take over.
function reached_signatures(signatures::Vector{RecordedSignature}, reader::TypeReader,
                            added::Vector{Pair{String,Method}})
    reached = Set{Int}()
    isempty(added) && return reached
    for (id, call) in enumerate(signatures)
        any(((key, m),) -> may_reach(reader, m, key, call), added) && push!(reached, id)
    end
    return reached
end

"""
    lookups_kept(t, reader, extended, m) -> Bool

Whether the recording kept every abstract lookup that the added method `m`
may meet (`lookup_kept`): its callee is reached only with a type or
function of the package, of a package that it depends on directly, or of the
tests (`always_involved`), whose lookups involve them and are among the
recorded call signatures; or it is below a callee that the package extended
when it was recorded (`extended`, by text).
"""
function lookups_kept(t::Target, reader::TypeReader, extended::Vector{String}, m::Method)
    c = whole_callee(m.sig)
    always_involved(t, c) && return true
    return any(extended) do text
        e = read_type(reader, text)
        return e !== nothing && c <: e
    end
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
recorded call signatures that an added method may take over (`reached`) and
the recorded lookups that it may match (`matched`, of `DispatchRecord`), a
reader of recorded types, and the names of this process.
"""
struct DispatchChanges
    methods::MethodChanges
    by_key::Dict{String,Vector{Method}}
    pending::Set{Int}
    reached::Set{Int}
    matched::Set{Int}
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
    kept = recorded(trace, Dispatch())
    for (key, m) in sort(methods.added; by=first)
        lookups_kept(t, reader, kept.extended, m) && continue
        return RunAll("a method was added to a function that the package did not extend when it was recorded, " *
                      "whose abstract lookups were not kept: " * call_text(key))
    end
    reached = reached_signatures(trace.signatures, reader, methods.added)
    matched = reached_signatures(kept.lookups, reader, methods.added)
    return DispatchChanges(methods, by_key, pending, reached, matched, reader, ctx.names)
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
    any(in(c.matched), recorded(trace, Dispatch()).items[k]) &&
        return "inference of its code made a lookup that an added method may match"
    return nothing
end

# The recorded methods that changed, each with why (`change_note`).
changed_method_notes(c::DispatchChanges, trace::Trace) =
    Pair{Int,String}[id => change_note(trace.methods[id], get(c.by_key, trace.methods[id].key, Method[]), c.names)
                     for id in sort!(collect(c.methods.changed))]

function shown(::Dispatch, c::DispatchChanges, trace::Trace)
    changed = changed_method_notes(c, trace)
    lookups = recorded(trace, Dispatch()).lookups
    added = ShownRow[]
    for (key, m) in sort(c.methods.added; by=first)
        push!(added, row(call_text(key), "added"; location=Location((String(m.file), m.line))))
        taken = taken_over(c, trace.signatures, c.reached, key, m)
        matched = taken_over(c, lookups, c.matched, key, m)
        isempty(taken) && isempty(matched) && push!(added, row("which takes over no recorded call"))
        append!(added, listed_rows("which may take over ", [trace.signatures[id].text for id in taken]))
        append!(added, listed_rows("which may match the lookup ", [lookups[id].text for id in matched]))
    end
    return [Shown("methods", ShownRow[], changed, Pair{Int,String}[]), Shown("added", added)]
end

function notes(::Dispatch, c::DispatchChanges, trace::Trace)
    methods = changed_method_notes(c, trace)
    signatures = Pair{Int,String}[id => "an added method may take it over: " * call_text(key)
                                  for (key, m) in c.methods.added
                                  for id in taken_over(c, trace.signatures, c.reached, key, m)]
    return (methods, signatures)
end

# Which of the recorded call signatures `signatures` that are `reached` the
# added method `m` (of key `key`) may take over.
taken_over(c::DispatchChanges, signatures::Vector{RecordedSignature}, reached::Set{Int}, key::String, m::Method) =
    Int[id for id in sort!(collect(reached)) if may_reach(c.reader, m, key, signatures[id])]

# Rows of the call signatures `texts`, the first after `lead`, the others
# below it.
listed_rows(lead::String, texts::Vector{String}) =
    ShownRow[row(string(j == 1 ? lead : repeat(' ', length(lead)), call_text(text))) for (j, text) in enumerate(texts)]

# ------------------------------------------------------------------- the rows

const DISPATCH_TAG = "P"
const LOOKUP_ROW = "lookup"
const ITEM_LOOKUPS_ROW = "item"
const LOADED_LOOKUPS_ROW = "loaded"
const EXTENDED_ROW = "extended"

handler_tag(::Dispatch) = DISPATCH_TAG

function rows(::Dispatch, d::DispatchRecord)
    out = Vector{String}[[LOOKUP_ROW, string.(signature_fields(s))...] for s in d.lookups]
    for (k, lookups) in enumerate(d.items)
        isempty(lookups) || push!(out, [ITEM_LOOKUPS_ROW, string(k), ids(lookups)])
    end
    push!(out, [LOADED_LOOKUPS_ROW, ids(d.loaded)])
    push!(out, [EXTENDED_ROW, list_field(d.extended)])
    return out
end

function from_rows(::Dispatch, rows::Vector{Vector{String}}, trace)
    d = DispatchRecord(RecordedSignature[], [Int[] for _ in trace.items], Int[], String[])
    for f in rows
        f[1] == LOOKUP_ROW && push!(d.lookups, read_signature(f[2:end]))
        f[1] == ITEM_LOOKUPS_ROW && (d.items[parse(Int, f[2])] = read_ids(f[3]))
        f[1] == LOADED_LOOKUPS_ROW && append!(d.loaded, read_ids(f[2]))
        f[1] == EXTENDED_ROW && append!(d.extended, read_list_field(f[2]))
    end
    return d
end
