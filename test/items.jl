@testitem "@testitem declares a name, the snippets and a body" setup=[Package, Quiet] begin
    i = declared(:(@testitem "sums" setup=[Data, More] begin
        @test sum(XS) == 6
    end))
    @test i isa R.Item
    @test i.name == "sums"
    @test i.setup == [:Data, :More]
    @test !i.noskip
    @test Meta.isexpr(i.code, :block)
    @test endswith(i.file, "items.jl") && i.line > 0
    j = declared(:(@testitem "plain" begin end))
    @test j.setup == Symbol[]
end

@testitem "@noskip marks a test item that runs every time" setup=[Package, Quiet] begin
    i = declared(:(@noskip @testitem "always" setup=[Data] begin
        @test true
    end))
    @test i.noskip
    @test i.name == "always" && i.setup == [:Data]
end

@testitem "@testsnippet declares named setup code" setup=[Package, Quiet] begin
    s = declared(:(@testsnippet Data begin
        const XS = [1, 2, 3]
    end))
    @test s isa R.Snippet
    @test s.name === :Data
    @test Meta.isexpr(s.code, :block)
end

@testitem "wrong declarations are errors that say what is wrong" setup=[Package, Quiet] begin
    @test_throws "the name must be a string literal" declared(:(@testitem name begin end))
    @test_throws "the body is missing" declared(:(@testitem "x"))
    @test_throws "must be a `begin ... end` block" declared(:(@testitem "x" 1 + 1))
    @test_throws "expected `setup=[...]`" declared(:(@testitem "x" setup=Data begin end))
    @test_throws "expected `setup=[...]`" declared(:(@testitem "x" tags=[:a] begin end))
    @test_throws "the name must be an identifier" declared(:(@testsnippet "Data" begin end))
    @test_throws "expected `@noskip @testitem ...`" declared(:(@noskip @testset "x" begin end))
end

@testitem "two test items or snippets of one name are errors" setup=[Package] begin
    # This test item and the snippet `Package` are declared.
    @test_throws "two test items named" R.declare!(R.Item("two test items or snippets of one name are errors",
        "x.jl", 1, Symbol[], false, Expr(:block)))
    @test_throws "two snippets named Package" R.declare!(R.Snippet(:Package, "x.jl", 1, Expr(:block)))
    @test_throws "no @testsnippet named NoSuchSnippet" R.snippet(:NoSuchSnippet)
    @test any(i -> i.name == "two test items or snippets of one name are errors", R.declared_items())
end

@testitem "a test item runs in a module of its own, after its snippets" setup=[Package, Quiet] begin
    body = quote
        @test isdefined(@__MODULE__, :R)          # from the snippet `Package`
        @test !isdefined(@__MODULE__, :LEFT)      # nothing is left from another run
        global LEFT = 1
        @test nameof(@__MODULE__) === Symbol("@testitem fresh")
        @test isdefined(@__MODULE__, Symbol("@testitem"))   # the package under test is used
        @test isdefined(@__MODULE__, Symbol("@test"))
    end
    for _ in 1:2
        o = quietly_run(item("fresh", body; setup=[:Package]))
        @test (o.passes, o.fails, o.errors) == (5, 0, 0)
    end
end

@testitem "the outcome counts passes, failures, errors and broken tests" setup=[Package, Quiet] begin
    o = quietly_run(item("counts", quote
        @test true
        @test 1 == 2
        @test_broken false
        @testset "inner" begin
            @test true
            @test false
        end
        error("outside any test")
    end))
    @test (o.passes, o.fails, o.errors, o.broken) == (2, 2, 1, 1)
    @test o.seconds >= 0
    @test !R.passed(o)
    @test R.passed(R.Outcome(1, 0, 0, 1, 0.0))
    @test !R.passed(R.Outcome(1, 1, 0, 0, 0.0))
    @test !R.passed(R.Outcome(1, 0, 1, 0, 0.0))
end

@testitem "an error in a snippet is an error of the test item" setup=[Package, Quiet] begin
    # The snippet `Quiet` is fine; a snippet that does not exist is an error.
    o = quietly_run(item("missing snippet", :(@test true); setup=[:Quiet, :NoSuchSnippet]))
    @test (o.passes, o.fails, o.errors) == (0, 0, 1)
end

@testitem "a test item draws the same random numbers, whichever test items ran before" setup=[Package, Quiet] begin
    Random = R.Random
    drawn = Float64[]
    quietly_run(item("random", :(push!($drawn, rand()))))
    quietly_run(item("other", :(rand(10))))
    rand()
    quietly_run(item("random", :(push!($drawn, rand()))))
    @test length(drawn) == 2 && drawn[1] == drawn[2]
    # The generator of the runner is left as it was.
    Random.seed!(1)
    state = copy(Random.default_rng())
    quietly_run(item("random", :(rand())))
    @test Random.default_rng() == state
end

@noskip @testitem "a test item runs where the package or a snippet makes Test mean another module" setup=[Package, Processes] begin
    mktempdir() do dir
        # The package has a submodule `Test` and exports it, as Graphs.jl does.
        pkg = fixture(dir, "TestNamePkg", "module Test\nhelper() = 1\nend\nexport Test", """
            @testsnippet Helpers begin
                using TestNamePkg.Test: helper
            end
            @testitem "helper" setup=[Helpers] begin
                @test helper() == 1
            end
            """)
        result = run_tests(pkg)
        @test result.ok
        @test occursin(r"TestNamePkg\s*\|\s*1\s+1", result.output)
    end
end
