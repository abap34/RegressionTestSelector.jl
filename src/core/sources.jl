@enum DefinitionKind TYPE_KIND IMPORT_KIND EXPORT_KIND OTHER_KIND

"""
    Definition

A definition of the package that is not a method: its kind, its file
(relative to the package), the module that holds it (the `path` of its
`Scope`), its name (of a type, or of the module that a `module` header
opens; empty otherwise), its code as text, for a type in a recording the
types it named then, and, for an `other` definition read from the package,
the names that its code uses (`uses_of`; empty for one read from a
recording).
"""
struct Definition
    kind::DefinitionKind
    file::String
    mod::ModulePath
    name::Symbol
    text::String
    qualified::Vector{QualifiedName}
    uses::Vector{Symbol}
end

Definition(kind::DefinitionKind, file::String, mod::ModulePath, name::Symbol, text::String,
    qualified::Vector{QualifiedName}=QualifiedName[]) = Definition(kind, file, mod, name, text, qualified, Symbol[])

const NO_NAME = Symbol("")

"""
    Scope

Where a top-level statement is: its module, when it is known, and the path
of that module.  The path is the full name of the module (`(:Pkg, :Sub)`)
when the module is known; else the modules that hold the statement inside
its file (`(:A, :B)` inside `module A` and `module B` in it; empty at the
top of the file).
"""
struct Scope
    mod::Union{Module,Nothing}
    path::ModulePath
end

Scope(mod::Module) = Scope(mod, fullname(mod))

# The scope inside `module name ... end` in `scope`: the module of that name
# that the module of `scope` holds, when there is one.
function inner(scope::Scope, name::Symbol)
    mod = scope.mod
    if mod !== nothing && isdefinedglobal(mod, name)
        child = getglobal(mod, name)
        child isa Module && parentmodule(child) === mod && return Scope(child)
    end
    return Scope(nothing, (scope.path..., name))
end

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
    # Whether the macros of every module are expanded (`ASSUME_MACROS`).
    macros::Bool
end

Sources(shadowed::Set{Symbol}=Set{Symbol}(); macros::Bool=false) = Sources(Definition[], Set{Symbol}(), shadowed, macros)

# Macros that leave a method definition a method definition, as it is written:
# for the inner constructors in the body of a type (`shape`), and for a
# top-level statement that cannot be lowered.  Else a top-level statement is a
# method definition when its lowered code says so (`defines_only_methods`).
const TRANSPARENT_MACROS = (Symbol("@inline"), Symbol("@noinline"), Symbol("@propagate_inbounds"),
    Symbol("@constprop"), Symbol("@assume_effects"), Symbol("@nospecializeinfer"), Symbol("@generated"))

# Macros that leave a type definition a type definition (with its fields' defaults).
const TYPE_MACROS = (Symbol("@kwdef"),)

const DOC_MACRO = Symbol("@doc")
const STATIC_MACRO = Symbol("@static")

# The macros whose effect the classification of definitions knows.
const KNOWN_MACROS = (TRANSPARENT_MACROS..., TYPE_MACROS..., DOC_MACRO, STATIC_MACRO)

# The names of the modules whose macros those are.
const BASE_MODULES = map(nameof, BASE_AND_CORE)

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
# definitions has the docstrings of what it defines inside.  A string that
# a block holds before its last statement is one that did not attach (a
# comment between it and the definition), whose value is not used.
function without_docs(@nospecialize(ex))
    ex isa Expr || return ex
    inner = without_doc(ex)
    inner === ex || return without_docs(inner)
    args = ex.head === :block ? Any[a for (i, a) in enumerate(ex.args) if i == lastindex(ex.args) || !is_string(a)] : ex.args
    return Expr(ex.head, Any[without_docs(a) for a in args]...)
end

is_string(@nospecialize(x)) = x isa String || Meta.isexpr(x, :string)

# A docstring that is an item of its own: `@doc "..." f` or `"..." f`.
is_bare_doc(@nospecialize(ex)) =
    is_macro_call(ex, (DOC_MACRO,)) && length(ex.args) == 4 && (ex.args[4] isa Symbol || Meta.isexpr(ex.args[4], :.))

