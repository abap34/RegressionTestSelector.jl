# The file of a recording (`TRACE_FILE`): its records, one per line, by tag.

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
