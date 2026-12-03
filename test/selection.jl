@testsnippet Kinds begin
    # A package with a type hierarchy, constants, macros (one of which writes
    # a closure into the test item), a generated function, and test items
    # that use each of them.
    const SOURCE = """
        export Shape, Square, Circle, area, perimeter, describe, @twice, @squares, unit_square, SIDES

        abstract type Shape end

        struct Square <: Shape
            a::Float64
        end

        struct Circle <: Shape
            r::Float64
        end

        struct Box
            inner::Circle
        end

        const SIDES = 4

        area(s::Square) = s.a * s.a
        area(c::Circle) = pi * c.r * c.r
        perimeter(s::Square) = SIDES * s.a
        describe(s::Shape) = string(nameof(typeof(s)), " ", area(s))
        unit_square() = Square(1.0)
        boxed_area(b::Box) = area(b.inner)

        macro twice(ex)
            return :(2 * \$(esc(ex)))
        end

        macro squares(n)
            return :(map(i -> i^2, 1:\$(esc(n))))
        end

        @generated function fieldsum(x)
            return :(+(0.0, \$([:(x.\$f) for f in fieldnames(x)]...)))
        end
        """
    const TESTS = """
        @testsnippet Two begin
            const S = Square(2.0)
        end
        @testitem "square" setup=[Two] begin
            @test area(S) == 4.0
        end
        @testitem "circle" begin
            @test area(Circle(1.0)) ≈ pi
        end
        @testitem "perimeter" begin
            @test perimeter(Square(1.0)) == 4.0
        end
        @testitem "describe" begin
            @test startswith(describe(Circle(1.0)), "Circle")
        end
        @testitem "macro" begin
            @test @twice(3) == 6
        end
        @testitem "closure of a macro" begin
            @test @squares(3) == [1, 4, 9]
        end
        @testitem "generated" begin
            @test SelectionKinds.fieldsum(Square(2.0)) == 2.0
        end
        @testitem "constant" begin
            @test SIDES == 4
        end
        @testitem "unit" begin
            @test unit_square().a == 1.0
        end
        @testitem "box" begin
            @test SelectionKinds.boxed_area(SelectionKinds.Box(Circle(1.0))) ≈ pi
        end
        @testitem "plain" begin
            @test 1 + 1 == 2
        end
        @noskip @testitem "always" begin
            @test true
        end
        """
    const SRC = "src/SelectionKinds.jl"
    const RUNTESTS = "test/runtests.jl"
    # What a selection runs besides the `@noskip` test item, which runs every time.
    function chosen_besides_noskip(plan)
        @test get(plan.items, "always", "") == "@noskip"
        return filter(!=("always"), chosen(plan))
    end
end

@noskip @testitem "a change of each kind runs the test items that it can affect" setup=[Package, Processes, Kinds] begin
    mktempdir() do dir
        pkg = fixture(dir, "SelectionKinds", SOURCE, TESTS)
        recorded = record!(pkg)
        @test recorded.ok
        recorded.ok || (@info "recording failed" recorded.output; return)
        @test length(recording(pkg).items) == 12
        runs(edits...) = chosen_besides_noskip(planned(pkg, edits...))

        @testset "nothing changed" begin
            @test runs() == String[]
            @test runs(SRC => ("export Shape" => "# A comment.\nexport Shape")) == String[]
            @test runs(SRC => ("abstract type" => "\n\n\nabstract type")) == String[]
        end
        @testset "the body of a method" begin
            @test runs(SRC => ("s.a * s.a" => "s.a * s.a + 0")) == ["square"]
            @test runs(SRC => ("pi * c.r * c.r" => "pi * c.r^2")) == ["box", "circle", "describe"]
        end
        @testset "a method that is gone" begin
            @test runs(SRC => ("boxed_area(b::Box) = area(b.inner)" => "")) == ["box"]
        end
        @testset "an added method, by the calls that it may take over" begin
            # The closure that `@squares` writes into its test item is no function of the package.
            @test runs(SRC => ("const SIDES = 4" => "const SIDES = 4\narea(x::Int) = x")) == String[]
            @test runs(SRC => ("const SIDES = 4" => "const SIDES = 4\narea(x) = 0.0")) == ["box", "circle", "describe", "square"]
        end
        @testset "a docstring is not code" begin
            @test runs(SRC => ("area(s::Square)" => "\"The area.\"\narea(s::Square)")) == String[]
        end
        @testset "a macro: the test items that call it, which dispatch it" begin
            @test runs(SRC => (":(2 * " => ":(3 * ")) == ["macro"]
            @test runs(SRC => ("i -> i^2" => "i -> i^3")) == ["closure of a macro"]
        end
        @testset "a generated function" begin
            @test runs(SRC => ("+(0.0, " => "+(1.0, ")) == ["generated"]
        end
        @testset "a type: the test items that may touch it" begin
            @test runs(SRC => ("    a::Float64" => "    a::Float64\n    b::Int")) == ["generated", "perimeter", "square", "unit"]
            # `Box` holds a `Circle`.
            @test runs(SRC => ("    r::Float64" => "    r::Float64\n    s::Int")) == ["box", "circle", "describe"]
            @test runs(SRC => ("    inner::Circle" => "    inner::Shape")) == ["box"]
            # A type that leaves its supertype: `describe(::Shape)` no longer takes it.
            @test runs(SRC => ("struct Circle <: Shape" => "struct Circle")) == ["box", "circle", "describe"]
            # An added subtype changes the subtypes of its supertype.
            @test runs(SRC => ("struct Box" => "struct Triangle <: Shape end\n\nstruct Box")) == ["describe"]
        end
        @testset "imports and exports" begin
            @test runs(SRC => ("abstract type" => "using Base: sqrt\n\nabstract type")) == String[]
            @test runs(SRC => ("area, perimeter, describe" => "area, describe")) == ["perimeter"]
        end
        @testset "a constant runs what reads it" begin
            # `perimeter` reads `SIDES`, and the code of the test item `constant` names it.
            plan = planned(pkg, SRC => ("const SIDES = 4" => "const SIDES = 5"))
            @test chosen_besides_noskip(plan) == ["constant", "perimeter"]
            @test startswith(plan.items["perimeter"], "uses a method that reads a changed type or constant")
            # A definition that is not a method and not a constant runs everything.
            plan = planned(pkg, SRC => ("const SIDES = 4" => "const SIDES = 4\nprintln(SIDES)"))
            @test plan.scope == "all"
            @test startswith(plan.reason, "a definition that is not a method changed")
        end
        @testset "the code of the test items" begin
            @test runs(RUNTESTS => ("perimeter(Square(1.0)) == 4.0" => "perimeter(Square(2.0)) == 8.0")) == ["perimeter"]
            @test runs(RUNTESTS => ("const S = Square(2.0)" => "const S = Square(1.0 + 1.0)")) == ["square"]
            plan = planned(pkg, RUNTESTS => ("@testitem \"plain\"" => "@testitem \"new\" begin\n    @test true\nend\n@testitem \"plain\""))
            @test chosen_besides_noskip(plan) == ["new"]
            @test plan.items["new"] == "new test item"
        end
    end
