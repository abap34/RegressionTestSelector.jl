@testsnippet Trees begin
    const NAMES = R.Names(R.Target(RegressionTestSelector))
    text(x) = sprint(io -> R.code_text(io, NAMES, x))
    # A syntax tree `head(leaves...)` with every node in `context`, at `line`
    # of `file`.  A string is an identifier, anything else a value.
    function tree(context, values...; head=:call, line=1, file=:a)
        at = LineNumberNode(line, file)
        leaf(v) = Base.Syntax(v isa String ? :identifier : :value, nothing, v, at, context)
        return Base.Syntax(head, Base.Syntax[leaf(v) for v in values], nothing, at, context)
    end
    context(mod=Main) = Base.SyntaxContext(mod, (1, 15))
end

@testitem "a syntax tree in code is its nodes, not where it is" setup=[Package, Trees] begin
    t = text(tree(context(), "+", 0.0, "x"))
    @test text(tree(context(), "+", 0.0, "x"; line=7, file=:b)) == t
    @test text(tree(context(), "+", 1.0, "x")) != t
    @test text(tree(context(), "+", 0.0, "y")) != t
    @test text(tree(context(), "+", 0.0, "x"; head=:macrocall)) != t
    @test text(tree(context(), "+", 0.0)) != t
    # Inside other code, as in the generator of a generated function.
    @test text(Expr(:call, :f, tree(context(), "x"))) == text(Expr(:call, :f, tree(context(), "x"; line=9)))
end

@testitem "a syntax tree in code is its hygiene: its contexts and scope layers" setup=[Package, Trees] begin
    shared = context()
    at = LineNumberNode(1, :a)
    two(first, second) = Base.Syntax(:call, Base.Syntax[Base.Syntax(:identifier, nothing, "x", at, first),
        Base.Syntax(:identifier, nothing, "x", at, second)], nothing, at, first)
    # Contexts are told apart by identity, and numbered within the tree.
    other = context()
    @test text(two(shared, shared)) == text(two(other, other))
    @test text(two(shared, shared)) != text(two(shared, other))
    # A layer escaped to another.
    inner = Base.ScopeLayer(Main, shared.layer)
    escaped = Base.SyntaxContext(inner, nothing, (1, 15), false)
    @test text(two(shared, escaped)) != text(two(shared, context()))
    @test text(tree(context(Base), "x")) != text(tree(context(Main), "x"))
    @test text(tree(Base.SyntaxContext(Main, (1, 14)), "x")) != text(tree(context(), "x"))
end

@testsnippet GeneratedFunction begin
    # A generated function is defined at the top level, so in a snippet.
    # JuliaLowering keeps its body in its generator as a syntax tree.
    @generated sum_of_fields(x) = :(+(0.0, $([:(x.$f) for f in fieldnames(x)]...)))
end

@testitem "a generated function has a digest" setup=[Package, Trees, GeneratedFunction] begin
    @test !isempty(R.method_digest(NAMES, only(methods(sum_of_fields))))
end
