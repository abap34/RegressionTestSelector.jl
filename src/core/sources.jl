@enum DefinitionKind TYPE_KIND IMPORT_KIND EXPORT_KIND OTHER_KIND

"""
    Definition

A definition of the package that is not a method: its kind, its file
(relative to the package), the module that holds it (the `path` of its
`Scope`), its name (of a type, or of the module that a `module` header
opens; empty otherwise), its code as text, for a type in a recording the
types it named then (`Module.Name`), and, for an `other` definition read
from the package, the names that its code uses (`uses_of`; empty for one
read from a recording).
"""
struct Definition
    kind::DefinitionKind
    file::String
    mod::String
    name::Symbol
    text::String
    qualified::Vector{String}
    uses::Vector{Symbol}
end

Definition(kind::DefinitionKind, file::String, mod::String, name::Symbol, text::String,
    qualified::Vector{String}=String[]) = Definition(kind, file, mod, name, text, qualified, Symbol[])

const NO_NAME = Symbol("")

"""
    Scope

Where a top-level statement is: its module, when it is known, and the name
of that module as text.  The name is the full name of the module (`Pkg.Sub`)
when the module is known; else the modules that hold the statement inside
its file (`A.B` inside `module A` and `module B` in it; empty at the top of
the file).
"""
struct Scope
    mod::Union{Module,Nothing}
    path::String
end

Scope(mod::Module) = Scope(mod, string(mod))

# The scope inside `module name ... end` in `scope`: the module of that name
# that the module of `scope` holds, when there is one.
function inner(scope::Scope, name::Symbol)
    mod = scope.mod
    if mod !== nothing && isdefinedglobal(mod, name)
        child = getglobal(mod, name)
        child isa Module && parentmodule(child) === mod && return Scope(child)
    end
    return Scope(nothing, isempty(scope.path) ? String(name) : string(scope.path, '.', name))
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
# The expression of the text of a definition, or nothing when the text does
# not parse: the text that `expr_text` prints of some code is no syntax
# (`(g::AG)::!IsDirected` of `@traitfn`).
function parsed_text(text::AbstractString)
    try
        return Meta.parse(text)
    catch
        return nothing
    end
end

function public_names(definitions::Vector{Definition})
    out = Set{PublicName}()
    for d in definitions
        d.kind == EXPORT_KIND || continue
        ex = parsed_text(d.text)
        Meta.isexpr(ex, (:export, :public)) || continue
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

# A type definition, an import or an export, of the kind its form says.
function definition_of(file::String, scope::Scope, @nospecialize(def))
    type = type_definition(def)
    type === nothing || return Definition(TYPE_KIND, file, scope.path, type_name(type), expr_text(without_docs(shape(def))))
    return Definition(is_import(def) ? IMPORT_KIND : EXPORT_KIND, file, scope.path, NO_NAME, expr_text(without_docs(def)))
end

is_module_definition(@nospecialize(ex)) = Meta.isexpr(ex, :module, 3) && ex.args[2] isa Symbol

# An `other` definition in `scope`, whose code is `text` and uses `uses`.
other_definition(file::String, scope::Scope, text::String, uses::Vector{Symbol}) =
    Definition(OTHER_KIND, file, scope.path, NO_NAME, text, String[], uses)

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
        # (`binding_owner`) and the methods that exist.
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

# ----------------------------------------------------------------- lowered code

"""
    lowered(scope, ex, macros=false) -> Union{Core.CodeInfo,Nothing}

The code of the top-level statement `ex` as lowering makes it in the module
of `scope` (`Meta.lower`: macros expanded, names resolved), or nothing: when
the module is not known, when `ex` calls a macro that may not be expanded
(`expands_only_known_macros`, unless `macros`: `ASSUME_MACROS`), when
lowering fails, and for a statement that lowering leaves to the top level.
"""
function lowered(scope::Scope, @nospecialize(ex), macros::Bool=false)
    mod = scope.mod
    (mod === nothing || !(macros || expands_only_known_macros(mod, ex))) && return nothing
    code = try
        Meta.lower(mod, ex)
    catch
        return nothing
    end
    return Meta.isexpr(code, :thunk, 1) && code.args[1] isa Core.CodeInfo ? code.args[1]::Core.CodeInfo : nothing
