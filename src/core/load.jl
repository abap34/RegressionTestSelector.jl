# The code that ran when the package loaded: its top-level code, which ran
# while it was precompiled, and its `__init__`.  No test item ran it, but
# what it computed (`const TABLE = [square(i) for i in 1:10]`) is there for
# every test item to read, so a change that reaches it runs every test item.

"""
    LoadedCode

What the code that ran when the package loaded may have run: the methods of
the package, by key (`method_key`), and the involved call signatures that it
resolved.
"""
struct LoadedCode
    methods::Vector{String}
    signatures::Vector{RecordedSignature}
end

"""
    load_roots(t) -> Dispatched

Where the code that ran when the package loaded is found: the
specializations that have compiled code, of the methods of the package and
of other methods for its types, and the involved entries of the dispatch
cache and the entries of the caches of `invoke` of the methods of the
package, which it takes.  Code that ran left compiled code of what it called
(also of a call that was inlined, among the edges of its caller); what an
interpreted top-level statement called was compiled when it was called.
"""
function load_roots(t::Target, own::Vector{Method}=own_methods(t))
    return append!(called_roots(t, own), compiled_roots(t))
end

# What was called in this process since the package loaded (its `__init__`,
# and the code of the tests that declares the test items, also what it
# expanded): the entries of the dispatch cache and of the caches of
# `invoke`, which it takes.
function called_roots(t::Target, own::Vector{Method})
    roots = take_dispatched!(t)
    append!(roots.instances, take_invoked!(own))
    return roots
end

# The specializations that have compiled code, of the methods of the package
# and of other methods for its types: also what ran when the package was
# precompiled, in another process, and its workloads.
function compiled_roots(t::Target)
    roots = Dispatched()
    Base.visit(Core.methodtable) do m
        is_own = own_method(t, m)
        for mi in method_instances(m)
            has_live_code(mi) && (is_own || involved(t, mi.specTypes)) && push!(roots.instances, mi)
        end
    end
    return roots
end

"""
    loaded_code(t, uses) -> LoadedCode

What the code of `uses`, the closure of `load_roots`, may have run.
"""
function loaded_code(t::Target, uses::Uses)
    names = Names(t)
    methods = sort!([method_key(names, m) for m in keys(uses.methods) if own_method(t, m)])
    signatures = unique!(s -> s.text, [RecordedSignature(names, sig) for sig in uses.signatures])
    return LoadedCode(methods, signatures)
end

# What either of `a` and `b` may have run.
combined(a::LoadedCode, b::LoadedCode) =
    LoadedCode(sort!(unique!([a.methods; b.methods])), unique!(s -> s.text, [a.signatures; b.signatures]))

"""
    dependents(t) -> Vector{String}

The names of the loaded packages that depend on the package under test,
directly or through others of them, sorted.  What their code computed when
it was precompiled, in another process, left nothing to follow here: a
constant of one may hold what a method of the package returned then.
"""
function dependents(t::Target)
    root = Base.PkgId(t.root)
    deps = Dict{Base.PkgId,Set{Base.UUID}}()
    for (id, mod) in Base.loaded_modules
        (id == root || id.uuid === nothing || own_module(t, mod)) && continue
        dir = Base.pkgdir(mod)
        (dir === nothing || startswith(dir, Sys.STDLIB)) && continue
        project = joinpath(dir, "Project.toml")
        isfile(project) || continue
        listed = get(Base.parsed_toml(project), "deps", Dict{String,Any}())::Dict{String,Any}
        deps[id] = Set{Base.UUID}(Base.UUID(u::String) for u in values(listed))
    end
    found = Set{Base.PkgId}()
    reached = Set{Base.UUID}([root.uuid])
    grew = true
    while grew
        grew = false
        for (id, uses) in deps
            (id in found || isdisjoint(uses, reached)) && continue
            push!(found, id)
            push!(reached, id.uuid)
            grew = true
        end
    end
    return sort!([id.name for id in found])
end

# ------------------------------------------------------------ extensions
#
# An extension of the package loads when a test item loads the package that
# it extends: its methods are not there when the selection is made, before
# the test items run.  Its files tell whether they changed.

