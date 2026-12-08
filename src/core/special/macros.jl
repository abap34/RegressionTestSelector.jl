"""
    Macros

A macro of the package: what top-level code that calls it expanded to is
not followed, so its change runs every test item (`macro_change`).
"""
struct Macros <: Handler end

# Whether the function named `name` is a macro (`@m`).
is_macro(name::Symbol) = startswith(String(name), '@')

# Whether the recorded method `id` is a method of a macro.
is_macro(trace::Trace, id::Int) = is_macro(trace.methods[id].name)

"""
    macro_change(trace, methods, by_key, now) -> Union{Nothing,RunAll}

Every test item runs when a macro of the package changed, was added or is
gone (`methods`) and top-level code of the package that is not a method
(`now`) calls it: what it expands to may have changed.  Else nothing.  When
code of the package names it (`@m` in code that a macro returns), any
macro of the package that such code calls counts.  Where top-level code
that calls a macro only defines methods, it is followed by them
(`ASSUME_MACROS`), and a test item that calls a macro dispatches it.
"""
function macro_change(trace::Trace, methods::MethodChanges, by_key::Dict{Expr,Vector{Method}}, now::Vector{Definition})
    changed_macros = Pair{String,Symbol}[trace.methods[id].shown => trace.methods[id].name for id in methods.changed]
    added_macros = Pair{String,Symbol}[shown_type(m.sig) => m.name for (_, m) in methods.added]
    macros = filter!(is_macro ∘ last, [changed_macros; added_macros])
    isempty(macros) && return nothing
    keys = first.(macros)
    changed = Set{Symbol}(last.(macros))
    own = [m for ms in values(by_key) for m in ms]
    named = any(m -> !(m.name in changed) && names_any(m, changed), own)
    calls = named ? Set{Symbol}(m.name for m in own if is_macro(m.name)) : changed
    for d in now
        (d.kind == OTHER_KIND && any(in(calls), d.uses)) || continue
        return RunAll(string("a macro of the package changed (", call_text(first(keys)),
                             ") and top-level code calls ", named ? "a macro of the package that may expand to it" : "it",
                             ": ", other_text(d)))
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

# -------------------------------------------------------------------- the changes

function change(::Macros, ctx::Comparison)
    dispatch = changed(ctx, Dispatch())
    return macro_change(ctx.trace, dispatch.methods, dispatch.by_key, ctx.now)
end