end

# The modules whose macros a statement is lowered with.  Lowering expands
# the macros of a statement in the loaded package, in the test process before
# the test items run: a macro of the package or of another package may change
# what the tests see (count its expansions, define a global, register a name),
# and what it does while it expands is not in the code that it returns.  The
# macros of `Base` and `Core` do neither.
const EXPANDED_MACRO_MODULES = (Base, Core)

"""
    expands_only_known_macros(mod, ex) -> Bool

Whether every macro that `ex` calls, as `mod` names it, is one of the
modules `EXPANDED_MACRO_MODULES`.  The macros in quoted code count too,
although lowering does not expand them, so that no macro is missed.
"""
function expands_only_known_macros(mod::Module, @nospecialize(ex))
    ex isa Expr || return true
    if ex.head === :macrocall
        f = resolved(mod, ex.args[1])
        (f isa Function && Base.moduleroot(parentmodule(f)) in EXPANDED_MACRO_MODULES) || return false
    end
    return all(a -> expands_only_known_macros(mod, a), ex.args)
end

"""
    expanded_toplevel(scope, ex, macros=false) -> Union{Expr,Nothing}

The statements that `ex`, a call of a macro of `EXPANDED_MACRO_MODULES` (of
any module when `macros`: `ASSUME_MACROS`) in the module of `scope`, expands
to when it returns top-level code of its own (`Expr(:toplevel, ...)`) or an
`export` or `public` statement, or nothing.
"""
function expanded_toplevel(scope::Scope, @nospecialize(ex), macros::Bool=false)
    mod = scope.mod
    (mod === nothing || !Meta.isexpr(ex, :macrocall) || !(macros || expands_only_known_macros(mod, ex))) && return nothing
    expanded = try
        macroexpand(mod, ex)
    catch
        return nothing
    end
    Meta.isexpr(expanded, :toplevel) && return expanded
    return is_export(unhygienic(expanded)) ? Expr(:toplevel, expanded) : nothing
end

# `ex` without the scopes and escapes that the expansion of a macro leaves,
# and a module that it holds by its name (`Base.@deprecate_binding` passes
# the module of the call).
function unhygienic(@nospecialize(ex))
    ex isa Module && return Symbol(string(ex))
    ex isa Expr || return ex
    Meta.isexpr(ex, (Symbol("hygienic-scope"), :escape)) && return unhygienic(ex.args[1])
    return Expr(ex.head, Any[unhygienic(a) for a in ex.args]...)
end

# What a statement of lowered top-level code does (`defines_only_methods`).
@enum StatementRole DEFINES_METHOD BUILDS_METHOD DOES_OTHER

# The functions that lowering calls to build the signature of a method: types,
# type variables, the tuples of them, the type of a keyword sorter, and the
# type of the keyword arguments that `kw...` collects (`Base.pairs` of
# `NamedTuple`, whose value is a type of Base).
const SIGNATURE_FUNCTIONS = (Core.svec, Core.apply_type, Core.TypeVar, Core.UnionAll, Core.typeof, Core.TypeEqOf,
    Core.kwftype, Core.ifelse, Base.pairs)

# The functions with which lowering defines the type of a closure, which it
# names with a `#` (`made_up`): flisp in a thunk of its own, JuliaLowering in
# one call.
const CLOSURE_TYPE_FUNCTIONS = (Core._structtype, Core._setsuper!, Core._typebody!, Core.declare_const)
const CLOSURE_TYPE_CALL = Base.JuliaLowering.eval_closure_type