# `f(x) = ...`, `function f(x) ... end`, `macro m(x) ... end`, with `where`
# and a return type, under macros that keep it a method definition: as it is
# written.
function is_method_definition(@nospecialize(ex))
    is_macro_call(ex, TRANSPARENT_MACROS) && return is_method_definition(ex.args[end])
    (Meta.isexpr(ex, (:function, :macro)) || Meta.isexpr(ex, :(=), 2)) || return false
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
    pure_if_leaves(scope, ex) -> Union{Vector{Any},Nothing}

The imports and method definitions of `ex`, an `if` (also `@static if`)
whose conditions, in the module of `scope`, only call `CONDITION_FUNCTIONS`
(`pure_condition`) and whose branches hold only imports, methods
(`defines_only_methods`) and such `if` blocks; else nothing.
"""
function pure_if_leaves(scope::Scope, @nospecialize(ex))
    scope.mod === nothing && return nothing
    is_macro_call(ex, (STATIC_MACRO,)) && return pure_if_leaves(scope, ex.args[end])
    Meta.isexpr(ex, (:if, :elseif)) || return nothing
    leaves = Any[]
    return pure_if_leaves!(leaves, scope, ex) ? leaves : nothing
end

function pure_if_leaves!(leaves::Vector{Any}, scope::Scope, @nospecialize(ex))
    if Meta.isexpr(ex, (:if, :elseif))
        pure_condition(scope, ex.args[1]) || return false
        return all(branch -> pure_if_leaves!(leaves, scope, branch), ex.args[2:end])
    elseif Meta.isexpr(ex, :block)
        return all(a -> a isa LineNumberNode || pure_if_leaves!(leaves, scope, a), ex.args)
    elseif Meta.isexpr(ex, (:using, :import))
        push!(leaves, ex)
        return true
    end
    def = without_doc(ex)
    code = lowered(scope, def)
    (code !== nothing && defines_only_methods(code, scope.mod::Module)) || return false
    push!(leaves, def)
    return true
end

# Whether the condition `c` of an `if` (in a block with its line, after
# `elseif`) runs nothing but `CONDITION_FUNCTIONS`, as lowered in the module
# of `scope`.
function pure_condition(scope::Scope, @nospecialize(c))
    Meta.isexpr(c, :block) && (c = Expr(:block, filter(a -> !(a isa LineNumberNode), c.args)...))
    Meta.isexpr(c, :block, 1) && (c = c.args[1])
    c isa Bool && return true
    code = lowered(scope, c)
    code === nothing && return false
    return all(st -> statement_role(code, scope.mod::Module, st, false) != DOES_OTHER, code.code)
end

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

# The expression of the text of a definition, or nothing when the text does
# not parse: the text that `expr_text` prints of some code is no syntax
# (`(g::AG)::!IsDirected` of `@traitfn`).
function parsed_text(text::AbstractString)
    try
        return Meta.parse(text)
    catch err
        rethrow_interrupt(err)
        return nothing
    end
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

# A type definition, an import or an export, of the kind its form says.
function definition_of(file::String, scope::Scope, @nospecialize(def))
    type = type_definition(def)
    type === nothing || return Definition(TYPE_KIND, file, scope.path, type_name(type), expr_text(without_docs(shape(def))))
    return Definition(is_import(def) ? IMPORT_KIND : EXPORT_KIND, file, scope.path, NO_NAME, expr_text(without_docs(def)))
end

is_module_definition(@nospecialize(ex)) = Meta.isexpr(ex, :module, 3) && ex.args[2] isa Symbol

# An `other` definition in `scope`, whose code is `text` and uses `uses`.
other_definition(file::String, scope::Scope, text::String, uses::Vector{Symbol}) =
    Definition(OTHER_KIND, file, scope.path, NO_NAME, text, QualifiedName[], uses)

# The names that code which is not lowered may use: all of its symbols.
all_symbols(@nospecialize(ex)) = sort!(collect(symbols!(Set{Symbol}(), ex)))

# The prefix of the `other` definition of a condition of an import.
const CONDITION_PREFIX = "if "

"""
    collect!(s, file, scope, ex) -> Sources

