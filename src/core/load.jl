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
        (dir === nothing || Base.is_stdlib(id)) && continue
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

# The files of the extension `name` of the package in `dir`: `ext/<name>.jl`,
# or the files under `ext/<name>/`, sorted.
function extension_files(dir::AbstractString, name::AbstractString)
    files = String[]
    file = joinpath(dir, EXTENSION_DIRECTORY, string(name, JULIA_EXTENSION))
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

The extension, of `names`, whose file `file` (of a recorded method, or of
the package) is, or nothing: `ext/<name>.jl`, or a file under `ext/<name>/`.
"""
function extension_of(file::AbstractString, names)
    parts = splitpath(file)
    for i in 1:(length(parts) - 1)
        parts[i] == EXTENSION_DIRECTORY || continue
        part = parts[i + 1]
        stem, extension = splitext(part)
        name = i + 1 == length(parts) ? (extension == JULIA_EXTENSION ? stem : nothing) : part
        name !== nothing && name in names && return String(name)
    end
    return nothing
end

# The extension among `names` that the recorded method `r` is of: by its
# file, else by its module, else by its signature, which names a function or
# type of the extension (`signature_names`: a method that a macro of another
# package wrote there, with its own file: `Makie.@recipe`,
# `ChainRulesCore.@scalar_rule`), or nothing.
function extension_of(r::RecordedMethod, names)
    name = extension_of(r.file, names)
    name === nothing || return name
    root = first(split(r.mod, '.'))
    for n in names
        root == n && return String(n)
    end
    for n in names, q in r.signature_names
        first(split(q, '.')) == n && return String(n)
    end
    return nothing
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
        foreach(s -> write_line(io, Tag.SIGNATURE, signature_fields(s)...), code.signatures)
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
            push!(signatures, read_signature(f[2:end]))
        end
    end
    return LoadedCode(methods, signatures)
end
