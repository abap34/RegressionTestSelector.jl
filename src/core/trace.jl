const TRACE_VERSION = "10"

module Tag
const VERSION = "V"
const JULIA = "J"
const ENVIRONMENT = "E"
const DEFINITION = "D"
const BINDING = "B"
const METHOD = "M"
const LOADED = "L"
const LOADED_CALLS = "C"
const ASSUMPTIONS = "A"
const DEPENDENTS = "U"
const EXTENSION = "X"
const SIGNATURE = "S"
const SNIPPET = "N"
const ITEM = "I"
const TIMING = "T"
end

"""
    Binding

The module whose binding a name means in a module of the package
(`binding_owner`).
"""
struct Binding
    mod::String
    name::Symbol
    owner::String
end

"""
    RecordedMethod

A method of the package in the recorded run: its key (the text of its
signature), the digest of its code, where it is defined, what its code
reads besides functions (`value_refs`), its module, the types and functions
of the package that its signature names (`type_names`), the name of its
function (`@m` for a macro), and whether it is a method of a function or
type of the package (`own_callee`).
"""
struct RecordedMethod
    key::String
    digest::String
    file::String
    line::Int
    refs::Vector{String}
    # The module of the method (`Pkg.Inner`, `PkgExt`).
    mod::String
    signature_names::Vector{String}
    name::String
    own_callee::Bool
end

RecordedMethod(key::String, digest::String, file::String, line::Int, refs::Vector{String}, mod::String="",
               signature_names::Vector{String}=String[], name::String="") =
    RecordedMethod(key, digest, file, line, refs, mod, signature_names, name, false)

# Whether the function named `name` is a macro (`@m`).
is_macro(name::Symbol) = startswith(String(name), '@')
is_macro(m::RecordedMethod) = is_macro(Symbol(m.name))

"""
    RecordedItem

A test item in the recorded run: its outcome, the methods and call
signatures that it used, the snippets that it names and its body (as code
without line numbers).  For each of its methods, how the edges first
reached it (`Reached`): from the method `parents[k]` (0: from the code of
the test item, or from what its run dispatched), past `through[k]` nodes of
the graph of edges in other modules (specializations, not methods: two of
one method count twice).  `queries` is what it asks of the method tables or
the names of modules, which its dispatch does not show (`table_query`,
`CodeNames`).  `refs` and `implicit` are what its code and the code of
its snippets mean (`CodeNames`).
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
    queries::Vector{String}
    refs::Vector{String}
    implicit::Vector{String}
end

# A test item that asks nothing of the method tables and whose code names nothing.
RecordedItem(name, file, line, noskip, outcome, methods, parents, through, signatures, setup, body, queries=String[]) =
    RecordedItem(name, file, line, noskip, outcome, methods, parents, through, signatures, setup, body, queries,
        String[], String[])

"""
    Trace

