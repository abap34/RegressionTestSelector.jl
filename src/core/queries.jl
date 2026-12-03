# Questions to the method tables and to the names of modules, which a test
# item may ask without dispatching to what they are about: `methods(f)`,
# `hasmethod(f, t)`, `applicable(f, x)`, `which`, `names(M)`, a test of
# ambiguities over a module, or a call that is expected to throw a
# `MethodError`.  Their answers change when a method is added or removed, or
# when a name is exported or no longer, also where no recorded call can reach
# the change.  A test item that asks one runs then (`why_runs`).

"""
    QueryClass

What a question asks about, which says what changes its answer
(`why_runs`): every method (`WHOLE_TABLE`: any method added or gone);
the methods of a function for some types (`SOME_METHODS`: a method added
or gone that names a type or function that the test item names or calls
with); the names of a module (`MODULE_NAMES`: an export that changed);
whether a name that `show` prints is visible, which it asks only for what
it prints (`PRINTED_NAMES`: an export that changed of a name that the test
item names, calls with or reaches).
"""
@enum QueryClass WHOLE_TABLE SOME_METHODS MODULE_NAMES PRINTED_NAMES

# How a recorded question begins, by its class, and what follows (what asked it).
const QUERY_CLASS_TEXT = Dict(WHOLE_TABLE => "all methods", SOME_METHODS => "methods", MODULE_NAMES => "names",
    PRINTED_NAMES => "printed names")
const QUERY_CLASS_SEPARATOR = ": "

query_text(class::QueryClass, what::AbstractString) = string(QUERY_CLASS_TEXT[class], QUERY_CLASS_SEPARATOR, what)

# What separates, in a question that the closure of a test item reached
# (`table_query`), the method that asks it from what it calls; a question
# that its code names (`named_queries`) is the name alone.
const QUERY_CALLS_MARK = " calls "
reached_query(q::AbstractString) = occursin(QUERY_CALLS_MARK, q)

# The question `q` as one of the class `class`.
with_class(q::AbstractString, class::QueryClass) = query_text(class, last(split(q, QUERY_CLASS_SEPARATOR; limit=2)))

function query_class(q::AbstractString)
    prefix = first(split(q, QUERY_CLASS_SEPARATOR; limit=2))
    return something(findfirst(==(prefix), QUERY_CLASS_TEXT), SOME_METHODS)
end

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

# The names that ask such a question in the code of a test item, by class:
# the builtins, which leave no dispatch to follow, the functions, and the
# exception of a call that no method matches.
const TABLE_QUERY_NAMES = Dict(:detect_ambiguities => WHOLE_TABLE, :detect_unbound_args => WHOLE_TABLE,
    :methodswith => WHOLE_TABLE, :applicable => SOME_METHODS, :hasmethod => SOME_METHODS, :methods => SOME_METHODS,
    :which => SOME_METHODS, Symbol("@which") => SOME_METHODS, :isambiguous => SOME_METHODS,
    :MethodError => SOME_METHODS, :isdefined => MODULE_NAMES, Symbol("@isdefined") => MODULE_NAMES,
    :isdefinedglobal => MODULE_NAMES, :names => MODULE_NAMES, :isexported => MODULE_NAMES, :ispublic => MODULE_NAMES,
    :isconst => MODULE_NAMES, :subtypes => MODULE_NAMES)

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

"""
    table_query(t, m) -> Union{Nothing,String}

What `m`, a method that is not of the package, asks of the method tables or
the names of modules in its own code (`TABLE_QUERY_CALLS`,
`TABLE_QUERY_BUILTINS`, `METHOD_TABLE`), as recorded (`query_text`), or
nothing.  A method whose code cannot be
read asks nothing that is seen here.
"""
function table_query(t::Target, m::Method)
    get!(t.table_queries, m) do
        isdefined(m, :source) || return nothing
        code = try
            Base.uncompressed_ir(m).code
        catch
            return nothing
        end
        for st in code
            found = asked(st)
            found === nothing || return query_text(found.second, string(m.module, '.', m.name, QUERY_CALLS_MARK, found.first))
        end
        return nothing
    end
end

"""
    named_queries(code) -> Vector{String}

The questions that the code `code` (an expression, or its text) asks by the
names of `TABLE_QUERY_NAMES`, as recorded (`query_text`), sorted.
"""
function named_queries(@nospecialize(code))
    found = Set{Symbol}()
    query_names!(found, code isa AbstractString ? Meta.parseall(code) : code)
    return sort!([query_text(TABLE_QUERY_NAMES[x], String(x)) for x in found])
end

function query_names!(found::Set{Symbol}, @nospecialize(x))
    if x isa Symbol
        haskey(TABLE_QUERY_NAMES, x) && push!(found, x)
    elseif Meta.isexpr(x, :., 2) && x.args[2] isa QuoteNode
        # A qualified name (`Test.detect_ambiguities`); also the field of a
        # value (`x.names`), which is counted as well.
        query_names!(found, x.args[1])
        query_names!(found, x.args[2].value)
    elseif x isa Expr
        foreach(a -> query_names!(found, a), x.args)
    end
    return found
end

"""
    package_names(key, root) -> Vector{String}

The qualified names of the types and functions of the package (under the
module `root`) that the text `key` (of a signature) names (`P.f`,
`P.Inner.T`).
"""
function package_names(text::AbstractString, root::AbstractString)
    return unique!([String(m.match) for m in eachmatch(QUALIFIED_NAME, text) if startswith(m.match, root * '.')])
end

const QUALIFIED_NAME = r"[A-Za-z_][A-Za-z0-9_!]*(?:\.[A-Za-z_][A-Za-z0-9_!]*)+"
