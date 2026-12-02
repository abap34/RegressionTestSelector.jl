@testsnippet Definitions begin
    # The definitions of `code`, as the file `f.jl` at the top of a package.
    definitions(code::String) = R.collect!(R.Sources(), "f.jl", "", Meta.parseall(code))
    kinds(code::String) = [(d.kind, d.text) for d in definitions(code).definitions]
end

@testitem "the text of code leaves out where it is" setup=[Package] begin
    @test R.expr_text(Meta.parse("begin\n@show 1\nend")) == R.expr_text(Meta.parse("begin\n\n\n@show 1\nend"))
    # A macro call holds the line where it is written.
    @test !occursin("#=", R.expr_text(Meta.parse("struct S\n    S() = @inbounds new()\nend")))
    @test R.expr_text(Meta.parse("f(x)")) != R.expr_text(Meta.parse("f(y)"))
end

@testitem "the kinds of definitions" setup=[Package, Definitions] begin
    k(code) = only(kinds(code))[1]
    @test k("struct S\n    a::Int\nend") == R.TYPE_KIND
    @test k("mutable struct S end") == R.TYPE_KIND
    @test k("abstract type A <: Number end") == R.TYPE_KIND
    @test k("primitive type P 8 end") == R.TYPE_KIND
    @test k("Base.@kwdef struct K\n    a::Int = 1\nend") == R.TYPE_KIND
    @test k("@kwdef struct K\n    a::Int = 1\nend") == R.TYPE_KIND
    @test k("using LinearAlgebra") == R.IMPORT_KIND
    @test k("import Base: show") == R.IMPORT_KIND
    @test k("using Base: sqrt as root") == R.IMPORT_KIND
    @test k("export f, g") == R.EXPORT_KIND
    @test k("public f") == R.EXPORT_KIND
    @test k("const C = 1") == R.OTHER_KIND
    @test k("global g = 1") == R.OTHER_KIND
    @test k("include(\"other.jl\")") == R.OTHER_KIND
    @test k("macro m(x)\n    x\nend") == R.OTHER_KIND
    @test k("for T in (:A, :B)\n    @eval f(::Val{\$T}) = 1\nend") == R.OTHER_KIND
    @test k("__init__() = nothing; push!(LOAD_PATH, \"x\")") == R.OTHER_KIND
    # The name of a type, and none of the others.
    @test only(definitions("struct S{T} <: AbstractVector{T} end").definitions).name === :S
    @test only(definitions("const C = 1").definitions).name === R.NO_NAME
end

@testitem "method definitions are not definitions" setup=[Package, Definitions] begin
    for code in ("f(x) = 1", "function f(x)\nend", "f(x)::Int = 1", "f(x::T) where {T} = 1", "f(x::T)::T where {T} = x",
        "@inline f(x) = 1", "@noinline function f(x) end", "Base.@propagate_inbounds f(x) = 1",
        "Base.show(io::IO, x::Int) = nothing", "(::Type{T})(x) where {T<:Real} = 1", "function (s::S)(x) end",
        "\"doc\"\nf(x) = 1", "@generated function g(x)\n    :(x)\nend", "f(x; k=1) = k")
        @test isempty(definitions(code).definitions)
    end
    @test R.is_method_definition(Meta.parse("f(x) = 1"))
    @test !R.is_method_definition(Meta.parse("f = 1"))
    @test !R.is_method_definition(Meta.parse("const f = x -> 1"))
    @test !R.is_method_definition(Meta.parse("@eval f(x) = 1"))
end

@testitem "the shape of a type leaves out its inner constructors and field docstrings" setup=[Package, Definitions] begin
    text(code) = only(definitions(code).definitions).text
    plain = text("struct S\n    a::Int\nend")
    @test text("struct S\n    a::Int\n    S(a) = new(abs(a))\nend") == plain
    @test text("struct S\n    a::Int\n    function S(a)\n        new(a)\n    end\nend") == plain
    @test text("struct S\n    \"the side\"\n    a::Int\nend") == plain
    @test text("\"A square.\"\nstruct S\n    a::Int\nend") == plain
    @test text("struct S\n    a::Int\n    b::Int\nend") != plain
    @test text("struct S\n    a::Float64\nend") != plain
    @test text("mutable struct S\n    a::Int\nend") != plain
    @test text("struct S <: Number\n    a::Int\nend") != plain
    @test text("struct S{T}\n    a::T\nend") != plain
    # The default of a field of `@kwdef` is part of the shape.
    @test text("@kwdef struct K\n    a::Int = 1\nend") != text("@kwdef struct K\n    a::Int = 2\nend")
end

@testitem "docstrings are left out, also inside a definition" setup=[Package, Definitions] begin
    @test isempty(definitions("\"doc\"\nf").definitions)
    @test isempty(definitions("@doc \"doc\" f").definitions)
    @test kinds("\"one\"\nconst C = 1") == kinds("\"two\"\nconst C = 1")
    mktempdir() do dir
        mkpath(joinpath(dir, "src"))
        texts(doc) = (write(joinpath(dir, "src", "X.jl"),
            "for T in (:A, :B)\n    @eval begin\n        \"$doc\"\n        struct \$T end\n    end\nend\n");
            [d.text for d in R.package_sources(dir).definitions])
        @test texts("one") == texts("two")
        @test length(texts("one")) == 1
    end
end

