"""
    Target(root)

The package under test, whose top module is `root`.  `involved` and
`own_method` keep what they found, since they are asked for every entry of
the dispatch cache and every node of the graph of edges.
"""
struct Target
    root::Module
    dir::String
    # The packages it depends on directly, other than standard libraries.
    dependencies::Set{Base.UUID}
    own_modules::IdDict{Module,Bool}
    dependency_modules::IdDict{Module,Bool}
    own_methods::IdDict{Method,Bool}
    involved::IdDict{Any,Bool}
    # What each method that is not of the package asks of the method tables (`table_query`).
    table_queries::IdDict{Method,Union{Nothing,Query}}
    # The loaded modules of the package, found once (`own_modules(t)`).
    modules::Vector{Module}
end

function Target(root::Module)
    dir = Base.pkgdir(root)
    dir === nothing && error("$root is not the module of a package")
    dir = realpath(dir)
    project = Base.parsed_toml(joinpath(dir, "Project.toml"))
    deps = get(project, "deps", Dict{String,Any}())::Dict{String,Any}
    return Target(root, dir, Set{Base.UUID}(Base.UUID(u::String) for u in values(deps)), IdDict{Module,Bool}(),
        IdDict{Module,Bool}(), IdDict{Method,Bool}(), IdDict{Any,Bool}(), IdDict{Method,Union{Nothing,Query}}(), Module[])
end

"""
    memo!(f, cache, key)

`cache[key]`, made with `f(key)` when it is missing.  The caches of types
are filled this way and not with `get!(() -> ..., cache, T)`: a closure that
captures a type is of a type of its own for each type (its parameter is
`Core.TypeEgal{T}`), so `get!` would be compiled again for every type.
"""
function memo!(f::F, cache::AbstractDict{K,V}, @nospecialize(key)) where {F,K,V}
    value = get(cache, key, nothing)
    value === nothing || return value::V
    return cache[key] = f(key)
end

# The directories whose files hold code of the package: the file of its
# module is under `src/`, and an extension is a module of its own, whose file
# is under `ext/`.
const SOURCE_DIRECTORY = "src"
const EXTENSION_DIRECTORY = "ext"
const PACKAGE_DIRECTORIES = (SOURCE_DIRECTORY, EXTENSION_DIRECTORY)

# Whether the path `file` is under the directory `dir`.
function inside(file::AbstractString, dir::AbstractString)
    f, d = splitpath(file), splitpath(dir)
    return length(f) > length(d) && f[1:length(d)] == d
end

# `file` relative to `dir` when it is inside it; else `file` itself.
relative_to(file::AbstractString, dir::AbstractString) =
    !isempty(dir) && inside(file, dir) ? relpath(file, dir) : String(file)

"""
    own_module(t, mod) -> Bool

Whether `mod` is a module of the package under test (or one of its submodules).
"""
function own_module(t::Target, mod::Module)
    get!(t.own_modules, mod) do
        root = Base.moduleroot(mod)
        root === Main && return false
        dir = Base.pkgdir(root)
        dir !== nothing && ispath(dir) && realpath(dir) == t.dir
    end
end

function dependency_module(t::Target, mod::Module)
    get!(t.dependency_modules, mod) do
        root = Base.moduleroot(mod)
        dir = Base.pkgdir(root)
        (dir === nothing || Base.is_stdlib(Base.PkgId(root))) && return false
        Base.PkgId(root).uuid in t.dependencies
    end
end

"""
    test_module(mod) -> Bool

Whether `mod` is code of the tests: `Main` and the modules under it, among
them the module of every test item.
"""
test_module(mod::Module) = Base.moduleroot(mod) === Main

owned(t::Target, mod::Module) = own_module(t, mod) || dependency_module(t, mod) || test_module(mod)

"""
    own_method(t, m) -> Bool

Whether `m` is a method of the package under test: of one of its modules, or
written in a file of its `src/` or `ext/`, also when it extends a function of
another module (`Base.show(::IO, ::MyType)`).  A method of the code of the
tests is not one, also when a macro of the package wrote it there with the
lines of the package's file: the closure of `@SVector [i for i in 1:3]` in
a test item is code of the test item, which the code of the test item and
the macro that it calls decide.
"""
function own_method(t::Target, m::Method)
    get!(t.own_methods, m) do
        own_module(t, m.module) && return true
        test_module(m.module) && return false
        file = String(m.file)
        any(d -> inside(file, joinpath(t.dir, d)), PACKAGE_DIRECTORIES)
    end
end

"""
    own_methods(t) -> Vector{Method}

Every method of the package under test that the method table holds now.
"""
function own_methods(t::Target)
    ms = Method[]
    Base.visit(Core.methodtable) do m
        own_method(t, m) && push!(ms, m)
    end
    return ms
end

