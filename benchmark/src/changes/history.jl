# Changes from the history of a package (`history_changes`): each undoes one
# commit of its git repository on the code of the package as it is now,
# whose tests are those of the newest commit.  Undoing a commit that fixed a
# bug brings the bug back under the tests that the fix added.

# What a change that undoes a commit is after it.
const UNDONE = "undone"

# The format of `git log` that shows a commit by its short hash and subject.
const COMMIT_FORMAT = "--format=%h %s"

git_lines(repo::AbstractString, args::Vector{String}) = readlines(`git -C $repo $args`)

# Whether `git` with `args` succeeds in `repo`, saying nothing when it does not.
git_succeeds(repo::AbstractString, args::Vector{String}) = success(pipeline(`git -C $repo $args`; stderr=devnull))

"""
    commit_text(repo, commit, file) -> Union{Nothing,String}

The text of `file` (relative to the root of the repository `repo`) at
`commit`, or nothing when the commit has no such file.
"""
function commit_text(repo::AbstractString, commit::AbstractString, file::AbstractString)
    spec = string(commit, ":", file)
    git_succeeds(repo, ["cat-file", "-e", spec]) || return nothing
    return read(`git -C $repo show $spec`, String)
end

package_text(pkg::AbstractString, file::AbstractString) =
    (path = joinpath(pkg, file); isfile(path) ? read(path, String) : nothing)

"""
    package_commit(pkg, repo, head, depth) -> String

The newest commit among the `depth` commits of the first-parent history of
the commit `head` of the repository `repo` whose code (`CODE_DIRECTORIES`)
is the code of the package at `pkg`.
"""
function package_commit(pkg::AbstractString, repo::AbstractString, head::AbstractString, depth::Int)
    for c in git_lines(repo, ["rev-list", "--first-parent", "-n", string(depth), head])
        git_succeeds(repo, ["--work-tree=$(abspath(pkg))", "diff", "--quiet", c, "--", CODE_DIRECTORIES...]) && return c
    end
    error("no commit of the last $depth before $head of $repo has the code of $pkg")
end

"""
    history_changes(pkg, repo; head, commits, depth) -> Vector{Change}

At most `commits` changes that each undo one commit of the first-parent
history of the git repository `repo` (`REVERT_COMMIT`), newest first, among
the `depth` commits up to the one whose code the package at `pkg` has
(`package_commit`, from `head`).  The files of the code (`CODE_DIRECTORIES`) that a
commit changed get their text from before it (or are gone, when it added
them); a commit is left out when one of them is no longer as it left it, or
when it changed no code.  A merge is undone against its first parent.
"""
function history_changes(pkg::AbstractString, repo::AbstractString; head::AbstractString="HEAD", commits::Int=20,
                         depth::Int=200)
    newest = package_commit(pkg, repo, head, depth)
    out = Change[]
    for c in git_lines(repo, ["rev-list", "--first-parent", "-n", string(depth), newest])
        length(out) >= commits && break
        parent = string(c, "^1")
        git_succeeds(repo, ["rev-parse", "--verify", "--quiet", parent]) || continue
        files = git_lines(repo, ["diff", "--no-renames", "--name-only", parent, c, "--", CODE_DIRECTORIES...])
        isempty(files) && continue
        all(f -> package_text(pkg, f) == commit_text(repo, c, f), files) || continue
        undo = Modification[Rewrite(f, commit_text(repo, parent, f)) for f in files]
        subject = only(git_lines(repo, ["log", "-1", COMMIT_FORMAT, c]))
        push!(out, Change(REVERT_COMMIT, COMMIT, undo, 0, subject, UNDONE))
    end
    return out
end
