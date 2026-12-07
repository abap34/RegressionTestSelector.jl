# The benchmarks of the real packages of a catalog (`CATALOG`), run again
# from nothing but the catalog and its patches (`run_suite`): each package is
# cloned, taken at its pinned commit, patched so that its tests are test
# items, and benchmarked with commits undone and with the changes of the
# operators.  The files of the work directory are listed in `SuiteFiles`.

const CATALOG = joinpath(dirname(@__DIR__), "packages.toml")
const PATCHES = joinpath(dirname(@__DIR__), "packages")
const PATCH_EXTENSION = ".patch"

"""
    Entry

A package of the catalog: its name, the URL of its git repository, the
commit that it is benchmarked at, at most how many commits before it are
undone (`history_changes`), and at most how many changes of each operator
and region are drawn (`sample`).
"""
struct Entry
    name::String
    url::String
    commit::String
    commits::Int
    per_group::Int
end

# The keys of an entry of the catalog.
module CatalogKeys
const PACKAGES = "package"
const NAME = "name"
const URL = "url"
const COMMIT = "commit"
const COMMITS = "commits"
const PER_GROUP = "per_group"
end

function read_catalog(path::AbstractString)
    entries = TOML.parsefile(path)[CatalogKeys.PACKAGES]
    return [Entry(e[CatalogKeys.NAME], e[CatalogKeys.URL], e[CatalogKeys.COMMIT], e[CatalogKeys.COMMITS],
        e[CatalogKeys.PER_GROUP]) for e in entries]
end

patch_path(e::Entry) = joinpath(PATCHES, e.name * PATCH_EXTENSION)

# The files of the work directory of a suite.
module SuiteFiles
const REPOSITORIES = "repositories"   # a clone of the repository of each package
const SOURCES = "sources"             # each package at its commit, patched
const CATALOG = "catalog.tsv"         # the entries that ran, with the digests of their patches
const SUMMARY = "summary.md"          # the tables of every benchmark of the suite
end

"""
    Kind

What a benchmark of a package of a suite changes: its commits, undone
(`UNDO_COMMITS`), or its code, by the operators (`USE_OPERATORS`).
"""
@enum Kind UNDO_COMMITS USE_OPERATORS

const KIND_VALUES = Dict(UNDO_COMMITS => "commits", USE_OPERATORS => "operators")

work_name(e::Entry, k::Kind) = string(e.name, "-", KIND_VALUES[k])

const CATALOG_COLUMNS = ["package", "url", "commit", "commits", "per_group", "patch_sha256"]

catalog_row(e::Entry) = Dict(zip(CATALOG_COLUMNS, string.((e.name, e.url, e.commit, e.commits, e.per_group,
    bytes2hex(open(SHA.sha256, patch_path(e)))))))

# Write the table of the entries that ran (`SuiteFiles.CATALOG`), its rows
# `rows` (by package), in the order of the catalog `entries`.
function write_catalog_table(path::AbstractString, rows::Dict{String,Dict{String,String}}, entries::Vector{Entry})
    open(path, "w") do io
        write_row(io, CATALOG_COLUMNS)
        for e in entries
            haskey(rows, e.name) && write_row(io, [rows[e.name][c] for c in CATALOG_COLUMNS])
        end
    end
    return path
end

# The work directories in `work` of the benchmarks of `entries` that have begun.
begun_works(work::AbstractString, entries::Vector{Entry}) =
    [dir for e in entries for k in instances(Kind) for dir in (joinpath(work, work_name(e, k)),)
     if isfile(joinpath(dir, WorkFiles.SETUP))]

"""
    clone!(e, dir) -> String

The clone of the repository of `e` in `dir`, made when there is none, and
fetched again when it does not have the commit of `e`.
"""
function clone!(e::Entry, dir::AbstractString)
    repo = joinpath(dir, e.name)
    isdir(joinpath(repo, ".git")) || run(`git clone --quiet $(e.url) $repo`)
    has_commit() = git_succeeds(repo, ["cat-file", "-e", string(e.commit, "^{commit}")])
    has_commit() || run(`git -C $repo fetch --quiet origin`)
    has_commit() || error("the repository of ", e.name, " at ", e.url, " has no commit ", e.commit)
    return repo
end

"""
    patched_source(e, repo, dest) -> String

The package of `e` at `dest`, which replaces what is there: the files of its
commit in the clone `repo`, with its patch.
"""
function patched_source(e::Entry, repo::AbstractString, dest::AbstractString)
    rm(dest; force=true, recursive=true)
    mkpath(dest)
    run(pipeline(`git -C $repo archive --format=tar $(e.commit)`, `tar -x -C $dest`))
    run(`patch -p1 -s -d $dest -i $(patch_path(e))`)
    return dest
end

"""
    run_suite(work, setup; catalog, only, kinds) -> String

Benchmark every package of the catalog (or the ones named in `only`) in the
work directory `work`, each with each of `kinds` (`Kind`), with `setup`
but for what the catalog says of the package; then write the tables of
every benchmark of the catalog in `work` (`summary`), with those of earlier
suites.  What an earlier suite in `work` judged is kept.  The path of the
tables.
"""
function run_suite(work::AbstractString, setup::Setup; catalog::AbstractString=CATALOG,
                   only::Vector{String}=String[], kinds::Vector{Kind}=collect(instances(Kind)))
    all_entries = read_catalog(catalog)
    unknown = setdiff(only, [e.name for e in all_entries])
    isempty(unknown) || error("no package of the catalog is named ", join(unknown, ", "))
    entries = isempty(only) ? all_entries : filter(e -> e.name in only, all_entries)
    mkpath(work)
    table = joinpath(work, SuiteFiles.CATALOG)
    rows = Dict(r[first(CATALOG_COLUMNS)] => r for r in read_rows(table))
    for e in entries
        rows[e.name] = catalog_row(e)
        write_catalog_table(table, rows, all_entries)
        repo = clone!(e, joinpath(work, SuiteFiles.REPOSITORIES))
        source = patched_source(e, repo, joinpath(work, SuiteFiles.SOURCES, e.name))
        for k in kinds
            println("== ", e.name, " ", KIND_VALUES[k])
            s = k == UNDO_COMMITS ? Setup(setup; history=repo, history_head=e.commit, commits=e.commits) :
                Setup(setup; history="", per_group=e.per_group)
            dir = joinpath(work, work_name(e, k))
            run_benchmark(source, dir, s)
        end
    end
    out = joinpath(work, SuiteFiles.SUMMARY)
    open(io -> summary(io, begun_works(work, all_entries)), out, "w")
    return out
end
