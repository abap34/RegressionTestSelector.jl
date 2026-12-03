@testsnippet Unfollowed begin
    # Two test items of a package `PiratePkg` whose module holds `source`:
    # `uses` checks `check`, and `other` uses nothing of it.
    function two_items(dir, source, check)
        return fixture(dir, "PiratePkg", source, """
            @testitem "uses" begin
                @test $check
            end
            @testitem "other" begin
                @test 1 + 1 == 2
            end
            """)
    end

    const PIRATE_SOURCE = "src/PiratePkg.jl"
    # A method of a function of Base for types of Base alone: type piracy.
    const PIRACY = "Base.:+(a::Symbol, b::Symbol) = Symbol(a, b)"
end

@noskip @testitem "a change of a method that can be called without a type of the package runs every test item" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        pkg = two_items(dir, PIRACY, ":a + :b == :ab")
        @test record!(pkg).ok
        plan = planned(pkg, PIRATE_SOURCE => ("Symbol(a, b)" => "Symbol(b, a)"))
        @test plan.scope == "all"
        @test occursin("a method that can be called without a type of the package changed or is gone", plan.reason)
        # The change makes `uses` fail.
        edit!(pkg, PIRATE_SOURCE, "Symbol(a, b)" => "Symbol(b, a)")
        @test !run_tests(pkg).ok
    end
end

@noskip @testitem "the removal of a method that can be called without a type of the package runs every test item" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        pkg = two_items(dir, PIRACY * "\nf() = 1", "PiratePkg.f() == 1")
        @test record!(pkg).ok
        plan = planned(pkg, PIRATE_SOURCE => (PIRACY => ""))
        @test plan.scope == "all"
        @test occursin("changed or is gone", plan.reason)
        # A method of the package that is gone with its function is no piracy.
        plan = planned(pkg, PIRATE_SOURCE => ("f() = 1" => ""))
        @test plan.scope != "all" || !occursin("changed or is gone", plan.reason)
    end
end

@noskip @testitem "a test item that calls a method of the package with invoke uses it" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        pkg = two_items(dir, "f(x) = 1\nf(x::Int) = 2", "invoke(PiratePkg.f, Tuple{Any}, 1) == 1")
        @test record!(pkg).ok
        plan = planned(pkg, PIRATE_SOURCE => ("f(x) = 1" => "f(x) = 3"))
        @test chosen(plan) == ["uses"]
        @test occursin("uses a changed method", plan.items["uses"])
    end
end

@noskip @testitem "a test item that asks what the methods are runs when a method is added or gone" setup=[Package, Processes, Unfollowed] begin
    added = PIRATE_SOURCE => ("f(x::Int) = 1" => "f(x::Int) = 1\nf(x::String) = 2")
    for check in ("length(methods(PiratePkg.f)) == 1",                 # a reflection that a method of Base answers
                  "!applicable(PiratePkg.f, \"a\")",                    # a builtin, which leaves no dispatch
                  "!hasmethod(PiratePkg.f, Tuple{String})",
                  "(try PiratePkg.f(\"a\"); false catch e; e isa MethodError end)")  # a call that no method matches
        mktempdir() do dir
            pkg = two_items(dir, "f(x::Int) = 1", check)
            @test record!(pkg).ok
            plan = planned(pkg, added)
            @test chosen(plan) == ["uses"]
            @test occursin("it asks of", plan.items["uses"])
            # A change of the code of a method alone does not change the answers.
            @test isempty(chosen(planned(pkg, PIRATE_SOURCE => ("f(x::Int) = 1" => "f(x::Int) = 3"))))
        end
    end
end

@noskip @testitem "a test of the ambiguities of the package runs when a method is added" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        pkg = two_items(dir, "g(x, y) = 0", "isempty(Test.detect_ambiguities(PiratePkg))")
        @test record!(pkg).ok
        @test any(q -> occursin("jl_matching_methods", q), only(i for i in recording(pkg).items if i.name == "uses").queries)
        edit = PIRATE_SOURCE => ("g(x, y) = 0" => "g(x, y) = 0\ng(x::Int, y) = 1\ng(x, y::Int) = 2")
        plan = planned(pkg, edit)
        @test chosen(plan) == ["uses"]
        # The new methods are ambiguous: the test item fails.
        edit!(pkg, edit...)
        @test !run_tests(pkg).ok
    end
end

@noskip @testitem "a test item that lists the names of the package through other code runs when an export changes" setup=[Package, Processes, Regressions, Auxiliary] begin
    mktempdir() do dir
        pkg = case_package(dir, "g() = 1\nexport g", "@test Main.ExtraPkg.exports_g(CasePkg)"; imports=", ExtraPkg")
        extra = auxiliary_package(dir, "exports_g(m::Module) = :g in names(m)")
        @test record!(pkg; extra=[extra]).ok
        # Not yet: `names(m)` is dispatched from `exports_g`, so it is a root
        # of the test item itself, of Base, and the closure reaches the
        # question first from there (`through_other_code`).
        @test_broken any(q -> startswith(q, "names: "), only(recording(pkg).items).queries)
        plan = planned(pkg, CASE_SOURCE => ("export g" => ""); extra=[extra])
        @test_broken chosen(plan) == ["regression"]
    end
