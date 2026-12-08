# A generic function is called through its singleton type, and a constructor
# through the type of a type.  Neither intersects anything else of its kind
# but itself, which tells most signatures apart without subtyping.
@enum CalleeKind FUNCTION = 1 CONSTRUCTOR = 2 OTHER_CALLEE = 3

# What a signature calls: its first parameter.
function callee_type(@nospecialize(sig))
    t = Base.unwrap_unionall(sig)
    (t isa DataType && t.name === Tuple.name && !isempty(t.parameters)) || return Any
    return t.parameters[1]
end

function callee_kind(@nospecialize(callee))
    callee isa DataType && callee <: Function && Base.issingletontype(callee) && return FUNCTION
    callee isa Type && callee <: Type && return CONSTRUCTOR
    return OTHER_CALLEE
end

"""
    own_callee(t, sig) -> Bool

Whether what `sig` calls is a function or type of the package: `f` of
`typeof(f)`, `T` of `Type{T}`, or a type `T` whose values are called.
"""
function own_callee(t::Target, @nospecialize(sig))
    callee = callee_type(sig)
    kind = callee_kind(callee)
    kind == FUNCTION && return own_module(t, parentmodule(callee.instance))
    body = Base.unwrap_unionall(callee)
    if kind == CONSTRUCTOR
        # The type `T` of `Type{T}` (`inner_types`).
        inner = body isa DataType ? collect(Any, body.parameters) : inner_types(body)
        isempty(inner) && return false
        body = Base.unwrap_unionall(first(inner))
    end
    return body isa DataType && own_module(t, body.name.module)
end

# The callee of a signature as a type of its own, with the variables of the
# signature that it names: `Type{T} where T<:Number` of the constructor
# `(::Type{T})(x) where T<:Number`.
whole_callee(@nospecialize(sig)) = Base.rewrap_unionall(callee_type(sig), sig)

"""
    leaf_callee(callee) -> Bool

Whether no type but `callee` itself and `Union{}` is below it: a concrete
type (`typeof(ndims)`), or the type of one type (`Type{Int}`).  A method
meets a lookup of a leaf callee only when the callee of the method is above
it.
"""
leaf_callee(@nospecialize(c)) = isconcretetype(c) || (Base.isType(c) && !Base.has_free_typevars(c))

"""
    extended_callees(t, own) -> Vector{Any}

The callees of the methods `own` of the package that a call reaches without
a type or function of the package, of a package that it depends on
directly, or of the tests (`always_involved`): the functions of other
modules that the package extends (`typeof(Base.size)` of `Base.size(b::Box)`),
each once.
"""
function extended_callees(t::Target, own::Vector{Method})
    callees = Any[]
    for m in own
        c = whole_callee(m.sig)
        always_involved(t, c) || c in callees || push!(callees, c)
    end
    return callees
end

"""
    lookup_kept(extended, callee) -> Bool

Whether a recording keeps an abstract lookup of `callee` that does not
involve the package (`note_lookup!`), given the callees that the package
extends (`extended_callees`).  A method that is added later meets the lookup
only if its own callee meets `callee`.  A lookup of a leaf callee
(`leaf_callee`) is kept when the package extends the callee: a method that
is added to a callee that the package did not extend may meet a lookup that
was not kept, and runs every test item (`lookups_kept`).  Any other lookup
is kept.
"""
lookup_kept(extended::Vector{Any}, @nospecialize(callee)) = !leaf_callee(callee) || any(e -> callee <: e, extended)

"""
    RecordedSignature

The text of a recorded call signature, with what it calls, and the types
and functions of the package that it names (`type_names`).
"""
struct RecordedSignature
    kind::CalleeKind
    callee::String
    text::String
    names::Vector{QualifiedName}
end

RecordedSignature(kind::CalleeKind, callee::String, text::String) = RecordedSignature(kind, callee, text, QualifiedName[])

RecordedSignature(names::Names, @nospecialize(sig)) =
    RecordedSignature(callee_kind(callee_type(sig)), part_text(names, callee_type(sig)), signature_text(names, sig),
        type_names(names.target, sig))

# ---------------------------------------------------------------- reading types

# Where the text of a type (`type_text`) is built back into a type: every
# loaded module is visible by name, and the stable names of the functions
# that lowering generated are their names here.  What was read is kept: the
# same text is asked about for every method that was added.
struct TypeReader
    scope::Module
    generated::Dict{Symbol,Symbol}   # stable name of a generated function => its name here
    read::Dict{String,Any}
    callees::Dict{Tuple{String,String},Bool}
    # How many parts the reader took to be any type (`NotBuilt`), so far.
    widened::Base.RefValue{Int}
end

function TypeReader(names::Names)
    scope = Module(:RecordedTypes)
    for mod in Base.loaded_modules_array()
        name = nameof(mod)
        isdefined(scope, name) || Core.eval(scope, Expr(:const, Expr(:(=), name, mod)))
    end
    generated = Dict{Symbol,Symbol}(Symbol(stable) => name for (name, stable) in names.stable)
    return TypeReader(scope, generated, Dict{String,Any}(), Dict{Tuple{String,String},Bool}(), Ref(0))
