# The copy of a package in a directory of work, which loads this checkout of
# RegressionTestSelector, and the edits made to it.

# This checkout of RegressionTestSelector, which the copies load.
const PRODUCT_DIR = pkgdir(RegressionTestSelector)

# What a copy leaves out, at any depth: histories, resolved environments,
# and recordings.
const LEFT_OUT = (".git", "Manifest.toml", "JuliaManifest.toml", RTS.RECORDING_DIR)

# The project files of a package that may name RegressionTestSelector by its path.
const PROJECT_FILES = ("Project.toml", joinpath("test", "Project.toml"))

# Where a project file names packages by their paths: `[sources]`, with
# `RegressionTestSelector = {path = "..."}`.
const SOURCES_KEY = "sources"
const SOURCE_PATH_KEY = "path"
const SELECTOR_NAME = String(nameof(RegressionTestSelector))

"""
    write_project(path, project)

Write the project file `project` (as `TOML.parsefile` reads it) at `path`,
its keys sorted: the copies and the changes of a project file write it so,
and differ only where they differ.
"""
write_project(path::AbstractString, project::Dict{String,Any}) = open(io -> TOML.print(io, project; sorted=true), path, "w")

function copy_tree(src::AbstractString, dest::AbstractString)
    mkpath(dest)
    for entry in readdir(src)
        entry in LEFT_OUT && continue
        from, to = joinpath(src, entry), joinpath(dest, entry)
        isdir(from) ? copy_tree(from, to) : cp(from, to)
    end
    return dest
end

"""
    copy_package(src, dest) -> String

A copy of the package directory `src` at `dest`, which replaces what is
there, without what `LEFT_OUT` names, and whose project files
(`write_project`) name this checkout of RegressionTestSelector
(`PRODUCT_DIR`) where they name one by its path.
"""
function copy_package(src::AbstractString, dest::AbstractString)
    rm(dest; force=true, recursive=true)
    copy_tree(src, dest)
    for project in PROJECT_FILES
        path = joinpath(dest, project)
        isfile(path) || continue
        p = TOML.parsefile(path)
        sources = get(p, SOURCES_KEY, nothing)
        if sources isa Dict && haskey(sources, SELECTOR_NAME)
            sources[SELECTOR_NAME] = Dict{String,Any}(SOURCE_PATH_KEY => PRODUCT_DIR)
        end
        write_project(path, p)
    end
    return dest
end

"""
    Edit(file, bytes, text)

A change of one file of a package: the bytes `bytes` of the file `file`
(relative to the package directory) replaced with `text`.  The empty range
`b:b-1` inserts `text` before the byte `b`.
"""
struct Edit
    file::String
    bytes::UnitRange{Int}
    text::String
end

# The text of the file `bytes` with the edit `e`.
edited(bytes::Vector{UInt8}, e::Edit) =
    vcat(bytes[1:(first(e.bytes) - 1)], Vector{UInt8}(codeunits(e.text)), bytes[(last(e.bytes) + 1):end])

"""
    Rewrite(file, text)

A file of a package (relative to the package directory) as a whole: the
text `text`, or no such file when `text` is nothing.
"""
struct Rewrite
    file::String
    text::Union{Nothing,String}
end

"""
    Modification

One modification of a file of a package: an `Edit` of some of its bytes,
or a `Rewrite` of all of it.
"""
const Modification = Union{Edit,Rewrite}

# The bytes of a file that were `bytes` (nothing: no such file) after the modification.
modified(bytes::Union{Nothing,Vector{UInt8}}, e::Edit) = edited(something(bytes, UInt8[]), e)
modified(::Union{Nothing,Vector{UInt8}}, r::Rewrite) = r.text === nothing ? nothing : Vector{UInt8}(codeunits(r.text))

file_bytes(path::AbstractString) = isfile(path) ? read(path) : nothing

function write_or_remove(path::AbstractString, bytes::Union{Nothing,Vector{UInt8}})
    if bytes === nothing
        rm(path; force=true)
    else
        mkpath(dirname(path))
        write(path, bytes)
    end
    return path
end

"""
    with_edits(f, pkg, modifications)

Call `f()` while the package at `pkg` has the modifications, made in order
(a second one of a file applies to its text after the first); every file is
as it was afterwards, or gone if there was none, also when `f` throws.
"""
function with_edits(f, pkg::AbstractString, modifications::Vector{<:Modification})
    files = unique!([m.file for m in modifications])
    originals = Dict(file => file_bytes(joinpath(pkg, file)) for file in files)
    try
        for m in modifications
            path = joinpath(pkg, m.file)
            write_or_remove(path, modified(file_bytes(path), m))
        end
        return f()
    finally
        for (file, bytes) in originals
            write_or_remove(joinpath(pkg, file), bytes)
        end
    end
end

with_edit(f, pkg::AbstractString, e::Edit) = with_edits(f, pkg, [e])
