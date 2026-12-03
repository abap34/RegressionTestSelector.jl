# What a recording holds and what a selection found, written for a person to
# read: `show` of a `Trace`, and `explain`, which a selection writes when
# `ENV_EXPLAIN` asks for it.  A method and a call signature are written as
# calls (`call_text`), and paths relative to the directory that holds every
# recorded file.

# ---------------------------------------------------------------------- calls

# The names of the kinds of `Type{T}` in the text of a signature, whose
# first parameter calls the type `T` itself.
const TYPE_CALLEES = (:Type, :TypeEq, :TypeEgal)

# `ex` without `Core.` before the names of `Core`, which every module sees.
without_core(@nospecialize(ex)) = ex

function without_core(ex::Expr)
    Meta.isexpr(ex, :., 2) && ex.args[1] === :Core && ex.args[2] isa QuoteNode && return ex.args[2].value
    return Expr(ex.head, Any[without_core(a) for a in ex.args]...)
end

# Whether `ex` names a kind of `Type{T}` (`Type`, `Core.TypeEgal`).
is_type_callee(_) = false
is_type_callee(ex::Symbol) = ex in TYPE_CALLEES
is_type_callee(ex::Expr) = Meta.isexpr(ex, :., 2) && ex.args[2] isa QuoteNode && is_type_callee(ex.args[2].value)

# What the first parameter `p` of a signature calls, as the callee of a call:
# `f` of `typeof(f)`, `T` of `Type{T}`, and `(::C)` of any other type `C`.
function callee_expr(@nospecialize(p))
    Meta.isexpr(p, :call, 2) && p.args[1] === :typeof && return without_core(p.args[2])
    Meta.isexpr(p, :curly, 2) && is_type_callee(p.args[1]) && return without_core(p.args[2])
    return Expr(:(::), without_core(p))
end

"""
    SignatureCall(key)

The text of a signature as a call, and what it calls:
`Shapes.area(::Shapes.Circle)` and `Shapes.area` for
`Tuple{typeof(Shapes.area), Shapes.Circle}`, `Shapes.Circle(::Float64)` and
`Shapes.Circle` for the constructor `Tuple{Type{Shapes.Circle},
Core.Float64}`.  `key` itself, calling nothing (an empty callee), when it is
not the text of a tuple type.
"""
struct SignatureCall
    text::String
    callee::String
end

function SignatureCall(key::AbstractString)
    ex = try
        Meta.parse(key)
    catch
        return SignatureCall(key, "")
    end
    variables = Any[]
    while Meta.isexpr(ex, :where)
        append!(variables, ex.args[2:end])
        ex = ex.args[1]
    end
    (Meta.isexpr(ex, :curly) && ex.args[1] === :Tuple && length(ex.args) >= 2) || return SignatureCall(key, "")
    callee = callee_expr(ex.args[2])
    call = Expr(:call, callee, Any[Expr(:(::), without_core(p)) for p in ex.args[3:end]]...)
    isempty(variables) || (call = Expr(:where, call, Any[without_core(v) for v in variables]...))
    return SignatureCall(string(call), string(callee))
end

"""
    call_text(key) -> String

The text of a signature as a call (`SignatureCall`).
"""
call_text(key::AbstractString) = SignatureCall(key).text

# --------------------------------------------------------------------- layout

# The deepest directory that holds every one of the absolute paths among
# `files`, or "" when there is none.
function common_directory(files)
    paths = [splitpath(dirname(file)) for file in files if isabspath(file)]
    isempty(paths) && return ""
    common = first(paths)
    for parts in paths
        n = 0
        while n < min(length(common), length(parts)) && common[n + 1] == parts[n + 1]
            n += 1
        end
        common = common[1:n]
    end
    return isempty(common) ? "" : joinpath(common...)
end

# The widest call that is padded, with the tree drawn before it; a wider one
# is followed by its location.
const MAX_CALL_WIDTH = 64