end

@noskip @testitem "a recording names the types of a package that a test item loaded" setup=[Package, Processes, Regressions, Auxiliary] begin
    # The recording names a call with a type whose parameter is a value of an
    # enum of a package that the test item loads: showing it calls a method
    # that is newer than the hook that runs the test items.
    mktempdir() do dir
        pkg = case_package(dir, "f(x) = 1", "using ExtraPkg\n    @test CasePkg.f(ExtraPkg.Tag{ExtraPkg.red}()) == 1")
        extra = auxiliary_package(dir, "@enum Color red blue\nstruct Tag{C} end")
        @test record!(pkg; extra=[extra]).ok
        @test any(s -> occursin("Tag{ExtraPkg.red}", s.text), recording(pkg).signatures)
    end
end

@noskip @testitem "a function of an extension that is not loaded when the selection is made is no type piracy" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        trigger = joinpath(dir, "TrigPkg")
        mkpath(joinpath(trigger, "src"))
        write(joinpath(trigger, "Project.toml"), "name = \"TrigPkg\"\nuuid = \"$(fixture_uuid("TrigPkg"))\"\nversion = \"0.1.0\"\n")
        write(joinpath(trigger, "src", "TrigPkg.jl"), "module TrigPkg\nstruct X end\nend\n")
        pkg = two_items(dir, "f(x::Int) = 1\nfunction ext_value end", "(using TrigPkg; PiratePkg.ext_value(TrigPkg.X()) == 2)")
        open(joinpath(pkg, "Project.toml"), "a") do io
            print(io, "\n[weakdeps]\nTrigPkg = \"$(fixture_uuid("TrigPkg"))\"\n\n[extensions]\nPirateExt = \"TrigPkg\"\n")
        end
        mkpath(joinpath(pkg, "ext"))
        # A function of the extension for types of Base alone: a method of the package all the same.
        write(joinpath(pkg, "ext", "PirateExt.jl"), """
            module PirateExt
            using PiratePkg, TrigPkg
            # A constant that calls Base alone, which no change of the package changes.
            const NAME = Symbol("pirate")
            helper(x, ::Colon) = 2
            PiratePkg.ext_value(::TrigPkg.X) = helper(1, :)
            end
            """)
        @test record!(pkg; extra=[trigger]).ok
        @test only(recording(pkg).extensions).first == "PirateExt"
        # The extension is not loaded when the selection is made; its methods
        # are not gone, and a change elsewhere runs nothing that uses them.
        plan = planned(pkg, PIRATE_SOURCE => ("f(x::Int) = 1" => "f(x::Int) = 3"); extra=[trigger])
        @test plan.scope != "all"
        @test chosen(plan) == String[]
        # A change of a file of the extension runs what used its methods.
        plan = planned(pkg, "ext/PirateExt.jl" => ("helper(x, ::Colon) = 2" => "helper(x, ::Colon) = 3"); extra=[trigger])
        @test chosen(plan) == ["uses"]
    end
end

@noskip @testitem "a change of the package runs what uses an extension whose code ran when it was precompiled" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        trigger = joinpath(dir, "TrigPkg")
        mkpath(joinpath(trigger, "src"))
        write(joinpath(trigger, "Project.toml"), "name = \"TrigPkg\"\nuuid = \"$(fixture_uuid("TrigPkg"))\"\nversion = \"0.1.0\"\n")
        write(joinpath(trigger, "src", "TrigPkg.jl"), "module TrigPkg\nstruct X end\nend\n")
        pkg = two_items(dir, "f(x) = x + 1\ng(x) = 0\nfunction ext_value end",
                        "(using TrigPkg; PiratePkg.ext_value(TrigPkg.X()) == 2)")
        open(joinpath(pkg, "Project.toml"), "a") do io
            print(io, "\n[weakdeps]\nTrigPkg = \"$(fixture_uuid("TrigPkg"))\"\n\n[extensions]\nPirateExt = \"TrigPkg\"\n")
        end
        mkpath(joinpath(pkg, "ext"))
        # The constant is computed with `f` when the extension is precompiled,
        # in another process: no test item dispatches `f`.
        write(joinpath(pkg, "ext", "PirateExt.jl"), """
            module PirateExt
            using PiratePkg, TrigPkg
            const VALUE = PiratePkg.f(1)
            PiratePkg.ext_value(::TrigPkg.X) = VALUE
            end
            """)
        @test record!(pkg; extra=[trigger]).ok
        plan = planned(pkg, PIRATE_SOURCE => ("x + 1" => "x + 2"); extra=[trigger])
        @test chosen(plan) == ["uses"]
        @test occursin("PirateExt", plan.items["uses"])
        # A change of a method that nothing calls, as any change, runs it as well.
        @test chosen(planned(pkg, PIRATE_SOURCE => ("g(x) = 0" => "g(x) = 1"); extra=[trigger])) == ["uses"]
    end
end

