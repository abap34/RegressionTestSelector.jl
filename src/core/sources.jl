@enum DefinitionKind TYPE_KIND IMPORT_KIND EXPORT_KIND OTHER_KIND

"""
    Definition

A definition of the package that is not a method: its kind, its file
(relative to the package), the modules that hold it inside the file (`A.B`
inside `module A` and `module B` in it; empty at the top of the file), its
name (of a type; empty otherwise), its code as text, and, for a type in a
recording, the types it named then (`Module.Name`).
"""
struct Definition
    kind::DefinitionKind
    file::String
    mod::String
    name::Symbol
    text::String
    qualified::Vector{String}
end

Definition(kind::DefinitionKind, file::String, mod::String, name::Symbol, text::String) =
    Definition(kind, file, mod, name, text, String[])

const NO_NAME = Symbol("")

# The path of the module `name` declared inside the module at `mod` of a file.
inner_module(mod::String, @nospecialize(name)) = isempty(mod) ? string(name) : string(mod, '.', name)

"""
    Sources

The definitions that are not methods, in file order, and the names that the
package's top-level code and the code that its methods build use.
`shadowed` are the names of the macros that the classification knows
(`KNOWN_MACROS`) which the package defines or imports itself: a top-level
statement that calls one is code that runs (`other`), whatever its form.
"""
struct Sources
    definitions::Vector{Definition}
    names::Set{Symbol}
    shadowed::Set{Symbol}
end

Sources(shadowed::Set{Symbol}=Set{Symbol}()) = Sources(Definition[], Set{Symbol}(), shadowed)

# Macros that leave a method definition a method definition.
const TRANSPARENT_MACROS = (Symbol("@inline"), Symbol("@noinline"), Symbol("@propagate_inbounds"),
    Symbol("@constprop"), Symbol("@assume_effects"), Symbol("@nospecializeinfer"), Symbol("@generated"))

# Macros that leave a type definition a type definition (with its fields' defaults).
const TYPE_MACROS = (Symbol("@kwdef"),)

const DOC_MACRO = Symbol("@doc")
const STATIC_MACRO = Symbol("@static")

# The macros whose effect the classification of definitions knows.
const KNOWN_MACROS = (TRANSPARENT_MACROS..., TYPE_MACROS..., DOC_MACRO, STATIC_MACRO)

# The modules whose macros those are.
const BASE_MODULES = (:Base, :Core)

"""
    macro_symbol(m, modules=BASE_MODULES) -> Union{Symbol,Nothing}

The name of the macro that `m`, the first argument of a macro call, calls:
when it is written plainly (`@inline`) or as a macro of one of `modules`
(`Base.@inline`); else nothing.  `Markers.@inline` is another macro, which
may do anything.
"""
function macro_symbol(@nospecialize(m), modules::Tuple{Vararg{Symbol}}=BASE_MODULES)
    m isa Symbol && return m
    m isa GlobalRef && return nameof(m.mod) in modules ? m.name : nothing
    Meta.isexpr(m, :., 2) || return nothing
    owner, name = m.args[1], m.args[2]
    return owner isa Symbol && owner in modules && name isa QuoteNode ? name.value : nothing
end

function is_macro_call(@nospecialize(ex), names::Tuple{Vararg{Symbol}}, modules::Tuple{Vararg{Symbol}}=BASE_MODULES)
    Meta.isexpr(ex, :macrocall) || return false
    name = macro_symbol(ex.args[1], modules)
    return name isa Symbol && any(n -> n === name, names)
end

# Whether `ex` calls one of the macros `names` (written plainly) anywhere.
calls_macro(@nospecialize(ex), names::Set{Symbol}) =
    ex isa Expr && ((ex.head === :macrocall && ex.args[1] isa Symbol && ex.args[1] in names) ||
                    any(a -> calls_macro(a, names), ex.args))

"""
    own_macros(ex) -> Set{Symbol}

The names of the macros that the code `ex` defines (`macro inline(ex)`) or
imports by name (`using M: @inline`, `import M.@inline`).
"""
own_macros(@nospecialize(ex)) = own_macros!(Set{Symbol}(), ex)