# The functions that the condition of an `if` that only defines methods may
# call: comparisons, the version of Julia, the system and whether a name is
# defined.  Which methods it defined is in their digests (`method_digest`).
const CONDITION_FUNCTIONS = (Base.:>=, Base.:<=, Base.:>, Base.:<, Base.:(==), Base.:!=, Base.:!, Core.:(===),
    Base.isequal, Base.isless, Core.isdefined, Core.isdefinedglobal, Base.Sys.iswindows, Base.Sys.isapple,
    Base.Sys.islinux, Base.Sys.isunix, Base.Sys.isbsd)

"""
    defines_only_methods(code, mod) -> Bool

Whether the lowered top-level `code` of `mod` defines methods and does
nothing else: it calls `Core.define_method`, the functions that build the
signatures (`SIGNATURE_FUNCTIONS`, `getproperty` of a module), and those that
declare a function (`Core.declare_global` of one) or define the type of a
closure.  A macro runs while the package loads, on code that is not a
method: a statement that defines one does more.
"""
function defines_only_methods(code::Core.CodeInfo, mod::Module)
    defines = false
    for stmt in code.code
        role = statement_role(code, mod, stmt, false)
        role == DOES_OTHER && return false
        defines |= role == DEFINES_METHOD
    end
    return defines
end

# `closure_type`: in the thunk of its own that defines the type of a closure.
function statement_role(code::Core.CodeInfo, mod::Module, @nospecialize(stmt), closure_type::Bool)
    if Meta.isexpr(stmt, :call)
        return call_role(code, mod, stmt, closure_type)
    elseif Meta.isexpr(stmt, (:latestworld, :meta)) || (!closure_type && stmt isa Union{Core.GotoIfNot,Core.GotoNode})
        # `Expr(:meta, :doc)` is where `Base.@__doc__` in the expansion of a
        # macro lets a docstring attach (`SimpleTraits.@traitfn`): it runs nothing.
        return BUILDS_METHOD
    elseif Meta.isexpr(stmt, :(=), 2) && stmt.args[1] isa Core.SlotNumber
        return statement_role(code, mod, stmt.args[2], closure_type)
    elseif Meta.isexpr(stmt, :thunk, 1) && stmt.args[1] isa Core.CodeInfo && !closure_type
        inner = stmt.args[1]::Core.CodeInfo
        return all(s -> statement_role(inner, mod, s, true) == BUILDS_METHOD, inner.code) ? BUILDS_METHOD : DOES_OTHER
    elseif stmt isa Union{Core.ReturnNode,GlobalRef,QuoteNode,Core.SSAValue,Core.SlotNumber,Nothing,Number,String}
        return BUILDS_METHOD
    end
    return DOES_OTHER
end

function call_role(code::Core.CodeInfo, mod::Module, ex::Expr, closure_type::Bool)
    callee = value_of(code, ex.args[1])
    callee === nothing && return DOES_OTHER
    f = something(callee)
    if f === Core.define_method
        return closure_type || may_define_macro(code, ex) ? DOES_OTHER : DEFINES_METHOD
    elseif any(g -> g === f, SIGNATURE_FUNCTIONS) || (!closure_type && any(g -> g === f, CONDITION_FUNCTIONS))
        return BUILDS_METHOD
    elseif f === getproperty
        return length(ex.args) == 3 && known_value(code, ex.args[2]) isa Module ? BUILDS_METHOD : DOES_OTHER
    elseif f === Core.declare_global
        return !closure_type && declares_function(code, mod, ex) ? BUILDS_METHOD : DOES_OTHER
    elseif f === CLOSURE_TYPE_CALL || (closure_type && any(g -> g === f, CLOSURE_TYPE_FUNCTIONS))
        return defines_closure_type(code, mod, f, ex) ? BUILDS_METHOD : DOES_OTHER
    end
    return DOES_OTHER
end

