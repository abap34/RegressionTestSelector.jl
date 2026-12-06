"""
    Macros

A macro of the package: what top-level code that calls it expanded to is
not followed, so its change runs every test item (`macro_reason`).
"""
struct Macros <: Handler end

record(::Macros, run) = String[String(m.name) for m in run.methods]

# Whether the function named `name` is a macro (`@m`).
is_macro(name::Symbol) = startswith(String(name), '@')

# The name of the function of the recorded method `id`, and whether it is a macro.
method_name(trace::Trace, id::Int) = Symbol((recorded(trace, Macros())::Vector{String})[id])
is_macro(trace::Trace, id::Int) = is_macro(method_name(trace, id))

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
    macros = filter!(is_macro ∘ last, Pair{String,Symbol}[[trace.methods[id].key => method_name(trace, id)
                                                           for id in methods.changed]; [key => m.name for (key, m) in methods.added]])
    isempty(macros) && return nothing
    keys = first.(macros)
    changed = Set{Symbol}(last.(macros))
    own = [m for ms in values(by_key) for m in ms]
    named = any(m -> !(m.name in changed) && names_any(m, changed), own)
    calls = named ? Set{Symbol}(m.name for m in own if is_macro(m.name)) : changed
    for d in now
        (d.kind == OTHER_KIND && any(in(calls), d.uses)) || continue
        return string("a macro of the package changed (", call_text(first(keys)),
                      ") and top-level code calls ", named ? "a macro of the package that may expand to it" : "it",
                      ": ", other_text(d))
    end
    return nothing
end

# Whether the lowered code of `m` has one of `names`, also quoted.
function names_any(m::Method, names::Set{Symbol})
    code = try
        Base.uncompressed_ir(m).code
    catch err
        rethrow_interrupt(err)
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

# ------------------------------------------------------------------- the rows

const MACROS_TAG = "F"

handler_tag(::Macros) = MACROS_TAG

rows(::Macros, names::Vector{String}) = [[string(id), field(name)] for (id, name) in enumerate(names)]

function from_rows(::Macros, rows::Vector{Vector{String}}, trace)
    names = fill("", length(trace.methods))
    foreach(f -> names[parse(Int, f[1])] = unfield(f[2]), rows)
    return names
end

# -------------------------------------------------------------------- the changes

function change(::Macros, ctx::Comparison)
    dispatch = changed(ctx, Dispatch())::DispatchChanges
    reason = macro_reason(ctx.trace, dispatch.methods, dispatch.by_key, ctx.now)
    return reason === nothing ? nothing : RunAll(reason)
end