"""
    extension_names(t) -> Vector{String}

The names of the extensions of the package (`[extensions]` of its
`Project.toml`), sorted, which a recording names also when they are not
loaded now.
"""
function extension_names(t::Target)
    project = Base.parsed_toml(joinpath(t.dir, "Project.toml"))
    extensions = get(project, "extensions", Dict{String,Any}())::Dict{String,Any}
    return sort!(collect(keys(extensions)))
end

"""
    own_modules(t) -> Vector{Module}

The modules of the package under test that are loaded: its top module, the
modules under it and its extensions.  Found the first time it is asked, once
the package and its extensions are loaded.
"""
function own_modules(t::Target)
    isempty(t.modules) && append!(t.modules, find_own_modules(t))
    return t.modules
end

function find_own_modules(t::Target)
    mods = Module[]
    work = Module[m for m in Base.loaded_modules_array() if own_module(t, m)]
    while !isempty(work)
        mod = pop!(work)
        any(m -> m === mod, mods) && continue
        push!(mods, mod)
        for n in names(mod; all=true)
            isdefinedglobal(mod, n) && isconst(mod, n) || continue
            v = getglobal(mod, n)
            v isa Module && v !== mod && parentmodule(v) === mod && push!(work, v)
        end
    end
    return mods
end

# ------------------------------------------------------------------ involvement
#
# A method that is added to the package can only change a call whose
# signature intersects the method's.  Only signatures that involve a type or
# function of the package, of a package it depends on directly, or of the
# test code are followed: a method of the package that can be called without
# any of them is type piracy, which the selection does not follow.

"""
    any_datatype(pred, T) -> Bool

Whether `pred` holds for one of the `DataType`s that `T` is made of: `T`
itself, the members of a `Union`, the body and the variable of a
`UnionAll`, the bounds of a `TypeVar`, the element type of a `Vararg`, the
parts of the other kinds of types (`inner_types`).  `pred` looks into the
parameters of a `DataType` itself, if it needs to.
"""
function any_datatype(pred::P, @nospecialize(T))::Bool where {P}
    T isa DataType && return pred(T)
    T isa Union && return any_datatype(pred, T.a) || any_datatype(pred, T.b)
    T isa UnionAll && return any_datatype(pred, T.var) || any_datatype(pred, T.body)
    T isa TypeVar && return any_datatype(pred, T.lb) || any_datatype(pred, T.ub)
    T isa Core.TypeofVararg && return isdefined(T, :T) && any_datatype(pred, T.T)
    T isa Type && return any(p -> any_datatype(pred, p), inner_types(T))
    return false
end

"""
    involved(t, T) -> Bool

Whether the type `T` names a type or function of the package under test, of
a package that it depends on directly, or of the tests, anywhere in it.
"""
involved(t::Target, @nospecialize(T)) = any_datatype(D -> memo!(D -> involved_datatype(t, D), t.involved, D), T)

involved_datatype(t::Target, D::DataType) = owned(t, D.name.module) || any(p -> involved(t, p), D.parameters)

"""
    mentions_module(T) -> Bool

Whether `Module` is a part of the type `T`, anywhere: a call that takes a
module, which may ask what the module holds (`names(M)`, a test of the
ambiguities of `M`) without naming a type of the package.
"""
mentions_module(@nospecialize(T)) = any_datatype(D -> D === Module || any(mentions_module, D.parameters), T)

"""
    mentions(T, names) -> Bool

Whether one of the types named `names` is a part of `T`, anywhere.
"""
mentions(@nospecialize(T), names::Base.IdSet{Core.TypeName})::Bool =
    any_datatype(D -> D.name in names || any(p -> mentions(p, names), D.parameters), T)

# Julia 1.15 has kinds of types besides `DataType`, `Union` and `UnionAll`:
# `Type{T}` in its variants (`Core.TypeEgal{T}` in the dispatch cache).  The
# types they are made of are in their fields.
function inner_types(@nospecialize(T))
    inner = Any[]
    for i in 1:nfields(T)
        isdefined(T, i) || continue
        part = getfield(T, i)
        (part isa Type || part isa TypeVar) && push!(inner, part)
    end
    return inner
end

"""
    always_involved(t, sig) -> Bool

Whether every call that matches `sig` involves such a type: then every call
that a method with this signature can take over was recorded.
"""
function always_involved(t::Target, @nospecialize(T))
    if T isa DataType
        return owned(t, T.name.module) || any(p -> always_involved(t, p), T.parameters)
    elseif T isa Union
        return always_involved(t, T.a) && always_involved(t, T.b)
    elseif T isa UnionAll
        return always_involved(t, T.body)
    elseif T isa TypeVar
        return always_involved(t, T.ub)
    elseif T isa Core.TypeofVararg
        # A vararg may have no argument at all.
        return false
    elseif T isa Type
        return any(p -> always_involved(t, p), inner_types(T))
    end
    return false
end