# Whether `Core.define_method(mod, f, ...)` defines a method whose name is
# not known.  It is named by a symbol, a global or a global of a module; a
# closure has none (`false`, `nothing`).  Names are compared and not values:
# lowering numbers the names it makes up again (`#f#9`), which the loaded
# package may not have.  A method of a macro (`@m`) is followed as any other,
# and what the top-level code that calls it expands to by `macro_reason`.
function may_define_macro(code::Core.CodeInfo, ex::Expr)
    length(ex.args) >= 3 || return true
    f = ex.args[3]
    (f === false || f === nothing) && return false
    return defined_name(code, f) === nothing
end

function defined_name(code::Core.CodeInfo, @nospecialize(x))
    x isa Symbol && return x
    x isa GlobalRef && return x.name
    x isa QuoteNode && return x.value isa Symbol ? x.value : nothing
    x isa Core.SSAValue || return nothing
    stmt = code.code[x.id]
    (stmt isa GlobalRef || stmt isa QuoteNode) && return defined_name(code, stmt)
    Meta.isexpr(stmt, :call, 3) && known_value(code, stmt.args[1]) === getproperty &&
        return defined_name(code, stmt.args[3])
    return nothing
end

# Whether `Core.declare_global(mod, name, ...)` declares a function: one that
# `mod` binds now, or one whose name lowering made up (a generator).
function declares_function(code::Core.CodeInfo, mod::Module, ex::Expr)
    length(ex.args) >= 3 || return false
    known_value(code, ex.args[2]) === mod || return false
    name = known_value(code, ex.args[3])
    name isa Symbol || return false
    return made_up(name) || (isdefinedglobal(mod, name) && getglobal(mod, name) isa Function)
end

# Whether a call that defines the type of a closure defines one in `mod` whose
# name lowering made up.  The calls that set its supertype and its fields act
# on the type that the same thunk made.
function defines_closure_type(code::Core.CodeInfo, mod::Module, @nospecialize(f), ex::Expr)
    (f === Core._setsuper! || f === Core._typebody!) && return true
    length(ex.args) >= 3 || return false
    known_value(code, ex.args[2]) === mod || return false
    name = known_value(code, ex.args[3])
    return name isa Symbol && made_up(name)
end

"""
    value_of(code, x) -> Union{Some,Nothing}

The value of `x`, an argument in lowered `code`, when it is known without
running the code: a constant, a global, or a global of a module that is the
value of another (`Base.show`).
"""
function value_of(code::Core.CodeInfo, @nospecialize(x))
    if x isa GlobalRef
        return isdefinedglobal(x.mod, x.name) ? Some{Any}(getglobal(x.mod, x.name)) : nothing
    elseif x isa QuoteNode
        return Some{Any}(x.value)
    elseif x isa Core.SSAValue
        stmt = code.code[x.id]
        (stmt isa GlobalRef || stmt isa QuoteNode) && return value_of(code, stmt)
        Meta.isexpr(stmt, :call, 3) || return nothing
        known_value(code, stmt.args[1]) === getproperty || return nothing
        owner = known_value(code, stmt.args[2])
        name = known_value(code, stmt.args[3])
        return owner isa Module && name isa Symbol && isdefinedglobal(owner, name) ? Some{Any}(getglobal(owner, name)) :
               nothing
    elseif x isa Expr || x isa Core.SlotNumber || x isa Core.Argument
        return nothing
    end
    return Some{Any}(x)
end

# The value of `x` (`value_of`), or nothing when it is not known.
function known_value(code::Core.CodeInfo, @nospecialize(x))
    value = value_of(code, x)
    return value === nothing ? nothing : something(value)
end

"""
    uses_of(code) -> Vector{Symbol}

The names that lowered `code` uses, sorted: the globals that it reads or
defines, and the symbols that it quotes (`M.x` reads `:x` of `M`; the code
that it builds), also in the methods and closures that it defines.  Its
local variables are not among them.
"""
uses_of(code::Core.CodeInfo) = sort!(collect(uses!(Set{Symbol}(), code)))