end

@noskip @testitem "a recording keeps how the edges reached each method, and an explanation draws it" setup=[Package, Processes] begin
    # `describe` calls `name` and `size_of` in its own code; `total` reaches
    # `size_of` past the code of `sum` in Base.
    source = """
        export describe, total
        name(x) = "x"
        size_of(x) = x
        describe(x) = string(name(x), size_of(x))
        total(xs) = sum(size_of, xs)
        """
    tests = """
        @testitem "describe" begin
            @test describe(1) == "x1"
        end
        @testitem "total" begin
            @test total([1, 2]) == 3
        end
        """
    mktempdir() do dir
        pkg = fixture(dir, "ReachedEdges", source, tests)
        recorded = record!(pkg)
        @test recorded.ok
        recorded.ok || (@info "recording failed" recorded.output; return)
        t = recording(pkg)
        # Each method as a call, with the one that it was reached from ("" for the run) and the nodes of other modules between.
        reached(r) = Dict(R.call_text(t.methods[m].key) => (p == 0 ? "" : R.call_text(t.methods[p].key), n)
                          for (m, p, n) in zip(r.methods, r.parents, r.through))
        describe, total = reached(t.items[1]), reached(t.items[2])
        @test describe["ReachedEdges.describe(::Any)"] == ("", 0)
        @test describe["ReachedEdges.name(::Any)"] == ("ReachedEdges.describe(::Any)", 0)
        @test describe["ReachedEdges.size_of(::Any)"] == ("ReachedEdges.describe(::Any)", 0)
        @test total["ReachedEdges.total(::Any)"] == ("", 0)
        @test first(total["ReachedEdges.size_of(::Any)"]) == "ReachedEdges.total(::Any)"
        @test last(total["ReachedEdges.size_of(::Any)"]) > 0
        # A change of `size_of` reaches both test items, along those ways.
        edit!(pkg, "src/ReachedEdges.jl", "size_of(x) = x" => "size_of(x) = x + 0")
        explained = run_tests(pkg, R.EnvVars(; mode=R.MODE_PLAN, explain=R.EXPLAIN_ON))
        @test explained.ok
        lines = split(explained.output, '\n')
        @test any(l -> occursin(r"^    methods     ReachedEdges\.describe\(::Any\)\s+src/ReachedEdges\.jl:5$", l), lines)
        @test any(l -> occursin(r"^\s+▸\s+[├└]─ ReachedEdges\.size_of\(::Any\)\s+src/ReachedEdges\.jl:4  its code changed$", l),
            lines)
        @test any(l -> occursin(r"^\s+▸\s+└┄ ReachedEdges\.size_of\(::Any\)\s+src/ReachedEdges\.jl:4  past \d+ nodes of other modules  its code changed$", l),
            lines)
        @test "  run   describe  test/runtests.jl:2" in lines && "  run   total  test/runtests.jl:5" in lines
    end
