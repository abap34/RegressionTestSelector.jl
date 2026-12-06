# The digests of the code of methods, from texts that two processes agree on.

# Code holds a value that has no text two processes agree on.
struct NoStableText <: Exception end

# `gensym` numbers the names it makes with a counter of the process, and so
# does the hygiene of macros (`#5#x`).  In code that a generator returned,
# such a name is named by its first appearance instead.
const GENSYM = r"^##|^#\d+#"

is_gensym(s::Symbol) = startswith(String(s), '#') && occursin(GENSYM, String(s))

# Data that cannot hold code or anything whose behaviour is not its content.
function plain_data(@nospecialize(T), depth::Int=0)::Bool
    (T isa DataType && isconcretetype(T)) || return false
    depth > 6 && return false
    (T <: Function || T <: Type || T <: Module || T <: Task || T <: IO || T <: Ptr) && return false
    isprimitivetype(T) && return true
    (T === String || T === Symbol || T === Char || T === Nothing || T === Missing) && return true
    (T <: Array || T <: Memory) && return plain_data(eltype(T), depth + 1)
    isstructtype(T) || return false
    for F in fieldtypes(T)
        plain_data(F, depth + 1) || return false
    end
    return true
end

# The marks that tell the kinds of values apart in the text of code
# (`code_text`): a syntax tree is not a value of an immutable type.
const GLOBAL_MARK = "G:"
const QUOTE_MARK = "Q:"
const TYPE_HASH_MARK = "H:"
const SYMBOL_MARK = "Symbol:"
const GENSYM_MARK = "Symbol:#"
const TYPE_MARK = "T:"
const REGEX_MARK = "R:"
const MODULE_MARK = "M:"
const FUNCTION_MARK = "F:"
const ARRAY_MARK = "A:"
const VALUE_MARK = "V:"
const STRUCT_MARK = "S:"
const SYNTAX_MARK = "X:"
const UNDEF_MARK = "#undef"
const GENERATOR_MARK = "generator "
const LAYER_MARK = 'L'
const CONTEXT_MARK = 'C'

function code_text(io::IO, names::Names, @nospecialize(x), gensyms::Union{Nothing,Dict{Symbol,String}}=nothing)
    if x isa Expr
        print(io, '(', x.head)
        for a in x.args
            print(io, ' ')
            code_text(io, names, a, gensyms)
        end
        print(io, ')')
    elseif x isa GlobalRef
        print(io, GLOBAL_MARK, x.mod, '.', own_module(names.target, x.mod) ? stable_name(names, x.name) : x.name, '@',
            meaning_text(binding_meaning(x)))
    elseif x isa Core.SSAValue || x isa Core.SlotNumber
        print(io, x isa Core.SSAValue ? '%' : '_', x.id)
    elseif x isa Core.Argument
        print(io, '_', x.n)
    elseif x isa QuoteNode
        print(io, QUOTE_MARK)
        code_text(io, names, x.value, gensyms)
    elseif x isa Base.Syntax
        syntax_text(io, names, x, SyntaxNumbers(), gensyms)
    elseif x isa LineNumberNode
    elseif x isa UInt && haskey(names.type_hashes, x)
        print(io, TYPE_HASH_MARK, names.type_hashes[x])
    elseif x isa Symbol
        if gensyms !== nothing && is_gensym(x)
            print(io, GENSYM_MARK, get!(() -> string(length(gensyms) + 1), gensyms, x))
        else
            print(io, SYMBOL_MARK)
            show(io, x)
        end
    elseif x isa Int64
        print(io, Int64, ':', x)
    elseif x isa String || x isa Number || x isa Char || x === nothing
        print(io, typeof(x), ':')
        show(io, x)
    elseif x isa Type
        print(io, TYPE_MARK, type_text(names, x))
    elseif x isa Regex
        print(io, REGEX_MARK, repr(x.pattern), ':', x.compile_options, ':', x.match_options)
    elseif x isa VersionNumber || x isa SubstitutionString
        print(io, typeof(x), ':', repr(x))
    elseif x isa Module
        print(io, MODULE_MARK, x)
    elseif x isa Function && Base.issingletontype(typeof(x))
        print(io, FUNCTION_MARK, type_text(names, typeof(x)))
    elseif x isa Tuple
        print(io, Tuple, '[')
        for i in 1:nfields(x)
            code_text(io, names, getfield(x, i), gensyms)
            print(io, ',')
        end
        print(io, ']')
    elseif x isa Core.SimpleVector || x isa Array
        # An array is also its element type, its dimensions and its size: `[1, 2]` is not `[1 2]`.
        x isa Array ? print(io, ARRAY_MARK, type_text(names, typeof(x)), size(x), '[') : print(io, nameof(typeof(x)), '[')
        for i in eachindex(x)
            isassigned(x, i) ? code_text(io, names, x[i], gensyms) : print(io, UNDEF_MARK)
            print(io, ',')
        end
        print(io, ']')
    elseif parentmodule(typeof(x)) === Core && isstructtype(typeof(x)) && !ismutable(x)
        # `GotoNode`, `ReturnNode` and the like.
        print(io, nameof(typeof(x)), '{')
        for i in 1:nfields(x)
            isdefined(x, i) ? code_text(io, names, getfield(x, i), gensyms) : print(io, UNDEF_MARK)
            print(io, ',')
        end
        print(io, '}')
    elseif Base.issingletontype(typeof(x))
        print(io, VALUE_MARK, type_text(names, typeof(x)))
    elseif plain_data(typeof(x))
        # Data that a macro left in the code, such as the format of `@printf`.
        print(io, VALUE_MARK, type_text(names, typeof(x)), ':')
        show(IOContext(io, :limit => false), x)
    elseif isstructtype(typeof(x)) && !ismutable(x)
        # A value of an immutable type that a macro left in the code, by its
        # fields (the pattern `MacroTools.OrBind` of `@capture`, of expressions).
        print(io, STRUCT_MARK, type_text(names, typeof(x)), '{')
        for i in 1:nfields(x)
            isdefined(x, i) ? code_text(io, names, getfield(x, i), gensyms) : print(io, UNDEF_MARK)
            print(io, ',')
        end
        print(io, '}')
    else
        throw(NoStableText())
    end
    return
