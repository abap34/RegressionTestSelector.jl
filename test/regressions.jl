@testsnippet Regressions begin
    """
        check_regression(pkg, file, edit, expected; extra=String[])

    Records the package `pkg`, whose test items pass, changes its file
    `file` (relative to it) by `edit`, and checks that the change makes the
    test items `expected` fail as they say (`(name, passes, fails, errors)`,
    in the order of the run) and that a selection runs every one of them.
    `extra` are more environments to load packages from.
    """
    function check_regression(pkg, file, edit, expected; extra=String[])
        baseline = record!(pkg; extra)
        @test baseline.ok
        baseline.ok || (@info "recording failed" baseline.output; return)
        recorded = recording(pkg)
        @test [i.name for i in recorded.items] == first.(expected)
        @test all(i -> R.passed(i.outcome), recorded.items)

        plan = planned(pkg, file => edit; extra)

        # Recording the changed package runs every test item and keeps its
        # outcome.  The counts tell the failures apart from an error of the
        # process.
        edit!(pkg, file, edit)
        @test !record!(pkg; extra).ok
        changed = recording(pkg)
        @test [(i.name, i.outcome.passes, i.outcome.fails, i.outcome.errors) for i in changed.items] == expected

        # Every test item that fails is selected.
        @test chosen(plan) == sort(first.(expected))
        return plan
    end

    # A package `CasePkg` whose one test item `regression` runs `body`.
    case_package(dir, source, body; imports="") =
        fixture(dir, "CasePkg", source, "@testitem \"regression\" begin\n    $body\nend"; imports)

    const CASE_SOURCE = "src/CasePkg.jl"
end

@noskip @testitem "a changed type reaches constants through other constants" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            struct T
                x::Int64
            end
            const C = sizeof(T)
            const D = C
            export D
            """, "@test D == 8")
        check_regression(pkg, CASE_SOURCE, "    x::Int64" => "    x::Int64\n    y::Int64", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "types of one name in two modules stay apart" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            module A
            struct T
                x::Int64
            end
            end
            module B
            struct T
                y::Int64
            end
            end
            """, "@test sizeof(CasePkg.A.T) == 8")
        check_regression(pkg, CASE_SOURCE, "    x::Int64" => "    x::Int64\n    z::Int64", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "export changed to public changes what using brings in" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, "export answer\nanswer() = 42", "@test answer() == 42")
        check_regression(pkg, CASE_SOURCE, "export answer" => "public answer", [("regression", 0, 0, 1)])
    end
end