const EXTENSION_DIRECTORY = "ext"

# The files of the extension `name` of the package in `dir`: `ext/<name>.jl`,
# or the files under `ext/<name>/`, sorted.
function extension_files(dir::AbstractString, name::AbstractString)
    files = String[]
    file = joinpath(dir, EXTENSION_DIRECTORY, name * ".jl")
    isfile(file) && push!(files, file)
    folder = joinpath(dir, EXTENSION_DIRECTORY, name)
    if isdir(folder)
        for (root, _, names) in walkdir(folder), f in names
            push!(files, joinpath(root, f))
        end
    end
    return sort!(files)
end

extension_digest(dir::AbstractString, name::AbstractString) =
    digest(join((string(relpath(f, dir), '\0', read(f, String)) for f in extension_files(dir, name)), '\0'))

"""
    extension_digests(t) -> Vector{Pair{String,String}}

The extensions of the package (`own_module_names`), each with a digest of
its files.
"""
extension_digests(t::Target) = [name => extension_digest(t.dir, name) for name in own_module_names(t)[2:end]]

"""
    extension_of(file, names) -> Union{Nothing,String}

The extension, of `names`, whose file `file` (of a recorded method) is, or
nothing.
"""
function extension_of(file::AbstractString, names)
    for name in names
        occursin(string('/', EXTENSION_DIRECTORY, '/', name, ".jl"), file) && return String(name)
        occursin(string('/', EXTENSION_DIRECTORY, '/', name, '/'), file) && return String(name)
    end
    return nothing
end

# The extension among `names` that the recorded method `r` is of: by its
# file, else by its module, else by its key, which names a function or type
# of the extension (a method that a macro of another package wrote there,
# with its own file: `Makie.@recipe`, `ChainRulesCore.@scalar_rule`), or
# nothing.
function extension_of(r::RecordedMethod, names)
    name = extension_of(r.file, names)
    name === nothing || return name
    root = first(split(r.mod, '.'))
    for n in names
        root == n && return String(n)
    end
    for n in names
        occursin(Regex(string("(?<![A-Za-z0-9_])", n, "\\.")), r.key) && return String(n)
    end
    return nothing
end

"""
    extensions_with_load_code(t, now) -> Vector{String}

The extensions of the package whose files hold top-level code that is not
a method (`OTHER_KIND` among the definitions `now`, but the header of a
module and code that calls Base alone, `calls_base_alone`): code that ran
when the extension was precompiled, in another process, which may have
called methods of the package and kept what they returned.
"""
function extensions_with_load_code(t::Target, now::Vector{Definition})
    extensions = own_module_names(t)[2:end]
    found = Set{String}()
    for d in now
        (d.kind == OTHER_KIND && !is_module_header(d) && !calls_base_alone(d, imported_names(now, d.file))) || continue
        name = extension_of('/' * d.file, extensions)
        name === nothing || push!(found, name)
    end
    return sort!(collect(found))
end

# The names of Base that run other code that the statement does not name.
const RUNS_OTHER_CODE = (:include, :include_string, :eval, :invokelatest, :invoke, :invoke_in_world, :getproperty,
    :getglobal, :getfield)

# The names that the imports of the file `file` name (`using P: parse`), or
# nothing when the text of one does not parse.
function imported_names(now::Vector{Definition}, file::AbstractString)
    names = Set{Symbol}()
    for d in now
        (d.kind == IMPORT_KIND && d.file == file) || continue
        ex = parsed_text(d.text)
        ex === nothing && return nothing
        union!(names, all_symbols(ex))
    end
    return names
end

"""
    calls_base_alone(d, imported) -> Bool

Whether the top-level statement of `d` names, besides the constant that it
defines, only names of Base and Core that its file does not import from
elsewhere (`imported`), and no macro (`const N = Symbol("name")`): it calls
no code of the package, which it could reach only through a method of the
package for types of Base alone (type piracy, whose change runs every test
item).
"""
function calls_base_alone(d::Definition, imported::Union{Nothing,Set{Symbol}})
    imported === nothing && return false
    ex = parsed_text(d.text)
    ex === nothing && return false
    defined = defined_constant(ex)
    return all(d.uses) do name
        name === defined && return true
        startswith(String(name), '@') && return false
        (name in RUNS_OTHER_CODE || name in imported) && return false
        return isdefinedglobal(Base, name) || isdefinedglobal(Core, name)
    end
