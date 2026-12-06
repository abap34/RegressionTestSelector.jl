"""
    Definitions

The definitions of the package that are not methods: types and constants.
A changed type or constant reaches the methods that read it, the call
signatures that name it, and the code of the test items that means it
(`Touched`); one whose effect cannot be followed so runs every test item.
"""
struct Definitions <: Handler end

"""
    DefinitionsRecord

The definitions of the package that are not methods, read from its source
files (`Definition`), what the code of each recorded method reads besides
functions (`value_refs`), and what the code of each recorded test item
means of the package (`CodeNames`), by index: nothing where the code could
not be read.
"""
struct DefinitionsRecord
    definitions::Vector{Definition}
    method_refs::Vector{Union{Nothing,Vector{QualifiedName}}}
    item_refs::Vector{Union{Nothing,Vector{QualifiedName}}}
end

record(::Definitions, run) =
    DefinitionsRecord(run.definitions, Union{Nothing,Vector{QualifiedName}}[value_refs(run.target, m) for m in run.methods],
        Union{Nothing,Vector{QualifiedName}}[n.refs for n in run.meanings])

# The definitions that are not methods of the recording `trace`.
recorded_definitions(trace::Trace) = (recorded(trace, Definitions())::DefinitionsRecord).definitions

# What an `other` definition is compared by: its file and its code.
other_key(d::Definition) = (d.file, d.text)
other_keys(definitions::Vector{Definition}) = [other_key(d) for d in definitions if d.kind == OTHER_KIND]

# An `other` definition for a person.
other_text(d::Definition) = string(d.file, ": ", d.text)

# ------------------------------------------------------------------ the types

# Every type that a module of the package defines, by the name it binds.
function own_types(t::Target)
    out = DataType[]
    for mod in own_modules(t), name in Base.names(mod; all=true)
        (isdefinedglobal(mod, name) && isconst(mod, name)) || continue
        T = Base.unwrap_unionall(getglobal(mod, name))
        T isa DataType && T.name.module === mod && T.name.name === name && push!(out, T)
    end
    return out
end

"""
    with_type_names(t, definitions) -> Vector{Definition}

`definitions` with the types that each type definition names here: the
types of the package with that name, in a module whose path ends with the
path of the definition's module (`Scope`).  That is its full path when the
module is known; else the modules that hold the definition inside its file,
and `T` at the top of such a file is every type named `T`.
"""
function with_type_names(t::Target, definitions::Vector{Definition})
    by_name = Dict{Symbol,Vector{QualifiedName}}()
    foreach(T -> push!(get!(Vector{QualifiedName}, by_name, T.name.name), QualifiedName(T)), own_types(t))
    named(d::Definition) = filter(q -> is_named(q, d), get(by_name, d.name, QualifiedName[]))
    return Definition[d.kind == TYPE_KIND ? Definition(d.kind, d.file, d.mod, d.name, d.text, named(d), d.uses) : d
                      for d in definitions]
end

# Whether the type `q` can be the one that `d` defines: its name, in a module
# whose path ends with the path of the module of `d`.
function is_named(q::QualifiedName, d::Definition)
    n = length(d.mod)
    return q.name === d.name && length(q.path) >= n && q.path[(end - n + 1):end] == d.mod
end

# What `ex` (`Name` or `Module.Name`) means in `mod`, or nothing.
function resolved(mod::Module, @nospecialize(ex))
    if ex isa Symbol
        return isdefinedglobal(mod, ex) ? getglobal(mod, ex) : nothing
    elseif Meta.isexpr(ex, :., 2) && ex.args[2] isa QuoteNode
        owner = resolved(mod, ex.args[1])
        name = ex.args[2].value
        return owner isa Module && name isa Symbol && isdefinedglobal(owner, name) ? getglobal(owner, name) : nothing
    end
    return nothing
end

# The type definition in the text of a definition, or nothing.
parsed_type(text::String) = type_definition(parsed_text(text))

# The names, in the modules of the package, of the type that `ex` names.
function type_names_of(t::Target, @nospecialize(ex))
    out = QualifiedName[]
    ex === nothing && return out
    for mod in own_modules(t)
        T = Base.unwrap_unionall(resolved(mod, ex))
        T isa DataType && T !== Any && push!(out, QualifiedName(T))
    end
    return out
end