@testitem "the modules that hold a definition are kept with it" setup=[Package, Definitions] begin
    s = definitions("""
        struct T end
        module A
        struct T end
        export T
        module B
        const C = 1
        end
        end
        baremodule D
        end
        """)
    @test [(d.kind, d.mod, d.text) for d in s.definitions if d.kind != R.TYPE_KIND] == [
        (R.OTHER_KIND, "", "module A"), (R.EXPORT_KIND, "A", "export T"), (R.OTHER_KIND, "A", "module B"),
        (R.OTHER_KIND, "A.B", "const C = 1"), (R.OTHER_KIND, "", "baremodule D")]
    @test [(d.mod, d.name) for d in s.definitions if d.kind == R.TYPE_KIND] == [("", :T), ("A", :T)]
end

@testitem "the conditions of the if blocks of imports are code that runs" setup=[Package, Definitions] begin
    s = definitions("""
        if (global choice = 1; true)
            using Base: sqrt
        elseif VERSION >= v"1.11"
            import Base: cos
        else
            if Sys.iswindows()
                using Base: sin
            end
        end
        """)
    @test [d.kind for d in s.definitions] == [R.IMPORT_KIND, R.OTHER_KIND, R.OTHER_KIND, R.OTHER_KIND]
    conditions = [d.text for d in s.definitions if d.kind == R.OTHER_KIND]
    @test all(startswith(R.CONDITION_PREFIX), conditions)
    @test occursin("choice = 1", conditions[1])
    @test occursin("VERSION", conditions[2])
    @test occursin("iswindows", conditions[3])
    # The condition's names are names of the top-level code; the imported ones are not.
    @test :choice in s.names && :Sys in s.names
    @test !(:sqrt in s.names) && !(:cos in s.names)
    # A changed condition changes an `other` definition.
    other(code) = [d.text for d in definitions(code).definitions if d.kind == R.OTHER_KIND]
    @test other("if (global choice = 1; true)\n    using Base: sqrt\nend") !=
          other("if (global choice = 2; true)\n    using Base: sqrt\nend")
    # `@static if` too.
    @test [d.kind for d in definitions("@static if Sys.isapple()\n    using Base: tan\nend").definitions] ==
          [R.IMPORT_KIND, R.OTHER_KIND]
    # A branch that does more than importing makes the whole block code that runs.
    @test only(kinds("if true\n    using Base: sqrt\n    f() = 1\nend"))[1] == R.OTHER_KIND
    @test R.import_conditions(Meta.parse("using Base: sqrt")) == []
end

@testitem "export and public are kept apart, by module" setup=[Package, Definitions] begin
    names(code) = R.public_names(definitions(code).definitions)
    @test names("export a, b\npublic c") ==
          Set([R.PublicName("f.jl", "", true, :a), R.PublicName("f.jl", "", true, :b), R.PublicName("f.jl", "", false, :c)])
    @test names("export a") != names("public a")
    @test names("module A\nexport a\nend") == Set([R.PublicName("f.jl", "A", true, :a)])
    @test names("export a\nexport b") == names("export b, a")
    # `export @m` names a macro.
    @test R.PublicName("f.jl", "", true, Symbol("@m")) in names("export @m")
end

@testitem "the names that top-level code and the code that methods build use" setup=[Package, Definitions] begin
    s = definitions("""
        using Base: sqrt
        const C = helper(1)
        f(x) = x + C
        macro m(ex)
            quote
                built(\$(esc(ex)))
            end
        end
        g() = :(made_up_name)
        """)
    @test :helper in s.names && :C in s.names
    @test :built in s.names && :made_up_name in s.names
    # Names inside methods that are not built code are their own business (their digest).
    @test !(:x in s.names)
    @test !(:sqrt in s.names)
end

@testitem "supertypes are compared with their parameters" setup=[Package] begin
    super(code) = R.declared_supertype(R.type_definition(Meta.parse(code)))
    @test super("struct C <: P{Int64} end") == :(P{Int64})
    @test super("struct C <: P{Int64} end") != super("struct C <: P{Float64} end")
    @test super("struct C{T} <: Base.P{T} end") == :(Base.P{T})
    @test super("abstract type A <: Number end") === :Number
    @test super("struct C end") === nothing
    @test R.unparameterized(:(P{Int64})) === :P
    @test R.unparameterized(:(Base.P{T})) == :(Base.P)
    @test R.unparameterized(:P) === :P
    @test R.unparameterized(nothing) === nothing
end

@testitem "the source files are src and ext, in sorted order" setup=[Package] begin
    mktempdir() do dir
        for (file, code) in ("src/b.jl" => "const B = 1", "src/a.jl" => "const A = 1", "src/sub/c.jl" => "const C = 1",
            "ext/E.jl" => "const E = 1", "test/t.jl" => "const T = 1", "src/notes.txt" => "const N = 1")
            mkpath(dirname(joinpath(dir, file)))
            write(joinpath(dir, file), code)
        end
        s = R.package_sources(dir)
        @test [d.file for d in s.definitions] == ["src/a.jl", "src/b.jl", "src/sub/c.jl", "ext/E.jl"]
        # A file that does not parse is code that the selection does not follow.
        write(joinpath(dir, "src", "broken.jl"), "f(x = \n")
        broken = filter(d -> d.file == "src/broken.jl", R.package_sources(dir).definitions)
        @test !isempty(broken) && all(d -> d.kind == R.OTHER_KIND, broken)
    end
end