"""
    Layout(trace)

How the texts of a recording are written: its methods and call signatures
as calls (`SignatureCall`), by id, padded to `width`; which of the
signatures call a function or a type of the package (`own_calls`), and are
written one by one; and paths relative to `root`, the directory that holds
every recorded file.
"""
struct Layout
    root::String
    methods::Vector{String}
    signatures::Vector{String}
    own_calls::BitVector
    width::Int
end

function Layout(trace::Trace)
    methods = SignatureCall[SignatureCall(m.key) for m in trace.methods]
    signatures = SignatureCall[SignatureCall(s.text) for s in trace.signatures]
    callees = Set{String}(c.callee for c in methods if !isempty(c.callee))
    own_calls = BitVector([c.callee in callees for c in signatures])
    texts = String[c.text for c in methods]
    widest = maximum(c -> textwidth(c.text), signatures[own_calls]; init=0)
    for r in trace.items
        widest = max(widest, tree_width(MethodTree(r), texts))
    end
    root = common_directory(Iterators.flatten(((m.file for m in trace.methods), (i.file for i in trace.items))))
    return Layout(root, texts, String[c.text for c in signatures], own_calls, min(MAX_CALL_WIDTH, widest))
end

# `text` with the paths under the root written relative to it.
shown(layout::Layout, text::AbstractString) = isempty(layout.root) ? String(text) : replace(text, layout.root * "/" => "")

location(file, line) = string(file, ':', line)

# ---------------------------------------------------------------------- rows

const DIM = :light_black
const RUN_COLOR = :yellow
const SKIP_COLOR = :green
const CHANGE_COLOR = :red
const MARK = "▸ "
const NO_MARK = "  "
const ROW_INDENT = "    "
const LABEL_WIDTH = 10

heading(io::IO, text::AbstractString) = (printstyled(io, text; bold=true); println(io))

"""
    print_row(io, layout, label, text; location="", note="")

A row: a label (empty under the first row of a group), a call or another
text, where it is defined, and what a change does to it.  A row with a note
is marked.
"""
function print_row(io::IO, layout::Layout, label::AbstractString, text::AbstractString; location::AbstractString="",
        note::AbstractString="")
    print(io, ROW_INDENT, rpad(label, LABEL_WIDTH))
    isempty(note) ? print(io, NO_MARK) : printstyled(io, MARK; color=CHANGE_COLOR)
    print(io, text)
    isempty(location) && isempty(note) && return println(io)
    print(io, " "^max(2, layout.width - textwidth(text) + 2))
    isempty(location) || printstyled(io, shown(layout, location); color=DIM)
    isempty(location) || isempty(note) || print(io, "  ")
    isempty(note) || printstyled(io, note; color=CHANGE_COLOR)
    println(io)
    return
end

# A group of rows under one label.
function print_rows(io::IO, layout::Layout, label::AbstractString, rows)
    for (i, row) in enumerate(rows)
        print_row(io, layout, i == 1 ? label : "", row.text; location=get(row, :location, ""), note=get(row, :note, ""))
    end
    return
end

function outcome_text(o::Outcome)
    counts = [string(n, ' ', what) for (n, what) in ((o.passes, "passed"), (o.fails, "failed"), (o.errors, "errored"),
                  (o.broken, "broken")) if n > 0]
    return string(isempty(counts) ? "no tests" : join(counts, ", "), " in ", round(o.seconds; sigdigits=2), " s")
end

# Whether a test item passed, as a mark.
const PASSED_MARK = "✓"
const FAILED_MARK = "✗"
const PASSED_COLOR = :green
const FAILED_COLOR = :red

print_outcome_mark(io::IO, passed::Bool) =
    printstyled(io, passed ? PASSED_MARK : FAILED_MARK; color=passed ? PASSED_COLOR : FAILED_COLOR, bold=true)