end

# JuliaLowering keeps syntax trees (`Base.Syntax`) in code, such as the
# body of a generated function in its generator.  A node is its head, its
# context, its flags, its module, its value, its metadata and its children.
# Where it is in the source (`source`, `jl_source`) and what its context
# was expanded from (`unexpanded`) are left out.  Hygiene tells contexts and
# scope layers apart by identity, so each is numbered by its first
# appearance in the tree and written out in full there.
struct SyntaxNumbers
    contexts::IdDict{Base.SyntaxContext,Int}
    layers::IdDict{Base.ScopeLayer,Int}
end

SyntaxNumbers() = SyntaxNumbers(IdDict{Base.SyntaxContext,Int}(), IdDict{Base.ScopeLayer,Int}())

function layer_text(io::IO, names::Names, layer::Union{Nothing,Base.ScopeLayer}, numbers::SyntaxNumbers)
    layer === nothing && return print(io, LAYER_MARK, 0)
    id = get(numbers.layers, layer, 0)
    id == 0 || return print(io, LAYER_MARK, id)
    id = numbers.layers[layer] = length(numbers.layers) + 1
    print(io, LAYER_MARK, id, '{')
    code_text(io, names, layer.mod)
    print(io, ',')
    layer_text(io, names, layer.escaped, numbers)
    print(io, '}')
    return
end

function context_text(io::IO, names::Names, context::Base.SyntaxContext, numbers::SyntaxNumbers)
    id = get(numbers.contexts, context, 0)
    id == 0 || return print(io, CONTEXT_MARK, id)
    id = numbers.contexts[context] = length(numbers.contexts) + 1
    print(io, CONTEXT_MARK, id, '{')
    layer_text(io, names, context.layer, numbers)
    print(io, ',', context.edition, ',', context.internal, '}')
    return
end

function syntax_value_text(io::IO, names::Names, @nospecialize(x), numbers::SyntaxNumbers,
                           gensyms::Union{Nothing,Dict{Symbol,String}})
    x isa Base.Syntax ? syntax_text(io, names, x, numbers, gensyms) : code_text(io, names, x, gensyms)
    return
end

function syntax_text(io::IO, names::Names, s::Base.Syntax, numbers::SyntaxNumbers,
                     gensyms::Union{Nothing,Dict{Symbol,String}})
    print(io, SYNTAX_MARK, '(', s.head, ' ')
    context_text(io, names, s.context, numbers)
    print(io, ' ', s.syntax_flags, ' ')
    code_text(io, names, s.mod, gensyms)
    print(io, ' ')
    syntax_value_text(io, names, s.value, numbers, gensyms)
    if s.meta !== nothing
        for (key, value) in s.meta
            print(io, ' ', key, '=')
            syntax_value_text(io, names, value, numbers, gensyms)
        end
    end
    if s.children !== nothing
        print(io, " [")
        for child in s.children
            syntax_text(io, names, child, numbers, gensyms)
            print(io, ',')
        end
        print(io, ']')
    end
    print(io, ')')
    return
end

function source_text(io::IO, names::Names, m::Method)
    isdefined(m, :source) || throw(NoStableText())
    src = Base.uncompressed_ir(m)
    code_text(io, names, src.code)
    print(io, ' ', src.inlining, src.propagate_inbounds, src.nospecializeinfer, src.purity)
    return
end

# The methods whose code is the code of `m`: the methods of the generator
# of a generated function, else `m` itself.
function code_methods(m::Method)
    isdefined(m, :generator) || return Method[m]
    gen = m.generator
    isdefined(gen, :gen) && (gen = gen.gen)
    return collect(methods(gen))
end

function method_text(names::Names, m::Method)
    io = IOBuffer()
    print(io, m.nargs, ' ', m.isva, ' ', m.nospecialize, ' ', m.constprop, ' ', m.purity, ' ', m.nkw, ' ')
    for text in sort!([sprint(io -> source_text(io, names, cm)) for cm in code_methods(m)])
        print(io, isdefined(m, :generator) ? GENERATOR_MARK : "", text)
    end
    return takestring!(io)
end

# The digest of code that has no text two processes agree on.
const UNKNOWN_DIGEST = ""

"""
    method_digest(names, m) -> String

A digest of the code of `m`, or `UNKNOWN_DIGEST` when it cannot be compared
between processes, which counts as changed.
"""
function method_digest(names::Names, m::Method)
    text = try
        method_text(names, m)
    catch err
        rethrow_interrupt(err)
        return UNKNOWN_DIGEST
    end
    return string(hash(text); base=16)
end
