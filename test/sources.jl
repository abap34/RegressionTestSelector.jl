@testsnippet Definitions begin
    # The definitions of `code`, as the file `f.jl` at the top of a package
    # whose module is a new one, where the macros and functions of `Base` are.
    definitions(code::String) = R.collect!(R.Sources(), "f.jl", R.Scope(Module(:Pkg), ()), Meta.parseall(code))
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
    # A macro is a method, followed by its code (`macro_reason`).
    @test isempty(kinds("macro m(x)\n    x\nend"))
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
    # As it is written, for the inner constructors in the body of a type.
    @test R.is_method_definition(Meta.parse("f(x) = 1"))
    @test !R.is_method_definition(Meta.parse("f = 1"))
    @test !R.is_method_definition(Meta.parse("const f = x -> 1"))
    @test !R.is_method_definition(Meta.parse("@eval f(x) = 1"))
end

@testitem "a statement defines only methods when its lowered code says so" setup=[Package] begin
    pkg = Module(:Pkg)
    Core.eval(pkg, quote
        macro pass(ex)
            esc(ex)
        end
        macro twice(name)
            esc(:($name(x) = 2x))
        end
        const EXPANSIONS = Ref(0)
        macro counted(ex)
            EXPANSIONS[] += 1
            esc(ex)
        end
        signature_type() = Int
        function declared end
    end)
    definitions(code) = R.collect!(R.Sources(), "f.jl", R.Scope(pkg, ()), Meta.parseall(code)).definitions
    # The forms that lowering gives a method, also with a macro of `Base`: no
    # definition.  A function that a statement declares is one of the loaded
    # package.
    for code in ("@static if true\n    f(x) = 1\nend", "Base.@assume_effects :foldable f(x::Int) = 1",
        "function declared end", "f(x) = (y -> y + x)(1)", "f(x::Vector{<:Real}) = 1", "f(x; k=1) = k",
        "f(::Val{1}) = 1", "macro m(x)\n    x\nend", "macro q(x)\n    :(@m \$x)\nend")
        @test isempty(definitions(code))
    end
    # An `if` whose condition compares versions, asks the system or whether a
    # name is defined, and whose branches only define methods: which ones it
    # defined is in their digests.
    for code in ("if VERSION >= v\"1.8\"\n    f(x) = 1\nelse\n    f(x) = 2\nend",
        "if isdefined(Base, :foo) && !Sys.iswindows()\n    f(x) = 1\nelseif VERSION < v\"1.9\"\n    f(x) = 2\nend")
        @test isempty(definitions(code))
    end
    # Where a docstring may attach in the expansion of a macro runs nothing.
    @test R.statement_role(Meta.lower(pkg, :(f(x) = 1)).args[1], pkg, Expr(:meta, :doc), false) == R.BUILDS_METHOD
    # A macro of `Base` that returns statements of their own: each is
    # classified, `@deprecate` an `export` and a method.
    @test [(d.kind, d.text) for d in definitions("Base.@deprecate old(x) new(x)")] == [(R.EXPORT_KIND, "export old")]
    @test isempty(definitions("Base.@deprecate old(x) new(x) false"))
    # One that passes the module of the call is classified as well.
    @test [d.kind for d in definitions("Base.@deprecate_binding Old signature_type")] ==
          [R.EXPORT_KIND, R.OTHER_KIND, R.OTHER_KIND, R.OTHER_KIND]
    # Code that runs while the package loads, also where it builds a signature
    # or around a method: an `other` definition.
    for code in ("f(x::signature_type()) = 1", "if rand() < 2\n    f() = 1\nend", "@pass const c = 1",
        "if VERSION >= v\"1.8\"\n    const d = 1\nend", "const f = x -> 1", "global y", "for T in (:A, :B)\n    @eval f(::Val{\$T}) = 1\nend")
        @test [d.kind for d in definitions(code)] == [R.OTHER_KIND]
    end
    # A macro of the package is not expanded, also where it would return a
    # method definition: what it does while it expands is not in that code,
    # and expanding it again would do it again in the loaded package.
    for code in ("@pass g(x) = x", "@twice h", "@counted g(x) = x")
        @test [d.kind for d in definitions(code)] == [R.OTHER_KIND]
    end
    @test pkg.EXPANSIONS[] == 0
    # Assumed (`ASSUME_MACROS`), a macro of the package is expanded, and a
    # statement whose expansion defines only methods is no definition.
    assumed(code) = R.collect!(R.Sources(; macros=true), "f.jl", R.Scope(pkg, ()), Meta.parseall(code)).definitions
    @test isempty(assumed("@pass g(x) = x")) && isempty(assumed("@twice h"))
    @test [d.kind for d in assumed("@pass const c = 1")] == [R.OTHER_KIND]
    # A statement whose module is not known is classified as it is written.
    unknown(code) = R.collect!(R.Sources(), "f.jl", R.Scope(nothing, ()), Meta.parseall(code)).definitions
    @test isempty(unknown("f(x) = 1")) && isempty(unknown("@inline f(x) = 1"))
    @test [d.kind for d in unknown("@pass g(x) = x")] == [R.OTHER_KIND]
    # A global that the package does not bind as a function is not declared by a method definition.
    @test [d.kind for d in definitions("function undeclared end")] == [R.OTHER_KIND]