@noskip @testitem "a submodule's export does not hide a removed export" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            export answer
            answer() = 42
            module Inner
            export answer
            answer() = 1
            end
            """, "@test answer() == 42")
        check_regression(pkg, CASE_SOURCE, "export answer\nanswer() = 42" => "answer() = 42", [("regression", 0, 0, 1)])
    end
end

@noskip @testitem "an export runs the test items whose modules use its module" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        # `inner` uses `Inner` through its snippet; `outer` uses the package only.
        pkg = fixture(dir, "CasePkg", """
            export answer
            answer() = 42
            module Inner
            helper() = 1
            export helper
            end
            """, """
            @testsnippet UseInner begin
                using CasePkg.Inner
            end
            @testitem "inner" setup=[UseInner] begin
                @test helper() == 1
            end
            @testitem "outer" begin
                @test answer() == 42
            end
            """)
        @test record!(pkg).ok
        # `Inner` exports `answer` too, which `outer` does not find through it.
        plan = planned(pkg, CASE_SOURCE => ("export helper" => "export helper, answer\nanswer() = 1"))
        @test chosen(plan) == String[]
        # `Inner` no longer exports `helper`, which `inner` finds through it.
        plan = planned(pkg, CASE_SOURCE => ("export helper" => ""))
        @test chosen(plan) == ["inner"]
        @test plan.items["inner"] == "its code finds CasePkg.Inner.helper through `using`, whose export changed"
    end
end

@noskip @testitem "a changed parameter of a supertype changes its subtypes" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            abstract type Parent{T} end
            struct Child <: Parent{Int64} end
            export Parent
            """, "@test length(Main.InteractiveUtils.subtypes(Parent{Int64})) == 1"; imports=", InteractiveUtils")
        check_regression(pkg, CASE_SOURCE, "Child <: Parent{Int64}" => "Child <: Parent{Float64}", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "the condition of an import can change a global" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            if (global choice = 1; true)
                using Base: sqrt
            end
            export choice
            """, "@test choice == 1")
        check_regression(pkg, CASE_SOURCE, "global choice = 1" => "global choice = 2", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "the module that the GitHub Action runs loads" setup=[Package, Processes] begin
    action = read(joinpath(ROOT, "action.yml"), String)
    entry = match(r"-m\s+([A-Za-z_][A-Za-z_0-9.]*)\s+ci\b", action)
    @test entry !== nothing
    if entry !== nothing
        load_path = "@" * (Sys.iswindows() ? ";" : ":") * "@stdlib"
        # The app, from the environment of these tests, which has it.
        app = dirname(Base.active_project())
        # Loads the module without running its command.
        cmd = `$(Base.julia_cmd()) --startup-file=no --project=$app -e $("using " * entry.captures[1])`
        @test run_julia(cmd, "JULIA_LOAD_PATH" => load_path).ok
        # Its command line says where to read how to use it.
        usage = run_julia(`$(Base.julia_cmd()) --startup-file=no --project=$app -m $(entry.captures[1]) ci`,
            "JULIA_LOAD_PATH" => load_path)
        @test !usage.ok && occursin("--help", usage.output)
    end
end

@testsnippet Auxiliary begin
    # A package `ExtraPkg` under `dir` that uses `CasePkg` and holds `source`.
    function auxiliary_package(dir, source)
        pkg = joinpath(dir, "ExtraPkg")
        mkpath(joinpath(pkg, "src"))
        write(joinpath(pkg, "Project.toml"), """
            name = "ExtraPkg"
            uuid = "$(fixture_uuid("ExtraPkg"))"
            version = "0.1.0"
            [deps]
            CasePkg = "$(fixture_uuid("CasePkg"))"
            """)
        write(joinpath(pkg, "src", "ExtraPkg.jl"), "module ExtraPkg\nusing CasePkg\n$source\nend\n")
        return pkg
    end
end

@noskip @testitem "a generator of another package counts for every test item that uses it" setup=[Package, Processes, Regressions, Auxiliary] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            struct T end
            helper(::Type{T}) = 1
            export T, helper
            """, "@test true")
        extra = auxiliary_package(dir, """
            @generated function wrapper(::Type{T}) where T
                value = CasePkg.helper(T)
                return :(\$value)
            end
            """)
        write(joinpath(pkg, "test", "runtests.jl"), """
            using RegressionTestSelector, CasePkg, ExtraPkg
            @testitem "first" begin
                @test Main.ExtraPkg.wrapper(T) isa Int
            end
            @testitem "second" begin
                @test Main.ExtraPkg.wrapper(T) == 1
            end
            """)
        check_regression(pkg, CASE_SOURCE, "helper(::Type{T}) = 1" => "helper(::Type{T}) = 2",
            [("first", 1, 0, 0), ("second", 0, 1, 0)]; extra=[extra])
    end
end

