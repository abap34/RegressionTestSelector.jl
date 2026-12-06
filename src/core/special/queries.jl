# Questions to the method tables and to the names of modules, which a test
# item may ask without dispatching to what they are about: `methods(f)`,
# `hasmethod(f, t)`, `applicable(f, x)`, `which`, `names(M)`, a test of
# ambiguities over a module, or a call that is expected to throw a
# `MethodError`.  Their answers change when a method is added or removed, or
# when a name is exported or no longer, also where no recorded call can reach
# the change.  A test item that asks one runs then (`Reflection`).

"""
    QueryClass

What a question asks about, which says what changes its answer
(`reason` of `Reflection`): every method (`WHOLE_TABLE`: any method added or gone);
the methods of a function for some types (`SOME_METHODS`: a method added
or gone that names a type or function that the test item names or calls
with); the names of a module (`MODULE_NAMES`: an export that changed);
whether a name that `show` prints is visible, which it asks only for what
it prints (`PRINTED_NAMES`: an export that changed of a name that the test
item names, calls with or reaches).
"""
@enum QueryClass WHOLE_TABLE SOME_METHODS MODULE_NAMES PRINTED_NAMES

"""
    Query

A question that a test item asks (`QueryClass`), and what asks it: a global
that its code means (`asker`, `Base.hasmethod`: `named_query`), or a method
of another package that its run reached (`asker`, `Base.which`), with what
that method calls (`calls`, `:jl_gf_invoke_lookup`: `table_query`), which
is nothing for a global.  The asker is nothing for code that cannot be read,
which asks every question.
"""
struct Query
    class::QueryClass
    asker::Union{Nothing,QualifiedName}
    calls::Union{Nothing,Symbol}
end

Query(class::QueryClass, asker::Union{Nothing,QualifiedName}) = Query(class, asker, nothing)

# Whether the run of the test item reached the question (`table_query`), not its code.
reached_query(q::Query) = q.calls !== nothing

# The question as one of the class `class`.
with_class(q::Query, class::QueryClass) = Query(class, q.asker, q.calls)

# The order in which a recording keeps the questions.
query_order(q::Query) =
    (Int(q.class), q.asker === nothing ? ((), Symbol()) : name_order(q.asker), something(q.calls, Symbol()))

# The question for a person: `methods: Base.hasmethod`, `methods: Base.which calls jl_gf_invoke_lookup`.
const QUERY_CLASS_TEXT = Dict(WHOLE_TABLE => "all methods", SOME_METHODS => "methods", MODULE_NAMES => "names",
    PRINTED_NAMES => "printed names")
const UNREAD_ASKER_TEXT = "code that cannot be read"
query_text(q::Query) = string(QUERY_CLASS_TEXT[q.class], ": ", q.asker === nothing ? UNREAD_ASKER_TEXT : name_text(q.asker),
    reached_query(q) ? string(" calls ", q.calls) : "")

# A list of questions as the strings of a record (`list`), three by question
# (the asker as its list, `name_list`; empty where there is none), and back.
query_strings(qs::Vector{Query}) = String[s for q in qs for s in (string(Int(q.class)),
    q.asker === nothing ? "" : name_list(q.asker), q.calls === nothing ? "" : String(q.calls))]
read_queries(v::Vector{String}) =
    Query[Query(QueryClass(parse(Int, v[i])), isempty(v[i + 1]) ? nothing : read_name_list(v[i + 1]),
                isempty(v[i + 2]) ? nothing : Symbol(v[i + 2])) for i in 1:3:length(v)]

# The functions of the runtime that answer such questions, which Julia code
# calls with `ccall`, and the builtins that do, by class.
const TABLE_QUERY_CALLS = Dict(:jl_matching_methods => SOME_METHODS, :jl_gf_invoke_lookup => SOME_METHODS,
    :jl_gf_invoke_lookup_worlds => SOME_METHODS, :jl_module_names => MODULE_NAMES, :jl_module_exports_p => MODULE_NAMES,
    :jl_module_public_p => MODULE_NAMES, :jl_is_binding_deprecated => MODULE_NAMES,
    :jl_get_module_of_binding => MODULE_NAMES)