# The row of how a test item did in the recorded run.
function print_outcome_row(io::IO, label::AbstractString, o::Outcome)
    print(io, ROW_INDENT, rpad(label, LABEL_WIDTH), NO_MARK)
    print_outcome_mark(io, passed(o))
    println(io, ' ', outcome_text(o))
    return
end

# ---------------------------------------------------------------------- notes

"""
    Notes

What the changes reach in a recording: notes on the recorded methods and
call signatures, by id; and the recorded signatures that each added method
may take over, by the method's name.
"""
struct Notes
    methods::Dict{Int,Vector{String}}
    signatures::Dict{Int,Vector{String}}
    takes::Dict{String,Vector{Int}}
end

Notes() = Notes(Dict{Int,Vector{String}}(), Dict{Int,Vector{String}}(), Dict{String,Vector{Int}}())

note!(notes::Dict{Int,Vector{String}}, id::Int, text::String) = (push!(get!(Vector{String}, notes, id), text); notes)

note_of(notes::Dict{Int,Vector{String}}, id::Int) = join(get(notes, id, String[]), "; ")

# Why the recorded method `r`, which the selection counts as changed, is
# changed, given the methods of its name now (`methods_by_key`): it is gone,
# or its code differs, or one of its digests is empty (`method_digest`: its
# code has no text that two processes agree on), which counts as changed.
function change_note(r::RecordedMethod, now::Vector{Method}, names::Names)
    isempty(now) && return "gone"
    (isempty(r.digest) || isempty(method_digest(names, only(now)))) && return "its code cannot be compared"
    return "its code changed"
end

"""
    Notes(trace, t, changes)

What `changes` (`changes_since`) reach in the recording `trace` of the
package `t`, which is loaded as it is now.
"""
function Notes(trace::Trace, t::Target, c::Changes)
    notes = Notes()
    names = Names(t)
    current = methods_by_key(t, names)
    for id in sort!(collect(c.methods.changed))
        note!(notes.methods, id, change_note(trace.methods[id], get(current, trace.methods[id].key, Method[]), names))
    end
    foreach(id -> note!(notes.methods, id, "reads a changed type or names one"), sort!(collect(c.touched.methods)))
    if !isempty(c.methods.added)
        reader = TypeReader(names)
        reached = sort!(collect(c.reached))
        for (key, m) in c.methods.added
            taken = notes.takes[key] = Int[id for id in reached if may_reach(reader, m, key, trace.signatures[id])]
            note = "an added method may take it over: " * call_text(key)
            for id in taken
                note!(notes.signatures, id, note)
            end
        end
    end
    foreach(id -> note!(notes.signatures, id, "names a changed type"), sort!(collect(c.touched.signatures)))
    return notes
end

# What changed in the code of the test item `item` since its recording `r`,
# and the names in it that a change reaches, as rows.  `snippets` are the
# codes of the snippets now (`snippet_texts`).
function code_rows(trace::Trace, r::RecordedItem, item::Item, snippets::Dict{Symbol,String}, c::Changes)
    rows = @NamedTuple{text::String, note::String}[]
    r.setup == item.setup ||
        push!(rows, (text="its setup", note=string("changed from [", join(r.setup, ", "), "] to [", join(item.setup, ", "), "]")))
    for s in item.setup
        s in r.setup && get(trace.snippets, s, "") != get(snippets, s, "") && push!(rows, (text="the snippet $s", note="changed"))
    end
    body = located_text(item.code)
    r.body == body || push!(rows, (text="its body", note="changed"))
    code = item_code(snippets, item.setup, body)
    for (pattern, what) in ((c.touched.code, "which a changed type reaches"), (c.exports, "whose export changed"))
        pattern === nothing && continue
        found = unique!(String[m.match for m in eachmatch(pattern, code)])
        isempty(found) || push!(rows, (text=string("names ", join(found, ", ")), note=what))
    end
    return rows
end

# ------------------------------------------------------------------- the uses

