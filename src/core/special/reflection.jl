"""
    Reflection

What a test item asks of the method tables or the names of modules
(`QueryClass`): its answer changes when a method is added or gone, or an
export changes, also where no recorded call reaches the change.
"""
struct Reflection <: Handler end

# What each recorded test item asks (`Query`), by index: what the code that
# its run reached asks (`table_query`), and what its code means (`CodeNames`).
record(::Reflection, run) =
    Vector{Query}[sort!(unique!(Query[u.queries; n.queries]); by=query_order) for (u, n) in zip(run.uses, run.meanings)]

"""
    table_query(t, m) -> Union{Nothing,Query}

What `m`, a method that is not of the package, asks of the method tables or
the names of modules in its own code (`TABLE_QUERY_CALLS`,
`TABLE_QUERY_BUILTINS`, `METHOD_TABLE`), or nothing.  A method whose code cannot be
read asks nothing that is seen here.
"""
function table_query(t::Target, m::Method)
    get!(t.table_queries, m) do
        isdefined(m, :source) || return nothing
        code = try
            Base.uncompressed_ir(m).code
        catch err
            rethrow_interrupt(err)
            return nothing
        end
        for st in code
            found = asked(st)
            found === nothing || return Query(found.second, QualifiedName(m.module, m.name), found.first)
        end
        return nothing
    end
end

"""
    AddedOrGone

A method that was added or is gone since the recording: its key, the types
and functions of the package that its signature names (`type_names`), and
whether it is a method of a function or type of the package (`own_callee`).
"""
struct AddedOrGone
    key::String
    names::Vector{QualifiedName}
    own_callee::Bool
end

# The methods added or gone since the recording, by key.
function added_or_gone_methods(trace::Trace, t::Target, methods::MethodChanges, by_key::Dict{String,Vector{Method}})
    added = AddedOrGone[AddedOrGone(key, type_names(t, m.sig), own_callee(t, m.sig)) for (key, m) in methods.added]
    gone = AddedOrGone[AddedOrGone(r.key, r.signature_names, r.own_callee)
                       for r in (trace.methods[id] for id in methods.changed) if !haskey(by_key, r.key)]
    return sort!([added; gone]; by=a -> a.key)
end

# Whether the `k`th test item names `name` of the package: its code means it
# (`CodeNames`, kept by `Definitions`), or a call that it made names it.
names_in_item(trace::Trace, k::Int, name::QualifiedName) =
    means_any((recorded(trace, Definitions())::DefinitionsRecord).item_refs[k], (name,)) ||
    any(id -> name in trace.signatures[id].names, trace.items[k].signatures)

# Whether the `k`th test item may print the name `name` (without its module):
# its code means a global by that name, or finds it through `using` (kept by
# `Exports`), or a call that it made or a method that it used names one.
function printed_in_item(trace::Trace, k::Int, name::Symbol)
    named(names) = names === nothing || any(q -> q.name === name, names)
    named((recorded(trace, Definitions())::DefinitionsRecord).item_refs[k]) && return true
    name in (recorded(trace, Exports())::ExportsRecord).implicit[k] && return true
    r = trace.items[k]
    any(id -> named(trace.signatures[id].names), r.signatures) && return true
    return any(id -> named(trace.methods[id].signature_names), r.methods)
end

# -------------------------------------------------------------------- the changes

"""
    ReflectionChanges

The methods added or gone (`AddedOrGone`), and the exports that changed
(`Exports`), which change the answers to the questions.
"""
struct ReflectionChanges
    added_or_gone::Vector{AddedOrGone}
    exports::Union{Nothing,ExportChanges}
end

function change(::Reflection, ctx::Comparison)
    dispatch = changed(ctx, Dispatch())::DispatchChanges
    added_or_gone = added_or_gone_methods(ctx.trace, ctx.t, dispatch.methods, dispatch.by_key)
    exports = changed(ctx, Exports())::Union{Nothing,ExportChanges}
    isempty(added_or_gone) && exports === nothing && return nothing
    return ReflectionChanges(added_or_gone, exports)
end

function reason(::Reflection, c::ReflectionChanges, trace::Trace, k::Int)
    why = asked_why(trace, k, c)
    return isempty(why) ? nothing : why
end

# Why the test item runs for what it asks of the method tables or the names
# of modules (`QueryClass`), or "".
function asked_why(trace::Trace, k::Int, c::ReflectionChanges)
    for q in (recorded(trace, Reflection())::Vector{Vector{Query}})[k]
        class = q.class
        if class == WHOLE_TABLE
            isempty(c.added_or_gone) && continue
            return string("it asks of ", query_text(q), ", and a method was added or is gone: ", call_text(first(c.added_or_gone).key))
        elseif class == SOME_METHODS
            for a in c.added_or_gone
                # What code of Base asks of the methods is about functions of
                # Base, for the types of the values of the test item: a method
                # of a function of the package answers none of it.
                reached_query(q) && a.own_callee && continue
                any(name -> names_in_item(trace, k, name), a.names) || continue
                return string("it asks of ", query_text(q), ", and a method that it may ask about was added or is gone: ",
                    call_text(a.key))
            end
        elseif class == MODULE_NAMES
            c.exports === nothing && continue
            return string("it asks of ", query_text(q), ", and the export of a name changed: ", first(c.exports.exported))
        elseif class == PRINTED_NAMES
            c.exports === nothing && continue
            # `show` prints a type by a visible alias of it.
            c.exports.alias && return string("it asks of ", query_text(q), ", and the export of a type alias changed")
            i = findfirst(name -> printed_in_item(trace, k, name), c.exports.exported)
            i === nothing && continue
            return string("it asks of ", query_text(q), ", and the export of a name that it may print changed: ",
                c.exports.exported[i])
        end
    end
    return ""
end

# ------------------------------------------------------------------- the rows

const REFLECTION_TAG = "Q"

handler_tag(::Reflection) = REFLECTION_TAG

rows(::Reflection, queries::Vector{Vector{Query}}) =
    [[string(k), list_field(query_strings(qs))] for (k, qs) in enumerate(queries) if !isempty(qs)]

function from_rows(::Reflection, rows::Vector{Vector{String}}, trace)
    queries = [Query[] for _ in trace.items]
    foreach(f -> queries[parse(Int, f[1])] = read_queries(read_list_field(f[2])), rows)
    return queries
end