end

"""
    unloaded_extensions(trace, t) -> Dict{String,Bool}

The extensions of the recording that are not loaded now, each with whether
its files changed since.
"""
function unloaded_extensions(trace::Trace, t::Target)
    return Dict(name => extension_digest(t.dir, name) != recorded for (name, recorded) in trace.extensions
                if Base.get_extension(t.root, Symbol(name)) === nothing)
end

# PrecompileTools runs the workloads of a package (`@compile_workload`,
# `@setup_workload`) only while it is precompiled, and not at all when the
# preference `precompile_workload` of the package is false.
const PRECOMPILE_TOOLS = Base.UUID("aea7be01-6a6a-4083-8856-8a6e6704d82a")
const WORKLOAD_PREFERENCE = "precompile_workload"

has_workloads(t::Target) = PRECOMPILE_TOOLS in t.dependencies

# What the other process runs: it loads this package and the package under
# test, and writes what ran when that loaded (`write_loaded`).
const LOADED_SCRIPT = """
    using RegressionTestSelector
    const R = RegressionTestSelector
    path, uuid, name = ARGS
    root = Base.require(Base.PkgId(Base.UUID(uuid), name))
    t = R.Target(root)
    R.write_loaded(path, R.loaded_code(t, only(R.attribute(t, [R.load_roots(t)]))))
    """

"""
    loaded_without_workloads(t) -> Union{LoadedCode,Nothing}

What ran when the package loaded, but its workloads, which a package that
uses PrecompileTools runs while it is precompiled: found in another process
that loads the package precompiled with `precompile_workload` false (a
precompiled file of its own, which this process does not use).  Nothing when
that process failed.

A recording uses it only when it assumes `ASSUME_WORKLOADS`: that a
workload leaves nothing behind but compiled code, as PrecompileTools means
it to, so that no test item reads what it computed.  Then a change of a
method that only a workload ran is followed as any other.
"""
function loaded_without_workloads(t::Target)
    project = Base.parsed_toml(joinpath(t.dir, "Project.toml"))
    name, uuid = project["name"]::String, project["uuid"]::String
    mktempdir() do dir
        # An environment that has the package, to which preferences of the
        # package apply (`Base.get_preferences`), before the others.
        env = mkpath(joinpath(dir, "env"))
        write(joinpath(env, "Project.toml"), """
            [deps]
            $name = "$uuid"

            [preferences.$name]
            $WORKLOAD_PREFERENCE = false
            """)
        path = joinpath(dir, "loaded.tsv")
        vars = copy(ENV)
        delete!(vars, "JULIA_PROJECT")
        vars["JULIA_LOAD_PATH"] = join([env; Base.load_path()], Sys.iswindows() ? ';' : ':')
        cmd = setenv(`$(Base.julia_cmd()) --startup-file=no -e $LOADED_SCRIPT $path $uuid $name`, vars)
        success(pipeline(cmd; stdout=devnull, stderr=devnull)) && isfile(path) || return nothing
        return read_loaded(path)
    end
end

function write_loaded(path::AbstractString, code::LoadedCode)
    open(path, "w") do io
        foreach(key -> write_line(io, Tag.METHOD, field(key)), code.methods)
        foreach(s -> write_line(io, Tag.SIGNATURE, Int(s.kind), field(s.callee), field(s.text)), code.signatures)
    end
    return path
end

function read_loaded(path::AbstractString)
    methods, signatures = String[], RecordedSignature[]
    for line in eachline(path)
        f = split(line, '\t')
        if f[1] == Tag.METHOD
            push!(methods, unfield(f[2]))
        elseif f[1] == Tag.SIGNATURE
            push!(signatures, RecordedSignature(CalleeKind(parse(Int, f[2])), unfield(f[3]), unfield(f[4])))
        end
    end
    return LoadedCode(methods, signatures)
end
