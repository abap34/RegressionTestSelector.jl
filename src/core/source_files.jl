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
    catch err
        rethrow_interrupt(err)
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
    paths = julia_files(dir)
    modules = included_modules(dir, paths)
    return SourceFile[SourceFile(p, Scope(nothing, get(modules, p, ()))) for p in paths]
end

# The literal `include`s in `ex`, which is inside the modules `mod` of a file
# (`(:A, :B)`; empty at its top), as the path that each names (relative to
# the directory of the file) and the modules that hold it.
function literal_includes!(out::Vector{Pair{String,ModulePath}}, @nospecialize(ex), mod::ModulePath)
    if Meta.isexpr(ex, (:toplevel, :block))
        foreach(a -> literal_includes!(out, a, mod), ex.args)
    elseif is_module_definition(without_doc(ex))
        def = without_doc(ex)::Expr
        literal_includes!(out, def.args[3], (mod..., def.args[2]::Symbol))
    elseif is_literal_include(ex)
        push!(out, ex.args[2]::String => mod)
    end
    return out
end

"""
    included_modules(dir, paths) -> Dict{String,ModulePath}

The modules that include the files `paths` of the package at `dir` (relative
to it), as far as their literal `include`s say, by the path of each file
that another one includes.  A file that no other one includes is at the top
(`()`), and the file that `include("b.jl")` inside `module A` of a file in
`(:M,)` includes is in `(:M, :A)`.  These are the paths that a cache file
gives the modules (`Scope`): the main file `src/P.jl` holds `module P`, and
a file that it includes there is in `(:P,)`.
"""
function included_modules(dir::AbstractString, paths::Vector{String})
    listed = Set(paths)
    includes = Dict{String,Vector{Pair{String,ModulePath}}}()
    for rel in paths
        code = parsed_file(dir, rel)
        code isa ParseFailure && continue
        includes[rel] = [normpath(joinpath(dirname(rel), file)) => mod
                         for (file, mod) in literal_includes!(Pair{String,ModulePath}[], code, ())]
    end
    included = Set(file for found in values(includes) for (file, _) in found)
    modules = Dict{String,ModulePath}(rel => () for rel in paths if !(rel in included))
    queue = [rel for rel in paths if haskey(modules, rel)]
    k = 0
    while k < length(queue)
        k += 1
        rel = queue[k]
        for (file, mod) in get(includes, rel, Pair{String,ModulePath}[])
            (file in listed && !haskey(modules, file)) || continue
            modules[file] = (modules[rel]..., mod...)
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
        rethrow_interrupt(err)
        return ParseFailure(sprint(showerror, err))
    end
end

# A file that `Meta.parseall` could not read.
struct ParseFailure
    message::String
end
