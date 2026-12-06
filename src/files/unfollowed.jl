"""
    IgnoredPaths(patterns)

The files that the configuration of the CI service says no test reads, as
patterns of paths relative to the package directory: `*` stands for any
characters but `/`, `**` for any characters, and every other character for
itself (`docs/**`, `**.md`, `LICENSE*`).
"""
struct IgnoredPaths
    regexes::Vector{Regex}
    IgnoredPaths(patterns=String[]) = new([pattern_regex(p) for p in patterns])
end

# The characters that a regular expression gives a meaning to.
const REGEX_SPECIALS = ('\\', '^', '$', '.', '|', '?', '*', '+', '(', ')', '[', ']', '{', '}')

function pattern_regex(pattern::AbstractString)
    out = IOBuffer()
    chars = collect(String(pattern))
    i = 1
    while i <= length(chars)
        c = chars[i]
        if c == '*' && i < length(chars) && chars[i + 1] == '*'
            print(out, ".*")
            i += 2
        elseif c == '*'
            print(out, "[^/]*")
            i += 1
        else
            c in REGEX_SPECIALS && print(out, '\\')
            print(out, c)
            i += 1
        end
    end
    return Regex(string('^', String(take!(out)), '$'))
end

ignored(rel::AbstractString, ignore::IgnoredPaths) = any(r -> occursin(r, rel), ignore.regexes)

"""
    followed_file(rel) -> Bool

Whether the test process follows the changes of the file `rel` (relative to
the package) by itself: a Julia file under `src/` or `ext/`, or a file of an
environment at the top of the package or in `test/`.  The Julia files under
`test/` are followed only for their declarations (`unfollowed_test_code`).
"""
function followed_file(rel::AbstractString)
    parts = splitpath(rel)
    length(parts) > 1 && first(parts) in PACKAGE_DIRECTORIES && last(splitext(rel)) == JULIA_EXTENSION && return true
    return is_environment_file(last(parts)) && (length(parts) == 1 || (length(parts) == 2 && first(parts) == TEST_DIRECTORY))
end

is_test_code(rel::AbstractString) = first(splitpath(rel)) == TEST_DIRECTORY && last(splitext(rel)) == JULIA_EXTENSION

# What declares test items and snippets: their code is compared in the test
# process.  They are macros of this package (`RegressionTestSelector.@testitem`).
const DECLARATION_MACROS = (Symbol("@testitem"), Symbol("@testsnippet"), Symbol("@noskip"))
const SELECTOR_MODULES = (nameof(@__MODULE__),)

# `include("file.jl")`: the declarations of the file are followed, and its other code is compared on its own.
is_literal_include(@nospecialize(ex)) =
    Meta.isexpr(ex, :call, 2) && ex.args[1] === :include && ex.args[2] isa String

# The top-level expressions of the code `text`, or nothing when it does not parse.
function top_level(text::String)
    parsed = try
        Meta.parseall(text)
    catch err
        rethrow_interrupt(err)
        return nothing
    end
    return Meta.isexpr(parsed, :toplevel) ? parsed.args : nothing
end

# The file that the test file `rel` includes with `include(path)`, relative to the package.
included_file(rel::AbstractString, path::AbstractString) = normpath(joinpath(dirname(rel), path))

"""
    unfollowed_test_code(text, dropped) -> String

The code of a test file that the test process does not follow: the file
without its declarations of test items and snippets and without the
`include(path)`s for whose `path` `dropped` is true, as code without line
numbers; empty when nothing is left.  A file that does not parse is its text.
"""
function unfollowed_test_code(text::String, dropped)
    exprs = top_level(text)
    exprs === nothing && return text
    kept = Any[ex for ex in exprs
               if !(ex isa LineNumberNode || is_macro_call(ex, DECLARATION_MACROS, SELECTOR_MODULES) ||
                    (is_literal_include(ex) && dropped(ex.args[2]::String)))]
    any(ex -> Meta.isexpr(ex, (:error, :incomplete)), kept) && return text
    return join(map(expr_text, kept), '\n')
end

"""
    declarations_only(texts) -> Set{String}

The test files of `texts` (their text by their path relative to the
package) that hold nothing but declarations of test items and snippets,
which the test process follows, and `include`s of such files: the least set
`S` with `F ∈ S` whenever `F` without its declarations and its `include`s
is empty and every file that `F` includes (`included_file`) is in `S`.  An
`include` of such a file is not compared, so that a new file of test items
does not run every test item; an `include` of any other file is (a file
that includes itself, through others or not, and a file that is not among
`texts`, are not in `S`).
"""
function declarations_only(texts::AbstractDict{String,String})
    code = Dict(rel => unfollowed_test_code(text, Returns(true)) for (rel, text) in texts)
    includes = Dict{String,Vector{String}}()
    for (rel, text) in texts
        exprs = top_level(text)
        includes[rel] = exprs === nothing ? String[] :
                        [included_file(rel, ex.args[2]::String) for ex in exprs if is_literal_include(ex)]
    end
    only = Dict{String,Bool}()
    return Set{String}(rel for rel in keys(texts) if only_declarations!(only, rel, code, includes))
end

# Whether `rel` is in the set of `declarations_only`, which `only` keeps for
# each file asked.  A file is taken not to be while the files that it
# includes are asked: one that it reaches again is in an include cycle, and
# so is not in the set, nor is any file that includes it.
function only_declarations!(only::Dict{String,Bool}, rel::String, code::Dict{String,String},
                            includes::Dict{String,Vector{String}})
    haskey(only, rel) && return only[rel]
    only[rel] = false
    haskey(code, rel) || return false
    return only[rel] = isempty(code[rel]) && all(f -> only_declarations!(only, f, code, includes), includes[rel])
end

"""
    unfollowed_files(dir; ignore=IgnoredPaths(), exclude=String[]) -> Dict{String,String}

The files of the package at `dir` that the test process does not follow
(`followed_file`, `unfollowed_test_code`, `declarations_only`), by their path relative
to `dir`, with the digest of their content.  Files that `ignore` matches,
the directories `exclude` (relative to `dir`) and the directory of git are
left out.
"""
function unfollowed_files(dir::AbstractString; ignore::IgnoredPaths=IgnoredPaths(), exclude=String[])
    out = Dict{String,String}()
    rels = String[rel for rel in package_files(dir; exclude) if !(followed_file(rel) || ignored(rel, ignore))]
    texts = Dict(rel => read(joinpath(dir, rel), String) for rel in rels
                 if is_test_code(rel) && !islink(joinpath(dir, rel)))
    only = declarations_only(texts)
    for rel in rels
        path = joinpath(dir, rel)
        if islink(path)
            out[rel] = digest(readlink(path))
        elseif is_test_code(rel)
            code = unfollowed_test_code(texts[rel], path -> included_file(rel, path) in only)
            isempty(code) || (out[rel] = digest(code))
        else
            out[rel] = digest(read(path))
        end
    end
    return out
end

"""
    changed_file(recorded, now) -> Union{Nothing,String}

The first path, in sorted order, whose file differs between the digests
`recorded` and `now`: changed, added or removed; or nothing.
"""
function changed_file(recorded::AbstractDict{String,String}, now::AbstractDict{String,String})
    for path in sort!(collect(union(keys(recorded), keys(now))))
        get(recorded, path, nothing) == get(now, path, nothing) || return path
    end
    return nothing
end