end

@testitem "a statement in a module of the package is lowered in that module" setup=[Package] begin
    pkg = Module(:Pkg)
    Core.eval(pkg, :(module Inner
        function declared end
    end))
    # `Inner` is defined after this test item began to run: what reads it runs
    # in the latest world, as the selection does after the package loaded.
    collected(code) = Base.invokelatest(R.collect!, R.Sources(), "f.jl", R.Scope(pkg), Meta.parseall(code))
    inner_module = Base.invokelatest(getglobal, pkg, :Inner)
    # `declared` is a function of `Inner`, not of `Pkg`: declaring it is a method definition only in `Inner`.
    s = collected("module Inner\nfunction declared end\nconst C = 1\nend")
    @test [(d.mod, d.name, d.text) for d in s.definitions] ==
          [(fullname(pkg), :Inner, "module Inner"), (fullname(inner_module), R.NO_NAME, "const C = 1")]
    @test [d.kind for d in collected("function declared end").definitions] == [R.OTHER_KIND]
    # A docstring of the module is left out, and its statements are read one by one.
    documented = collected("\"doc\"\nmodule Inner\nconst C = 1\nend")
    @test [d.text for d in documented.definitions] == ["module Inner", "const C = 1"]
end

@testitem "the names that a statement uses are those it is written with and those of its lowered code" setup=[Package, Definitions] begin
    uses(code) = only(definitions(code).definitions).uses
    computed = uses("const C = let local_name = 1\n    local_name + D\nend")
    @test :C in computed && :D in computed
    @test issorted(computed)
    @test :Hidden in uses("const E = Inner.Hidden")     # a name in another module
    @test :built in uses("const Q = :(built(1))")       # code that it builds
    @test !(:Text in uses("const S = \"Text\""))        # a string is no name
    # The names that an expansion evaluated away, and the macro.
    static = uses("const C = @static Int === Int64 ? 1 : 2")
    @test :Int64 in static && Symbol("@static") in static
    # Lowered code alone has the globals and what it quotes, not the local variables.
    lowered = R.uses_of(R.lowered(R.Scope(Module(:Pkg)), Meta.parse("const C = let local_name = 1\n    local_name + D\nend")))
    @test :D in lowered && !(:local_name in lowered)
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

@testitem "a string before the last statement of a block is left out as a docstring" setup=[Package, Definitions] begin
    loop(doc) = "for T in (:A, :B)\n    @eval begin\n        \"\"\"\n        \$(\$T) $doc\n        \"\"\"\n        # a comment\n        f(::\$T) = 1\n        \"last\"\n    end\nend"
    texts(doc) = [d.text for d in definitions(loop(doc)).definitions]
    @test texts("one") == texts("two")
    @test occursin("last", only(texts("one")))
end