supertype_of(text::String) = (def = parsed_type(text); def === nothing ? nothing : declared_supertype(def))

# The supertypes that a type leaves and joins when its definition `before`
# becomes `after`, by their names without parameters: their subtypes differ
# now.  `Parent{Int64}` and `Parent{Float64}` are different supertypes.
function moved_supertypes(t::Target, before::String, after::String)
    old, new = supertype_of(before), supertype_of(after)
    old == new && return QualifiedName[]
    return union(type_names_of(t, unparameterized(old)), type_names_of(t, unparameterized(new)))
end

"""
    TypeChanges

The type definitions of the package that changed or are gone (`changed`) and
that were added (`added`), and what they can reach (`names`): the changed
types; their subtypes; the types whose fields hold them; the bindings whose
value is one of them, or holds one; the constants that top-level code
computes from one of these names, and from those constants in turn; the
supertypes that a changed type leaves or joins (with their parameters:
`Parent{Int64}` to `Parent{Float64}` moves), and that an added type joins.
`reason` is set when a change cannot be followed that way, and every test
item runs.
"""
struct TypeChanges
    changed::Vector{Definition}
    added::Vector{Definition}
    names::Set{QualifiedName}
    reason::Union{Nothing,String}
end

TypeChanges() = TypeChanges(Definition[], Definition[], Set{QualifiedName}(), nothing)

Base.isempty(c::TypeChanges) = isempty(c.changed) && isempty(c.added)

# A type definition for a person.
type_definition_text(d::Definition) = string(d.file, ": ", d.name)

# The order in which type definitions are listed.
type_order(d::Definition) = (d.file, d.name)

type_key(d::Definition) = (d.file, d.mod, d.name)

"""
    type_changes(trace, t, now) -> TypeChanges

What the type definitions `now` (with their names here) change from the
recording.
"""
function type_changes(trace::Trace, t::Target, now::Vector{Definition})
    before = Dict(type_key(d) => d for d in recorded_definitions(trace) if d.kind == TYPE_KIND)
    after = Dict(type_key(d) => d for d in now if d.kind == TYPE_KIND)
    changed, added = Definition[], Definition[]
    types = Set{QualifiedName}()        # the changed types
    supertypes = Set{QualifiedName}()   # the types whose subtypes changed
    for (key, d) in before
        a = get(after, key, nothing)
        a !== nothing && a.text == d.text && continue
        push!(changed, d)
        known = a === nothing ? d.qualified : union(d.qualified, a.qualified)
        isempty(known) && return TypeChanges(changed, added, types, "a changed type that names no type here: $(type_definition_text(d))")
        union!(types, known)
        a === nothing || union!(supertypes, moved_supertypes(t, d.text, a.text))
    end
    for (key, a) in after
        haskey(before, key) && continue
        push!(added, a)
        union!(supertypes, type_names_of(t, unparameterized(supertype_of(a.text))))
    end
    isempty(changed) && isempty(added) && return TypeChanges()
    sort!(changed; by=type_order)
    sort!(added; by=type_order)
    names = union(reached_names(t, types), supertypes)
    reason = computed_constants!(names, t, now)
    return TypeChanges(changed, added, names, reason)
end

subtype_of_any(T::DataType, names::Base.IdSet{Core.TypeName})::Bool = any(S -> T.name.wrapper <: S.wrapper, names)

# Whether the fields of the concrete struct `T` can hold one of the types named `names`.
function holds_any(T::DataType, names::Base.IdSet{Core.TypeName})
    (isstructtype(T) && !isabstracttype(T)) || return false
    for F in fieldtypes(T)
        mentions(F, names) && return true
    end
    return false
end

# The changed `types`, the types they reach (subtypes, types whose fields
# hold them) and the bindings whose value is one of them or holds one.
function reached_names(t::Target, types::Set{QualifiedName})
    own = own_types(t)
    seeds = Base.IdSet{Core.TypeName}(T.name for T in own if QualifiedName(T) in types)
    grew = true
    while grew
        grew = false
        for T in own
            T.name in seeds && continue
            if subtype_of_any(T, seeds) || holds_any(T, seeds)
                push!(seeds, T.name)
                grew = true
            end
        end
    end
    names = copy(types)
    foreach(T -> T.name in seeds && push!(names, QualifiedName(T)), own)
    for mod in own_modules(t), name in Base.names(mod; all=true)
        (isdefinedglobal(mod, name) && !made_up(name)) || continue
        v = getglobal(mod, name)
        (v isa Function || v isa Module) && continue
        mentions(v isa Type ? v : typeof(v), seeds) && push!(names, QualifiedName(mod, name))
    end
    return names
