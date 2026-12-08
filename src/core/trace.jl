# A recording (`Trace`): the methods, call signatures and test items of the
# recorded run, and what each handler kept of it.  Its file is `io/trace.jl`.

"""
    RecordedMethod

A method of the package in the recorded run: its key (`method_key`), its
signature as a person is shown it (`shown_type`), the digest of its code,
where it is defined, its module (`(:Pkg, :Inner)`, `(:PkgExt,)`), the types
and functions of the package that its signature names (`type_names`),
whether it is a method of a function or type of the package
(`own_callee`), and the name of its function (`f`, `@m` of a macro;
`NO_NAME` where it is not known).
"""
struct RecordedMethod
    key::Expr
    shown::String
    digest::String
    file::String
    line::Int
    mod::ModulePath
    signature_names::Vector{QualifiedName}
    own_callee::Bool
    name::Symbol
end

# A method as it is shown by its key.
RecordedMethod(key::Expr, digest::String, file::String, line::Int, mod::ModulePath=(),
               signature_names::Vector{QualifiedName}=QualifiedName[], own_callee::Bool=false, name::Symbol=NO_NAME) =
    RecordedMethod(key, string(key), digest, file, line, mod, signature_names, own_callee, name)

method_location(m::RecordedMethod) = Location((m.file, m.line))

"""
    CodeNames

The globals that the code of a test item means, read from its syntax with
its macros expanded and its scopes resolved (`code_names`), not from its
text: a local variable is none of them, and a string is no name.

- `refs`: the globals of the package, by their names where they are
  defined.  An import is followed to its owner (`U` of `using P: T as U` is
  `P.T`); a constant that holds a type or function of the package adds it
  (`const S = P.T`), as does a type or function that a macro wrote into the
  code as a value.
- `implicit`: the names that it finds through `using`, whose meaning an
  export changes (`f` of `!f(x)` under `using P`).
- `used`: the modules of the package that the module in which it ran uses
  (`using_modules`), the only ones whose exports `implicit` may come from.
- `queries`: what it asks of the method tables or the names of modules by
  the globals that it means (`named_query`: `hasmethod` of `Base`, also by
  another name) and by `@isdefined` (`Query`).

When the code could not be read, `refs` is nothing and `queries` asks every
class of question, as code that cannot be read (`Query`): every change
counts.  `used` is known still.
"""
struct CodeNames
    refs::Union{Nothing,Vector{QualifiedName}}
    implicit::Vector{Symbol}
    used::Vector{ModulePath}
    queries::Vector{Query}
end

# What code that means nothing of the package means.
CodeNames() = CodeNames(QualifiedName[], Symbol[], ModulePath[], Query[])

# What code that could not be read means, in a module that uses `used`.
unknown_names(used::Vector{ModulePath}) =
    CodeNames(nothing, Symbol[], used, Query[Query(class, nothing) for class in instances(QueryClass)])

# Whether the code could be read.
known(n::CodeNames) = n.refs !== nothing

# Whether recorded names (nothing: of code that could not be read, which
# means every name) have one of `changed`.
means_any(names::Union{Nothing,Vector{QualifiedName}}, changed) =
    !isempty(changed) && (names === nothing || any(in(changed), names))

"""
    RecordedItem

A test item in the recorded run: its outcome, the methods and call
signatures that it used, the snippets that it names, its body (as code
without line numbers), and what its code means (`CodeNames`).  For each of
its methods, how the edges first reached it (`Reached`): from the method
`parents[k]` (0: from the code of the test item, or from what its run
dispatched), past `through[k]` nodes of the graph of edges in other modules
(specializations, not methods: two of one method count twice).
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
    names::CodeNames
end

RecordedItem(name::String, file::String, line::Int, noskip::Bool, outcome::Outcome, methods::Vector{Int},
             parents::Vector{Int}, through::Vector{Int}, signatures::Vector{Int}, setup::Vector{Symbol}, body::String) =
    RecordedItem(name, file, line, noskip, outcome, methods, parents, through, signatures, setup, body, CodeNames())

"""
    Trace

A recording: what the recording assumed (`Assumption`); the methods of the
package, the call signatures that the test items made, and the test items,
whose indices the handlers keep what they need by (`records`, in the order
of `HANDLERS`: `recorded`, of the type `record_type`); the code of the snippets; the extensions of the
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
run (`unrecorded`).
"""
function Trace(; assume=(), methods=RecordedMethod[], signatures=RecordedSignature[], snippets=Dict{Symbol,String}(),
               items=RecordedItem[], extensions=Pair{String,String}[], timing=Pair{String,Float64}[], records=())
    trace = Trace(assume, methods, signatures, snippets, items, extensions, timing, Any[])
    given = Dict{Handler,Any}(records)
    for h in HANDLERS
        push!(trace.records, haskey(given, h) ? given[h] : unrecorded(h, trace))
    end
    return trace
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
