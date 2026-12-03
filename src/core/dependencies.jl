# The packages that the tests load, other than the one under test.  The
# selection does not follow their methods: when one of them is of another
# version, or its code changed with the same version (a package that
# `Pkg.develop` or a path in `[sources]` put in the environment), every test
# item runs.

"""
    LoadedBy

What loaded a package of the environment (`Dependency`): the tests, before
the test items ran (`LOADED_BY_TESTS`: the test files, or a package that
they load), or a snippet or a test item (`LOADED_BY_ITEMS`).  A selection is
made before the test items run: it finds a package of the second kind where
the environment of the tests has it (`Base.locate_package`).
"""
@enum LoadedBy LOADED_BY_TESTS LOADED_BY_ITEMS

# How a recording writes each.
const LOADED_BY_VALUES = Dict(LOADED_BY_TESTS => "tests", LOADED_BY_ITEMS => "items")

# The version of a package that has none, and the code of a package whose
# directory is not found (`Main`, `Base`, `Core`).
const NO_VERSION = "-"
const NO_CODE = "-"
# The code of a standard library, which is the code of the Julia that was recorded.
const STDLIB_CODE = "stdlib"
# The directory of a depot where packages are installed: each tree of a
# package is in a directory of its own, named by the tree (`Base.version_slug`).
const DEPOT_PACKAGES = "packages"
# The code of a package installed in a depot is the name of its directory;
# of any other package, the digest of its files (`files_digest`).
const SLUG_CODE = "slug "
const FILES_CODE = "files "

"""
    Dependency

A package that the tests loaded, other than the one under test: its id, its
version (`NO_VERSION` when it has none), what its code is (`package_code`),
and what loaded it (`LoadedBy`).
"""
struct Dependency
    id::Base.PkgId
    version::String
    code::String
    loaded_by::LoadedBy
end

describe(d::Dependency) = string(d.id.name, ' ', d.version)

# The directory of the package whose module is in `entry`: `<dir>/src/<Name>.jl`.
function package_root(entry::AbstractString)
    dir, base = splitdir(dirname(entry))
    return base == SOURCE_DIRECTORY ? dir : nothing
end

function project_version(root::AbstractString)
    for name in PROJECT_FILES
        file = joinpath(root, name)
        isfile(file) || continue
        version = get(Base.parsed_toml(file), "version", nothing)
        return version isa String ? version : NO_VERSION
    end
    return NO_VERSION
end

# The files of the package in `root` that hold its code: those under `src/`
# and `ext/`, and its project file, each with its path relative to `root`.
function code_files(root::AbstractString)
    files = String[]
    for d in PACKAGE_DIRECTORIES
        dir = joinpath(root, d)
        isdir(dir) || continue
        for (folder, _, names) in walkdir(dir), name in names
            push!(files, joinpath(folder, name))
        end
    end
    for name in PROJECT_FILES
        file = joinpath(root, name)
        isfile(file) && push!(files, file)
    end
    return sort!(files)
end

files_digest(root::AbstractString) =
    digest(join((string(relpath(f, root), '\0', read(f, String)) for f in code_files(root)), '\0'))

"""
    package_code(name, root) -> String

What the code of the package `name` in the directory `root` is: the name of
its directory when a depot installed it (it names the tree), `STDLIB_CODE`
for a standard library, `NO_CODE` when `root` is nothing, else the digest
of its files.
"""
function package_code(name::AbstractString, root::Union{Nothing,AbstractString})
    root === nothing && return NO_CODE
    root = normpath(root)
    inside(root, normpath(Sys.STDLIB)) && return STDLIB_CODE
    for depot in DEPOT_PATH
        dirname(root) == normpath(joinpath(depot, DEPOT_PACKAGES, name)) && return SLUG_CODE * basename(root)
    end
    return FILES_CODE * files_digest(root)
end

"""
    dependency(id, loaded_by) -> Dependency

The package `id` where the environment of the tests has it now, loaded or
not.
"""
function dependency(id::Base.PkgId, loaded_by::LoadedBy)
    entry = Base.locate_package(id)
    root = entry === nothing ? nothing : package_root(entry)
    return Dependency(id, root === nothing ? NO_VERSION : project_version(root), package_code(id.name, root), loaded_by)
end

# Whether the loaded module `mod` of `id` is an extension, whose code is in
# the directory of the package that it extends, which the environment has.
function is_extension(id::Base.PkgId, mod::Module)
    root = Base.pkgdir(mod)
    root === nothing && return false
    for name in PROJECT_FILES
        file = joinpath(root, name)
        isfile(file) || continue
        uuid = get(Base.parsed_toml(file), "uuid", nothing)
        return uuid isa String && id.uuid != Base.UUID(uuid)
    end
    return false
end

"""
    environment(t, before=keys(Base.loaded_modules)) -> Vector{Dependency}

Every loaded package but the one under test and the extensions, sorted by
name: those in `before` as loaded by the tests, the others as loaded by the
test items.
"""
function environment(t::Target, before=Set(keys(Base.loaded_modules)))
    out = Dependency[]
    for (id, mod) in Base.loaded_modules
        (own_module(t, mod) || is_extension(id, mod)) && continue
        push!(out, dependency(id, id in before ? LOADED_BY_TESTS : LOADED_BY_ITEMS))
    end
    return sort!(out; by=d -> (d.id.name, string(d.id.uuid)))
end

# Why the package of `recorded` is not what it was, given what it is `now`; or nothing.
function changed_dependency(recorded::Dependency, now::Dependency)
    name = recorded.id.name
    (now.code == NO_CODE && recorded.code != NO_CODE) && return "$name is not found"
    now.version == recorded.version || return "$name $(now.version), $(recorded.version) was recorded"
    now.code == recorded.code || return "the code of $(describe(recorded)) changed"
    return nothing
end

"""
    environment_change(recorded, t) -> Union{Nothing,String}

Why the environment of the tests is not the one that was recorded
(`recorded`), or nothing: a package that the tests loaded before the test
items is no longer loaded, or another one is; or a package of the recording,
whoever loaded it, is of another version or its code changed.  It is asked
before the test items run, when the packages that they load are not loaded.
"""
function environment_change(recorded::Vector{Dependency}, t::Target)
    now = Dict(d.id => d for d in environment(t))
    for r in recorded
        d = get(now, r.id, nothing)
        if d === nothing
            r.loaded_by == LOADED_BY_TESTS && return "$(describe(r)) is not loaded"
            d = dependency(r.id, LOADED_BY_ITEMS)
        end
        why = changed_dependency(r, d)
        why === nothing || return why
    end
    by_tests = Set(r.id for r in recorded if r.loaded_by == LOADED_BY_TESTS)
    for d in sort!(collect(values(now)); by=d -> (d.id.name, string(d.id.uuid)))
        d.id in by_tests || return "$(describe(d)) is loaded before the test items"
    end
    return nothing
end