function own_macros!(out::Set{Symbol}, @nospecialize(ex))
    ex isa Expr || return out
    if ex.head === :macro && !isempty(ex.args)
        sig = ex.args[1]
        name = Meta.isexpr(sig, :call) ? sig.args[1] : sig
        name isa Symbol && push!(out, Symbol('@', name))
    elseif ex.head in (:using, :import)
        imported_macros!(out, ex)
    else
        foreach(a -> own_macros!(out, a), ex.args)
    end
    return out
end

# The names of the macros that an import binds: `@m` of `using M: @m` and
# `import M.@m`, `@n` of `using M: @m as @n`.  What `Base` and `Core` give
# is what the classification knows.
function imported_macros!(out::Set{Symbol}, @nospecialize(ex))
    if ex isa Symbol
        startswith(String(ex), '@') && push!(out, ex)
    elseif Meta.isexpr(ex, :(:)) && !isempty(ex.args)
        from_base(ex.args[1]) || foreach(a -> imported_macros!(out, a), ex.args[2:end])
    elseif Meta.isexpr(ex, :as, 2)
        imported_macros!(out, ex.args[2])
    elseif Meta.isexpr(ex, :.) && !isempty(ex.args)
        # `M.@m` binds its last part.
        from_base(ex) || imported_macros!(out, ex.args[end])
    elseif ex isa Expr
        foreach(a -> imported_macros!(out, a), ex.args)
    end
    return out
end

# Whether the module path `ex` (`(. Base)`, `(. Base @kwdef)`) starts with `Base` or `Core`.
function from_base(@nospecialize(ex))::Bool
    (Meta.isexpr(ex, :.) && !isempty(ex.args)) || return false
    first_part = ex.args[1]
    return first_part isa Symbol && first_part in BASE_MODULES
end

# The definition inside a docstring, or the expression itself.
without_doc(@nospecialize(ex)) = is_macro_call(ex, (DOC_MACRO,)) && length(ex.args) == 4 ? ex.args[4] : ex

# `ex` without the docstrings anywhere in it: a loop that `@eval`s
# definitions has the docstrings of what it defines inside.
function without_docs(@nospecialize(ex))
    ex isa Expr || return ex
    inner = without_doc(ex)
    inner === ex || return without_docs(inner)
    return Expr(ex.head, Any[without_docs(a) for a in ex.args]...)
end

# A docstring that is an item of its own: `@doc "..." f` or `"..." f`.
is_bare_doc(@nospecialize(ex)) =
    is_macro_call(ex, (DOC_MACRO,)) && length(ex.args) == 4 && (ex.args[4] isa Symbol || Meta.isexpr(ex.args[4], :.))

# `f(x) = ...`, `function f(x) ... end`, with `where` and a return type,
# under macros that keep it a method definition.
function is_method_definition(@nospecialize(ex))
    is_macro_call(ex, TRANSPARENT_MACROS) && return is_method_definition(ex.args[end])
    (Meta.isexpr(ex, :function) || Meta.isexpr(ex, :(=), 2)) || return false
    sig = ex.args[1]
    while Meta.isexpr(sig, :where) || Meta.isexpr(sig, :(::), 2)
        sig = sig.args[1]
    end
    return Meta.isexpr(sig, :call)
end

# ------------------------------------------------------------------------ types

# The `struct`, `abstract type` or `primitive type` of `ex`, or nothing.
function type_definition(@nospecialize(ex))
    is_macro_call(ex, TYPE_MACROS) && return type_definition(ex.args[end])
    return Meta.isexpr(ex, (:struct, :abstract, :primitive)) ? ex : nothing
end

# `Name`, `Name{T}`, `Name <: Super`, `Name{T} <: Super{T}`.
type_header(def::Expr) = def.head === :struct ? def.args[2] : def.args[1]

function type_name(def::Expr)
    header = type_header(def)
    Meta.isexpr(header, :<:) && (header = header.args[1])
    Meta.isexpr(header, :curly) && (header = header.args[1])
    return header isa Symbol ? header : NO_NAME
end

"""
    declared_supertype(def) -> Any

The supertype in the header of the type definition `def` as it is written,
with its parameters (`Super`, `Base.Super`, `Super{Int64}`), or nothing.
`Child <: Parent{Int64}` and `Child <: Parent{Float64}` have different
supertypes: `subtypes(Parent{Int64})` differs.
"""
function declared_supertype(def::Expr)
    header = type_header(def)
    return Meta.isexpr(header, :<:) ? header.args[2] : nothing
