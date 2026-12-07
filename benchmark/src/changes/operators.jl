# Finding every change that the operators can make to a package
# (`package_changes`).

# The token changes (`TOKEN`) of the operators and names, both ways where it
# is a pair; an integer `n` becomes `n + 1`.
const SWAPS = Dict("+" => "-", "-" => "+", "*" => "+", "<" => "<=", "<=" => "<", ">" => ">=", ">=" => ">",
    "==" => "!=", "!=" => "==", "true" => "false", "false" => "true", "÷" => "*", "min" => "max", "max" => "min",
    "first" => "last", "last" => "first")

# The functions whose calls a token change negates (`isempty(x)` becomes
# `!isempty(x)`): only where the name is called, not where it is named
# (`Base.isempty`, `import Base: isempty`).
const NEGATED_CALLS = ("isempty",)
const NEGATION = "!"

# The functions that an import that renames one may import instead (`SWAP_IMPORT`).
const IMPORT_SWAPS = Dict("sum" => "prod", "prod" => "sum", "maximum" => "minimum", "minimum" => "maximum",
    "first" => "last", "last" => "first", "min" => "max", "max" => "min")

# What `EDIT_DOCSTRING` adds to a docstring, and `SHIFT_LINES` before the code of a file.
const DOCSTRING_EDIT = " Edited."
const SHIFTED_LINE = "# A line that moves the code below it.\n"

# The macros of precompile workloads (PrecompileTools).
const WORKLOAD_MACROS = (Symbol("@compile_workload"), Symbol("@setup_workload"))

# The macros that declare test items and snippets.
const ITEM_MACRO = Symbol("@testitem")
const SNIPPET_MACRO = Symbol("@testsnippet")
const NOSKIP_MACRO = Symbol("@noskip")

# The name of the method that runs when a module is loaded: a name that
# Julia gives a meaning, which is not exported.
const INIT_NAME = "__init__"

# The directories of the code of a package, and of its tests.
const CODE_DIRECTORIES = ("src", "ext")
const TEST_DIRECTORY = "test"
const PROJECT_FILE = "Project.toml"
const JULIA_EXTENSION = ".jl"

# The keywords that `UNEXPORT` writes a statement again with.
const EXPORT_KEYWORDS = Dict(K"export" => "export", K"public" => "public")

"""
    ModuleNames

What a module of the package defines and exports, as the walk of its
statements finds them: the functions that its methods define, by name, and
the names that it exports or makes public.
"""
struct ModuleNames
    functions::Set{String}
    exported::Set{String}
end

ModuleNames() = ModuleNames(Set{String}(), Set{String}())

"""
    Walk

The walk of the top-level statements of one file (`file`, relative to the
package directory), which adds the changes that it finds to `out`, with what
the modules around the statement define and export (`modules`).
"""
struct Walk
    file::String
    out::Vector{Change}
    modules::Vector{ModuleNames}
end

function add!(w::Walk, operator::Operator, region::Region, node::SyntaxNode, text::String)
    push!(w.out, Change(operator, region, Edit(w.file, code_bytes(node), text), node_line(node), code_text(node), text))
    return w
end

function insert_change!(w::Walk, operator::Operator, region::Region, at::Int, line::Int, text::String)
    push!(w.out, Change(operator, region, Edit(w.file, at:(at - 1), text), line, "", text))
    return w
end

# The token that the leaf `leaf` becomes (`TOKEN`), or nothing.
function swapped(leaf::SyntaxNode)
    text = node_text(leaf)
    if kind(leaf) == K"Integer"
        n = tryparse(Int, text)
        return n === nothing ? nothing : string(n + 1)
    end
    text in NEGATED_CALLS && return is_callee(leaf) ? NEGATION * text : nothing
    return get(SWAPS, text, nothing)
end

# Whether the leaf `leaf` is what its call calls (`f` of `f(x)`).
function is_callee(leaf::SyntaxNode)
    p = leaf.parent
    return p !== nothing && kind(p) == K"call" && first(children(p)) === leaf
end

# Every token change (`TOKEN`) in `nodes`, in `region`.
function tokens!(w::Walk, region::Region, nodes::SyntaxNode...)
    for node in nodes, leaf in leaves(node)
        new = swapped(leaf)
        new === nothing || add!(w, TOKEN, region, leaf, new)
    end
    return w