@testitem "docstrings are left out, also inside a definition" setup=[Package, Definitions] begin
    @test isempty(definitions("\"doc\"\nf").definitions)
    @test isempty(definitions("@doc \"doc\" f").definitions)
    @test kinds("\"one\"\nconst C = 1") == kinds("\"two\"\nconst C = 1")
    texts(doc) = [d.text for d in definitions("for T in (:A, :B)\n    @eval begin\n        \"$doc\"\n        struct \$T end\n    end\nend\n").definitions]
    @test texts("one") == texts("two")
    @test length(texts("one")) == 1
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
        (R.OTHER_KIND, (), "module A"), (R.EXPORT_KIND, (:A,), "export T"), (R.OTHER_KIND, (:A,), "module B"),
        (R.OTHER_KIND, (:A, :B), "const C = 1"), (R.OTHER_KIND, (), "baremodule D")]
    @test [(d.mod, d.name) for d in s.definitions if d.kind == R.TYPE_KIND] == [((), :T), ((:A,), :T)]
    # The header of a module names it.
    @test [d.name for d in s.definitions if R.is_module_header(d)] == [:A, :B, :D]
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
    # A branch that does more than importing makes the whole block code that runs.
    @test only(kinds("if true\n    using Base: sqrt\n    x = 1\nend"))[1] == R.OTHER_KIND
    # Conditions that compare versions, ask the system or what is defined run
    # nothing else: an `if` of imports and methods is its imports, `@static
    # if` too.  What they make the names mean is in the code of the methods.
    @test [d.kind for d in definitions("@static if Sys.isapple()\n    using Base: tan\nend").definitions] == [R.IMPORT_KIND]
    mixed = """
        if VERSION >= v"1.6.0-DEV"
            if isdefined(Base, :typejoin_union_tuple)
                using Base: typejoin_union_tuple
            else
                using Base.Broadcast: typejoin_union_tuple
            end
        else
            typejoin_union_tuple(::Type) = Any
        end
        """
    @test [d.kind for d in definitions(mixed).definitions] == [R.IMPORT_KIND, R.IMPORT_KIND]
    @test only(kinds("if true\n    using Base: sqrt\n    f() = 1\nend"))[1] == R.IMPORT_KIND
    @test R.import_conditions(Meta.parse("using Base: sqrt")) == []
end

@testitem "export and public are kept apart, by module" setup=[Package, Definitions] begin
    names(code) = R.public_names(definitions(code).definitions)
    @test names("export a, b\npublic c") ==
          Set([R.PublicName("f.jl", (), true, :a), R.PublicName("f.jl", (), true, :b), R.PublicName("f.jl", (), false, :c)])
    @test names("export a") != names("public a")
    @test names("module A\nexport a\nend") == Set([R.PublicName("f.jl", (:A,), true, :a)])
    @test names("export a\nexport b") == names("export b, a")
    # `export @m` names a macro.
    @test R.PublicName("f.jl", (), true, Symbol("@m")) in names("export @m")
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

@testitem "the files of a precompiled package come from its cache file, with their modules" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    files = R.source_files(t)
    # Every Julia file of `src/`, which the package includes, in the order of the includes.
    @test first(files).path == joinpath("src", "RegressionTestSelector.jl")
    @test Set(f.path for f in files) ==
          Set(relpath(joinpath(dir, f), ROOT) for (dir, _, fs) in walkdir(joinpath(ROOT, "src")) for f in fs if endswith(f, ".jl"))
    @test all(f -> f.scope.mod === RegressionTestSelector, files)
    s = R.package_sources(t)
    # A statement inside `module Tag` of an included file is in that module.
    @test any(d -> d.file == joinpath("src", "core", "trace.jl") && d.mod == (:RegressionTestSelector, :Tag), s.definitions)
    # A method of the package is no definition, nor is a macro.
    @test !any(d -> startswith(d.text, "function run_item"), s.definitions)
    @test !any(d -> startswith(d.text, "macro testitem"), s.definitions)
    @test any(d -> startswith(d.text, "const ENV_MODE"), s.definitions)
end

