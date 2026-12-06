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
    catch err
        rethrow_interrupt(err)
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
const EXPANDED_MACRO_MODULES = BASE_AND_CORE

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
    catch err
        rethrow_interrupt(err)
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
# and what the top-level code that calls it expands to by `macro_change`.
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