# How the rows of the methods of a test item draw their tree: a root, which
# has no branch; a method that the code of another one leads to over the
# edges (the last one under it, and one past code of other modules); and the
# lines that go on below them.
const ROOT_BRANCH = ""
const BRANCH = "├─ "
const LAST_BRANCH = "└─ "
const FAR_BRANCH = "├┄ "
const LAST_FAR_BRANCH = "└┄ "
const STEM = "│  "
const NO_STEM = "   "

"""
    MethodTree(r)

The methods of the recorded test item `r` as a forest: under each method,
the ones that its code leads to over the edges (`RecordedItem`).  The roots
are under 0.
"""
struct MethodTree
    children::Dict{Int,Vector{Int}}
    through::Dict{Int,Int}
end

function MethodTree(r::RecordedItem)
    used = Set(r.methods)
    children = Dict{Int,Vector{Int}}()
    for (id, p) in zip(r.methods, r.parents)
        push!(get!(Vector{Int}, children, p in used ? p : 0), id)
    end
    return MethodTree(children, Dict(zip(r.methods, r.through)))
end

children(tree::MethodTree, id::Int) = get(tree.children, id, Int[])

# The widest row of `tree` under `id`, at `level`, with the `texts` of its
# methods: a method under another is drawn after one more `BRANCH`.
tree_width(tree::MethodTree, texts::Vector{String}, id::Int=0, level::Int=0) =
    maximum(c -> max(level * textwidth(BRANCH) + textwidth(texts[c]),
            tree_width(tree, texts, c, level + 1)), children(tree, id); init=0)

# The methods that a change reaches, or that lead to one that it reaches.
function leading_to_changes!(hot::Set{Int}, tree::MethodTree, notes::Notes, id::Int=0)
    reaches = haskey(notes.methods, id)
    for c in children(tree, id)
        reaches |= leading_to_changes!(hot, tree, notes, c)
    end
    reaches && push!(hot, id)
    return reaches
end

past_other_modules(n::Int) = string("past ", n, n == 1 ? " node" : " nodes", " of other modules")

# A row of the tree: the method `id`, drawn with `stem` and `branch`, then the
# methods under it.
function print_tree_row(io::IO, layout::Layout, trace::Trace, tree::MethodTree, notes::Notes, hot::Set{Int},
        label::AbstractString, stem::String, branch::String, id::Int)
    note = note_of(notes.methods, id)
    leads = id in hot
    text = layout.methods[id]
    print(io, ROW_INDENT, rpad(label, LABEL_WIDTH))
    isempty(note) ? print(io, NO_MARK) : printstyled(io, MARK; color=CHANGE_COLOR)
    printstyled(io, stem; color=DIM)
    printstyled(io, branch; color=leads ? CHANGE_COLOR : DIM)
    printstyled(io, text; color=isempty(note) ? :normal : CHANGE_COLOR, bold=leads)
    print(io, " "^max(2, layout.width - textwidth(stem) - textwidth(branch) - textwidth(text) + 2))
    printstyled(io, shown(layout, location(trace.methods[id].file, trace.methods[id].line)); color=DIM)
    n = tree.through[id]
    n == 0 || printstyled(io, "  ", past_other_modules(n); color=DIM)
    isempty(note) || printstyled(io, "  ", note; color=CHANGE_COLOR)
    println(io)
    below = children(tree, id)
    for (k, c) in enumerate(below)
        last_one = k == length(below)
        far = tree.through[c] > 0
        twig = last_one ? (far ? LAST_FAR_BRANCH : LAST_BRANCH) : (far ? FAR_BRANCH : BRANCH)
        print_tree_row(io, layout, trace, tree, notes, hot, "", branch == ROOT_BRANCH ? stem :
            stem * (branch in (LAST_BRANCH, LAST_FAR_BRANCH) ? NO_STEM : STEM), twig, c)
    end
    return
end