end

# The text of a type is made of the expressions that `type_expr` writes; the
# type is built from them directly, never evaluated.  `NotBuilt()` when the
# expression has another form or names something that does not exist here
# (a type of the test code, a value that `type_expr` wrote by its `show`).
# A part of a type that cannot be built is any type (`built_curly`,
# `built_variable`): what is built is then a supertype of the type that the
# text names.  A widened part stays a supertype only where a supertype of
# the part makes a supertype of the whole: a parameter of `Tuple`, `Union`
# and `Vararg`, an upper bound.  Elsewhere a parameter becomes a variable
# bounded above by it, and a lower bound is left out.
struct NotBuilt end

# The parameters of these types are covariant.
const COVARIANT_HEADS = (Tuple, Union, Vararg)

# `built`, and whether it took a part to be any type.
function built_widened(reader::TypeReader, @nospecialize(ex), variables::Vector{Pair{Symbol,TypeVar}})
    before = reader.widened[]
    value = built(reader, ex, variables)
    return value, reader.widened[] > before
end

# A part that is taken to be any type.
function any_part(reader::TypeReader, lower=Union{}, upper=Any)
    reader.widened[] += 1
    return TypeVar(:_, lower, upper)
end

function built(reader::TypeReader, @nospecialize(ex), variables::Vector{Pair{Symbol,TypeVar}})
    if ex isa Symbol
        for (name, variable) in Iterators.reverse(variables)
            name === ex && return variable
        end
        return isdefined(reader.scope, ex) ? getglobal(reader.scope, ex) : NotBuilt()
    elseif ex isa QuoteNode
        return ex.value
    elseif !(ex isa Expr)
        return ex                # a number, a character
    elseif ex.head === :. && length(ex.args) == 2 && ex.args[2] isa QuoteNode
        owner = built(reader, ex.args[1], variables)
        name = ex.args[2].value
        name isa Symbol || return NotBuilt()
        name = get(reader.generated, name, name)
        return owner isa Module && isdefined(owner, name) ? getglobal(owner, name) : NotBuilt()
    elseif ex.head === :curly
        return built_curly(reader, ex, variables)
    elseif ex.head === :tuple
        parts = Any[built(reader, a, variables) for a in ex.args]
        return any(p -> p isa NotBuilt, parts) ? NotBuilt() : (parts...,)
    elseif ex.head === :call && length(ex.args) == 2
        callee = ex.args[1] === :typeof ? typeof : built(reader, ex.args[1], variables)
        value = built(reader, ex.args[2], variables)
        value isa NotBuilt && return value
        # `type_expr` writes `typeof(f)` only for a function `f`: a name that
        # is another value here (a type) does not name the type of `f`.
        callee === typeof && return value isa Function ? typeof(value) : NotBuilt()
        # A number of a type that a literal does not tell (`Core.Int32(1)`).
        callee isa DataType && callee <: Number && isprimitivetype(callee) && value isa Number && return callee(value)
        return NotBuilt()
    elseif ex.head === :where && length(ex.args) >= 2
        return built_where(reader, ex, variables)
    end
    return NotBuilt()
end

# `T{A, B}`, where a parameter may be `<:U` or `>:L`: a variable of its own,
# bound around the type.  A parameter that cannot be built is any type: `Any`
# in a type that is covariant in it, else a variable of its own without
# bounds; but the number of a `Vararg` is left out.  A widened parameter of a
# type that is not covariant in it is a variable bounded above by it
# (`G{Val{_} where _}` would not be above `G{Val{1//2}}`).  `Core.TypeEgal{X}`
# takes no variable: `Type{X}`, which is above it, takes its place.
function built_curly(reader::TypeReader, ex::Expr, variables::Vector{Pair{Symbol,TypeVar}})
    head = built(reader, first(ex.args), variables)
    head isa NotBuilt && return head
    covariant = any(h -> head === h, COVARIANT_HEADS)
    parts = Any[head]
    around = TypeVar[]
    usable(x) = x isa Type || x isa TypeVar
    for a in ex.args[2:end]
        if Meta.isexpr(a, :<:, 1) || Meta.isexpr(a, :>:, 1)
            bound, widened = built_widened(reader, a.args[1], variables)
            v = !usable(bound) || (widened && a.head === :>:) ? any_part(reader) :
                a.head === :<: ? TypeVar(:_, bound) : TypeVar(:_, bound, Any)
            push!(around, v)
            push!(parts, v)
            continue
        end
        part, widened = built_widened(reader, a, variables)
        if part isa NotBuilt
            reader.widened[] += 1
            head === Vararg && length(parts) == 2 && continue
            if covariant
                push!(parts, Any)
            else
                v = TypeVar(:_)
                push!(around, v)
                push!(parts, v)
            end
        elseif widened && !covariant && usable(part)
            v = TypeVar(:_, part)
            push!(around, v)
            push!(parts, v)
        else
            push!(parts, part)
        end
    end
    isempty(around) || head !== Core.TypeEgal || (parts[1] = Type)
    return wrapped(() -> Core.apply_type(parts...), around)
