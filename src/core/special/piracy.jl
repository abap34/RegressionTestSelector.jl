"""
    Piracy

A method of the package that can be called without a type of the package
(`always_involved`): calls of it are not recorded (`involved`), so its
addition, change or removal runs every test item.
"""
struct Piracy <: Handler end

"""
    recorded_always_involved(t, reader, r) -> Bool

Whether every call of the recorded method `r`, which is gone, involves a
type of the package (`always_involved`): its signature read here, where a
part that no longer exists is any type, or else its callee, a function or
type of the package when it was recorded (`own_callee`).
"""
function recorded_always_involved(t::Target, reader::TypeReader, r::RecordedMethod)
    sig = read_type(reader, r.key)
    sig !== nothing && always_involved(t, sig) && return true
    return r.own_callee
end

# -------------------------------------------------------------------- the changes

function change(::Piracy, ctx::Comparison)
    dispatch = changed(ctx, Dispatch())::DispatchChanges
    for (key, m) in dispatch.methods.added
        always_involved(ctx.t, m.sig) ||
            return RunAll("a method that can be called without a type of the package was added: " * call_text(key))
    end
    for id in sort!(collect(dispatch.methods.changed))
        id in dispatch.pending && continue
        r = ctx.trace.methods[id]
        current = get(dispatch.by_key, r.key, nothing)
        piracy = current === nothing ? !recorded_always_involved(ctx.t, dispatch.reader, r) :
                 !always_involved(ctx.t, only(current).sig)
        piracy || continue
        return RunAll("a method that can be called without a type of the package changed or is gone: " *
                      call_text(r.key))
    end
    return nothing
end