# The methods of the package that the recorded test item `r` used, as a tree
# of what its run reached and what the edges lead to from there, and its
# calls that involve the package, with the notes on them.
function print_uses(io::IO, layout::Layout, trace::Trace, r::RecordedItem, notes::Notes)
    tree = MethodTree(r)
    hot = Set{Int}()
    leading_to_changes!(hot, tree, notes)
    roots = children(tree, 0)
    isempty(roots) && print_row(io, layout, "methods", "none")
    for (k, id) in enumerate(roots)
        print_tree_row(io, layout, trace, tree, notes, hot, k == 1 ? "methods" : "", "", ROOT_BRANCH, id)
    end
    rows = [(text=layout.signatures[id], note=note_of(notes.signatures, id)) for id in r.signatures if layout.own_calls[id]]
    others = [id for id in r.signatures if !layout.own_calls[id]]
    isempty(others) || push!(rows, (text=calls_of_other_modules(length(others)), note=counted_notes(notes.signatures, others)))
    print_rows(io, layout, "calls", isempty(rows) ? [(text="none", note="")] : rows)
    return
end

calls_of_other_modules(n::Int) = string(n, n == 1 ? " call" : " calls", " of functions of other modules")

# The notes on the signatures `ids`, each once, with how many it is on.
function counted_notes(notes::Dict{Int,Vector{String}}, ids::Vector{Int})
    counts = Dict{String,Int}()
    for id in ids, note in get(notes, id, String[])
        counts[note] = get(counts, note, 0) + 1
    end
    return join((string(note, " (", n, ")") for (note, n) in sort!(collect(counts))), "; ")
end

# The name of a test item and where it is declared.
function print_item_name(io::IO, layout::Layout, name::AbstractString, file::AbstractString, line::Int)
    printstyled(io, name; bold=true)
    print(io, "  ")
    printstyled(io, shown(layout, location(file, line)); color=DIM)
    return
end

# A test item that runs, or is skipped.
function print_item_heading(io::IO, layout::Layout, name::AbstractString, file::AbstractString, line::Int, run::Bool)
    print(io, "  ")
    printstyled(io, run ? "run " : "skip"; color=run ? RUN_COLOR : SKIP_COLOR, bold=true)
    print(io, "  ")
    print_item_name(io, layout, name, file, line)
    println(io)
    return
end

"""
    show(io, MIME"text/plain"(), trace::Trace)

What each test item of the recording used: the methods of the package that
it reached, and its calls that involve the package; after whether it
passed in the recorded run.
"""
function Base.show(io::IO, ::MIME"text/plain", trace::Trace)
    layout = Layout(trace)
    failed = count(r -> !passed(r.outcome), trace.items)
    printstyled(io, "A recording of ", length(trace.items), " test items, by Julia ", trace.julia; bold=true)
    for (ok, n) in ((true, length(trace.items) - failed), (false, failed))
        n == 0 && continue
        print(io, "  ")
        print_outcome_mark(io, ok)
        print(io, ' ', n, ok ? " passed" : " failed")
    end
    println(io)
    for r in trace.items
        print(io, "  ")
        print_outcome_mark(io, passed(r.outcome))
        print(io, ' ')
        print_item_name(io, layout, r.name, r.file, r.line)
        printstyled(io, "  ", outcome_text(r.outcome); color=DIM)
        println(io)
        print_uses(io, layout, trace, r, Notes())
    end
    return
end

# ---------------------------------------------------------------- the changes

