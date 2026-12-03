# ------------------------------------------------------------- generated names
#
# Lowering numbers the functions it generates (`#f#12`) with a counter of the
# module, so one more definition renumbers the ones after it.  They are named
# by their rank among the names of the same shape instead.

const GENERATED_NUMBER = r"#\d+"
const STABLE_MARK = '~'

numbers(name::AbstractString) = [parse(Int, m.match[2:end]) for m in eachmatch(GENERATED_NUMBER, name)]

function stable_names(mod::Module)
    by_shape = Dict{String,Vector{String}}()
    for n in names(mod; all=true)
        name = String(n)
        occursin(GENERATED_NUMBER, name) || continue
        push!(get!(Vector{String}, by_shape, replace(name, GENERATED_NUMBER => "#N")), name)
    end
    out = Dict{Symbol,String}()
    for (shape, members) in by_shape
        for (rank, name) in enumerate(sort!(members; by=numbers))
            out[Symbol(name)] = string(shape, STABLE_MARK, rank)
        end
    end
    return out
end

"""
    Names(t)

What the texts of one process name things by: the stable names of the
functions that lowering generated in the package, and the texts of the hashes
of its types.  Make it once the package and the tests are loaded; a method
defined later can have a generated name that it does not know.
"""
struct Names
    target::Target
    stable::Dict{Symbol,String}
    # `hash(T)` and `objectid(T)` of a type of the package mix in the build of
    # its module, so a value computed from them is named by the type instead.
    type_hashes::Dict{UInt,String}
    parts::IdDict{Any,String}
end

function Names(t::Target)
    stable = Dict{Symbol,String}()
    clashing = Set{Symbol}()
    hashes = Dict{UInt,String}()
    names = Names(t, stable, hashes, IdDict{Any,String}())
    for mod in own_modules(t)
        for (name, s) in stable_names(mod)
            get!(stable, name, s) == s || push!(clashing, name)
        end
    end
    # The same generated name in two modules keeps its number.
    foreach(n -> delete!(stable, n), clashing)
    for mod in own_modules(t), n in Base.names(mod; all=true)
        (isdefinedglobal(mod, n) && isconst(mod, n)) || continue
        T = getglobal(mod, n)
        T isa Type || continue
        text = type_text(names, T)
        hashes[hash(T)] = string("hash(", text, ")")
        hashes[objectid(T)] = string("objectid(", text, ")")
    end
    return names
end

stable_name(names::Names, name::Symbol) = get(names.stable, name, String(name))

# Type names are printed with their module, so that the text does not depend
# on what `Main` imports, and as they are, not by an alias.  A type variable
# that the source does not name (`Vector{<:Real}`) is named with a counter
# (`#s12`) that other code moves; it is renamed after how deep its `where` is.
const UNNAMED_VARIABLE = r"^#s\d+$"

unnamed(name) = name isa Symbol && occursin(UNNAMED_VARIABLE, String(name))

function declared(@nospecialize(d))
    d isa Symbol && return d
    d isa Expr || return nothing
    (d.head === :<: || d.head === :>:) && length(d.args) == 2 && return d.args[1]
    d.head === :comparison && length(d.args) == 5 && return d.args[3]
    return nothing
end

function renamed(@nospecialize(ex), names::Vector{Pair{Symbol,Symbol}})
    if ex isa Symbol
        for (old, new) in Iterators.reverse(names)
            old === ex && return new
        end
        return ex
    elseif !(ex isa Expr)
        return ex
    elseif ex.head === :where && length(ex.args) >= 2
        before = length(names)
        declarations = Any[]
        for d in ex.args[2:end]
            d = renamed(d, names)
            name = declared(d)
            if unnamed(name)
                new = Symbol("#s", count(p -> unnamed(first(p)), names) + 1)
                push!(names, name => new)
                d = renamed(d, names)
            end
            push!(declarations, d)
        end
        body = renamed(ex.args[1], names)
        resize!(names, before)
        return Expr(:where, body, declarations...)
    end
    return Expr(ex.head, Any[renamed(a, names) for a in ex.args]...)
end

function with_stable_variables(text::String)
    occursin("var\"#s", text) || return text
    ex = try
        Meta.parse(text)
    catch
        return text
    end
    return string(renamed(ex, Pair{Symbol,Symbol}[]))
end

single_line(text::AbstractString) = replace(text, r"[\t\n]" => " ")

# A module that sees no name, not even those of Base and Core: shown from it,
# every name is qualified.  (`:module => nothing` says the same to most of
# `show`, but `show` of a function in a type, `Val{sin}`, throws with it.)
const NO_MODULE = OncePerProcess{Module}(() -> Module(:NoModule, false, false))