end

statements!(w::Walk, block::SyntaxNode) = foreach(st -> statement!(w, st, st), children(block))

"""
    statement!(w, st, outer)

Add the changes of the top-level statement `st`, which is `outer` or inside
it: what deleting it removes, with its docstring and its macros.
"""
function statement!(w::Walk, st::SyntaxNode, outer::SyntaxNode)
    k = kind(st)
    if k == K"toplevel" || k == K"block"
        statements!(w, st)
    elseif k == K"module"
        module!(w, st)
    elseif k == K"doc"
        docstring!(w, children(st)[1])
        statement!(w, children(st)[end], outer)
    elseif k == K"macrocall"
        macrocall!(w, st, outer)
    elseif k == K"function"
        method!(w, st, outer, false)
    elseif k == K"macro"
        length(children(st)) == 2 && tokens!(w, MACRO, children(st)[2])
    elseif k == K"struct" || k == K"abstract"
        type!(w, st)
    elseif k == K"primitive"
        nothing
    elseif k == K"const"
        tokens!(w, CONSTANT, children(st)[1])
    elseif k == K"using" || k == K"import"
        imports!(w, st)
    elseif k == K"export" || k == K"public"
        exports!(w, st)
    elseif k == K"if"
        conditional!(w, st)
    elseif is_include(st)
        nothing
    else
        tokens!(w, LOAD_CODE, st)
    end
    return w
end

function module!(w::Walk, st::SyntaxNode)
    names = ModuleNames()
    push!(w.modules, names)
    statements!(w, children(st)[end])
    pop!(w.modules)
    # Before the `end` of the module; not the name that Julia gives a meaning
    # (`INIT_NAME`).
    at = last(node_bytes(st)) - 2
    for name in sort!(collect(setdiff(names.functions, names.exported, (INIT_NAME,))))
        insert_change!(w, EXPORT_NAME, EXPORT, at, node_line(st), string("export ", name, "\n"))
    end
    return w
end

function docstring!(w::Walk, doc::SyntaxNode)
    strings = filter(leaf -> kind(leaf) == K"String", leaves(doc))
    isempty(strings) && return w
    last_string = strings[end]
    return insert_change!(w, EDIT_DOCSTRING, DOCSTRING, last(node_bytes(last_string)) + 1, node_line(last_string), DOCSTRING_EDIT)
end

function macrocall!(w::Walk, st::SyntaxNode, outer::SyntaxNode)
    m = macro_symbol(st)
    args = macro_arguments(st)
    isempty(args) && return w
    if m === Symbol("@generated")
        method!(w, args[end], outer, true)
    elseif m in RTS.TRANSPARENT_MACROS || m in RTS.TYPE_MACROS || m === RTS.STATIC_MACRO
        statement!(w, args[end], outer)
    elseif m === RTS.DOC_MACRO
        docstring!(w, args[1])
        length(args) >= 2 && statement!(w, args[end], outer)
    elseif m in WORKLOAD_MACROS
        tokens!(w, WORKLOAD, args...)
    else
        tokens!(w, MACRO_CALL, args...)
    end
    return w
end

# Where the method `st` with the callee `f` is (`Region`).
function method_region(f::SyntaxNode, generated::Bool)
    generated && return GENERATED
    kind(f) == K"." && return OTHER_METHOD
    node_text(f) == INIT_NAME && return INIT
    return METHOD
end

function method!(w::Walk, st::SyntaxNode, outer::SyntaxNode, generated::Bool)
    kind(st) == K"function" || return w
    cs = children(st)
    length(cs) == 2 || return w
    call = signature_call(cs[1])
    call === nothing && return w
    f = callee(call)
    region = method_region(f, generated)
    kind(f) == K"Identifier" && !isempty(w.modules) && push!(w.modules[end].functions, node_text(f))
    tokens!(w, region, cs[2])
    add!(w, DELETE_METHOD, region, outer, "")
    for arg in call_arguments(call)
        a = children(arg)
        if kind(arg) == K"::" && length(a) == 2 && kind(a[1]) == K"Identifier"
            add!(w, DROP_ANNOTATION, region, arg, node_text(a[1]))
        end
    end
    return w
end

