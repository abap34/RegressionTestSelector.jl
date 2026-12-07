# The file of a recording (`TRACE_FILE`): its records, one per line, by tag.

const TRACE_VERSION = "16"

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
# An abstract lookup, in the file of what ran when the package loaded
# (`write_loaded`); the recording keeps them among the records of `Dispatch`.
const LOOKUP = "K"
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

# A recorded method as the fields of a record (`Tag.METHOD`), and back.
method_fields(m::RecordedMethod) = (field(m.key), m.digest, field(m.file), m.line, path_field(m.mod),
    names_field(m.signature_names), m.own_callee, field(String(m.name)))
read_method(f) = RecordedMethod(unfield(f[1]), String(f[2]), unfield(f[3]), parse(Int, f[4]), read_path_field(f[5]),
    read_names_field(f[6]), parse(Bool, f[7]), Symbol(unfield(f[8])))

# What the code of a test item means (`CodeNames`) as fields, and back:
# whether it could be read, its globals, its names found through `using`,
# the modules that its module used, and its questions (`query_strings`).
code_names_fields(n::CodeNames) = (known(n), names_field(something(n.refs, QualifiedName[])), list_field(n.implicit),
    list_field(list(path) for path in n.used), list_field(query_strings(n.queries)))
function read_code_names(f)
    used = ModulePath[Tuple(Symbol.(read_list(x))) for x in read_list_field(f[4])]
    refs = parse(Bool, f[1]) ? read_names_field(f[2]) : nothing
    return CodeNames(refs, Symbol.(read_list_field(f[3])), used, read_queries(read_list_field(f[5])))
end

# A recorded test item as the fields of a record (`Tag.ITEM`), and back.
function item_fields(i::RecordedItem)
    o = i.outcome
    return (field(i.name), field(i.file), i.line, i.noskip, o.passes, o.fails, o.errors, o.broken, o.seconds,
        ids(i.methods), ids(i.parents), ids(i.through), ids(i.signatures), list_field(i.setup), field(i.body),
        code_names_fields(i.names)...)
end
function read_item(f)
    outcome = Outcome(parse(Int, f[5]), parse(Int, f[6]), parse(Int, f[7]), parse(Int, f[8]), parse(Float64, f[9]))
    return RecordedItem(unfield(f[1]), unfield(f[2]), parse(Int, f[3]), parse(Bool, f[4]), outcome, read_ids(f[10]),
        read_ids(f[11]), read_ids(f[12]), read_ids(f[13]), Symbol.(read_list_field(f[14])), unfield(f[15]),
        read_code_names(f[16:20]))
end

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
        foreach(m -> write_line(io, Tag.METHOD, method_fields(m)...), t.methods)
        foreach(s -> write_line(io, Tag.SIGNATURE, signature_fields(s)...), t.signatures)
        for name in sort!(collect(keys(t.snippets)))
            write_line(io, Tag.SNIPPET, field(String(name)), field(t.snippets[name]))
        end
        foreach(i -> write_line(io, Tag.ITEM, item_fields(i)...), t.items)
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
    assume = ()
    methods, signatures, items = RecordedMethod[], RecordedSignature[], RecordedItem[]
    snippets = Dict{Symbol,String}()
    extensions, timing = Pair{String,String}[], Pair{String,Float64}[]
    tags = Dict{String,Handler}(handler_tag(h) => h for h in HANDLERS if handler_tag(h) !== nothing)
    handler_rows = Dict{Handler,Vector{Vector{String}}}()
    for (n, line) in enumerate(eachline(path))
        f = split(line, '\t')
        tag, fields = f[1], f[2:end]
        if tag == Tag.VERSION
            only(fields) == TRACE_VERSION || error("$path is a recording of version $(only(fields)), not $TRACE_VERSION")
        elseif tag == Tag.ASSUMPTIONS
            assume = parse_assumptions(only(fields))
        elseif tag == Tag.EXTENSION
            push!(extensions, unfield(fields[1]) => String(fields[2]))
        elseif tag == Tag.METHOD
            push!(methods, read_method(fields))
        elseif tag == Tag.SIGNATURE
            push!(signatures, read_signature(fields))
        elseif tag == Tag.SNIPPET
            snippets[Symbol(unfield(fields[1]))] = unfield(fields[2])
        elseif tag == Tag.ITEM
            push!(items, read_item(fields))
        elseif tag == Tag.TIMING
            push!(timing, unfield(fields[1]) => parse(Float64, fields[2]))
        elseif haskey(tags, tag)
            push!(get!(Vector{Vector{String}}, handler_rows, tags[tag]), String.(fields))
        else
            error("$path:$n: unknown record $(repr(tag))")
        end
    end
    trace = Trace(assume, methods, signatures, snippets, items, extensions, timing, Any[])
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