end

# Adds the constants that top-level code computes from one of `names`, and
# from those constants in turn, until no constant is added: `const C =
# sizeof(T)` and `const D = C` both change with `T`.  Code reads a name when
# the name is among the names that it uses (`Definition`), without its
# module: `M.T` uses `T`.  A reason when such code is not a constant, else
# nothing.
function computed_constants!(names::Set{QualifiedName}, t::Target, now::Vector{Definition})
    pending = collect(names)          # the names whose readers are not followed yet
    followed = falses(length(now))    # the definitions already followed
    while !isempty(pending)
        wanted = Set{Symbol}(n.name for n in pending)
        empty!(pending)
        for (i, d) in enumerate(now)
            (d.kind == OTHER_KIND && !followed[i] && any(in(wanted), d.uses)) || continue
            followed[i] = true
            constant = defined_constant(parsed_text(d.text))
            constant === nothing && return "top-level code that names a changed type or constant: $(d.file): $(d.text)"
            for mod in own_modules(t)
                name = QualifiedName(mod, constant)
                if isdefinedglobal(mod, constant) && !(name in names)
                    push!(names, name)
                    push!(pending, name)
                end
            end
        end
    end
    return nothing
end

"""
    constant_changes(trace, t, now) -> Union{Set{QualifiedName},String}

The constants whose definitions changed since the recording (`const X =
...`: another value, added or gone), with the constants that top-level code
computes from them (`computed_constants!`).
A reason instead, when every test item runs: a changed definition that is
not a method is not one of a constant; a macro of the package reads one of
the constants (what it wrote into code when the package loaded is not
followed); a type definition names one.  Otherwise a test item depends on a
changed constant through the methods that read it (`refs`, also of a
generator) and through its own code, as on a changed type (`touched`).
"""
function constant_changes(trace::Trace, t::Target, now::Vector{Definition})
    before, after = other_keys(recorded_definitions(trace)), other_keys(now)
    before == after && return Set{QualifiedName}()
    sort(before) == sort(after) && return "the definitions that are not methods moved"
    changed = [[d for d in recorded_definitions(trace) if d.kind == OTHER_KIND && !(other_key(d) in after)];
               [d for d in now if d.kind == OTHER_KIND && !(other_key(d) in before) && !includes_new_file(t, trace, d)]]
    names = Set{QualifiedName}()
    for d in changed
        constant = defined_constant(parsed_text(d.text))
        constant === nothing && return "a definition that is not a method changed: $(other_text(d))"
        candidates = QualifiedName[QualifiedName(mod, constant) for mod in own_modules(t) if isdefinedglobal(mod, constant)]
        isempty(d.mod) || push!(candidates, QualifiedName(d.mod, constant))
        # A file that the package includes while it runs defines it, in no module seen here.
        isempty(candidates) && return "a changed constant that no module of the package defines now: $(other_text(d))"
        union!(names, candidates)
    end
    reason = computed_constants!(names, t, now)
    reason === nothing || return reason
    refs = (recorded(trace, Definitions())::DefinitionsRecord).method_refs
    for (id, m) in enumerate(trace.methods)
        is_macro(trace, id) && any(in(names), refs[id]) && return "a macro of the package reads a changed constant: $(m.key)"
    end
    # A type definition names it without its module (`NTuple{N,Int}`), in its syntax.
    wanted = Set{Symbol}(n.name for n in names)
    for d in now
        d.kind == TYPE_KIND || continue
        ex = parsed_text(d.text)
        (ex === nothing || any(in(wanted), all_symbols(ex))) &&
            return "a type definition names a changed constant: $(d.file): $(d.name)"
    end
    return names
end

# Whether `d` is `include("file.jl")` of a file of the package that exists
# and that the recording has no definition of: an `include` that was added
# runs a new file, whose definitions are collected with the others and
# compared as theirs (`source_files`).  A file that the recording has
# definitions of was there, also not included (its definitions are collected
# all the same): including it now runs them.  An `include` that is gone is a
# change of what runs, as any other.
function includes_new_file(t::Target, trace::Trace, d::Definition)
    ex = parsed_text(d.text)
    is_literal_include(ex) || return false
    file = normpath(joinpath(dirname(d.file), ex.args[2]))
    isfile(joinpath(t.dir, file)) || return false
    return !any(r -> r.file == file, recorded_definitions(trace))
