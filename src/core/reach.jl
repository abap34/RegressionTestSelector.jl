# A generic function is called through its singleton type, and a constructor
# through the type of a type.  Neither intersects anything else of its kind
# but itself, which tells most signatures apart without subtyping.
@enum CalleeKind FUNCTION = 1 CONSTRUCTOR = 2 OTHER_CALLEE = 3

# How the text of a type of the code of the tests begins: of `Main` or a
# module under it, such as the module of a test item
# (`Main.var"@testitem name".var"#1#2"`) or of the code that `julia -e` runs
# (`Main.anonymous`).
const TEST_CODE_PREFIX = string(nameof(Main), '.')
# How the text of a callee of the code of the tests begins: a callable of a
# type of it (a closure), or a function of it (`typeof(Main.helper)`).
const TEST_CALLEE_PREFIXES = (TEST_CODE_PREFIX, string("typeof(", TEST_CODE_PREFIX))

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
    RecordedSignature

The text of a recorded call signature, with what it calls, and the types
and functions of the package that it names (`type_names`).
"""
struct RecordedSignature
    kind::CalleeKind
    callee::String
    text::String
    names::Vector{String}
end

RecordedSignature(kind::CalleeKind, callee::String, text::String) = RecordedSignature(kind, callee, text, String[])

RecordedSignature(names::Names, @nospecialize(sig)) =
    RecordedSignature(callee_kind(callee_type(sig)), part_text(names, callee_type(sig)), signature_text(names, sig),
        type_names(names.target, sig))

# ---------------------------------------------------------------- reading types

# Where the text of a type is evaluated: every loaded module is visible by
# name.  What was read is kept: the same text is asked about for every
# method that was added.
struct TypeReader
    scope::Module
    generated::Dict{String,String}   # stable name of a generated function => its name here
    read::Dict{String,Any}
    callees::Dict{Tuple{String,String},Bool}
end

function TypeReader(names::Names)
    scope = Module(:RecordedTypes)
    for mod in Base.loaded_modules_array()
        name = nameof(mod)
        isdefined(scope, name) || Core.eval(scope, Expr(:const, Expr(:(=), name, mod)))
    end
    generated = Dict{String,String}(stable => String(name) for (name, stable) in names.stable)
    return TypeReader(scope, generated, Dict{String,Any}(), Dict{Tuple{String,String},Bool}())
end

# The text of a type is made of few kinds of expressions.  Building the type
# from them directly is much faster than evaluating the expression, which
# lowers it first.  `NotBuilt()` when the expression has another form or
# names something that does not exist here.
struct NotBuilt end

function built(scope::Module, @nospecialize(ex), variables::Vector{Pair{Symbol,TypeVar}})
    if ex isa Symbol
        for (name, variable) in Iterators.reverse(variables)
            name === ex && return variable
        end
        return isdefined(scope, ex) ? getglobal(scope, ex) : NotBuilt()
    elseif ex isa QuoteNode
        return ex.value
    elseif !(ex isa Expr)
        return ex                # a number, a string, a character
    elseif ex.head === :. && length(ex.args) == 2 && ex.args[2] isa QuoteNode
        owner = built(scope, ex.args[1], variables)
        name = ex.args[2].value
        return owner isa Module && name isa Symbol && isdefined(owner, name) ? getglobal(owner, name) : NotBuilt()
    elseif ex.head === :curly
        parts = Any[built(scope, a, variables) for a in ex.args]
        any(p -> p isa NotBuilt, parts) && return NotBuilt()
        return Core.apply_type(parts...)
    elseif ex.head === :tuple
        parts = Any[built(scope, a, variables) for a in ex.args]
        return any(p -> p isa NotBuilt, parts) ? NotBuilt() : (parts...,)
    elseif ex.head === :call && length(ex.args) == 2 && ex.args[1] === :typeof
        value = built(scope, ex.args[2], variables)
        return value isa NotBuilt ? value : typeof(value)
    elseif ex.head === :where && length(ex.args) >= 2
        added = 0
        for declaration in ex.args[2:end]
            variable = built_variable(scope, declaration, variables)
            if variable === nothing
                resize!(variables, length(variables) - added)
                return NotBuilt()
            end
            push!(variables, variable.name => variable)
            added += 1
        end
        body = built(scope, ex.args[1], variables)
        mine = [pop!(variables).second for _ in 1:added]       # the innermost first
        body isa NotBuilt && return body
        for variable in mine
            body = UnionAll(variable, body)
        end
        return body
    end
    return NotBuilt()
end

# `T`, `T<:U`, `T>:L` or `L<:T<:U` after `where`.
function built_variable(scope::Module, @nospecialize(d), variables::Vector{Pair{Symbol,TypeVar}})
    bound(x) = built(scope, x, variables)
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

function evaluated(reader::TypeReader, @nospecialize(ex))
    # The bindings of the scope are defined after the code that reads types
    # began to run, in a later world: they are read in the latest one.
    value = try
        Base.invokelatest(built, reader.scope, ex, Pair{Symbol,TypeVar}[])
    catch
        NotBuilt()
    end
    value isa NotBuilt || return Some{Any}(value)
    return try
        Some{Any}(Core.eval(reader.scope, ex))
    catch
        nothing
    end
end

const ANY_PARAMETER = Expr(:<:, :Any)

# An expression for a supertype of the type that `ex` names, in which every
# part that cannot be evaluated here is replaced by "any parameter", or
# nothing when `ex` as a whole cannot be evaluated.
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
        # The stable names of generated functions are their names here.
        source = text
        for found in eachmatch(r"var\"([^\"]+)\"", text)
            name = something(found.captures[1])
            STABLE_MARK in name || continue
            actual = get(reader.generated, name, nothing)
            actual === nothing && continue
            source = replace(source, found.match => string("var\"", actual, "\""))
        end
        ex = try
            Meta.parse(source)
        catch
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
    # A function of the code of the tests, such as a closure in the code of a
    # test item, does not exist here, and no method of the package is a
    # method of it.
    kind == FUNCTION && call.kind == FUNCTION && any(p -> startswith(call.callee, p), TEST_CALLEE_PREFIXES) && return false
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