end

# The name of a supertype that `declared_supertype` gives, without its parameters.
unparameterized(@nospecialize(super)) = Meta.isexpr(super, :curly) ? super.args[1] : super

# The shape of a type definition: a `struct` without its inner
# constructors and its fields' docstrings, which are bare strings.
function shape(@nospecialize(ex))
    if is_macro_call(ex, TYPE_MACROS)
        return Expr(:macrocall, ex.args[1], nothing, shape(ex.args[end]))
    elseif Meta.isexpr(ex, :struct)
        fields = Any[a for a in ex.args[3].args
                     if !(a isa LineNumberNode || a isa String || is_method_definition(without_doc(a)))]
        return Expr(:struct, ex.args[1], ex.args[2], Expr(:block, fields...))
    end
    return ex
end

# ---------------------------------------------------------- imports and exports

is_import(@nospecialize(ex)) =
    Meta.isexpr(ex, (:using, :import)) || is_import_if(ex) ||
    (is_macro_call(ex, (STATIC_MACRO,)) && is_import_if(ex.args[end]))

# `if c ... elseif d ... else ... end` whose branches hold only imports.
is_import_if(@nospecialize(ex)) = Meta.isexpr(ex, (:if, :elseif)) && all(is_import_branch, ex.args[2:end])

is_import_branch(@nospecialize(ex)) =
    Meta.isexpr(ex, :block) ? all(a -> a isa LineNumberNode || is_import(a), ex.args) : is_import(ex)

"""
    import_conditions(ex) -> Vector{Any}

The conditions of the `if` blocks of the import `ex` (`is_import`), also of
`elseif` and of the `if` blocks inside the branches, outermost first.  A
condition is code that runs, `if (global choice = 1; true)` as well as
`if VERSION >= v"1.11"`.
"""
import_conditions(@nospecialize(ex)) = import_conditions!(Any[], ex)

function import_conditions!(out::Vector{Any}, @nospecialize(ex))
    if is_macro_call(ex, (STATIC_MACRO,))
        import_conditions!(out, ex.args[end])
    elseif Meta.isexpr(ex, (:if, :elseif))
        push!(out, ex.args[1])
        foreach(branch -> import_conditions!(out, branch), ex.args[2:end])
    elseif Meta.isexpr(ex, :block)
        foreach(a -> import_conditions!(out, a), ex.args)
    end
    return out
end

is_export(@nospecialize(ex)) = Meta.isexpr(ex, (:export, :public))

"""
    PublicName

A name that a module of the package declares public: where (the file, and
the modules inside it, as in `Definition`), whether it is `export`ed or only
`public`, and the name.  `using` brings in the exported names only, and only
those of the module that it names.
"""
struct PublicName
    file::String
    mod::String
    exported::Bool
    name::Symbol
end

"""
    public_names(definitions) -> Set{PublicName}

What the `export` and `public` definitions declare.
"""
function public_names(definitions::Vector{Definition})
    out = Set{PublicName}()
    for d in definitions
        d.kind == EXPORT_KIND || continue
        ex = Meta.parse(d.text)
        for n in ex.args
            n isa Symbol && push!(out, PublicName(d.file, d.mod, ex.head === :export, n))
        end
    end
    return out
end

# ------------------------------------------------------------------------ names

function symbols!(out::Set{Symbol}, @nospecialize(x))
    if x isa Symbol
        push!(out, x)
    elseif x isa QuoteNode
        symbols!(out, x.value)
    elseif x isa Expr
        foreach(a -> symbols!(out, a), x.args)
    end
    return out
end

# The names in the code that `ex` builds: inside `quote ... end` and `:(...)`.
function quoted_symbols!(out::Set{Symbol}, @nospecialize(x))
    if Meta.isexpr(x, :quote) || x isa QuoteNode
        symbols!(out, x)
    elseif x isa Expr
        foreach(a -> quoted_symbols!(out, a), x.args)
    end
    return out
end

# ------------------------------------------------------------------- collecting