function print_changes(io::IO, layout::Layout, trace::Trace, c::Changes, notes::Notes)
    rows = 0
    for d in c.types.changed
        print_row(io, layout, rows == 0 ? "types" : "", d; note="changed")
        rows += 1
    end
    if !isempty(c.types)
        print_row(io, layout, "", string("which reach ", join(sort!(collect(c.types.names)), ", ")))
    end
    changed = sort!(collect(c.methods.changed))
    print_rows(io, layout, "methods", [(text=layout.methods[id],
        location=location(trace.methods[id].file, trace.methods[id].line), note=first(notes.methods[id])) for id in changed])
    rows += length(changed)
    for (i, (key, m)) in enumerate(sort(c.methods.added; by=first))
        print_row(io, layout, i == 1 ? "added" : "", call_text(key); location=location(m.file, m.line), note="added")
        taken = notes.takes[key]
        isempty(taken) && print_row(io, layout, "", "which takes over no recorded call")
        for (j, id) in enumerate(taken)
            print_row(io, layout, "", string(j == 1 ? "which may take over " : "                    ", layout.signatures[id]))
        end
        rows += 1
    end
    reading = [id for id in sort!(collect(c.touched.methods)) if !(id in c.methods.changed)]
    print_rows(io, layout, "readers", [(text=layout.methods[id],
        location=location(trace.methods[id].file, trace.methods[id].line), note="reads a changed type or names one")
        for id in reading])
    naming = sort!(collect(c.touched.signatures))
    others = count(id -> !layout.own_calls[id], naming)
    print_rows(io, layout, "calls", vcat([(text=layout.signatures[id], note="names a changed type") for id in naming
                                          if layout.own_calls[id]],
        others == 0 ? @NamedTuple{text::String, note::String}[] :
        [(text=calls_of_other_modules(others), note="names a changed type")]))
    print_rows(io, layout, "exports", [(text=name, note="its export changed") for name in c.exported])
    rows += length(reading) + length(naming) + length(c.exported)
    rows == 0 && print_row(io, layout, "nothing", "that a test item can use")
    return
end

# The change that the selection does not follow, for `reason`, and every test item, which runs.
function print_unfollowed(io::IO, layout::Layout, reason::String, items::Vector{Item})
    print_row(io, layout, "reason", reason; note="not followed")
    heading(io, string("Every one of the ", length(items), " test items runs"))
    foreach(item -> print_item_heading(io, layout, item.name, item.file, item.line, true), items)
    return
end

"""
    explain(io, trace, t, items, changes, selection)

Write for a person what changed in the package `t` since the recording
`trace` (`changes`, from `changes_since`), and for each of `items` whether
`selection` runs it and why, with what it used in the recorded run: the
methods of the package that it reached and its calls that involve the
package, marked where a change reaches them.  For a change that the
selection does not follow, why every test item runs.
"""
function explain(io::IO, trace::Trace, t::Target, items::Vector{Item}, changes::Changes, s::Selection)
    layout = Layout(trace)
    isempty(trace.assume) ||
        print_row(io, layout, "assumed", string(assumptions_text(trace.assume), " (", ENV_ASSUME, " of the recording)"))
    heading(io, "What changed since the recording")
    changes.reason === nothing || return print_unfollowed(io, layout, changes.reason, items)
    notes = Notes(trace, t, changes)
    print_changes(io, layout, trace, changes, notes)
    recorded = Dict(r.name => r for r in trace.items)
    running = count(item -> s.decisions[item.name].run, items)
    saved = sum((recorded[item.name].outcome.seconds for item in items if !s.decisions[item.name].run); init=0.0)
    skipped = length(items) - running
    heading(io, string(running, " of ", length(items), " test items run",
        skipped == 0 ? "" : string("; the ", skipped, " skipped took ", round(saved; sigdigits=2), " s in the recorded run")))
    snippets = snippet_texts(items)
    for item in items
        d = s.decisions[item.name]
        print_item_heading(io, layout, item.name, item.file, item.line, d.run)
        print_row(io, layout, d.run ? "why" : "why not", d.run ? shown(layout, d.why) : "nothing that it used changed")
        r = get(recorded, item.name, nothing)
        r === nothing && continue
        print_rows(io, layout, "code", code_rows(trace, r, item, snippets, changes))
        print_outcome_row(io, "recorded", r.outcome)
        print_uses(io, layout, trace, r, notes)
    end
    declared = Set(item.name for item in items)
    gone = [r.name for r in trace.items if !(r.name in declared)]
    isempty(gone) || print_row(io, layout, "gone", join(gone, ", "); note="no longer declared")
    return
end
