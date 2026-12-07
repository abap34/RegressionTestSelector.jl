# Reading the syntax trees of JuliaSyntax.

children(node::SyntaxNode) = something(JuliaSyntax.children(node), SyntaxNode[])
node_text(node::SyntaxNode) = String(JuliaSyntax.sourcetext(node))
node_bytes(node::SyntaxNode) = JuliaSyntax.byte_range(node)

# The text of `node` without the whitespace before it: the range of a node
# that is not a leaf may begin with it (` S <: A` in `struct S <: A`).
code_text(node::SyntaxNode) = String(lstrip(node_text(node)))

# The bytes of `node` without the whitespace before it (`code_text`).
function code_bytes(node::SyntaxNode)
    r = node_bytes(node)
    return (first(r) + ncodeunits(node_text(node)) - ncodeunits(code_text(node))):last(r)
end

node_line(node::SyntaxNode) = JuliaSyntax.source_line(node)
is_leaf(node::SyntaxNode) = JuliaSyntax.is_leaf(node)

"""
    parse_file(path, name) -> Union{SyntaxNode,Nothing}

The syntax tree of the Julia file at `path`, named `name` in its
locations, or nothing when it does not parse.
"""
function parse_file(path::AbstractString, name::AbstractString)
    try
        return JuliaSyntax.parseall(SyntaxNode, read(path, String); filename=name)
    catch err
        err isa JuliaSyntax.ParseError || rethrow()
        return nothing
    end
end

"""
    macro_symbol(node) -> Union{Symbol,Nothing}

The name of the macro that the macro call `node` calls (`Symbol("@inline")`
for `@inline` and `Base.@inline`), or nothing for a string macro.
"""
function macro_symbol(node::SyntaxNode)
    name = children(node)[1]
    while kind(name) == K"."
        name = children(name)[end]
    end
    kind(name) == K"macro_name" || return nothing
    return Symbol("@", node_text(children(name)[1]))
end

# What a macro call passes its macro.
macro_arguments(node::SyntaxNode) = children(node)[2:end]

"""
    signature_call(sig) -> Union{SyntaxNode,Nothing}

The call in the signature `sig` of a method (`f(x::T)` of
`f(x::T)::R where {T}`), or nothing when it has none.
"""
function signature_call(sig::SyntaxNode)
    while kind(sig) == K"where" || (kind(sig) == K"::" && length(children(sig)) == 2)
        sig = children(sig)[1]
    end
    return kind(sig) == K"call" ? sig : nothing
end

is_infix_call(call::SyntaxNode) = JuliaSyntax.is_infix_op_call(JuliaSyntax.head(call))

# The callee of the call `call` (`f` of `f(x)`, `+` of `a + b`), and its arguments.
callee(call::SyntaxNode) = is_infix_call(call) ? children(call)[2] : children(call)[1]
call_arguments(call::SyntaxNode) =
    is_infix_call(call) ? children(call)[[1, 3]] : [a for a in children(call)[2:end] if kind(a) != K"parameters"]

# Whether `node` is a call of `include`.
is_include(node::SyntaxNode) =
    kind(node) == K"call" && !isempty(children(node)) && node_text(children(node)[1]) == INCLUDE_NAME

const INCLUDE_NAME = "include"

# The leaves of `node`, in order.
function leaves!(out::Vector{SyntaxNode}, node::SyntaxNode)
    if is_leaf(node)
        push!(out, node)
    else
        foreach(c -> leaves!(out, c), children(node))
    end
    return out
end

leaves(node::SyntaxNode) = leaves!(SyntaxNode[], node)

# The nodes of `node` and of its descendants of kind `k`, in order.
function descendants!(out::Vector{SyntaxNode}, node::SyntaxNode, k)
    kind(node) == k && push!(out, node)
    is_leaf(node) || foreach(c -> descendants!(out, c, k), children(node))
    return out
end

descendants(node::SyntaxNode, k) = descendants!(SyntaxNode[], node, k)