const TABLE_QUERY_BUILTINS = Dict(:applicable => SOME_METHODS)
# The global method table, whose methods code may walk itself
# (`Base.visit(f, Core.methodtable)`).
const METHOD_TABLE = GlobalRef(Core, :methodtable)

# The globals that ask such a question when the code of a test item means
# them (`CodeNames`), by the package that defines them and their name, by
# class: the builtins, which leave no dispatch to follow, the functions, and
# the exception of a call that no method matches.
const INTERACTIVE_UTILS = Base.PkgId(Base.UUID("b77e0a4c-d291-57a0-90e8-8db25a27a240"), "InteractiveUtils")
const TABLE_QUERY_GLOBALS = Dict{Tuple{Base.PkgId,Symbol},QueryClass}(
    (Base.PkgId(Test), :detect_ambiguities) => WHOLE_TABLE, (Base.PkgId(Test), :detect_unbound_args) => WHOLE_TABLE,
    (INTERACTIVE_UTILS, :methodswith) => WHOLE_TABLE,
    (Base.PkgId(Core), :applicable) => SOME_METHODS, (Base.PkgId(Base), :hasmethod) => SOME_METHODS,
    (Base.PkgId(Base), :methods) => SOME_METHODS, (Base.PkgId(Base), :which) => SOME_METHODS,
    (Base.PkgId(Base), :isambiguous) => SOME_METHODS, (Base.PkgId(Core), :MethodError) => SOME_METHODS,
    (Base.PkgId(Core), :isdefined) => MODULE_NAMES, (Base.PkgId(Core), :isdefinedglobal) => MODULE_NAMES,
    (Base.PkgId(Base), :names) => MODULE_NAMES, (Base.PkgId(Base), :isexported) => MODULE_NAMES,
    (Base.PkgId(Base), :ispublic) => MODULE_NAMES, (Base.PkgId(Base), :isconst) => MODULE_NAMES,
    (INTERACTIVE_UTILS, :subtypes) => MODULE_NAMES)

# What `@isdefined x` asks, which lowering writes as a form of its own.
const ISDEFINED_QUERY = Query(MODULE_NAMES, QualifiedName((:Base,), Symbol("@isdefined")))

"""
    named_query(owner) -> Union{Nothing,Query}

The question that code asks by the global `owner` (`TABLE_QUERY_GLOBALS`), or nothing.
"""
function named_query(owner::GlobalRef)
    class = get(TABLE_QUERY_GLOBALS, (Base.PkgId(Base.moduleroot(owner.mod)), owner.name), nothing)
    return class === nothing ? nothing : Query(class, QualifiedName(owner))
end

# The symbol of the function that a `:foreigncall` calls, or nothing: lowered
# code writes `ccall(:name, ...)` as `(:name,)`, and `(:name, lib)` with a library.
function foreign_symbol(@nospecialize(callee))
    callee isa QuoteNode && (callee = callee.value)
    callee isa Symbol && return callee
    Meta.isexpr(callee, :tuple) && !isempty(callee.args) && return foreign_symbol(callee.args[1])
    callee isa Tuple && !isempty(callee) && return foreign_symbol(first(callee))
    return nothing
end

# The question that the code `x` asks the runtime directly, with its class, or nothing.
function asked(@nospecialize(x))
    x isa Expr || return nothing
    if x.head === :foreigncall && !isempty(x.args)
        s = foreign_symbol(x.args[1])
        haskey(TABLE_QUERY_CALLS, s) && return s => TABLE_QUERY_CALLS[s]
    elseif x.head === :call && !isempty(x.args)
        f = x.args[1]
        f isa GlobalRef && f.mod === Core && haskey(TABLE_QUERY_BUILTINS, f.name) && return f.name => TABLE_QUERY_BUILTINS[f.name]
    end
    any(a -> a == METHOD_TABLE, x.args) && return METHOD_TABLE.name => WHOLE_TABLE
    for a in x.args
        found = asked(a)
        found === nothing || return found
    end
    return nothing
end
