# What a test item depends on, and what changed since a recording, is found
# by handlers (`Handler`), each for one kind of dependency, which the
# recording, the selection and `explain` ask in one way, in the order of
# `HANDLERS`.  The handlers of the core follow what the run of a test item
# shows (`ItemState`: its code and outcome; `Dispatch`: the dispatch cache,
# the edges of the compiled code, generators run again); the special
# handlers (`special/`) follow what it does not show.

"""
    Handler

A kind of dependency of the test items.  A handler keeps what it needs of
the recorded run (`record`, written and read back as rows: `rows`,
`from_rows`), says what changed since the recording (`change`: nothing, a
change of its own, or `RunAll`), why a recorded test item runs for that
change (`reason`), and what a person is shown of it (`shown`, `notes`,
`item_rows`).  What a handler keeps of a test item, a method or a call
signature is by its index in the recording (`Trace`).
"""
abstract type Handler end

"""
    RunAll(reason, by)

A change that the selection does not follow: every test item runs, for
`reason`, which the handler `by` gave (nothing until `changes_since` says
which one did).
"""
struct RunAll
    reason::String
    by::Union{Nothing,Handler}
end

RunAll(reason::String) = RunAll(reason, nothing)

# ------------------------------------------------------------------ recording

"""
    record(h, run) -> record_type(h)

What the handler `h` keeps of the recorded run `run` (`RecordedRun`), or
nothing when it keeps nothing.
"""
record(::Handler, _) = nothing

"""
    record_type(h) -> Type

What `h` keeps of the recorded run (`record`): `Nothing` for a handler that
keeps nothing.
"""
record_type(::Handler) = Nothing

"""
    handler_tag(h) -> Union{Nothing,String}

How the records of `h` begin in the file of a recording; nothing for a
handler that keeps nothing in it.
"""
handler_tag(::Handler) = nothing

"""
    rows(h, kept) -> Vector{Vector{String}}

What `h` kept (`record`) as rows of fields, which `from_rows` reads back.
"""
rows(::Handler, ::Nothing) = Vector{String}[]

"""
    from_rows(h, rows, trace) -> Any

What `h` kept, read back from its rows (`rows`), in the recording `trace`
whose test items, methods and call signatures it is by index.
"""
from_rows(::Handler, ::Vector{Vector{String}}, _) = nothing

# ------------------------------------------------------------------ selection

"""
    Comparison

What the selection compares: the recording `trace`, the package `t` as it
is loaded now, the test items declared now and the code of the snippets
that they name (`snippet_texts`), the definitions of the package that are
not methods (`now`, with the names of its types), the names of one process
(`Names`), and what each handler before found (`found`, in the order of
`HANDLERS`: `changed`).
"""
struct Comparison
    trace::Trace
    t::Target
    items::Vector{Item}
    snippets::Dict{Symbol,String}
    now::Vector{Definition}
    names::Names
    found::Vector{Any}
end

Comparison(trace::Trace, t::Target, items::Vector{Item}) = Comparison(trace, t, items, snippet_texts(items),
    with_type_names(t, package_sources(t, trace.assume).definitions), Names(t), Any[])

"""
    change(h, ctx) -> Union{change_type(h),RunAll}

What changed for the handler `h` since the recording (`Comparison`):
nothing, a change of its own, or `RunAll`.
"""
function change end

"""
    change_type(h) -> Type

What `h` finds changed (`change`) when it does not run every test item:
`Nothing` for a handler whose changes all run every test item.
"""
change_type(::Handler) = Nothing

"""
    changed(ctx, h) -> change_type(h)

What the handler `h`, which comes before in `HANDLERS`, found (`change`).
"""
function changed(ctx::Comparison, h::Handler)
    i = handler_index(h)
    i <= length(ctx.found) || error("$(nameof(typeof(h))) is asked before it found its change")
    return ctx.found[i]::change_type(h)
end

"""
    reason(h, change, trace, k) -> Union{Nothing,String}

Why the `k`th recorded test item runs for the change `change` of `h`, or nothing.
"""
reason(::Handler, _, ::Trace, ::Int) = nothing

# ---------------------------------------------------------------- explanation

"""
    Location

Where something is defined: its file and line.
"""
const Location = @NamedTuple{file::String, line::Int}

const ShownRow = @NamedTuple{text::String, location::Union{Nothing,Location}, note::String}

"""
    Shown

What a change shows a person under `heading` (`explain`): rows of text, then
recorded methods and call signatures by index, each with its note.
"""
struct Shown
    heading::String
    rows::Vector{ShownRow}
    methods::Vector{Pair{Int,String}}
    signatures::Vector{Pair{Int,String}}
end

Shown(heading::String, rows::Vector{ShownRow}) = Shown(heading, rows, Pair{Int,String}[], Pair{Int,String}[])

row(text::AbstractString, note::AbstractString=""; location::Union{Nothing,Location}=nothing) =
    ShownRow((text, location, note))

"""
    shown(h, change, trace) -> Vector{Shown}

What the change `change` of `h` shows a person.
"""
shown(::Handler, _, ::Trace) = Shown[]

"""
    notes(h, change, trace) -> Tuple{Vector{Pair{Int,String}},Vector{Pair{Int,String}}}

The notes that the change `change` of `h` puts on the recorded methods and
call signatures that the test items used, by index: those that it shows
(`shown`).
"""
function notes(h::Handler, change, trace::Trace)
    s = shown(h, change, trace)
    return (Pair{Int,String}[p for x in s for p in x.methods], Pair{Int,String}[p for x in s for p in x.signatures])
end

"""
    item_rows(h, change, trace, k) -> Vector{ShownRow}

What the change `change` of `h` reaches in the code of the `k`th recorded test item.
"""
item_rows(::Handler, _, ::Trace, ::Int) = ShownRow[]

handler_index(h::Handler) = something(findfirst(==(h), HANDLERS))

"""
    recorded(trace, h) -> record_type(h)

What the handler `h` kept of the recorded run (`record`).
"""
recorded(trace::Trace, h::Handler) = trace.records[handler_index(h)]::record_type(h)