end

# `X` of `const X = ...` or `const X::T = ...`, or nothing.
function defined_constant(@nospecialize(ex))
    (Meta.isexpr(ex, :const, 1) && Meta.isexpr(ex.args[1], :(=), 2)) || return nothing
    lhs = ex.args[1].args[1]
    Meta.isexpr(lhs, :(::), 2) && (lhs = lhs.args[1])
    return lhs isa Symbol ? lhs : nothing
end

"""
    Touched

What a change of the package's types touches in the recording: the methods
that read a changed type or name one in their signature, the call
signatures that name one, and the changed names, which the code of a test
item may mean (`CodeNames`).
"""
struct Touched
    methods::Set{Int}
    signatures::Set{Int}
    names::Set{QualifiedName}
end

Touched() = Touched(Set{Int}(), Set{Int}(), Set{QualifiedName}())

function touched(trace::Trace, names::Set{QualifiedName})
    isempty(names) && return Touched()
    refs = (recorded(trace, Definitions())::DefinitionsRecord).method_refs
    methods = Set{Int}(id for (id, m) in enumerate(trace.methods)
                       if means_any(refs[id], names) || means_any(m.signature_names, names))
    signatures = Set{Int}(id for (id, s) in enumerate(trace.signatures) if means_any(s.names, names))
    return Touched(methods, signatures, names)
end

# -------------------------------------------------------------------- the changes

"""
    DefinitionChanges

The changed types (`TypeChanges`), the changed constants, and what they
touch in the recording (`Touched`).
"""
struct DefinitionChanges
    types::TypeChanges
    constants::Set{QualifiedName}
    touched::Touched
end

function change(::Definitions, ctx::Comparison)
    types = type_changes(ctx.trace, ctx.t, ctx.now)
    types.reason === nothing || return RunAll(types.reason)
    constants = constant_changes(ctx.trace, ctx.t, ctx.now)
    constants isa String && return RunAll(constants)
    # A changed constant reaches the test items as a changed type does.
    touch = touched(ctx.trace, union(types.names, constants))
    return DefinitionChanges(types, constants, touch)
end

function reason(::Definitions, c::DefinitionChanges, trace::Trace, k::Int)
    r = trace.items[k]
    i = findfirst(in(c.touched.methods), r.methods)
    i === nothing || return string("uses a method that reads a changed type or constant: ",
        call_text(trace.methods[r.methods[i]].key))
    any(in(c.touched.signatures), r.signatures) && return "its calls involve a changed type"
    refs = (recorded(trace, Definitions())::DefinitionsRecord).item_refs[k]
    means_any(refs, c.touched.names) && return "its code names a name that a changed type or constant reaches"
    return nothing
end

function shown(::Definitions, c::DefinitionChanges, ::Trace)
    types = ShownRow[[row(type_definition_text(d), "changed") for d in c.types.changed]; [row(type_definition_text(d), "added") for d in c.types.added]]
    isempty(c.types) || push!(types, row(string("which reach ", join(name_text.(sorted_names(c.types.names)), ", "))))
    return [Shown("types", types),
        Shown("readers", ShownRow[], [id => "reads a changed type or names one" for id in sort!(collect(c.touched.methods))],
            Pair{Int,String}[]),
        Shown("calls", ShownRow[], Pair{Int,String}[],
            [id => "names a changed type" for id in sort!(collect(c.touched.signatures))])]
end

function item_rows(::Definitions, c::DefinitionChanges, trace::Trace, k::Int)
    refs = (recorded(trace, Definitions())::DefinitionsRecord).item_refs[k]
    found = QualifiedName[n for n in something(refs, QualifiedName[]) if n in c.touched.names]
    return isempty(found) ? ShownRow[] : [row(string("names ", join(name_text.(found), ", ")), "which a changed type reaches")]
end

# ------------------------------------------------------------------- the rows

