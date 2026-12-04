const TRACE_VERSION = "14"

# How the records of the file of a recording begin; the records of a handler
# begin with its own tag (`handler_tag`).
module Tag
const VERSION = "V"
const ASSUMPTIONS = "A"
const EXTENSION = "X"
const METHOD = "M"
const SIGNATURE = "S"
const SNIPPET = "N"
const ITEM = "I"
const TIMING = "T"
end

"""
    RecordedMethod

A method of the package in the recorded run: its key (the text of its
signature), the digest of its code, where it is defined, its module
(`(:Pkg, :Inner)`, `(:PkgExt,)`), the types and functions of the package
that its signature names (`type_names`), and whether it is a method of a
function or type of the package (`own_callee`).
"""
struct RecordedMethod
    key::String
    digest::String
    file::String
    line::Int
    mod::ModulePath
    signature_names::Vector{QualifiedName}
    own_callee::Bool
end

RecordedMethod(key::String, digest::String, file::String, line::Int, mod::ModulePath=(),
               signature_names::Vector{QualifiedName}=QualifiedName[]) =
    RecordedMethod(key, digest, file, line, mod, signature_names, false)

method_location(m::RecordedMethod) = Location((m.file, m.line))

"""
    RecordedItem

A test item in the recorded run: its outcome, the methods and call
signatures that it used, the snippets that it names and its body (as code
without line numbers).  For each of its methods, how the edges first
reached it (`Reached`): from the method `parents[k]` (0: from the code of
the test item, or from what its run dispatched), past `through[k]` nodes of
the graph of edges in other modules (specializations, not methods: two of
one method count twice).
"""
struct RecordedItem
    name::String
    file::String
    line::Int
    noskip::Bool
    outcome::Outcome
    methods::Vector{Int}
    parents::Vector{Int}
    through::Vector{Int}
    signatures::Vector{Int}
    setup::Vector{Symbol}
    body::String
end

"""
    Trace

A recording: what the recording assumed (`Assumption`); the methods of the
package, the call signatures that the test items made, and the test items,
whose indices the handlers keep what they need by (`records`, in the order
of `HANDLERS`: `recorded`); the code of the snippets; the extensions of the
package, each with a digest of its files (`extension_digests`); and the
seconds of the phases of the recording beyond the test items.
"""
struct Trace
    assume::Tuple{Vararg{Assumption}}
    methods::Vector{RecordedMethod}
    signatures::Vector{RecordedSignature}
    snippets::Dict{Symbol,String}
    items::Vector{RecordedItem}
    extensions::Vector{Pair{String,String}}
    timing::Vector{Pair{String,Float64}}
    records::Vector{Any}
end

"""
    Trace(; assume, methods, signatures, snippets, items, extensions, timing, records...)

A recording of these parts, in which each handler in `records` (`handler =>
kept`) kept what it is paired with, and every other kept what it keeps of no
run (`from_rows` of no rows).
"""
function Trace(; assume=(), methods=RecordedMethod[], signatures=RecordedSignature[], snippets=Dict{Symbol,String}(),
               items=RecordedItem[], extensions=Pair{String,String}[], timing=Pair{String,Float64}[], records=())
    trace = Trace(assume, methods, signatures, snippets, items, extensions, timing, Any[])
    given = Dict{Handler,Any}(records)
    for h in HANDLERS
        push!(trace.records, haskey(given, h) ? given[h] : from_rows(h, Vector{String}[], trace))
    end
    return trace
end

field(s::AbstractString) = replace(s, '\\' => "\\\\", '\t' => "\\t", '\n' => "\\n")
unfield(s::AbstractString) = replace(s, "\\n" => '\n', "\\t" => '\t', "\\\\" => '\\')

ids(v::Vector{Int}) = join(v, ' ')
read_ids(s::AbstractString) = isempty(s) ? Int[] : parse.(Int, split(s, ' '))

list(v) = join((replace(string(x), '\\' => "\\\\", ' ' => "\\s") for x in v), ' ')
read_list(s::AbstractString) = isempty(s) ? String[] : [replace(x, "\\s" => ' ', "\\\\" => '\\') for x in split(s, ' ')]