Collect the definitions of `ex`, which is in `scope` of `file`, and the names
that they use.  A statement whose lowered code only defines methods
(`defines_only_methods`) is no definition: its methods are followed by their
code (`method_digest`), and the names of the code that it quotes are kept.
A statement that is not lowered (`lowered`: its module is not known, or it
calls a macro that is not one of `Base` or `Core`) is a method definition
when it is written as one (`is_method_definition`).  A recording and a
selection that classify a statement differently see an `other` definition
change, and every test item runs.
"""
function collect!(s::Sources, file::String, scope::Scope, @nospecialize(ex))
    if Meta.isexpr(ex, (:toplevel, :block))
        for a in ex.args
            a isa LineNumberNode || collect!(s, file, scope, a)
        end
    elseif is_module_definition(ex) || (!(DOC_MACRO in s.shadowed) && is_module_definition(without_doc(ex)))
        # The header (`module`/`baremodule` and the name), then the body; a
        # docstring of the module is left out.
        def = without_doc(ex)::Expr
        name = def.args[2]::Symbol
        push!(s.definitions, Definition(OTHER_KIND, file, scope.path, name, module_header(def.args[1], name)))
        collect!(s, file, inner(scope, name), def.args[3])
    elseif calls_macro(ex, s.shadowed)
        # A macro of the package with the name of one that the classification
        # knows: what it does is the package's.
        uses = all_symbols(ex)
        push!(s.definitions, other_definition(file, scope, expr_text(ex), uses))
        union!(s.names, uses)
    elseif !(ex isa LineNumberNode || is_bare_doc(ex))
        collect_statement!(s, file, scope, without_doc(ex))
    end
    return s
end

# The text of the definition of a module, which is its header alone.
const MODULE_HEADERS = Dict(true => "module ", false => "baremodule ")
module_header(regular::Bool, name::Symbol) = string(MODULE_HEADERS[regular], name)
is_module_header(d::Definition) = d.kind == OTHER_KIND && d.name !== NO_NAME

# `lowerable`: what is lowered in place of `def`, as a macro expanded it.
function collect_statement!(s::Sources, file::String, scope::Scope, @nospecialize(def), @nospecialize(lowerable=def))
    leaves = pure_if_leaves(scope, def)
    if leaves !== nothing
        # An `if` whose conditions run nothing but compare versions and ask
        # the system or what is defined, of imports and methods: which ones
        # it made is what the names mean in the code of the methods
        # (`binding_meaning`) and the methods that exist.
        for leaf in leaves
            if is_import(leaf)
                push!(s.definitions, definition_of(file, scope, leaf))
            else
                quoted_symbols!(s.names, leaf)
            end
        end
    elseif is_import(def)
        push!(s.definitions, definition_of(file, scope, def))
        # What an import makes a name mean shows where the name is used;
        # the conditions of its `if` blocks run.
        for c in import_conditions(def)
            uses = all_symbols(c)
            push!(s.definitions, other_definition(file, scope, CONDITION_PREFIX * expr_text(c), uses))
            union!(s.names, uses)
        end
    elseif type_definition(def) !== nothing || is_export(def)
        push!(s.definitions, definition_of(file, scope, def))
        symbols!(s.names, without_docs(def))
    elseif (expanded = expanded_toplevel(scope, def, s.macros)) !== nothing
        # A macro of `Base` that returns statements of their own
        # (`@deprecate`: an `export` and a method): each is classified, as
        # it is written without the scopes of the expansion, and lowered with them.
        for part in expanded.args
            written = unhygienic(part)
            (written === nothing || written isa LineNumberNode) && continue
            collect_statement!(s, file, scope, written, part)
        end
    else
        code = lowered(scope, lowerable, s.macros)
        if code === nothing ? is_method_definition(def) : defines_only_methods(code, scope.mod::Module)
            quoted_symbols!(s.names, def)
            return s
        end
        # The names that it is written with, which include the macros that it
        # calls and the names that the expansion of one may have evaluated
        # away (`@static`), and those of its lowered code.
        uses = all_symbols(without_docs(def))
        code === nothing || (uses = sort!(union(uses, uses_of(code))))
        push!(s.definitions, other_definition(file, scope, expr_text(without_docs(def)), uses))
        union!(s.names, uses)
    end
    return s
end