end

# The type that `make` builds, with the variables `around` bound around it
# (the innermost last); `NotBuilt()` when Julia refuses to build it (a
# part that Julia checks, `Core.Intersect`): the part is then any type.
function wrapped(make, around::Vector{TypeVar})
    try
        T = make()
        for v in Iterators.reverse(around)
            T = UnionAll(v, T)
        end
        return T
    catch err
        rethrow_interrupt(err)
        return NotBuilt()
    end
end

function built_where(reader::TypeReader, ex::Expr, variables::Vector{Pair{Symbol,TypeVar}})
    added = 0
    for declaration in ex.args[2:end]
        variable = built_variable(reader, declaration, variables)
        if variable === nothing
            resize!(variables, length(variables) - added)
            return NotBuilt()
        end
        push!(variables, variable.name => variable)
        added += 1
    end
    body = built(reader, ex.args[1], variables)
    mine = [pop!(variables).second for _ in 1:added]       # the innermost first
    body isa NotBuilt && return body
    return wrapped(() -> body, reverse!(mine))
end

# `T`, `T<:U`, `T>:L` or `L<:T<:U` after `where`.  A bound that cannot be
# built is left out, and so is a lower bound that is widened: the variable
# ranges over more types.
function built_variable(reader::TypeReader, @nospecialize(d), variables::Vector{Pair{Symbol,TypeVar}})
    function bound(x, none)
        b, widened = built_widened(reader, x, variables)
        usable = (b isa Type || b isa TypeVar) && !(widened && none === Union{})
        usable || (reader.widened[] += 1)
        return usable ? b : none
    end
    if d isa Symbol
        return TypeVar(d)
    elseif d isa Expr && d.head === :<: && length(d.args) == 2 && d.args[1] isa Symbol
        return TypeVar(d.args[1], bound(d.args[2], Any))
    elseif d isa Expr && d.head === :>: && length(d.args) == 2 && d.args[1] isa Symbol
        return TypeVar(d.args[1], bound(d.args[2], Union{}), Any)
    elseif d isa Expr && d.head === :comparison && length(d.args) == 5 && d.args[2] === :<: && d.args[4] === :<: &&
            d.args[3] isa Symbol
        return TypeVar(d.args[3], bound(d.args[1], Union{}), bound(d.args[5], Any))
    end
    return nothing
end

# The value that `ex` builds, or nothing.
function evaluated(reader::TypeReader, @nospecialize(ex))
    # The bindings of the scope are defined after the code that reads types
    # began to run, in a later world: they are read in the latest one.
    value = try
        Base.invokelatest(built, reader, ex, Pair{Symbol,TypeVar}[])
    catch err
        rethrow_interrupt(err)
        NotBuilt()
    end
    return value isa NotBuilt ? nothing : Some{Any}(value)
end

# The type that `text` names in this process.  A part that cannot be read (a
# type of the test code, or one that no longer exists) is taken to be any
# type (`NotBuilt`); nothing when no type is left.
function read_type(reader::TypeReader, text::String)
    get!(reader.read, text) do
        ex = try
            Meta.parse(text)
        catch err
            rethrow_interrupt(err)
            return nothing
        end
        value = evaluated(reader, ex)
        value !== nothing && something(value) isa Type ? something(value) : nothing
    end
end

"""
    may_reach(reader, method, key, call) -> Bool

Whether the added `method` (named `key`) may take over the recorded `call`.
"""
function may_reach(reader::TypeReader, m::Method, key::String, call::RecordedSignature)
    callee = callee_type(m.sig)
    kind = callee_kind(callee)
    if kind != OTHER_CALLEE && call.kind != OTHER_CALLEE
        kind == call.kind || return false
    end
    # Most calls call something else.  That is seen from the first parameter
    # alone, which many calls share, before the whole signature is read.
    pair = (key, call.callee)
    meets = get(reader.callees, pair, nothing)
    if meets === nothing
        recorded = read_type(reader, call.callee)
        meets = reader.callees[pair] = recorded === nothing || typeintersect(recorded, callee) !== Union{}
    end
    meets || return false
    # A callee that cannot be read here (a closure of a module that the code
    # of the tests made) does not exist here, where the added method does:
    # it is not the callee of the method when that is a function or another
    # type that is not abstract.
    if read_type(reader, call.callee) === nothing
        body = Base.unwrap_unionall(callee)
        body isa DataType && !isabstracttype(body) && return false
    end
    # Parts of the signature that cannot be read here are types of the test
    # code, which are taken to be any type.
    sig = read_type(reader, call.text)
    sig === nothing && return true
    return typeintersect(sig, m.sig) !== Union{}
end