# A list as one field, and back.
list_field(v) = field(list(v))
read_list_field(s::AbstractString) = read_list(unfield(s))

# The path of a module as one field, and back.
path_field(path::ModulePath) = list_field(path)
read_path_field(s::AbstractString) = Tuple(Symbol.(read_list_field(s)))

# A qualified name as a list of its parts (`P Inner T`), and back.
name_list(q::QualifiedName) = list((q.path..., q.name))
function read_name_list(s::AbstractString)
    parts = Symbol.(read_list(s))
    return QualifiedName(Tuple(parts[1:(end - 1)]), parts[end])
end

# Qualified names as one field, a list of their lists, and back.
names_field(names) = list_field(name_list(q) for q in names)
read_names_field(s::AbstractString) = QualifiedName[read_name_list(x) for x in read_list_field(s)]

# A call signature as the fields of a record (`Tag.SIGNATURE`), and back.
signature_fields(s::RecordedSignature) = (Int(s.kind), field(s.callee), field(s.text), names_field(s.names))
read_signature(f) = RecordedSignature(CalleeKind(parse(Int, f[1])), unfield(f[2]), unfield(f[3]), read_names_field(f[4]))

function write_line(io::IO, tag::String, fields...)
    print(io, tag)
    for f in fields
        print(io, '\t', f)
    end
    println(io)
    return
end

"""
    write_trace(path, trace)

Write `trace` to `path` (first to a temporary file, then renamed).
"""
function write_trace(path::AbstractString, t::Trace)
    partial = path * ".partial"
    open(partial, "w") do io
        write_line(io, Tag.VERSION, TRACE_VERSION)
        write_line(io, Tag.ASSUMPTIONS, assumptions_text(t.assume))
        foreach(((name, d),) -> write_line(io, Tag.EXTENSION, field(name), d), t.extensions)
        for m in t.methods
            write_line(io, Tag.METHOD, field(m.key), m.digest, field(m.file), m.line, path_field(m.mod),
                names_field(m.signature_names), m.own_callee)
        end
        foreach(s -> write_line(io, Tag.SIGNATURE, signature_fields(s)...), t.signatures)
        for name in sort!(collect(keys(t.snippets)))
            write_line(io, Tag.SNIPPET, field(String(name)), field(t.snippets[name]))
        end
        for i in t.items
            o = i.outcome
            write_line(io, Tag.ITEM, field(i.name), field(i.file), i.line, i.noskip, o.passes, o.fails, o.errors,
                o.broken, o.seconds, ids(i.methods), ids(i.signatures), list_field(i.setup), field(i.body),
                ids(i.parents), ids(i.through))
        end
        for (h, kept) in zip(HANDLERS, t.records), r in rows(h, kept)
            write_line(io, handler_tag(h), r...)
        end
        foreach(((phase, seconds),) -> write_line(io, Tag.TIMING, field(phase), seconds), t.timing)
    end
    mv(partial, path; force=true)
    return path
end