@noskip @testitem "a changed constant that a macro or a type of the package reads runs every test item" setup=[Package, Processes, Unfollowed] begin
    for (source, check, reason) in (
        ("const N = 2\nmacro times(x)\n    :(\$N * \$(esc(x)))\nend\nf(x) = @times(x)", "PiratePkg.f(1) == 2",
         "a macro of the package reads a changed constant"),
        ("const N = 2\nstruct S\n    x::NTuple{N,Int}\nend", "fieldcount(PiratePkg.S) == 1",
         "a type definition names a changed constant"))
        mktempdir() do dir
            pkg = two_items(dir, source, check)
            @test record!(pkg).ok
            plan = planned(pkg, PIRATE_SOURCE => ("const N = 2" => "const N = 3"))
            @test plan.scope == "all"
            @test startswith(plan.reason, reason)
        end
    end
end

@noskip @testitem "a statement that a macro of the package makes methods of is followed by them when macros are assumed to do nothing else" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        source = "macro unit(name, value)\n    esc(:(\$name(x) = \$value))\nend\n@unit one 1\n@unit two 2"
        pkg = two_items(dir, source, "PiratePkg.one(0) == 1")
        edit = PIRATE_SOURCE => ("@unit two 2" => "@unit two 3")
        # Without the assumption, what the macro did while it expanded may be what changed.
        @test record!(pkg).ok
        @test planned(pkg, edit).scope == "all"
        @test run_tests(pkg, R.EnvVars(; mode=R.MODE_RECORD, assume=(R.ASSUME_MACROS,))).ok
        @test recording(pkg).assume == (R.ASSUME_MACROS,)
        plan = planned(pkg, edit)
        @test plan.scope != "all"
        @test chosen(plan) == String[]
        @test chosen(planned(pkg, PIRATE_SOURCE => ("@unit one 1" => "@unit one 4"))) == ["uses"]
    end
end

@noskip @testitem "code that holds a cache that the test items fill is the code as the package loaded" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        # `f` holds the dictionary of the `let`, which the test item fills.
        source = "let cache = Dict{Int,Int}()\n    global f\n    f(n) = get!(cache, n, n + 1)\nend\ng(x) = 0"
        pkg = two_items(dir, source, "PiratePkg.f(1) == 2")
        @test record!(pkg).ok
        @test chosen(planned(pkg, PIRATE_SOURCE => ("g(x) = 0" => "g(x) = 1"))) == String[]
        @test chosen(planned(pkg, PIRATE_SOURCE => ("n + 1" => "n + 2"))) != String[]
    end
end

@noskip @testitem "an import that renames another function changes the methods that call it" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        for source in ("using Base: sum as total\nf(x) = total(x)",
                       "if VERSION >= v\"1.6\"\n    using Base: sum as total\nelse\n    total(x) = 0\nend\nf(x) = total(x)")
            pkg = two_items(mkpath(joinpath(dir, string(hash(source)))), source, "PiratePkg.f([2, 3]) == 5")
            @test record!(pkg).ok
            @test chosen(planned(pkg, PIRATE_SOURCE => ("sum as total" => "prod as total"))) == ["uses"]
        end
    end
end

@noskip @testitem "printing a type asks whether its name is visible, which an export of another name does not change" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        # `describe` prints `S`, which `show` qualifies unless `Main` sees it.
        source = "struct S end\nexport S\nstruct Unrelated end\ndescribe() = string(S)"
        pkg = two_items(dir, source, "PiratePkg.describe() == \"S\"")
        @test record!(pkg).ok
        uses = only(r for r in recording(pkg).items if r.name == "uses")
        @test any(q -> R.query_class(q) == R.PRINTED_NAMES, uses.queries)
        @test chosen(planned(pkg, PIRATE_SOURCE => ("struct Unrelated end" => "struct Unrelated end\nexport Unrelated"))) == String[]
        plan = planned(pkg, PIRATE_SOURCE => ("export S\n" => ""))
        @test chosen(plan) == ["uses"]
        # The change makes the test item fail.
        edit!(pkg, PIRATE_SOURCE, "export S\n" => "")
        @test !run_tests(pkg).ok
    end
end

@noskip @testitem "an include that was added runs its file, whose definitions are followed; one that is gone runs every test item" setup=[Package, Processes, Unfollowed] begin
    mktempdir() do dir
        pkg = two_items(dir, "f(x) = 1\ninclude(\"kept.jl\")", "PiratePkg.f(0) == 1")
        write(joinpath(pkg, "src", "kept.jl"), "const KEPT = 1\n")
        @test record!(pkg).ok
        # A new file of methods that no test item uses, and its `include`.
        added = joinpath(pkg, "src", "added.jl")
        write(added, "g(x) = 2\n")
        plan = planned(pkg, PIRATE_SOURCE => ("f(x) = 1" => "f(x) = 1\ninclude(\"added.jl\")"))
        rm(added)
        @test plan.scope != "all"
        @test chosen(plan) == String[]
        # The file stays, but the package no longer includes it.
        plan = planned(pkg, PIRATE_SOURCE => ("\ninclude(\"kept.jl\")" => ""))
        @test plan.scope == "all"
    end
end