const DEFINITIONS_TAG = "D"
const DEFINITION_ROW = "definition"
const METHOD_REFS_ROW = "method"
const ITEM_REFS_ROW = "item"
# The code of a method or test item that could not be read.
const UNREAD_METHOD_ROW = "unread method"
const UNREAD_ITEM_ROW = "unread item"

handler_tag(::Definitions) = DEFINITIONS_TAG

# The rows of what code reads, by index: `row` where it reads something, `unread` where it could not be read.
function refs_rows(refs::Vector{Union{Nothing,Vector{QualifiedName}}}, row::String, unread::String)
    out = Vector{String}[]
    for (id, r) in enumerate(refs)
        r === nothing ? push!(out, [unread, string(id)]) : isempty(r) || push!(out, [row, string(id), names_field(r)])
    end
    return out
end

function rows(::Definitions, d::DefinitionsRecord)
    out = Vector{String}[[DEFINITION_ROW, string(Int(x.kind)), field(x.file), path_field(x.mod), field(String(x.name)),
                          names_field(x.qualified), field(x.text)] for x in d.definitions]
    append!(out, refs_rows(d.method_refs, METHOD_REFS_ROW, UNREAD_METHOD_ROW))
    append!(out, refs_rows(d.item_refs, ITEM_REFS_ROW, UNREAD_ITEM_ROW))
    return out
end

function from_rows(::Definitions, rows::Vector{Vector{String}}, trace)
    d = DefinitionsRecord(Definition[], Union{Nothing,Vector{QualifiedName}}[QualifiedName[] for _ in trace.methods],
        Union{Nothing,Vector{QualifiedName}}[QualifiedName[] for _ in trace.items])
    for f in rows
        if f[1] == DEFINITION_ROW
            push!(d.definitions, Definition(DefinitionKind(parse(Int, f[2])), unfield(f[3]), read_path_field(f[4]),
                Symbol(unfield(f[5])), unfield(f[7]), read_names_field(f[6])))
        elseif f[1] == METHOD_REFS_ROW
            d.method_refs[parse(Int, f[2])] = read_names_field(f[3])
        elseif f[1] == ITEM_REFS_ROW
            d.item_refs[parse(Int, f[2])] = read_names_field(f[3])
        elseif f[1] == UNREAD_METHOD_ROW
            d.method_refs[parse(Int, f[2])] = nothing
        elseif f[1] == UNREAD_ITEM_ROW
            d.item_refs[parse(Int, f[2])] = nothing
        end
    end
    return d
end

# --------------------------------------------------------------- value refs

# Names that lowering made up (`#f#12`) change from run to run.
made_up(name::Symbol) = startswith(String(name), '#')

function value_refs!(out::Set{QualifiedName}, t::Target, @nospecialize(x))
    if x isa GlobalRef
        own_module(t, x.mod) && !made_up(x.name) || return out
        defined = isdefinedglobal(x.mod, x.name)
        (defined && getglobal(x.mod, x.name) isa Function) || push!(out, QualifiedName(x))
    elseif x isa Type
        own_type_names!(out, t, x)
    elseif x isa QuoteNode
        value_refs!(out, t, x.value)
    elseif x isa Expr
        foreach(a -> value_refs!(out, t, a), x.args)
    elseif x isa Core.SimpleVector || x isa Array
        for i in eachindex(x)
            isassigned(x, i) && value_refs!(out, t, x[i])
        end
    end
    return out
end

# The names of the package's types that `T` is made of.
function own_type_names!(out::Set{QualifiedName}, t::Target, @nospecialize(T))
    any_datatype(T) do D
        own_module(t, D.name.module) && !made_up(D.name.name) && push!(out, QualifiedName(D))
        foreach(p -> own_type_names!(out, t, p), D.parameters)
        false
    end
    return out
end

"""
    value_refs(t, m) -> Union{Nothing,Vector{QualifiedName}}

What the code of `m` reads of the package other than its functions: the
bindings that hold a type or another value, and the types that the code
holds.  A change of a type of the package can change `m` through them
(`Definitions`).  Nothing when the code cannot be read: then every change of
a type is taken to change the method.
"""
function value_refs(t::Target, m::Method)
    out = Set{QualifiedName}()
    try
        for cm in code_methods(m)
            isdefined(cm, :source) || continue
            value_refs!(out, t, Base.uncompressed_ir(cm).code)
        end
    catch err
        rethrow_interrupt(err)
        return nothing
    end
    return sorted_names(out)
end
