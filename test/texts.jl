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

@testitem "the expression of a type qualifies every name, and names a type by the name of its type" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    @test R.type_expr(names, Dict{Int,String}) == :(Base.Dict{Core.Int64, Core.String})
    @test R.type_expr(names, Val{sin}) == :(Base.Val{Base.sin})
    # The type of a function is not `typeof` of a name: a name may hold another value.
    @test R.type_expr(names, Tuple{typeof(sin), Int}) == :(Tuple{Base.var"#sin", Core.Int64})
    # `show` writes `Int32(1)` as `1`, which is another value.
    @test R.type_expr(names, Val{Int32(1)}) == :(Base.Val{Core.Int32(1)})
    # A type variable is named after how deep its `where` is.
    @test R.type_expr(names, Vector{<:Real}) == :(Core.Array{var"#v1", 1} where var"#v1" <: Core.Real)
    # A type is shown to a person as `show` writes it, every name qualified but those of `Core`.
    @test R.shown_type(Tuple{typeof(sin), Vector{Int}}) == "Tuple{typeof(Base.sin), Base.Vector{Int64}}"
end

@testitem "a type reads back from its expression as itself" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    for T in Any[Val{Int32(1)}, Val{Float16(1.5)}, Val{:a}, Val{'c'}, Val{(1, :b)}, Val{0x03}, Val{nothing}, Val{sin},
                 Vector{<:Real}, Union{}, Tuple{}, Type{Tuple{}}, Tuple{Vararg{Int}}, Tuple{Vararg{Int,N}} where N,
                 Tuple{typeof(R.read_trace), String}, Tuple{Type{R.Item}, Vararg{Any}}, Type{<:AbstractVector{<:Real}},
                 Dict{K,V} where {K<:Integer,V}, Array{T,N} where N where T>:Int, Union{Int, Val{T}} where T,
                 Core.TypeEgal{Int}, Val{NaN}, Val{()}, Val{R}, Val{R.SCOPE_SOME}]
        @test R.read_type(reader, R.type_expr(names, T)) == T
    end
    # A value that has no expression is unwritten, and read back as any value.
    @test R.type_expr(names, Val{1//2}).args[2].head === R.UNWRITTEN
    @test Val{1//2} <: R.read_type(reader, R.type_expr(names, Val{1//2})) != Val{1//2}
    # A name that does not exist here is any type.
    @test R.read_type(reader, :(Base.Val{Main.NoSuchType})) == (Val{T} where T)
    # A type is built, never evaluated.
    @test R.read_type(reader, :(Base.Val{error("evaluated")})) == (Val{T} where T)
end

@testitem "an inner type variable does not take the name of an outer one" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    # The variable `N` of `AbstractArray{T,N}` is another than the `N` around it.
    for T in Any[AbstractArray{CartesianIndex{N}} where N, OrdinalRange{Int}, (StepRangeLen{T, S} where S) where T]
        @test R.read_type(reader, R.type_expr(names, T)) == T
    end
end

@testitem "a function that only a newer syntax writes reads back" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    # `+%` is no name in the syntax of Julia 1.13, which `Meta.parse` reads by.
    wrapping = getglobal(Base, Symbol("+%"))
    T = Tuple{typeof(wrapping), Int, Int}
    @test R.read_type(reader, R.type_expr(names, T)) == T
    @test R.read_type(reader, R.type_expr(names, Val{wrapping})) == Val{wrapping}
end

@testitem "a type that holds a type with a variable as itself reads back as a type above it" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    # `Core.TypeEgal{X}` holds `X` itself (`===`): `X` built again, with
    # variables of other names, is not it.  `Type{X}` holds what is equal to it.
    egal = Core.Typeof(Vector)
    @test egal isa Core.TypeEgal
    @test R.read_type(reader, R.type_expr(names, egal)) == Type{Vector}
    for T in Any[Tuple{typeof(convert), egal, Vector{Int}}, Val{egal}, Union{Int, egal}, Core.TypeEgal{Vector{Vector}}]
        read = R.read_type(reader, R.type_expr(names, T))
        @test read !== nothing && T <: read
    end
    # Without a variable, it is itself.
    @test R.read_type(reader, R.type_expr(names, Core.TypeEgal{Vector{Int}})) === Core.TypeEgal{Vector{Int}}
end

@testitem "a type variable that no where binds is unwritten" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    # Its name is not read as a global of that name (`Base.names`).
    free = Base.unwrap_unionall(NamedTuple{names} where names)
    @test R.type_expr(names, free).args[2].head === R.UNWRITTEN
    @test NamedTuple <: R.read_type(reader, R.type_expr(names, free))
end

@testitem "every method and specialization reads back as its signature or a type above it" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    signatures = Any[]
    Base.visit(Core.methodtable) do m
        push!(signatures, m.sig)
        for mi in Base.specializations(m)
            mi isa Core.MethodInstance && push!(signatures, mi.specTypes)
        end
    end
    unread, not_holding = Any[], Any[]
    for T in signatures
        read = R.read_type(reader, R.signature_expr(names, T))
        read === nothing ? push!(unread, T) : T <: read || push!(not_holding, T)
    end
    @test length(signatures) > 10_000
    # The first ten, when there are.
    @test isempty(first(unread, 10))
    @test isempty(first(not_holding, 10))
end

@testitem "a type with a part that cannot be read reads back as a type above it" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    # `Memory` names its address space by a value that has no expression.
    @test occursin(string(R.UNWRITTEN), R.type_text(names, Memory{Int}))
    for T in Any[Memory{Int}, Type{S} where S<:Memory, Tuple{Type{S} where S<:Memory, UndefInitializer, Int},
                 Vector{Val{1//2}}, Array{T,1} where T>:Val{1//2}, Tuple{Vararg{Val{1//2}}}, Type{Val{1//2}},
                 Union{Int, Val{1//2}}, Ref{<:Val{1//2}}]
        read = R.read_type(reader, R.type_expr(names, T))
        @test read !== nothing && T <: read
    end
    # The parts that could be read still tell types apart: a constructor of
    # `Memory` is not one of `Vector`.
    memory = R.read_type(reader, R.type_expr(names, Type{S} where S<:Memory))
    @test typeintersect(memory, Type{Vector{Int}}) === Union{}
    @test R.read_type(reader, R.type_expr(names, Vector{Val{1//2}})) != (Vector{T} where T)
    # A part that cannot be read is `Any` in a tuple.  `Core.TypeEgal{X}`,
    # which takes no variable, is read as `Type{X}` above it when a part of
    # `X` cannot be read.
    @test R.read_type(reader, :(Tuple{Base.Val{Main.NoSuchType}, Core.Int64})) == Tuple{Val, Int}
    @test R.read_type(reader, :(Tuple{Core.TypeEgal{Main.NoSuchType}, Core.Int64})) == Tuple{Type, Int}
    # A call is read only as a number of a type that a literal does not tell.
    @test R.read_type(reader, :(Tuple{typeof(Core.Int64), Core.Int64})) == Tuple{Any, Int}
    egal = R.read_type(reader, :(Core.TypeEgal{Core.Array{Main.NoSuchType, 1}}))
    @test Core.TypeEgal{Vector{Int}} <: egal && Type{Vector{Int}} <: egal
    @test typeintersect(egal, Type{Dict{Int,Int}}) === Union{}
    @test R.read_type(reader, :(Core.TypeEgal{Core.Int64})) === Core.TypeEgal{Int}
end

@testitem "a number of a type that a literal does not tell is written as a call of its type" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    reader = R.TypeReader(names)
    for v in Any[Int8(-3), Int16(300), Int32(1), Int128(5), Int128(2)^100, -Int128(2)^100, typemin(Int128), Float16(0.1)]
        ex = R.type_expr(names, Val{v})
        @test Meta.isexpr(ex.args[2], :call, 2) && ex.args[2].args[1] == R.type_expr(names, typeof(v))
        @test R.read_type(reader, ex) == Val{v}
    end
    # A literal tells the type of these.
    for v in Any[0x03, 0xffff, UInt128(7), true, 'c', 1.5f0, 2.5, -7, typemax(Int64)]
        ex = R.type_expr(names, Val{v})
        @test ex.args[2] === v
        @test R.read_type(reader, ex) == Val{v}
    end
end


@testitem "a value of an immutable type that a macro left in code is in the digest by its fields" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    m = Module(:Holder)
    Core.eval(m, :(struct Pattern
        ex::Any
    end))
    P = Base.invokelatest(getglobal, m, :Pattern)
    Core.eval(m, :(f() = $(Base.invokelatest(P, :(x + 1)))))
    Core.eval(m, :(g() = $(Base.invokelatest(P, :(x + 2)))))
    Core.eval(m, :(h() = $(Base.invokelatest(P, :(x + 1)))))
    digest(name) = R.method_digest(names, only(methods(Base.invokelatest(getglobal, m, name))))
    @test digest(:f) != "" && digest(:f) != digest(:g)
    @test digest(:f) == digest(:h)
end