function uses!(out::Set{Symbol}, @nospecialize(x))
    if x isa GlobalRef
        push!(out, x.name)
    elseif x isa Symbol
        push!(out, x)
    elseif x isa QuoteNode
        uses!(out, x.value)
    elseif x isa Expr
        foreach(a -> uses!(out, a), x.args)
    elseif x isa Core.CodeInfo
        foreach(a -> uses!(out, a), x.code)
    elseif x isa Tuple || x isa Core.SimpleVector
        foreach(a -> uses!(out, a), x)
    end
    return out
end

# ------------------------------------------------------------------------ files

"""
    SourceFile

A Julia file of the package: its path relative to the package, and where the
code at its top is (`Scope`).
"""
struct SourceFile
    path::String
    scope::Scope
end

"""
    source_files(t) -> Vector{SourceFile}

The Julia files of the package under test and of its loaded extensions, in
the order they were included when they were precompiled, each with the
module that included it: read from the header of the cache file, as Revise
reads it.  Then the other Julia files under `src/` and `ext/`, which the
package may include while it runs (in a function or `__init__`, with
Requires.jl, or in an extension that a test item loads), in modules that are
not known: the CI job leaves every one of them to the test process
(`followed_file`).  Without a cache file for one of the top modules, every
Julia file under `src/` and `ext/` (`walked_files`).
"""
function source_files(t::Target)
    files = SourceFile[]
    for top in top_modules(t)
        included = included_files(t, top)
        included === nothing && return walked_files(t.dir)
        append!(files, included)
    end
    listed = Set(f.path for f in files)
    append!(files, filter(f -> !(f.path in listed), walked_files(t.dir)))
    return files
end

# The top modules of the package: its own, then its extensions by name.
function top_modules(t::Target)
    extensions = sort!(Module[m for m in own_modules(t) if Base.moduleroot(m) === m && m !== t.root]; by=string)
    return Module[t.root; extensions]
end

"""
    included_files(t, top) -> Union{Vector{SourceFile},Nothing}

The files that `include` read when the top module `top` of the package was
precompiled, in order, or nothing when it was not loaded from a cache file.
The header of the cache file says which module included each file, as its
path below `top`; the file that defines `top` has no module of the package
(its code is read in `top`, whose name it binds: only `module` is there).
"""
function included_files(t::Target, top::Module)
    origin = get(Base.pkgorigins, Base.PkgId(top), nothing)
    (origin === nothing || origin.cachepath === nothing) && return nothing
    _, (_, sources, _) = try
        Base.parse_cache_header(origin.cachepath)
    catch
        return nothing
    end
    files = SourceFile[]
    for inc in sources
        scope = isempty(inc.id.name) ? Scope(top) : foldl(inner, Symbol.(inc.modpath); init=Scope(top))
        path = ispath(inc.filename) ? realpath(inc.filename) : inc.filename
        push!(files, SourceFile(relpath(path, t.dir), scope))
    end
    return files
end

"""
    walked_files(dir) -> Vector{SourceFile}

Every Julia file under `src/` and `ext/` of the package at `dir`, in sorted
order, in modules that are not known: their statements are classified as
they are written (`collect!`).  Each is named by the module that includes
it, as far as the literal `include`s say (`included_modules`).  For a
package loaded without a cache file (`--compiled-modules=no`), and for the
files that no cache file lists.
"""
function walked_files(dir::AbstractString)
    paths = String[]
    for sub in PACKAGE_DIRECTORIES
        root = joinpath(dir, sub)
        isdir(root) || continue
        found = String[]
        for (path, _, names) in walkdir(root), name in names
            last(splitext(name)) == JULIA_EXTENSION && push!(found, relpath(joinpath(path, name), dir))
        end
        append!(paths, sort!(found))
    end
    modules = included_modules(dir, paths)
    return SourceFile[SourceFile(p, Scope(nothing, get(modules, p, ""))) for p in paths]