@noskip @testitem "a selection in a process that loaded the package without a cache file selects as with one" setup=[Package, Processes] begin
    # A type in a file that the package includes is in the same module with
    # and without a cache file: it does not seem to change.
    source = """
        export area, describe, Box
        include("box.jl")
        area(x) = 2x
        name(x) = "x"
        describe(x) = string(name(x), area(x))
        """
    tests = """
        @testitem "area" begin
            @test area(1) == 2
        end
        @testitem "describe" begin
            @test describe(1) == "x2"
        end
        @testitem "box" begin
            @test Box(1).side == 1
        end
        """
    mktempdir() do dir
        pkg = fixture(dir, "NoCache", source, tests)
        write(joinpath(pkg, "src", "box.jl"), "struct Box\n    side::Int\nend\n")
        recorded = record!(pkg)
        @test recorded.ok
        recorded.ok || (@info "recording failed" recorded.output; return)
        edit!(pkg, joinpath("src", "NoCache.jl"), "name(x) = \"x\"" => "name(x) = \"y\"")
        # Selected as `run_tests` does, but loading every package from its source.
        load_path = join([ROOT, pkg, "@stdlib"], Sys.iswindows() ? ';' : ':')
        cmd = `$(Base.julia_cmd()) --startup-file=no --compiled-modules=no --project=$pkg $(joinpath(pkg, "test", "runtests.jl"))`
        selected = run_julia(cmd, "JULIA_LOAD_PATH" => load_path, R.env_pairs(R.EnvVars(; mode=R.MODE_PLAN))...)
        @test selected.ok
        selected.ok || (@info "selection failed" selected.output; return)
        @test chosen(read_plan(R.recording_file(pkg, R.REPORT_FILE))) == ["describe"]
    end
end

@testitem "without a cache file, the files are those of src and ext, in sorted order" setup=[Package] begin
    mktempdir() do dir
        for (file, code) in ("src/b.jl" => "const B = 1", "src/a.jl" => "const A = 1\nf(x) = 1", "src/sub/c.jl" => "const C = 1",
            "ext/E.jl" => "const E = 1", "test/t.jl" => "const T = 1", "src/notes.txt" => "const N = 1")
            mkpath(dirname(joinpath(dir, file)))
            write(joinpath(dir, file), code)
        end
        files = R.walked_files(dir)
        @test [f.path for f in files] == ["src/a.jl", "src/b.jl", "src/sub/c.jl", "ext/E.jl"]
        @test all(f -> f.scope.mod === nothing, files)
        # Their modules are not known: a method definition is one as it is written.
        s = R.sources_of(dir, files)
        @test [d.text for d in s.definitions if d.file == "src/a.jl"] == ["const A = 1"]
        # A file that does not parse is code that the selection does not follow.
        write(joinpath(dir, "src", "broken.jl"), "f(x = \n")
        broken = filter(d -> d.file == "src/broken.jl", R.sources_of(dir, R.walked_files(dir)).definitions)
        @test !isempty(broken) && all(d -> d.kind == R.OTHER_KIND, broken)
    end
end

@testitem "without a cache file, a file is in the module that its literal include names" setup=[Package] begin
    mktempdir() do dir
        for (file, code) in ("src/P.jl" => "module P\ninclude(\"types.jl\")\n\"doc\"\nmodule Sub\ninclude(\"sub/s.jl\")\nend\nend",
            "src/types.jl" => "struct T end\ninclude(\"more.jl\")", "src/more.jl" => "struct M end",
            "src/sub/s.jl" => "struct U end", "src/loose.jl" => "struct L end", "ext/E.jl" => "module E\ninclude(\"e/x.jl\")\nend",
            "ext/e/x.jl" => "struct X end")
            mkpath(dirname(joinpath(dir, file)))
            write(joinpath(dir, file), code)
        end
        # As a cache file names them: the main file holds `module P`, and the
        # files that it includes, also from an included file, are in `P` or in
        # the module inside it.  A file that nothing includes is at the top.
        @test Dict(f.path => f.scope.path for f in R.walked_files(dir)) ==
              Dict("src/P.jl" => (), "src/types.jl" => (:P,), "src/more.jl" => (:P,), "src/sub/s.jl" => (:P, :Sub),
                  "src/loose.jl" => (), "ext/E.jl" => (), "ext/e/x.jl" => (:E,))
        types = Dict(d.name => d.mod for d in R.sources_of(dir, R.walked_files(dir)).definitions if d.kind == R.TYPE_KIND)
        @test types == Dict(:T => (:P,), :M => (:P,), :U => (:P, :Sub), :L => (), :X => (:E,))
    end
end