"""
    type_text(names, T) -> String

The text of a type that another process reads back as the same type.
"""
function type_text(names::Names, @nospecialize(T))
    text = sprint(show, T; context=(:module => NO_MODULE(), :compact => false))
    occursin("var\"", text) || return single_line(text)
    text = with_stable_variables(text)
    # `quoted` is `var"name"`; the name is taken by characters, not bytes
    # (`var"#≊##0"`).
    return single_line(replace(text,
        r"var\"([^\"]+)\"" => quoted -> string("var\"", stable_name(names, Symbol(chop(quoted; head=4, tail=1))), "\"")))
end

part_text(names::Names, @nospecialize(T)) = memo!(T -> type_text(names, T), names.parts, T)

"""
    signature_text(names, sig) -> String

The text of a call signature: a tuple type is the texts of its parameters.
"""
function signature_text(names::Names, @nospecialize(sig))
    (sig isa DataType && sig.name === Tuple.name) || return type_text(names, sig)
    io = IOBuffer()
    print(io, "Tuple{")
    for (i, p) in enumerate(sig.parameters)
        i > 1 && print(io, ", ")
        print(io, part_text(names, p))
    end
    print(io, '}')
    return takestring!(io)
end

"""
    method_key(names, m) -> String

The name of a method: the text of its signature.
"""
method_key(names::Names, m::Method) = signature_text(names, m.sig)

# ---------------------------------------------------------------------- digests

# Code holds a value that has no text two processes agree on.
struct NoStableText <: Exception end

function owner_module(mod::Module, s::Symbol)
    try
        return Base.binding_module(mod, s)
    catch
        return nothing
    end
end

# What `binding_owner` gives for a name that means nothing, and for one that
# two modules that are used both export.
const UNDEFINED_BINDING = "?"
const AMBIGUOUS_BINDING = "ambiguous"

"""
    binding_owner(ref) -> String

The global that the global name `ref` means, as text: its module and its
name there, also through an import that renames it (`using Base: sum as
total` means `Base.sum`).
"""
function binding_owner(ref::GlobalRef)
    isdefinedglobal(ref.mod, ref.name) || return UNDEFINED_BINDING
    owner = owner_ref(ref)
    return owner === nothing ? AMBIGUOUS_BINDING : string(owner)
end

# The global that `ref` means, followed through explicit imports, which may
# rename it, to the module that has it; nothing when the name is ambiguous.
function owner_ref(ref::GlobalRef)
    world = Base.get_world_counter()
    for _ in 1:MAX_IMPORTS
        bpart = Base.lookup_binding_partition(world, convert(Core.Binding, ref))
        Base.is_some_explicit_imported(Base.binding_kind(bpart)) || break
        from = Base.partition_restriction(bpart)
        from isa Core.Binding || break
        ref = from.globalref
    end
    owner = owner_module(ref.mod, ref.name)
    return owner === nothing ? nothing : GlobalRef(owner, ref.name)
end

# How many explicit imports of an import `owner_ref` follows.
const MAX_IMPORTS = 16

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