@noskip @testitem "a package that is no longer loaded changes the environment" setup=[Package, Processes, Regressions, Auxiliary] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            struct T end
            function f end
            export T, f
            """, "@test f(T()) == 1"; imports=", ExtraPkg")
        extra = auxiliary_package(dir, "CasePkg.f(::CasePkg.T) = 1")
        plan = check_regression(pkg, "test/runtests.jl", ", ExtraPkg" => "", [("regression", 0, 0, 1)]; extra=[extra])
        @test plan.scope == "all" && occursin("ExtraPkg", plan.reason)
    end
end

@noskip @testitem "an array in the code of a method is compared with its shape" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            macro literal(n)
                value = n == 1 ? [1, 2] : reshape([1, 2], 1, 2)
                return QuoteNode(value)
            end
            f() = @literal 1
            export f
            """, "@test size(f()) == (2,)")
        check_regression(pkg, CASE_SOURCE, "f() = @literal 1" => "f() = @literal 2", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "a macro of another module is not known by its name alone" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            module Markers
            macro inline(ex)
                return esc(quote
                    global choice = \$(ex.args[2])
                    \$ex
                end)
            end
            end
            Markers.@inline unused() = 1
            export choice
            """, "@test choice == 1")
        check_regression(pkg, CASE_SOURCE, "Markers.@inline unused() = 1" => "Markers.@inline unused() = 2",
            [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "a macro of the package with a known name is code that runs" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            macro inline(ex)
                return esc(quote
                    global choice = \$(ex.args[2])
                    \$ex
                end)
            end
            @inline unused() = 1
            export choice
            """, "@test choice == 1")
        check_regression(pkg, CASE_SOURCE, "@inline unused() = 1" => "@inline unused() = 2", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "a test item that uses its line runs when it moves" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, "f() = 1\nexport f", "@test (@__LINE__) == 3")
        check_regression(pkg, "test/runtests.jl", "@testitem" => "\n@testitem", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "a constant that a macro computes from a type changes with the type" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            struct T
                a::Int
            end
            macro nbytes(name)
                sizeof(Core.eval(__module__, name))
            end
            const C = @nbytes T
            f() = C
            export f
            """, "@test f() == 8")
        check_regression(pkg, CASE_SOURCE, "    a::Int" => "    a::Int\n    b::Int", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "what an import makes the name of a macro mean is recorded" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            using Base: @eval as @value
            const C = @value true
            f() = C
            export f
            """, "@test f() === true")
        # `Test`, whose macro the change imports, is a dependency of the package.
        open(io -> println(io, "[deps]\nTest = \"", Base.PkgId(Test).uuid, "\""), joinpath(pkg, "Project.toml"), "a")
        check_regression(pkg, CASE_SOURCE, "using Base: @eval as @value" => "using Test: @test as @value",
            [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "what a macro of the package does while it expands is followed" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            macro choose(ex)
                Core.eval(__module__, :(global choice = \$(ex.args[2])))
                esc(ex)
            end
            @choose unused() = 1
            value() = choice
            export value
            """, "@test value() == 1")
        check_regression(pkg, CASE_SOURCE, "@choose unused() = 1" => "@choose unused() = 2", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "reading the code does not expand a macro of the package again" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            const EXPANSIONS = Ref(0)
            macro counted(ex)
                EXPANSIONS[] += 1
                esc(ex)
            end
            @counted double(x) = 2x
            export EXPANSIONS
            """, "@test EXPANSIONS[] == 1")
        recorded = record!(pkg)
        @test recorded.ok
        recorded.ok || (@info "recording failed" recorded.output; return)
        # Nor is the macro a method that the test item used.
        @test isempty(only(recording(pkg).items).methods)
        # A selection that runs the test item leaves the package as loading left it.
        edit!(pkg, CASE_SOURCE, "2x" => "3x")
        selected = run_tests(pkg, R.EnvVars(; mode=R.MODE_SELECT))
        @test selected.ok
        @test occursin("1 of 1 test items run", selected.output)
    end
end

@noskip @testitem "a file of src that the package includes while it runs is read" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            load_extra() = include(joinpath(@__DIR__, "extra.jl"))
            export load_extra
            """, "load_extra()\n    @test CasePkg.LIMIT == 10")
        write(joinpath(pkg, "src", "extra.jl"), "const LIMIT = 10\n")
        check_regression(pkg, joinpath("src", "extra.jl"), "LIMIT = 10" => "LIMIT = 20", [("regression", 0, 1, 0)])
    end
end

@noskip @testitem "the code of a package of the environment changes with the same version" setup=[Package, Processes, Regressions, Auxiliary] begin
    mktempdir() do dir
        extra = auxiliary_package(dir, "value() = 1")
        source = joinpath("..", "ExtraPkg", "src", "ExtraPkg.jl")
        # Loaded by the test files.
        pkg = case_package(joinpath(dir, "files"), "", "@test Main.ExtraPkg.value() == 1"; imports=", ExtraPkg")
        cp(extra, joinpath(dir, "files", "ExtraPkg"))
        plan = check_regression(pkg, source, "value() = 1" => "value() = 2", [("regression", 0, 1, 0)];
            extra=[joinpath(dir, "files", "ExtraPkg")])
        @test plan.scope == "all" && occursin("the code of ExtraPkg 0.1.0 changed", plan.reason)

        # Loaded by a snippet, when the test items run: a selection finds it where the environment has it.
        pkg = case_package(joinpath(dir, "items"), "", "")
        cp(extra, joinpath(dir, "items", "ExtraPkg"))
        write(joinpath(pkg, "test", "runtests.jl"), """
            using RegressionTestSelector, CasePkg
            @testsnippet Extra begin
                using ExtraPkg
            end
            @testitem "regression" setup=[Extra] begin
                @test ExtraPkg.value() == 1
            end
            """)
        environments = [joinpath(dir, "items", "ExtraPkg")]
        @test record!(pkg; extra=environments).ok
        by = Dict(d.id.name => d.loaded_by for d in R.recorded(recording(pkg), R.Environment()).packages)
        @test by["ExtraPkg"] == R.LOADED_BY_ITEMS && by["RegressionTestSelector"] == R.LOADED_BY_TESTS
        @test !haskey(by, "CasePkg")
        @test planned(pkg; extra=environments).scope == "none"
        plan = check_regression(pkg, source, "value() = 1" => "value() = 2", [("regression", 0, 1, 0)];
            extra=environments)
        @test plan.scope == "all" && occursin("the code of ExtraPkg 0.1.0 changed", plan.reason)
    end
end

# Inference of an abstract call (`ndims(::AbstractVector{Int})`, which names
# no type of the package) decides the element type of an empty `map`; a
# method added for a type of the package changes what it finds.  The lookup
# is kept when the package extends `ndims` (`lookup_kept`); else a method
# added to `ndims` runs every test item.
@testsnippet AbstractCalls begin
    abstract_case(dir, extended) = case_package(dir, """
        struct Box <: AbstractVector{Int}
            x::Vector{Int}
        end
        Base.size(b::Box) = size(b.x)
        Base.getindex(b::Box, i::Int) = b.x[i]
        $(extended ? "struct Flat end\nBase.ndims(::Flat) = 0" : "")
        dims_of(vs::Vector{AbstractVector{Int}}) = map(ndims, vs)
        export dims_of
        """, "@test eltype(dims_of(AbstractVector{Int}[])) == Int")

    const ADD_NDIMS = "dims_of(vs" => "Base.ndims(::Box) = Int32(1)\ndims_of(vs"
end

@noskip @testitem "a method added to a function that the package extends changes an abstract call" setup=[Package, Processes, Regressions, AbstractCalls] begin
    mktempdir() do dir
        pkg = abstract_case(dir, true)
        plan = check_regression(pkg, CASE_SOURCE, ADD_NDIMS, [("regression", 0, 1, 0)])
        @test plan.scope == "some"
        @test plan.items["regression"] == "inference of its code made a lookup that an added method may match"
    end
end

@noskip @testitem "a generator that runs again owns only what it dispatches" setup=[Package, Processes] begin
    # The recording dispatches calls of its own after the last test item, which
    # may involve the package: none of them is a generator's.  Here, a call
    # that takes a type of the package comes before a run of no generator.
    mktempdir() do dir
        pkg = fixture(dir, "GeneratorPkg", "struct Part end", "")
        code = """
            using RegressionTestSelector, GeneratorPkg
            const R = RegressionTestSelector
            t = R.Target(GeneratorPkg)
            g = R.EdgeGraph(t)
            R.take_dispatched!(t)
            Base.invokelatest(identity, GeneratorPkg.Part())
            d = R.regenerated(g, Core.MethodInstance[])
            print(isempty(d.instances) && isempty(d.signatures))
            """
        load_path = join([ROOT, pkg, "@stdlib"], Sys.iswindows() ? ';' : ':')
        result = run_julia(`$(Base.julia_cmd()) --startup-file=no -e $code`, "JULIA_LOAD_PATH" => load_path)
        @test result.ok && endswith(result.output, "true")
    end
end

@noskip @testitem "what is dispatched before a test item begins is not its own" setup=[Package, Processes] begin
    # What the runner dispatches between test items, here a call that takes a
    # type of the package, is not taken over by the next one.
    mktempdir() do dir
        pkg = fixture(dir, "BetweenPkg", "struct Part end", "")
        code = """
            using RegressionTestSelector, BetweenPkg
            const R = RegressionTestSelector
            r = R.Recorder(R.Baseline(R.Target(BetweenPkg)))
            Base.invokelatest(identity, BetweenPkg.Part())
            R.begin_item!(r)
            R.end_item!(r, Module(:Item))
            d = only(r.dispatched)
            # What the script itself dispatched (`Module(:Item)`) takes a module, and is taken.
            print(!any(mi -> R.involved(r.baseline.target, mi.specTypes), d.instances) && isempty(d.signatures))
            """
        load_path = join([ROOT, pkg, "@stdlib"], Sys.iswindows() ? ';' : ':')
        result = run_julia(`$(Base.julia_cmd()) --startup-file=no -e $code`, "JULIA_LOAD_PATH" => load_path)
        @test result.ok && endswith(result.output, "true")
    end
end

@noskip @testitem "the module that the runner makes for a test item is not its own" setup=[Package, Processes] begin
    # Its `using` dispatches calls that take a module, which the recording
    # takes when a test item dispatches them.
    mktempdir() do dir
        pkg = fixture(dir, "MadePkg", "", "")
        code = """
            using RegressionTestSelector, MadePkg, Test
            const R = RegressionTestSelector
            t = R.Target(MadePkg)
            r = R.Recorder(R.Baseline(t))
            items = [R.Item(name, "t.jl", 1, Symbol[], false, Expr(:block)) for name in ("a", "b")]
            R.run_items!(R.Outcome[], items, MadePkg; before=() -> Base.invokelatest(R.begin_item!, r),
                after=(_, m) -> Base.invokelatest(R.end_item!, r, m))
            # What `f()` dispatches that the recording takes.
            function taken(f)
                R.take_dispatched!(t)
                f()
                return R.take_dispatched!(t).instances
            end
            made = taken(() -> R.item_module(items[1], MadePkg))
            m = R.item_module(items[1], MadePkg)
            ran = taken(() -> @testset "MadePkg" begin R.run_item(items[1], MadePkg, m) end)
            # What only making the module dispatches.
            only_made = setdiff(made, ran)
            print(!isempty(only_made) && all(d -> isdisjoint(d.instances, only_made), r.dispatched))
            """
        load_path = join([ROOT, pkg, "@stdlib"], Sys.iswindows() ? ';' : ':')
        result = run_julia(`$(Base.julia_cmd()) --startup-file=no -e $code`, "JULIA_LOAD_PATH" => load_path)
        @test result.ok && endswith(result.output, "true")
    end
end

@noskip @testitem "a method added to a function that the package did not extend runs every test item" setup=[Package, Processes, Regressions, AbstractCalls] begin
    mktempdir() do dir
        pkg = abstract_case(dir, false)
        plan = check_regression(pkg, CASE_SOURCE, ADD_NDIMS, [("regression", 0, 1, 0)])
        @test plan.scope == "all" && occursin("did not extend", plan.reason) && occursin("ndims", plan.reason)
    end
end

@noskip @testitem "a subtype of Function is written by the name of its type" setup=[Package, Processes] begin
    # The name of a subtype of `Function` (`nameof`) is the name of its type,
    # whose global is the type: `typeof` of it would read back as `DataType`.
    # Every type is written by the name of its type.
    mktempdir() do dir
        pkg = fixture(dir, "CallablePkg", "struct Op <: Function end\nstruct ParametricOp{T} <: Function end", "")
        code = """
            using RegressionTestSelector, CallablePkg
            const R = RegressionTestSelector
            const C = CallablePkg
            names = R.Names(R.Target(C))
            reader = R.TypeReader(names)
            exact = all(T -> R.read_type(reader, R.type_expr(names, T)) == T,
                Any[C.Op, Tuple{C.Op, Int}, C.ParametricOp{Int}, Tuple{C.ParametricOp{Int}, Int}])
            # A value of such a type, which no name holds, is unwritten, and read back as any value.
            wider = Val{C.Op()} <: R.read_type(reader, R.type_expr(names, Val{C.Op()}))
            print(exact, " ", wider)
            """
        load_path = join([ROOT, pkg, "@stdlib"], Sys.iswindows() ? ';' : ':')
        result = run_julia(`$(Base.julia_cmd()) --startup-file=no -e $code`, "JULIA_LOAD_PATH" => load_path)
        @test result.ok && endswith(result.output, "true true")
    end
end

@noskip @testitem "a method added to a subtype of Function takes over its calls" setup=[Package, Processes, Regressions] begin
    mktempdir() do dir
        pkg = case_package(dir, """
            struct Op <: Function end
            (::Op)(x) = "generic"
            use() = Op()(1)
            """, "@test CasePkg.use() == \"generic\"")
        check_regression(pkg, CASE_SOURCE, "use() = Op()(1)" => "(::Op)(x::Int) = \"int\"\nuse() = Op()(1)", [("regression", 0, 1, 0)])
    end
    mktempdir() do dir
        pkg = case_package(dir, """
            struct Op{T} <: Function end
            (::Op{T})(x) where {T} = "generic"
            use() = Op{Int}()(1)
            """, "@test CasePkg.use() == \"generic\"")
        check_regression(pkg, CASE_SOURCE, "use() = Op{Int}()(1)" => "(::Op{Int})(x::Int) = \"int\"\nuse() = Op{Int}()(1)",
            [("regression", 0, 1, 0)])
    end
end