"""
    read_trace(path) -> Trace

Read a recording; an error when it is of another version.
"""
function read_trace(path::AbstractString)
    trace = Trace((), RecordedMethod[], RecordedSignature[], Dict{Symbol,String}(), RecordedItem[],
        Pair{String,String}[], Pair{String,Float64}[], Any[])
    assume = ()
    tags = Dict{String,Handler}(handler_tag(h) => h for h in HANDLERS if handler_tag(h) !== nothing)
    handler_rows = Dict{Handler,Vector{Vector{String}}}()
    for (n, line) in enumerate(eachline(path))
        f = split(line, '\t')
        tag = f[1]
        if tag == Tag.VERSION
            f[2] == TRACE_VERSION || error("$path is a recording of version $(f[2]), not $TRACE_VERSION")
        elseif tag == Tag.ASSUMPTIONS
            assume = parse_assumptions(f[2])
        elseif tag == Tag.EXTENSION
            push!(trace.extensions, unfield(f[2]) => String(f[3]))
        elseif tag == Tag.METHOD
            push!(trace.methods, RecordedMethod(unfield(f[2]), f[3], unfield(f[4]), parse(Int, f[5]), read_path_field(f[6]),
                read_names_field(f[7]), parse(Bool, f[8])))
        elseif tag == Tag.SIGNATURE
            push!(trace.signatures, read_signature(f[2:end]))
        elseif tag == Tag.SNIPPET
            trace.snippets[Symbol(unfield(f[2]))] = unfield(f[3])
        elseif tag == Tag.ITEM
            outcome = Outcome(parse(Int, f[6]), parse(Int, f[7]), parse(Int, f[8]), parse(Int, f[9]), parse(Float64, f[10]))
            push!(trace.items, RecordedItem(unfield(f[2]), unfield(f[3]), parse(Int, f[4]), parse(Bool, f[5]), outcome,
                read_ids(f[11]), read_ids(f[15]), read_ids(f[16]), read_ids(f[12]), Symbol.(read_list_field(f[13])),
                unfield(f[14])))
        elseif tag == Tag.TIMING
            push!(trace.timing, unfield(f[2]) => parse(Float64, f[3]))
        elseif haskey(tags, tag)
            push!(get!(Vector{Vector{String}}, handler_rows, tags[tag]), String.(f[2:end]))
        else
            error("$path:$n: unknown record $(repr(tag))")
        end
    end
    trace = Trace(assume, trace.methods, trace.signatures, trace.snippets, trace.items, trace.extensions, trace.timing,
        Any[])
    for h in HANDLERS
        push!(trace.records, from_rows(h, get(handler_rows, h, Vector{String}[]), trace))
    end
    return trace
end

"""
    trace_version(path) -> Union{Nothing,String}

The version of the recording at `path`, read from its first record, or
nothing when there is no recording there.
"""
function trace_version(path::AbstractString)
    isfile(path) || return nothing
    f = split(open(readline, path), '\t')
    return length(f) == 2 && f[1] == Tag.VERSION ? String(f[2]) : nothing
end

"""
    trace_assumptions(path) -> Tuple{Vararg{Assumption}}

What the recording at `path` assumed (`Assumption`), from its first lines;
none when it says nothing of it.
"""
function trace_assumptions(path::AbstractString)
    for line in eachline(path)
        f = split(line, '\t')
        f[1] == Tag.ASSUMPTIONS && return parse_assumptions(length(f) >= 2 ? f[2] : "")
        f[1] == Tag.VERSION || break
    end
    return ()
end

"""
    trace_item_count(path) -> Int

The count of the test items of the recording at `path`, from the tags of
its records.
"""
trace_item_count(path::AbstractString) = count(line -> first(split(line, '\t'; limit=2)) == Tag.ITEM, eachline(path))

# ------------------------------------------------------------------ the code

# The macros whose value is where they are written.
const LOCATION_MACROS = (Symbol("@__LINE__"), Symbol("@__FILE__"), Symbol("@__DIR__"))

uses_location(@nospecialize(ex)) = ex isa Expr && (is_macro_call(ex, LOCATION_MACROS) || any(uses_location, ex.args))

"""
    located_text(ex) -> String

The code of a test item or a snippet as text: without line numbers
(`expr_text`), so that it can move; but with them, and with its file, when
it uses where it is (`@__LINE__`, `@__FILE__`, `@__DIR__`): moved, it does
something else.
"""
located_text(@nospecialize(ex)) = uses_location(ex) ? string(ex) : expr_text(ex)

"""
    item_code(snippets, setup, body) -> String

The code that a test item runs: the texts of the snippets that it names, in
order, and its body.  The code of a snippet that does not exist is empty.
"""
item_code(snippets::AbstractDict{Symbol,String}, setup::Vector{Symbol}, body::String) =
    join(push!(String[get(snippets, s, "") for s in setup], body), '\n')

item_code(trace::Trace, r::RecordedItem) = item_code(trace.snippets, r.setup, r.body)

"""
    snippet_texts(items) -> Dict{Symbol,String}

The code of every snippet that one of `items` names (`located_text`).
A snippet that is not declared has no code: the test item that names it
fails when it runs.
"""
function snippet_texts(items::Vector{Item})
    out = Dict{Symbol,String}()
    for item in items, name in item.setup
        s = get(DECLARED_SNIPPETS, name, nothing)
        s === nothing || haskey(out, name) || (out[name] = located_text(s.code))
    end
    return out
end