end

@noskip @testitem "the test items run when the process exits, in the mode of its variables" setup=[Package, Processes] begin
    tests = """
        @testitem "passes" begin
            @test RunModes.double(2) == 4
        end
        @testitem "fails" begin
            @test RunModes.double(2) == 5
        end
        """
    mktempdir() do dir
        pkg = fixture(dir, "RunModes", "double(x) = 2x", tests)
        plain = run_tests(pkg)
        @test !plain.ok
        @test occursin("passes", plain.output) && occursin("fails", plain.output)
        # A selection needs a recording.
        unrecorded = run_tests(pkg, R.EnvVars(; mode=R.MODE_SELECT))
        @test !unrecorded.ok && occursin("no recording in $(R.recording_file(pkg, R.TRACE_FILE))", unrecorded.output)
        recorded = record!(pkg)
        @test !recorded.ok
        t = recording(pkg)
        @test [(i.name, i.outcome.passes, i.outcome.fails) for i in t.items] == [("passes", 1, 0), ("fails", 0, 1)]
        # A selection runs the test item that failed in the recorded run.
        selected = run_tests(pkg, R.EnvVars(; mode=R.MODE_SELECT))
        @test !selected.ok
        @test occursin("1 of 2 test items run", selected.output)
        plan = planned(pkg)
        @test plan.items == Dict("fails" => "failed in the recorded run")
        # Fixed, every test item passes.
        edit!(pkg, "test/runtests.jl", "double(2) == 5" => "double(2) == 4")
        @test run_tests(pkg).ok
        @test run_tests(pkg, R.EnvVars(; mode=R.MODE_SELECT)).ok
        # Test files that fail to load run no test item.
        write(joinpath(pkg, "test", "runtests.jl"), read(joinpath(pkg, "test", "runtests.jl"), String) * "error(\"broken\")\n")
        broken = run_tests(pkg)
        @test !broken.ok
        @test occursin("broken", broken.output)
        @test !occursin("Test Summary", broken.output)
    end
end

@noskip @testitem "the example package Shapes" setup=[Package, Processes] begin
    mktempdir() do dir
        pkg = joinpath(dir, "Shapes")
        cp(joinpath(ROOT, "test", "fixtures", "Shapes"), pkg)
        @test record!(pkg).ok
        @test [i.name for i in recording(pkg).items] == ["circle", "square", "perimeter"]
        runs(edit) = chosen(planned(pkg, "src/Shapes.jl" => edit))
        @test runs("area(s::Square) = s.a * s.a" => "area(s::Square) = s.a * s.a + 0") == ["square"]
        @test runs("perimeter(s::Square) = 4 * s.a" => "perimeter(s::Square) = 4 * s.a\narea(x::Real) = x") == String[]
        @test runs("perimeter(s::Square) = 4 * s.a" => "perimeter(s::Square) = 4 * s.a\narea(x) = 0.0") == ["circle", "square"]
        @test runs("    a::Float64" => "    a::Float64\n    b::Int") == ["perimeter", "square"]
        # An inner constructor is a method, not a part of the type's shape.
        @test runs("    a::Float64" => "    a::Float64\n    Square(a::Float64) = new(abs(a))") == ["perimeter", "square"]
        @test runs("export Circle" => "using Base: sqrt\nexport Circle") == String[]
        @test runs("area, perimeter" => "area") == ["perimeter"]
        # What a selection writes for a person (`ENV_EXPLAIN`): the added
        # method, the calls that it may take over, and every test item.
        edit!(pkg, "src/Shapes.jl", "perimeter(s::Square) = 4 * s.a" => "perimeter(s::Square) = 4 * s.a\narea(x) = 0.0")
        explained = run_tests(pkg, R.EnvVars(; mode=R.MODE_PLAN, explain=R.EXPLAIN_ON))
        @test explained.ok
        lines = split(explained.output, '\n')
        @test any(l -> occursin(r"^    added     ▸ Shapes\.area\(::Any\)\s+src/Shapes\.jl:16  added$", l), lines)
        @test any(l -> occursin(r"^\s+which may take over Shapes\.area\(::Shapes\.Circle\)$", l), lines)
        @test "  run   circle  test/runtests.jl:7" in lines
        @test "  run   square  test/square.jl:5" in lines
        @test "  skip  perimeter  test/square.jl:9" in lines
        @test count(l -> endswith(l, "an added method may take it over: Shapes.area(::Any)"), lines) == 2
        # Reading the recorded types sees the bindings that the reading defines.
        @test !occursin("world prior to its definition", explained.output)
        # Without the variable, nothing is written.
        quiet = run_tests(pkg, R.EnvVars(; mode=R.MODE_PLAN))
        @test quiet.ok && !occursin("What changed since the recording", quiet.output)
    end
end
