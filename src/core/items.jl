"""
    Snippet

Setup code with a name.  A test item that names it in `setup=[...]`
evaluates it again in its own module, before its body: no two test items
share what a snippet defines.
"""
struct Snippet
    name::Symbol
    file::String
    line::Int
    code::Expr
end

"""
    Item

A test item: tests that run in a module of their own, after the snippets
that they name.  Test items are taken to be independent of each other.  A
`noskip` item runs every time, whatever changed.
"""
struct Item
    name::String
    file::String
    line::Int
    setup::Vector{Symbol}
    noskip::Bool
    code::Expr
end

# What the test files declared, in the order of their `include`s.
const DECLARED_ITEMS = Item[]
const DECLARED_SNIPPETS = Dict{Symbol,Snippet}()

"""
    declared_items() -> Vector{Item}

The test items declared so far, in order.
"""
declared_items() = DECLARED_ITEMS

"""
    snippet(name) -> Snippet

The snippet declared with `name`; the error names the snippets that exist.
"""
function snippet(name::Symbol)
    s = get(DECLARED_SNIPPETS, name, nothing)
    s === nothing && error("no @testsnippet named $name; declared: $(join(sort!(collect(keys(DECLARED_SNIPPETS))), ", "))")
    return s
end

function declare!(item::Item)
    i = findfirst(other -> other.name == item.name, DECLARED_ITEMS)
    if i !== nothing
        other = DECLARED_ITEMS[i]
        error("two test items named \"$(item.name)\": $(other.file):$(other.line) and $(item.file):$(item.line)")
    end
    push!(DECLARED_ITEMS, item)
    schedule_run!()
    return nothing
end

function declare!(s::Snippet)
    old = get(DECLARED_SNIPPETS, s.name, nothing)
    old === nothing || error("two snippets named $(s.name): $(old.file):$(old.line) and $(s.file):$(s.line)")
    DECLARED_SNIPPETS[s.name] = s
    return nothing
end

"""
    forget_declared!()

Forget the declared test items and snippets.
"""
function forget_declared!()
    empty!(DECLARED_ITEMS)
    empty!(DECLARED_SNIPPETS)
    return nothing
end

source_file(source::LineNumberNode) = source.file === nothing ? "none" : String(source.file)

function block_of(macroname, code)
    Meta.isexpr(code, :block) || error("$macroname: the last argument must be a `begin ... end` block")
    return code
end

# `name`, then `setup=[A, B]` or nothing, then the body.
function item_of(macroname::String, source::LineNumberNode, name, args::Tuple, noskip::Bool)
    name isa String || error("$macroname: the name must be a string literal")
    isempty(args) && error("$macroname: the body is missing")
    setup = Symbol[]
    for arg in args[1:end-1]
        (Meta.isexpr(arg, :(=), 2) && arg.args[1] === :setup && Meta.isexpr(arg.args[2], :vect)) ||
            error("$macroname: expected `setup=[...]`, got `$arg`")
        setup = Symbol[s for s in arg.args[2].args]
    end
    return Item(name, source_file(source), source.line, setup, noskip, block_of(macroname, args[end]))
end

"""
    @testsnippet Name begin ... end

Declare setup code named `Name`.  Test items name it in `setup=[Name]`; it
is evaluated again in the module of each of them, before the body.
"""
macro testsnippet(name, code)
    name isa Symbol || error("@testsnippet: the name must be an identifier")
    s = Snippet(name, source_file(__source__), __source__.line, block_of("@testsnippet", code))
    return :($declare!($s))
end

"""
    @testitem "name" [setup=[A, B]] begin ... end

Declare a test item.  It runs in a module of its own, which uses `Test` and
the package under test, after the snippets in `setup`.  Test items are taken
to be independent of each other.
"""
macro testitem(name, args...)
    return :($declare!($(item_of("@testitem", __source__, name, args, false))))
end

"""
    @noskip @testitem "name" [setup=[A, B]] begin ... end

Declare a test item that runs every time, whatever changed: one that is not
independent of the others, or that depends on what the selection does not
follow (files, the network).
"""
macro noskip(ex)
    (Meta.isexpr(ex, :macrocall) && ex.args[1] === Symbol("@testitem")) ||
        error("@noskip: expected `@noskip @testitem ...`")
    source = ex.args[2] isa LineNumberNode ? ex.args[2] : __source__
    return :($declare!($(item_of("@noskip @testitem", source, ex.args[3], Tuple(ex.args[4:end]), true))))
end