function code_text(io::IO, names::Names, @nospecialize(x), gensyms::Union{Nothing,Dict{Symbol,String}}=nothing)
    if x isa Expr
        print(io, '(', x.head)
        for a in x.args
            print(io, ' ')
            code_text(io, names, a, gensyms)
        end
        print(io, ')')
    elseif x isa GlobalRef
        print(io, "G:", x.mod, '.', own_module(names.target, x.mod) ? stable_name(names, x.name) : x.name, '@',
            binding_owner(x))
    elseif x isa Core.SSAValue || x isa Core.SlotNumber
        print(io, x isa Core.SSAValue ? '%' : '_', x.id)
    elseif x isa Core.Argument
        print(io, '_', x.n)
    elseif x isa QuoteNode
        print(io, "Q:")
        code_text(io, names, x.value, gensyms)
    elseif x isa Base.Syntax
        syntax_text(io, names, x, SyntaxNumbers(), gensyms)
    elseif x isa LineNumberNode
    elseif x isa UInt && haskey(names.type_hashes, x)
        print(io, "H:", names.type_hashes[x])
    elseif x isa Symbol
        if gensyms !== nothing && is_gensym(x)
            print(io, "Symbol:#", get!(() -> string(length(gensyms) + 1), gensyms, x))
        else
            print(io, "Symbol:")
            show(io, x)
        end
    elseif x isa Int64
        print(io, "Int64:", x)
    elseif x isa String || x isa Number || x isa Char || x === nothing
        print(io, typeof(x), ':')
        show(io, x)
    elseif x isa Type
        print(io, "T:", type_text(names, x))
    elseif x isa Regex
        print(io, "R:", repr(x.pattern), ':', x.compile_options, ':', x.match_options)
    elseif x isa VersionNumber || x isa SubstitutionString
        print(io, typeof(x), ':', repr(x))
    elseif x isa Module
        print(io, "M:", x)
    elseif x isa Function && Base.issingletontype(typeof(x))
        print(io, "F:", type_text(names, typeof(x)))
    elseif x isa Tuple
        print(io, "Tuple[")
        for i in 1:nfields(x)
            code_text(io, names, getfield(x, i), gensyms)
            print(io, ',')
        end
        print(io, ']')
    elseif x isa Core.SimpleVector || x isa Array
        # An array is also its element type, its dimensions and its size: `[1, 2]` is not `[1 2]`.
        x isa Array ? print(io, "A:", type_text(names, typeof(x)), size(x), '[') : print(io, nameof(typeof(x)), '[')
        for i in eachindex(x)
            isassigned(x, i) ? code_text(io, names, x[i], gensyms) : print(io, "#undef")
            print(io, ',')
        end
        print(io, ']')
    elseif parentmodule(typeof(x)) === Core && isstructtype(typeof(x)) && !ismutable(x)
        # `GotoNode`, `ReturnNode` and the like.
        print(io, nameof(typeof(x)), '{')
        for i in 1:nfields(x)
            isdefined(x, i) ? code_text(io, names, getfield(x, i), gensyms) : print(io, "#undef")
            print(io, ',')
        end
        print(io, '}')
    elseif Base.issingletontype(typeof(x))
        print(io, "V:", type_text(names, typeof(x)))
    elseif plain_data(typeof(x))
        # Data that a macro left in the code, such as the format of `@printf`.
        print(io, "V:", type_text(names, typeof(x)), ':')
        show(IOContext(io, :limit => false), x)
    elseif isstructtype(typeof(x)) && !ismutable(x)
        # A value of an immutable type that a macro left in the code, by its
        # fields (the pattern `MacroTools.OrBind` of `@capture`, of expressions).
        print(io, "S:", type_text(names, typeof(x)), '{')
        for i in 1:nfields(x)
            isdefined(x, i) ? code_text(io, names, getfield(x, i), gensyms) : print(io, "#undef")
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
    layer === nothing && return print(io, "L0")
    id = get(numbers.layers, layer, 0)
    id == 0 || return print(io, 'L', id)
    id = numbers.layers[layer] = length(numbers.layers) + 1
    print(io, 'L', id, '{')
    code_text(io, names, layer.mod)
    print(io, ',')
    layer_text(io, names, layer.escaped, numbers)
    print(io, '}')
    return
end

function context_text(io::IO, names::Names, context::Base.SyntaxContext, numbers::SyntaxNumbers)
    id = get(numbers.contexts, context, 0)
    id == 0 || return print(io, 'C', id)
    id = numbers.contexts[context] = length(numbers.contexts) + 1
    print(io, 'C', id, '{')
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
    print(io, "S:(", s.head, ' ')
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
        print(io, isdefined(m, :generator) ? "generator " : "", text)
    end
    return takestring!(io)
end

"""
    method_digest(names, m) -> String

A digest of the code of `m`, or "" when it cannot be compared between
processes; "" counts as changed.
"""
function method_digest(names::Names, m::Method)
    text = try
        method_text(names, m)
    catch
        return ""
    end
    return string(hash(text); base=16)
end

# --------------------------------------------------------------- value refs

qualified_name(D::DataType) = string(D.name.module, '.', D.name.name)

# Names that lowering made up (`#f#12`) change from run to run.
made_up(name::Symbol) = startswith(String(name), '#')

function value_refs!(out::Set{String}, t::Target, @nospecialize(x))
    if x isa GlobalRef
        own_module(t, x.mod) && !made_up(x.name) || return out
        defined = isdefinedglobal(x.mod, x.name)
        (defined && getglobal(x.mod, x.name) isa Function) || push!(out, string(x.mod, '.', x.name))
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
function own_type_names!(out::Set{String}, t::Target, @nospecialize(T))
    any_datatype(T) do D
        own_module(t, D.name.module) && !made_up(D.name.name) && push!(out, qualified_name(D))
        foreach(p -> own_type_names!(out, t, p), D.parameters)
        false
    end
    return out
end

"""
    value_refs(t, m) -> Vector{String}

What the code of `m` reads of the package other than its functions, as
`Module.name`: the bindings that hold a type or another value, and the
types that the code holds.  A change of a type of the package can change
`m` through them (`select.jl`).
"""
function value_refs(t::Target, m::Method)
    out = Set{String}()
    try
        for cm in code_methods(m)
            isdefined(cm, :source) || continue
            value_refs!(out, t, Base.uncompressed_ir(cm).code)
        end
    catch
        return [UNKNOWN_REFS]
    end
    return sort!(collect(out))
end

# What `value_refs` gives when the code cannot be read: every change of a
# type is taken to change the method.
const UNKNOWN_REFS = "*"