end

# The literal `include`s in `ex`, which is inside the modules `mod` of a file
# (`A.B`; empty at its top), as the path that each names (relative to the
# directory of the file) and the modules that hold it.
function literal_includes!(out::Vector{Pair{String,String}}, @nospecialize(ex), mod::String)
    if Meta.isexpr(ex, (:toplevel, :block))
        foreach(a -> literal_includes!(out, a, mod), ex.args)
    elseif is_module_definition(without_doc(ex))
        def = without_doc(ex)::Expr
        literal_includes!(out, def.args[3], inner(Scope(nothing, mod), def.args[2]::Symbol).path)
    elseif is_literal_include(ex)
        push!(out, ex.args[2]::String => mod)
    end
    return out
end

"""
    included_modules(dir, paths) -> Dict{String,String}

The modules that include the files `paths` of the package at `dir` (relative
to it), as far as their literal `include`s say, by the path of each file
that another one includes.  A file that no other one includes is at the top
(""), and the file that `include("b.jl")` inside `module A` of a file in `M`
includes is in `M.A`.  These are the names that a cache file gives the modules
(`Scope`): the main file `src/P.jl` holds `module P`, and a file that it
includes there is in `P`.
"""
function included_modules(dir::AbstractString, paths::Vector{String})
    listed = Set(paths)
    includes = Dict{String,Vector{Pair{String,String}}}()
    for rel in paths
        code = parsed_file(dir, rel)
        code isa ParseFailure && continue
        includes[rel] = [normpath(joinpath(dirname(rel), file)) => mod
                         for (file, mod) in literal_includes!(Pair{String,String}[], code, "")]
    end
    included = Set(file for found in values(includes) for (file, _) in found)
    modules = Dict{String,String}(rel => "" for rel in paths if !(rel in included))
    queue = [rel for rel in paths if haskey(modules, rel)]
    k = 0
    while k < length(queue)
        k += 1
        rel = queue[k]
        for (file, mod) in get(includes, rel, Pair{String,String}[])
            (file in listed && !haskey(modules, file)) || continue
            outer = modules[rel]
            modules[file] = isempty(outer) ? mod : isempty(mod) ? outer : string(outer, '.', mod)
            push!(queue, file)
        end
    end
    return modules
end

"""
    package_sources(t, assume=()) -> Sources

The definitions that are not methods in the Julia files of the package under
test (`source_files`), and the names their code uses, as a recording that
assumes `assume` classifies them (`ASSUME_MACROS`).
"""
package_sources(t::Target, assume::Tuple{Vararg{Assumption}}=()) =
    sources_of(t.dir, source_files(t); macros=ASSUME_MACROS in assume)

"""
    sources_of(dir, files; macros=false) -> Sources

The definitions that are not methods in `files` of the package at `dir`, in
the order of the files and of each file, and the names their code uses.  A
file that does not parse is one `other` definition that says so.
"""
function sources_of(dir::AbstractString, files::Vector{SourceFile}; macros::Bool=false)
    parsed = Any[parsed_file(dir, f.path) for f in files]
    shadowed = Set{Symbol}()
    for code in parsed
        code isa ParseFailure || union!(shadowed, own_macros(code))
    end
    s = Sources(intersect!(shadowed, KNOWN_MACROS); macros)
    for (f, code) in zip(files, parsed)
        if code isa ParseFailure
            push!(s.definitions, other_definition(f.path, f.scope, string("does not parse: ", code.message), Symbol[]))
        else
            collect!(s, f.path, f.scope, code)
        end
    end
    return s
end

function parsed_file(dir::AbstractString, rel::String)
    try
        return Meta.parseall(read(joinpath(dir, rel), String); filename=rel)
    catch err
        return ParseFailure(sprint(showerror, err))
    end
end

# A file that `Meta.parseall` could not read.
struct ParseFailure
    message::String
end