"""
    expr_text(ex) -> String

The code of `ex` as text without line numbers, so that code that moves to
other lines keeps its text.  A macro call holds the line where it is written
(`#= file:line =# @m ...`), which `Base.remove_linenums!` keeps: it goes too.
"""
expr_text(@nospecialize(ex))::String = string(without_macro_lines!(Base.remove_linenums!(deepcopy(ex))))

function without_macro_lines!(@nospecialize(ex))
    ex isa Expr || return ex
    if ex.head === :macrocall && length(ex.args) >= 2 && ex.args[2] isa LineNumberNode
        ex.args[2] = nothing
    end
    foreach(without_macro_lines!, ex.args)
    return ex
end

function definition_of(file::String, mod::String, @nospecialize(def))
    type = type_definition(def)
    type === nothing || return Definition(TYPE_KIND, file, mod, type_name(type), expr_text(without_docs(shape(def))))
    kind = is_import(def) ? IMPORT_KIND : is_export(def) ? EXPORT_KIND : OTHER_KIND
    return Definition(kind, file, mod, NO_NAME, expr_text(without_docs(def)))
end

# The prefix of the `other` definition of a condition of an import.
const CONDITION_PREFIX = "if "

# Collects the definitions of `ex`, which is inside the modules `mod` of `file`.
function collect!(s::Sources, file::String, mod::String, @nospecialize(ex))
    if Meta.isexpr(ex, (:toplevel, :block))
        for a in ex.args
            a isa LineNumberNode || collect!(s, file, mod, a)
        end
    elseif Meta.isexpr(ex, :module)
        # The header (`module`/`baremodule` and the name), then the body.
        name = ex.args[2]
        push!(s.definitions, Definition(OTHER_KIND, file, mod, NO_NAME, string(ex.args[1] ? "module " : "baremodule ", name)))
        collect!(s, file, inner_module(mod, name), ex.args[3])
    elseif calls_macro(ex, s.shadowed)
        # A macro of the package with the name of one that the classification
        # knows: what it does is the package's.
        push!(s.definitions, Definition(OTHER_KIND, file, mod, NO_NAME, expr_text(ex)))
        symbols!(s.names, ex)
    elseif !(ex isa LineNumberNode || is_bare_doc(ex))
        def = without_doc(ex)
        if is_method_definition(def)
            quoted_symbols!(s.names, def)
        else
            d = definition_of(file, mod, def)
            push!(s.definitions, d)
            if d.kind == IMPORT_KIND
                # What an import makes a name mean shows where the name is used;
                # the conditions of its `if` blocks run.
                for c in import_conditions(def)
                    push!(s.definitions, Definition(OTHER_KIND, file, mod, NO_NAME, CONDITION_PREFIX * expr_text(c)))
                    symbols!(s.names, c)
                end
            else
                symbols!(s.names, without_docs(def))
            end
        end
    end
    return s
end

"""
    package_sources(dir) -> Sources

The definitions that are not methods in the Julia files under `src/` and
`ext/` of the package at `dir`, files in sorted order and definitions in
the order of each file, and the names their code uses.  A file that does
not parse is one `other` definition that says so.
"""
function package_sources(dir::AbstractString)
    parsed = Pair{String,Any}[]
    for sub in PACKAGE_DIRECTORIES
        root = joinpath(dir, sub)
        isdir(root) || continue
        files = String[]
        for (path, _, names) in walkdir(root), name in names
            endswith(name, ".jl") && push!(files, joinpath(path, name))
        end
        for file in sort!(files)
            rel = relpath(file, dir)
            code = try
                Meta.parseall(read(file, String); filename=rel)
            catch err
                ParseFailure(sprint(showerror, err))
            end
            push!(parsed, rel => code)
        end
    end
    shadowed = Set{Symbol}()
    for (_, code) in parsed
        code isa ParseFailure || union!(shadowed, own_macros(code))
    end
    s = Sources(intersect!(shadowed, KNOWN_MACROS))
    for (rel, code) in parsed
        if code isa ParseFailure
            push!(s.definitions, Definition(OTHER_KIND, rel, "", NO_NAME, string("does not parse: ", code.message)))
        else
            collect!(s, rel, "", code)
        end
    end
    return s
end

# A file that `Meta.parseall` could not read.
struct ParseFailure
    message::String
end