function type!(w::Walk, st::SyntaxNode)
    cs = children(st)
    if kind(cs[1]) == K"<:"
        add!(w, DROP_SUPERTYPE, TYPE, cs[1], node_text(children(cs[1])[1]))
    end
    length(cs) >= 2 && tokens!(w, TYPE, cs[2:end]...)
    return w
end

function imports!(w::Walk, st::SyntaxNode)
    for renamed in descendants(st, K"as")
        names = filter(leaf -> kind(leaf) == K"Identifier", leaves(children(renamed)[1]))
        isempty(names) && continue
        new = get(IMPORT_SWAPS, node_text(names[end]), nothing)
        new === nothing || add!(w, SWAP_IMPORT, IMPORT, names[end], new)
    end
    return w
end

function exports!(w::Walk, st::SyntaxNode)
    names = node_text.(children(st))
    isempty(w.modules) || union!(w.modules[end].exported, names)
    keyword = EXPORT_KEYWORDS[kind(st)]
    for i in eachindex(names)
        rest = names[[j for j in eachindex(names) if j != i]]
        add!(w, UNEXPORT, EXPORT, st, isempty(rest) ? "" : string(keyword, " ", join(rest, ", ")))
    end
    return w
end

function conditional!(w::Walk, st::SyntaxNode)
    cs = children(st)
    tokens!(w, CONDITION, cs[1])
    for c in cs[2:end]
        kind(c) == K"block" && statements!(w, c)
        kind(c) == K"elseif" && conditional!(w, c)
    end
    return w
end

# The Julia files under the directory `dir` of the package at `pkg`,
# relative to it, in order.
function julia_files(pkg::AbstractString, dir::AbstractString)
    root = joinpath(pkg, dir)
    isdir(root) || return String[]
    out = String[]
    for (d, _, names) in walkdir(root), name in sort(names)
        last(splitext(name)) == JULIA_EXTENSION && push!(out, relpath(joinpath(d, name), pkg))
    end
    return sort!(out)
end

# The changes of the bodies of the test items and snippets of a test file.
function test_changes!(w::Walk, tree::SyntaxNode)
    for call in descendants(tree, K"macrocall")
        m = macro_symbol(call)
        (m === ITEM_MACRO || m === SNIPPET_MACRO) || continue
        args = macro_arguments(call)
        isempty(args) || tokens!(w, m === ITEM_MACRO ? ITEM : SNIPPET, args[end])
    end
    return w
end

# The key of the version of a project file.
const VERSION_KEY = "version"

# The project file with one more patch of its version (`BUMP_VERSION`),
# written as the copies write it (`write_project`), or nothing.
function version_change(pkg::AbstractString)
    path = joinpath(pkg, PROJECT_FILE)
    isfile(path) || return nothing
    p = TOML.parsefile(path)
    haskey(p, VERSION_KEY) || return nothing
    v = VersionNumber(p[VERSION_KEY])
    next = VersionNumber(v.major, v.minor, v.patch + 1, v.prerelease, v.build)
    p[VERSION_KEY] = string(next)
    text = sprint(io -> TOML.print(io, p; sorted=true))
    return Change(BUMP_VERSION, PROJECT, Modification[Rewrite(PROJECT_FILE, text)], 0, string(v), string(next))
end

"""
    package_changes(pkg) -> Vector{Change}

Every change that the operators make to the package at `pkg` (`Operator`):
in the Julia files of its code (`CODE_DIRECTORIES`), in the bodies of its
test items and snippets, and in its project file.  A file that does not
parse has none.
"""
function package_changes(pkg::AbstractString)
    out = Change[]
    for dir in CODE_DIRECTORIES, file in julia_files(pkg, dir)
        tree = parse_file(joinpath(pkg, file), file)
        tree === nothing && continue
        w = Walk(file, out, ModuleNames[])
        statements!(w, tree)
        insert_change!(w, SHIFT_LINES, FILE, 1, 1, SHIFTED_LINE)
    end
    for file in julia_files(pkg, TEST_DIRECTORY)
        tree = parse_file(joinpath(pkg, file), file)
        tree === nothing || test_changes!(Walk(file, out, ModuleNames[]), tree)
    end
    v = version_change(pkg)
    v === nothing || push!(out, v)
    return out
end