A recording: the environment (`Dependency`), the definitions and methods of
the package, and every test item with what it used.
"""
struct Trace
    julia::String
    environment::Vector{Dependency}
    definitions::Vector{Definition}
    bindings::Vector{Binding}
    methods::Vector{RecordedMethod}
    # What the code that ran when the package loaded may have run
    # (`LoadedCode`): methods, and call signatures, by id.
    loaded::Vector{Int}
    loaded_calls::Vector{Int}
    signatures::Vector{RecordedSignature}
    snippets::Dict{Symbol,String}
    items::Vector{RecordedItem}
    # Seconds of the phases of the recording beyond the test items.
    timing::Vector{Pair{String,Float64}}
    # What the recording assumed (`Assumption`).
    assume::Tuple{Vararg{Assumption}}
    # The packages that depend on the package and that the tests loaded (`dependents`).
    dependents::Vector{String}
    # The extensions of the package, each with a digest of its files (`extension_digests`).
    extensions::Vector{Pair{String,String}}
end

field(s::AbstractString) = replace(s, '\\' => "\\\\", '\t' => "\\t", '\n' => "\\n")
unfield(s::AbstractString) = replace(s, "\\n" => '\n', "\\t" => '\t', "\\\\" => '\\')

ids(v::Vector{Int}) = join(v, ' ')
read_ids(s::AbstractString) = isempty(s) ? Int[] : parse.(Int, split(s, ' '))

list(v) = join((replace(string(x), '\\' => "\\\\", ' ' => "\\s") for x in v), ' ')
read_list(s::AbstractString) = isempty(s) ? String[] : [replace(x, "\\s" => ' ', "\\\\" => '\\') for x in split(s, ' ')]

# A call signature as the fields of a record (`Tag.SIGNATURE`), and back.
signature_fields(s::RecordedSignature) = (Int(s.kind), field(s.callee), field(s.text), field(list(s.names)))
read_signature(f) = RecordedSignature(CalleeKind(parse(Int, f[2])), unfield(f[3]), unfield(f[4]), read_list(unfield(f[5])))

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
        write_line(io, Tag.JULIA, field(t.julia))
        write_line(io, Tag.ASSUMPTIONS, assumptions_text(t.assume))
        write_line(io, Tag.DEPENDENTS, field(list(t.dependents)))
        foreach(((name, d),) -> write_line(io, Tag.EXTENSION, field(name), d), t.extensions)
        foreach(d -> write_line(io, Tag.ENVIRONMENT, environment_fields(d)...), t.environment)
        for d in t.definitions
            write_line(io, Tag.DEFINITION, Int(d.kind), field(d.file), field(d.mod), field(String(d.name)),
                field(list(d.qualified)), field(d.text))
        end
        foreach(b -> write_line(io, Tag.BINDING, field(b.mod), field(String(b.name)), field(b.owner)), t.bindings)
        for m in t.methods
            write_line(io, Tag.METHOD, field(m.key), m.digest, field(m.file), m.line, field(list(m.refs)), field(m.mod),
                field(list(m.signature_names)), field(m.name), m.own_callee)
        end
        write_line(io, Tag.LOADED, ids(t.loaded))
        write_line(io, Tag.LOADED_CALLS, ids(t.loaded_calls))
        foreach(s -> write_line(io, Tag.SIGNATURE, signature_fields(s)...), t.signatures)
        for name in sort!(collect(keys(t.snippets)))
            write_line(io, Tag.SNIPPET, field(String(name)), field(t.snippets[name]))
        end
        for i in t.items
            o = i.outcome
            write_line(io, Tag.ITEM, field(i.name), field(i.file), i.line, i.noskip, o.passes, o.fails, o.errors,
                o.broken, o.seconds, ids(i.methods), ids(i.signatures), field(list(i.setup)), field(i.body),
                ids(i.parents), ids(i.through), field(list(i.queries)), field(list(i.refs)), field(list(i.implicit)))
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
    julia = ""
    assume = ()
    users = String[]
    extensions = Pair{String,String}[]
    environment, definitions, bindings = Dependency[], Definition[], Binding[]
    methods, loaded, loaded_calls, signatures = RecordedMethod[], Int[], Int[], RecordedSignature[]
    snippets, items, timing = Dict{Symbol,String}(), RecordedItem[], Pair{String,Float64}[]
    for (n, line) in enumerate(eachline(path))
        f = split(line, '\t')
        tag = f[1]
        if tag == Tag.VERSION
            f[2] == TRACE_VERSION || error("$path is a recording of version $(f[2]), not $TRACE_VERSION")
        elseif tag == Tag.JULIA
            julia = unfield(f[2])
        elseif tag == Tag.ASSUMPTIONS
            assume = parse_assumptions(f[2])
        elseif tag == Tag.DEPENDENTS
            append!(users, read_list(unfield(f[2])))
        elseif tag == Tag.EXTENSION
            push!(extensions, unfield(f[2]) => String(f[3]))
        elseif tag == Tag.ENVIRONMENT
            push!(environment, read_dependency(f))
        elseif tag == Tag.DEFINITION
            push!(definitions, Definition(DefinitionKind(parse(Int, f[2])), unfield(f[3]), unfield(f[4]),
                Symbol(unfield(f[5])), unfield(f[7]), read_list(unfield(f[6]))))
        elseif tag == Tag.BINDING
            push!(bindings, Binding(unfield(f[2]), Symbol(unfield(f[3])), unfield(f[4])))
        elseif tag == Tag.METHOD
            push!(methods, RecordedMethod(unfield(f[2]), f[3], unfield(f[4]), parse(Int, f[5]), read_list(unfield(f[6])),
                unfield(f[7]), read_list(unfield(f[8])), unfield(f[9]), parse(Bool, f[10])))
        elseif tag == Tag.LOADED
            append!(loaded, read_ids(f[2]))
        elseif tag == Tag.LOADED_CALLS
            append!(loaded_calls, read_ids(f[2]))
        elseif tag == Tag.SIGNATURE
            push!(signatures, read_signature(f))
        elseif tag == Tag.SNIPPET
            snippets[Symbol(unfield(f[2]))] = unfield(f[3])
        elseif tag == Tag.ITEM
            outcome = Outcome(parse(Int, f[6]), parse(Int, f[7]), parse(Int, f[8]), parse(Int, f[9]), parse(Float64, f[10]))
            push!(items, RecordedItem(unfield(f[2]), unfield(f[3]), parse(Int, f[4]), parse(Bool, f[5]), outcome,
                read_ids(f[11]), read_ids(f[15]), read_ids(f[16]), read_ids(f[12]), Symbol.(read_list(unfield(f[13]))),
                unfield(f[14]), read_list(unfield(f[17])), read_list(unfield(f[18])), read_list(unfield(f[19]))))
        elseif tag == Tag.TIMING
            push!(timing, unfield(f[2]) => parse(Float64, f[3]))
        else
            error("$path:$n: unknown record $(repr(tag))")
        end
    end
    return Trace(julia, environment, definitions, bindings, methods, loaded, loaded_calls, signatures, snippets, items,
        timing, assume, users, extensions)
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
        f[1] in (Tag.VERSION, Tag.JULIA) || break
    end
    return ()
end

# ------------------------------------------------------------ the environment

julia_version() = string(VERSION, " ", Base.GIT_VERSION_INFO.commit_short)

# A package of the environment, as a recording writes it (`Tag.ENVIRONMENT`):
# its name, its UUID (`NO_UUID` when it has none), its version, its code, and
# what loaded it.
const NO_UUID = "-"

environment_fields(d::Dependency) = (field(d.id.name), d.id.uuid === nothing ? NO_UUID : string(d.id.uuid),
    field(d.version), field(d.code), LOADED_BY_VALUES[d.loaded_by])

function read_dependency(f)
    uuid = f[3] == NO_UUID ? nothing : Base.UUID(f[3])
    loaded_by = enum_of(LOADED_BY_VALUES, f[6])
    loaded_by === nothing && error("unknown loader of a package: $(repr(f[6]))")
    return Dependency(Base.PkgId(uuid, unfield(f[2])), unfield(f[4]), unfield(f[5]), loaded_by)
end

# ------------------------------------------------------------------- bindings

"""
    bindings(t, names) -> Vector{Binding}

The module that each of `names` means in each module of the package, where
it means something.
"""
function bindings(t::Target, names)
    out = Binding[]
    for mod in own_modules(t), name in sort!(collect(names))
        owner = binding_owner(GlobalRef(mod, name))
        owner == UNDEFINED_BINDING || push!(out, Binding(string(mod), name, owner))
    end
    return out
end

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
