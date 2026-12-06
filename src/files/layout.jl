# Where the files of a package are, and their digests: the selector reads
# the code of the package under test and of the packages that it loads, and
# the command line of a job compares the files that the test process does
# not follow (`unfollowed_files`).

# The directories whose files hold code of the package: the file of its
# module is under `src/`, and an extension is a module of its own, whose file
# is under `ext/`.
const SOURCE_DIRECTORY = "src"
const EXTENSION_DIRECTORY = "ext"
const PACKAGE_DIRECTORIES = (SOURCE_DIRECTORY, EXTENSION_DIRECTORY)

# The directories of the code of the tests.
const TEST_DIRECTORY = "test"

# The files that name a package, in the order that Julia reads them; the
# first is the one that a new environment is written to.
const PROJECT_FILE = "Project.toml"
const JULIA_PROJECT_FILE = "JuliaProject.toml"
const PROJECT_FILES = (JULIA_PROJECT_FILE, PROJECT_FILE)

# The files of an environment, which the test process compares by the packages it loads.
const ENVIRONMENT_FILES = (PROJECT_FILE, JULIA_PROJECT_FILE, "Manifest.toml", "JuliaManifest.toml")
const VERSIONED_MANIFEST = r"^(Julia)?Manifest-v[0-9.]+\.toml$"

# The directory of a version control system, which is not part of the package.
const VCS_DIRECTORY = ".git"

const JULIA_EXTENSION = ".jl"

is_environment_file(name::AbstractString) = name in ENVIRONMENT_FILES || occursin(VERSIONED_MANIFEST, name)

# The project file of the package in `dir`, the first of `PROJECT_FILES`
# that is there, as Julia reads it; or nothing.
function project_file(dir::AbstractString)
    for name in PROJECT_FILES
        file = joinpath(dir, name)
        isfile(file) && return file
    end
    return nothing
end

# What the project file of the package in `dir` says; empty when it has none.
project_toml(dir::AbstractString) = (file = project_file(dir); file === nothing ? Dict{String,Any}() : Base.parsed_toml(file))

# Whether the path `file` is under the directory `dir`.
function inside(file::AbstractString, dir::AbstractString)
    f, d = splitpath(file), splitpath(dir)
    return length(f) > length(d) && f[1:length(d)] == d
end

# `file` relative to `dir` when it is inside it; else `file` itself.
relative_to(file::AbstractString, dir::AbstractString) =
    !isempty(dir) && inside(file, dir) ? relpath(file, dir) : String(file)

digest(bytes) = bytes2hex(sha256(bytes))

# The digest of `files` (under `dir`): their paths relative to `dir` and their contents.
files_digest(dir::AbstractString, files) =
    digest(join((string(relpath(f, dir), '\0', read(f, String)) for f in files), '\0'))

# The Julia files under `src/` and `ext/` of the package in `dir`, relative
# to `dir`, sorted in each directory.
function julia_files(dir::AbstractString)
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
    return paths
end

# The files of the package in `root` that hold its code: those under `src/`
# and `ext/`, and its project files, sorted.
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

"""
    package_files(dir; exclude=String[]) -> Vector{String}

Every file under `dir`, as a path relative to it with `/` between its parts,
in sorted order, but those in the directory of git and in the directories
`exclude` (relative to `dir`).  A link is a file of its own, known by where
it points, as git knows it: a linked directory is not followed.
"""
function package_files(dir::AbstractString; exclude=String[])
    out = String[]
    pending = [""]
    while !isempty(pending)
        rel = pop!(pending)
        for name in readdir(isempty(rel) ? dir : joinpath(dir, rel))
            r = isempty(rel) ? name : string(rel, '/', name)
            path = joinpath(dir, r)
            if islink(path) || isfile(path)
                push!(out, r)
            elseif isdir(path)
                (name == VCS_DIRECTORY || r in exclude) || push!(pending, r)
            end
        end
    end
    return sort!(out)
end
