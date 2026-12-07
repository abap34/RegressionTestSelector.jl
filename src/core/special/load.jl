"""
    LoadTime

The code that ran when the package loaded (`LoadedCode`), and when the
packages that depend on it and its extensions were precompiled: what it
computed is there for every test item, so a change that reaches it runs
every test item; a change of the package runs the test items that use an
extension whose top-level code may have called it.
"""
struct LoadTime <: Handler end

"""
    LoadRecord

What the code that ran when the package loaded may have run (`LoadedCode`):
recorded methods and call signatures, by index; and the packages that
depend on the package and that the tests loaded (`dependents`).
"""
struct LoadRecord
    methods::Vector{Int}
    calls::Vector{Int}
    dependents::Vector{String}
end

record(::LoadTime, run) = LoadRecord(run.loaded_methods, run.loaded_calls, dependents(run.target))

record_type(::LoadTime) = LoadRecord

"""
    extensions_with_load_code(t, now) -> Vector{String}

The extensions of the package whose files hold top-level code that is not
a method (`OTHER_KIND` among the definitions `now`, but the header of a
module and code that calls Base alone, `calls_base_alone`): code that ran
when the extension was precompiled, in another process, which may have
called methods of the package and kept what they returned.
"""
function extensions_with_load_code(t::Target, now::Vector{Definition})
    extensions = extension_names(t)
    found = Set{String}()
    for d in now
        (d.kind == OTHER_KIND && !is_module_header(d) && !calls_base_alone(d, imported_names(now, d.file))) || continue
        name = extension_of(d.file, extensions)
        name === nothing || push!(found, name)
    end
    return sort!(collect(found))
end

# The names of Base that run other code that the statement does not name.
const RUNS_OTHER_CODE = (:include, :include_string, :eval, :invokelatest, :invoke, :invoke_in_world, :getproperty,
    :getglobal, :getfield)

# The names that the imports of the file `file` name (`using P: parse`), or
# nothing when the text of one does not parse.
function imported_names(now::Vector{Definition}, file::AbstractString)
    names = Set{Symbol}()
    for d in now
        (d.kind == IMPORT_KIND && d.file == file) || continue
        ex = parsed_text(d.text)
        ex === nothing && return nothing
        union!(names, all_symbols(ex))
    end
    return names
end

"""
    calls_base_alone(d, imported) -> Bool

Whether the top-level statement of `d` names, besides the constant that it
defines, only names of Base and Core that its file does not import from
elsewhere (`imported`), and no macro (`const N = Symbol("name")`): it calls
no code of the package, which it could reach only through a method of the
package for types of Base alone (type piracy, whose change runs every test
item).
"""
function calls_base_alone(d::Definition, imported::Union{Nothing,Set{Symbol}})
    imported === nothing && return false
    ex = parsed_text(d.text)
    ex === nothing && return false
    defined = defined_constant(ex)
    return all(d.uses) do name
        name === defined && return true
        startswith(String(name), '@') && return false
        (name in RUNS_OTHER_CODE || name in imported) && return false
        return any(m -> isdefinedglobal(m, name), BASE_AND_CORE)
    end
end

# -------------------------------------------------------------------- the changes

"""
    LoadChanges

The extensions whose code that ran when they loaded may have called a
method that changed (`extensions_with_load_code`).
"""
struct LoadChanges
    extensions::Vector{String}
end

function change(::LoadTime, ctx::Comparison)
    trace = ctx.trace
    loaded = recorded(trace, LoadTime())
    definitions = changed(ctx, Definitions())
    dispatch = changed(ctx, Dispatch())
    methods = dispatch.methods
    for id in loaded.methods
        (id in methods.changed || id in definitions.touched.methods) || continue
        return RunAll("a method that may have run when the package loaded changed or reads a changed type: " *
                      call_text(trace.methods[id].key))
    end
    package_changed = !(isempty(methods.changed) && isempty(methods.added) && isempty(definitions.types) &&
                        isempty(definitions.constants))
    if !isempty(loaded.dependents) && !(ASSUME_DEPENDENTS in trace.assume) && package_changed
        return RunAll(string("the tests load packages that depend on the package (", join(loaded.dependents, ", "),
            "), whose code that ran when they were precompiled may have used a method that changed or a method that was added (",
            ENV_ASSUME, "=", ASSUME_VALUES[ASSUME_DEPENDENTS], " assumes it did not)"))
    end
    for id in loaded.calls
        id in dispatch.reached || continue
        return RunAll("a method was added that may take a call made when the package loaded: " *
                      call_text(trace.signatures[id].text))
    end
    lookups = recorded(trace, Dispatch())
    for id in lookups.loaded
        id in dispatch.matched || continue
        return RunAll("a method was added that may match a lookup that inference made for code that ran when the " *
                      "package loaded: " * call_text(lookups.lookups[id].text))
    end
    package_changed || return nothing
    extensions = extensions_with_load_code(ctx.t, ctx.now)
    return isempty(extensions) ? nothing : LoadChanges(extensions)
end

change_type(::LoadTime) = Union{Nothing,LoadChanges}

function reason(::LoadTime, c::LoadChanges, trace::Trace, k::Int)
    for id in trace.items[k].methods
        name = extension_of(trace.methods[id], c.extensions)
        name === nothing || return string("uses the extension ", name,
            ", whose code that ran when it loaded may have called a method that changed")
    end
    return nothing
end

# ------------------------------------------------------------------- the rows

const LOAD_TAG = "L"
const LOADED_METHODS_ROW = "methods"
const LOADED_CALLS_ROW = "calls"
const DEPENDENTS_ROW = "dependents"

handler_tag(::LoadTime) = LOAD_TAG

rows(::LoadTime, l::LoadRecord) =
    [[LOADED_METHODS_ROW, ids(l.methods)], [LOADED_CALLS_ROW, ids(l.calls)], [DEPENDENTS_ROW, list_field(l.dependents)]]

function from_rows(::LoadTime, rows::Vector{Vector{String}}, _)
    l = LoadRecord(Int[], Int[], String[])
    for f in rows
        f[1] == LOADED_METHODS_ROW && append!(l.methods, read_ids(f[2]))
        f[1] == LOADED_CALLS_ROW && append!(l.calls, read_ids(f[2]))
        f[1] == DEPENDENTS_ROW && append!(l.dependents, read_list_field(f[2]))
    end
    return l
end
