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
end

function TypeReader(names::Names)
    scope = Module(:RecordedTypes)
    for mod in Base.loaded_modules_array()
        name = nameof(mod)
        isdefined(scope, name) || Core.eval(scope, Expr(:const, Expr(:(=), name, mod)))
    end
    generated = Dict{Symbol,Symbol}(Symbol(stable) => name for (name, stable) in names.stable)
    return TypeReader(scope, generated, Dict{String,Any}(), Dict{Tuple{String,String},Bool}())
end

# The text of a type is made of the expressions that `type_expr` writes; the
# type is built from them directly, never evaluated.  `NotBuilt()` when the
# expression has another form or names something that does not exist here.
struct NotBuilt end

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
        callee === typeof && return typeof(value)
        # A number of a type that a literal does not tell (`Core.Int32(1)`).
        callee isa DataType && callee <: Number && isprimitivetype(callee) && value isa Number && return callee(value)
        return NotBuilt()
    elseif ex.head === :where && length(ex.args) >= 2
        return built_where(reader, ex, variables)
    end
    return NotBuilt()
end

# `T{A, B}`, where a parameter may be `<:U` or `>:L`: a variable of its own,
# bound around the type (what `readable` writes for a part that it cannot read).
function built_curly(reader::TypeReader, ex::Expr, variables::Vector{Pair{Symbol,TypeVar}})
    parts = Any[]
    around = TypeVar[]
    for a in ex.args
        if (Meta.isexpr(a, :<:, 1) || Meta.isexpr(a, :>:, 1)) && a !== first(ex.args)
            bound = built(reader, a.args[1], variables)
            (bound isa Type || bound isa TypeVar) || return NotBuilt()
            v = a.head === :<: ? TypeVar(:_, bound) : TypeVar(:_, bound, Any)
            push!(around, v)
            push!(parts, v)
        else
            part = built(reader, a, variables)
            part isa NotBuilt && return part
            push!(parts, part)
        end
    end
    T = Core.apply_type(parts...)
    for v in Iterators.reverse(around)
        T = UnionAll(v, T)
    end
    return T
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
    for variable in mine
        body = UnionAll(variable, body)
    end
    return body
end

# `T`, `T<:U`, `T>:L` or `L<:T<:U` after `where`.
function built_variable(reader::TypeReader, @nospecialize(d), variables::Vector{Pair{Symbol,TypeVar}})
    bound(x) = built(reader, x, variables)
    usable(x) = !(x isa NotBuilt) && (x isa Type || x isa TypeVar)
    if d isa Symbol
        return TypeVar(d)
    elseif d isa Expr && d.head === :<: && length(d.args) == 2 && d.args[1] isa Symbol
        upper = bound(d.args[2])
        return usable(upper) ? TypeVar(d.args[1], upper) : nothing
    elseif d isa Expr && d.head === :>: && length(d.args) == 2 && d.args[1] isa Symbol
        lower = bound(d.args[2])
        return usable(lower) ? TypeVar(d.args[1], lower, Any) : nothing
    elseif d isa Expr && d.head === :comparison && length(d.args) == 5 && d.args[2] === :<: && d.args[4] === :<: &&
            d.args[3] isa Symbol
        lower, upper = bound(d.args[1]), bound(d.args[5])
        return usable(lower) && usable(upper) ? TypeVar(d.args[3], lower, upper) : nothing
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

const ANY_PARAMETER = Expr(:<:, :Any)

# An expression for a supertype of the type that `ex` names, in which every
# part that cannot be built here is replaced by "any parameter", or nothing
# when `ex` as a whole cannot be built.
function readable(reader::TypeReader, @nospecialize(ex))
    evaluated(reader, ex) === nothing || return ex
    (ex isa Expr && ex.head === :curly && evaluated(reader, ex.args[1]) !== nothing) || return nothing
    parameters = Any[something(readable(reader, p), ANY_PARAMETER) for p in ex.args[2:end]]
    widened = Expr(:curly, ex.args[1], parameters...)
    return evaluated(reader, widened) === nothing ? nothing : widened
end

# The type that `text` names in this process.  A part that cannot be read (a
# type of the test code, or one that no longer exists) is taken to be any
# type; nothing when no type is left.
function read_type(reader::TypeReader, text::String)
    get!(reader.read, text) do
        ex = try
            Meta.parse(text)
        catch err
            rethrow_interrupt(err)
            return nothing
        end
        ex = readable(reader, ex)
        ex === nothing && return nothing
        value = something(evaluated(reader, ex))
        value isa Type ? value : nothing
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
