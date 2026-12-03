@testsnippet Loading begin
    # Two test items of a package `LoadPkg` whose module holds `source`:
    # `lookup` checks `lookup(3) == 9`, and `other` uses nothing of it.
    load_package(dir, source) = fixture(dir, "LoadPkg", source, """
        @testitem "lookup" begin
            @test LoadPkg.lookup(3) == 9
        end
        @testitem "other" begin
            @test 1 + 1 == 2
        end
        """)

    const LOAD_SOURCE = "src/LoadPkg.jl"
    const TABLE_SOURCE = """
        square(x) = x * x
        const TABLE = [square(i) for i in 1:10]
        lookup(i) = TABLE[i]
        """

    # A package `WorkPkg` that uses PrecompileTools: its module holds
    # `source` after `using PrecompileTools`, and its test items `double`
    # and `triple` call the functions of those names.  PrecompileTools is
    # added to its environment from the depot, offline.
    function workload_package(dir, source)
        pkg = fixture(dir, "WorkPkg", "using PrecompileTools\n" * source, """
            @testitem "double" begin
                @test WorkPkg.double(2) == 4
            end
            @testitem "triple" begin
                @test WorkPkg.triple(2) == 6
            end
            """)
        add = `$(Base.julia_cmd()) --startup-file=no --project=$pkg -e 'using Pkg; Pkg.add("PrecompileTools")'`
        added = run_julia(add, "JULIA_PKG_OFFLINE" => "true", "JULIA_LOAD_PATH" => "@:@stdlib")
        added.ok || error("PrecompileTools could not be added:\n$(added.output)")
        return pkg
    end

    const WORK_SOURCE = "src/WorkPkg.jl"
    const WORKLOAD_SOURCE = """
        double(x) = 2x
        triple(x) = 3x
        @compile_workload begin
            double(1)
            triple(1)
        end
        """

    # Records the package at `pkg`, assuming that its workloads leave nothing behind.
    record_assuming_workloads!(pkg) = run_tests(pkg, R.EnvVars(; mode=R.MODE_RECORD, assume=(R.ASSUME_WORKLOADS,)))
end

@noskip @testitem "a method added for a call that ran when the package loaded runs every test item" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = load_package(dir, TABLE_SOURCE)
        @test record!(pkg).ok
        edit = "const TABLE" => "square(x::Int) = x * x + 1\nconst TABLE"
        plan = planned(pkg, LOAD_SOURCE => edit)
        @test plan.scope == "all"
        @test occursin("a method was added that may take a call made when the package loaded", plan.reason)
        @test occursin("square", plan.reason)
        # The change makes `lookup` fail.
        edit!(pkg, LOAD_SOURCE, edit)
        @test !run_tests(pkg).ok
    end
end

@noskip @testitem "a method added for a call of __init__ runs every test item" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = load_package(dir, """
            square(x) = x * x
            const TABLE = Int[]
            __init__() = append!(TABLE, [square(i) for i in 1:10])
            lookup(i) = TABLE[i]
            """)
        @test record!(pkg).ok
        plan = planned(pkg, LOAD_SOURCE => ("const TABLE" => "square(x::Int) = x * x + 1\nconst TABLE"))
        @test plan.scope == "all"
        @test occursin("when the package loaded", plan.reason)
    end
end

@noskip @testitem "a changed method that ran when the package loaded runs every test item" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = load_package(dir, TABLE_SOURCE)
        @test record!(pkg).ok
        plan = planned(pkg, LOAD_SOURCE => ("square(x) = x * x" => "square(x) = x * x + 1"))
        @test plan.scope == "all"
        @test occursin("a method that may have run when the package loaded changed", plan.reason)
    end
end

@noskip @testitem "assuming workloads leave nothing behind, a method that only a workload ran is followed as any other" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = workload_package(dir, WORKLOAD_SOURCE)
        @test record_assuming_workloads!(pkg).ok
        loaded = recording(pkg)
        @test loaded.assume == (R.ASSUME_WORKLOADS,)
        @test !any(id -> occursin("double", loaded.methods[id].key), R.recorded(loaded, R.LoadTime()).methods)
        plan = planned(pkg, WORK_SOURCE => ("double(x) = 2x" => "double(x) = x + x"))
        @test plan.scope == "some"
        @test chosen(plan) == ["double"]
    end
end

@noskip @testitem "assuming workloads, what the code of the tests called outside the test items still ran when the package loaded" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = workload_package(dir, WORKLOAD_SOURCE * "macro twice(x)\n    esc(:(2 * \$x))\nend\n")
        # A constant and a function of the code of the tests, which the test items read and call.
        runtests = joinpath(pkg, "test", "runtests.jl")
        write(runtests, replace(read(runtests, String), "@testitem \"double\" begin" =>
            "const TRIPLED = WorkPkg.triple(1)\nhelper(x) = WorkPkg.@twice(x)\n@testitem \"double\" begin\n    @test Main.TRIPLED == 3\n    @test Main.helper(1) == 2"))
        @test record_assuming_workloads!(pkg).ok
        for edit in ("triple(x) = 3x" => "triple(x) = x + x + x", ":(2 * " => ":(3 * ")
            plan = planned(pkg, WORK_SOURCE => edit)
            @test plan.scope == "all"
            @test occursin("a method that may have run when the package loaded changed", plan.reason)
        end
    end
end

@noskip @testitem "without the assumption, a method that a workload ran runs every test item when it changes" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = workload_package(dir, WORKLOAD_SOURCE)
        @test record!(pkg).ok
        @test recording(pkg).assume == ()
        plan = planned(pkg, WORK_SOURCE => ("double(x) = 2x" => "double(x) = x + x"))
        @test plan.scope == "all"
        @test occursin("a method that may have run when the package loaded changed", plan.reason)
    end
end

@noskip @testitem "top-level code beside a workload still runs every test item when it changes" setup=[Package, Processes, Loading] begin
    mktempdir() do dir
        pkg = workload_package(dir, """
            double(x) = 2x
            triple(x) = 3x
            const SIX = triple(2)
            @compile_workload begin
                double(1)
            end
            """)
        @test record_assuming_workloads!(pkg).ok
        plan = planned(pkg, WORK_SOURCE => ("triple(x) = 3x" => "triple(x) = x + x + x"))
        @test plan.scope == "all"
        @test occursin("triple", plan.reason)
    end
end

@noskip @testitem "a change of a method runs every test item when the tests load a package that depends on the package" setup=[Package, Processes, Regressions, Auxiliary] begin
    mktempdir() do dir
        pkg = case_package(dir, "f(x) = x + 1", "@test Main.ExtraPkg.T2 == 2"; imports=", ExtraPkg")
        extra = auxiliary_package(dir, "const T2 = CasePkg.f(1)")
        @test record!(pkg; extra=[extra]).ok
        @test R.recorded(recording(pkg), R.LoadTime()).dependents == ["ExtraPkg"]
        edit = CASE_SOURCE => ("x + 1" => "x + 2")
        plan = planned(pkg, edit; extra=[extra])
        @test plan.scope == "all"
        @test occursin("the tests load packages that depend on the package (ExtraPkg)", plan.reason)
        # Assuming that what such a package computed does not depend on the package, the selection follows the change.
        @test run_tests(pkg, R.EnvVars(; mode=R.MODE_RECORD, assume=(R.ASSUME_DEPENDENTS,)); extra=[extra]).ok
        @test planned(pkg, edit; extra=[extra]).scope != "all"
        # The change makes the test item fail.
        edit!(pkg, edit...)
        @test !run_tests(pkg; extra=[extra]).ok
    end
end
