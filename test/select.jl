@testsnippet Decisions begin
    # A recording of one test item `i`, which used the method 1 and the call
    # signature 1, and passed; its code means `P.f`, which it finds through
    # `using P`, and `x` of its snippet.
    recorded(; passed=true, noskip=false, refs=["P.f"], implicit=["f"]) = R.RecordedItem("i", "t.jl", 1, noskip,
        R.Outcome(1, passed ? 0 : 1, 0, 0, 0.0), [1], [0], [0], [1], [:S], "@test f(x) == 1", String[], refs, implicit)
    trace_with(r) = R.Trace("", String[], R.Definition[], R.Binding[],
        [R.RecordedMethod("Tuple{typeof(P.f), P.T}", "d", "src/P.jl", 3, ["P.C"], "P", ["P.T", "P.f"], "f")], Int[], Int[],
        [R.RecordedSignature(R.FUNCTION, "typeof(P.f)", "Tuple{typeof(P.f), P.T}", ["P.T", "P.f"])], Dict(:S => "x = 1"),
        r === nothing ? R.RecordedItem[] : [r], Pair{String,Float64}[], (), String[], Pair{String,String}[])
    test_item(; noskip=false) = R.Item("i", "t.jl", 1, [:S], noskip, Expr(:block))
    code = R.item_code(Dict(:S => "x = 1"), [:S], "@test f(x) == 1")
    changes(; changed=Int[], reached=Int[], touched_methods=Int[], touched_signatures=Int[], types=Set{String}(),
        exported=String[]) =
        R.Changes(nothing, R.TypeChanges(), R.MethodChanges(Set(changed), Pair{String,Method}[]), Set(reached),
            R.Touched(Set(touched_methods), Set(touched_signatures), types), exported, R.AddedOrGone[], String[], false)
    why(c; r=recorded(), item=test_item(), code=code) = R.why_runs(trace_with(r), r, item, code, c)
end

@testitem "the first element that is not in another collection" setup=[Package] begin
    @test R.first_missing([1, 2, 3], [1, 3]) == 2
    @test R.first_missing([1, 2], [2, 1]) === nothing
    @test R.first_missing(Int[], [1]) === nothing
    @test R.changed_definition(["a", "b"], ["a", "b"]) === nothing
    @test R.changed_definition(["a"], ["a", "b"]) == "b"
    @test R.changed_definition(["a", "b"], ["a"]) == "b"
    @test R.changed_definition(["a", "b"], ["b", "a"]) == "their order"
    @test R.changed_definition(["a", "a"], ["a"]) == "their order"
end

@testitem "the definitions that every test item depends on" setup=[Package] begin
    ds = [R.Definition(R.OTHER_KIND, "src/a.jl", "", R.NO_NAME, "const C = 1"),
        R.Definition(R.TYPE_KIND, "src/a.jl", "", :T, "struct T end"),
        R.Definition(R.OTHER_KIND, "src/b.jl", "M", R.NO_NAME, "include(\"c.jl\")")]
    @test R.other_texts(ds) == ["src/a.jl: const C = 1", "src/b.jl: include(\"c.jl\")"]
end

@testitem "why a test item runs, in order" setup=[Package, Decisions] begin
    none = changes()
    @test why(none) == ""
    @test why(none; r=nothing) == "new test item"
    @test why(none; code="@test f(x) == 2") == "its code changed"
    # A snippet is part of the code.
    @test why(none; code=R.item_code(Dict(:S => "x = 2"), [:S], "@test f(x) == 1")) == "its code changed"
    @test why(none; r=recorded(passed=false)) == "failed in the recorded run"
    @test why(none; item=test_item(noskip=true)) == "@noskip"
    @test startswith(why(changes(changed=[1])), "uses a changed method: P.f(::P.T) (src/P.jl:3)")
    @test why(changes(changed=[2])) == ""       # a method that it did not use
    @test why(changes(reached=[1])) == "its calls may reach an added method"
    @test why(changes(touched_methods=[1])) == "uses a method that reads a changed type or constant: P.f(::P.T)"
    @test why(changes(touched_signatures=[1])) == "its calls involve a changed type"
    @test why(changes(types=Set(["P.f"]))) == "its code names a name that a changed type or constant reaches"
    @test why(changes(types=Set(["P.g"]))) == ""
    @test why(changes(exported=["f"])) == "its code names a name whose export changed"
    # `x` is a global of its snippet, which no export changes.
    @test why(changes(exported=["x"])) == ""
    # Code that could not be read means every name.
    unknown = recorded(refs=[R.UNKNOWN_REFS], implicit=String[])
    @test why(changes(types=Set(["P.g"])); r=unknown) == "its code names a name that a changed type or constant reaches"
    @test why(changes(exported=["x"]); r=unknown) == "its code names a name whose export changed"
    @test why(changes(); r=unknown) == ""
    # The first reason is given.
    @test why(changes(changed=[1], reached=[1]); r=recorded(passed=false)) == "failed in the recorded run"
    @test startswith(why(changes(changed=[1], touched_methods=[1])), "uses a changed method")
end

@testitem "a selection that runs everything says why for every test item" setup=[Package, Decisions] begin
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Expr(:block)) for n in ("a", "b")]
    # Directly, and for a change that the selection does not follow, also
    # where nothing else changed.
    for s in (R.select_all(items, "because"), R.select(trace_with(recorded()), R.unfollowed("because"), items))
        @test s.scope === :all && s.reason == "because"
        @test all(d -> d.run && d.why == "because", values(s.decisions))
        @test sort!(collect(keys(s.decisions))) == ["a", "b"]
    end
    u = R.unfollowed("because")
    @test u.reason == "because" && isempty(u.methods.changed) && isempty(u.methods.added) && isempty(u.reached)
    @test isempty(u.types) && isempty(u.exported) && isempty(u.touched.names)
    # Without a reason, the same test items are decided one by one.
    @test R.select(trace_with(nothing), changes(), items).scope === :some
end

@testitem "the report of a selection" setup=[Package] begin
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Expr(:block)) for n in ("a\tb", "c")]
    s = R.Selection(:some, "", Dict("a\tb" => R.Decision(true, "its code changed"), "c" => R.Decision(false, "")))
    mktempdir() do dir
        path = R.write_report(joinpath(dir, "report.tsv"), s, items, 0.5)
        lines = [split(l, '\t') for l in eachline(path)]
        @test lines[1][1:3] == [R.REPORT_SCOPE, "some", ""]
        @test [(R.unfield(l[2]), l[3], R.unfield(l[4])) for l in lines[2:end]] ==
              [("a\tb", R.REPORT_RUN, "its code changed"), ("c", R.REPORT_SKIP, "")]
    end
end

@testitem "no method of the package takes a call of a function of the code of the tests" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    reader = R.TypeReader(R.Names(t))
    m = which(R.read_trace, (String,))
    key = R.method_key(R.Names(t), m)
    for callee in ("Main.anonymous.var\"#1#2\"", "Main.var\"@testitem a\".var\"#3#4\"", "typeof(Main.helper)")
        call = R.RecordedSignature(R.FUNCTION, callee, "Tuple{$callee, Core.String}")
        @test !R.may_reach(reader, m, key, call)
    end
    own = R.RecordedSignature(R.FUNCTION, "typeof(RegressionTestSelector.read_trace)",
        "Tuple{typeof(RegressionTestSelector.read_trace), Core.String}")
    @test R.may_reach(reader, m, key, own)
    # A callee that cannot be read does not exist here: a function of the
    # package is not it.  A method of an abstract callee may be its method,
    # and the arguments decide.
    closure = "Main.anonymous.var\"#1#2\""
    closure_call(arguments) = R.RecordedSignature(R.OTHER_CALLEE, closure, "Tuple{$closure, $arguments}")
    @test !R.may_reach(reader, m, key, closure_call("Core.String"))
    holder = Module(:Holder)
    Core.eval(holder, :(abstract type Callable end))
    Core.eval(holder, :(struct Concrete <: Callable end))
    Core.eval(holder, :((c::Callable)(x::String) = 1))
    callable = Base.invokelatest(() -> which(getglobal(holder, :Concrete)(), (String,)))
    for (arguments, reaches) in (("Core.Module, Core.Float64", false), ("Core.String", true))
        @test R.may_reach(reader, callable, "callable", closure_call(arguments)) == reaches
    end
end

@testitem "a recorded method of an extension is known by its file, else by the names in its signature" setup=[Package] begin
    method(key, file, signature_names) = R.RecordedMethod(key, "digest", file, 1, String[], "", signature_names, "f")
    names = ["PkgMakieExt", "PkgRandomExt"]
    @test R.extension_of(method("PkgMakieExt.f(::Int)", "/p/ext/PkgMakieExt.jl", ["PkgMakieExt.f"]), names) == "PkgMakieExt"
    # A macro of another package wrote it there, with the file of that package.
    @test R.extension_of(method("kwcall(::NamedTuple, ::typeof(PkgMakieExt.plot), ::Vararg{Any})", "/d/Makie/src/recipes.jl",
        ["PkgMakieExt.plot"]), names) == "PkgMakieExt"
    # A type of another package whose name ends as the extension's is none of it.
    @test R.extension_of(method("f(::OtherPkgMakieExt.T)", "/p/src/Pkg.jl", ["Pkg.f"]), names) === nothing
    # Or by its module: a method whose signature names functions of others alone.
    scalar_rule = R.RecordedMethod("ChainRulesCore.derivatives_given_output(::Any, ::typeof(Pkg.f), ::Number)", "digest",
        "/d/ChainRulesCore/src/rule_definition_tools.jl", 1, String[], "PkgRandomExt", ["Pkg.f"], "derivatives_given_output")
    @test R.extension_of(scalar_rule, names) == "PkgRandomExt"
end

@testitem "a method of a function or type of the package is known from its signature" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    @test R.own_callee(t, Tuple{typeof(R.read_trace), String})
    @test R.own_callee(t, Tuple{Type{R.Item}, String})                 # a constructor
    @test R.own_callee(t, Tuple{R.Decision, Int})                      # a value that is called
    @test !R.own_callee(t, Tuple{typeof(sum), Vector{R.Item}})         # a function of Base
    @test !R.own_callee(t, Tuple{typeof(Core.kwcall), NamedTuple, typeof(R.read_trace)})
    @test !R.own_callee(t, Tuple{Type{Vector{R.Item}}, Int})
end

@testitem "a changed type touches the methods and calls whose signatures name it" setup=[Package, Decisions] begin
    trace = trace_with(recorded())
    touched = R.touched(trace, R.TypeChanges(["P.T"], Set(["P.T"]), nothing))
    @test touched.methods == Set([1]) && touched.signatures == Set([1]) && touched.names == Set(["P.T"])
    # The method reads the constant `P.C`; no signature names it.
    touched = R.touched(trace, R.TypeChanges(String[], Set(["P.C"]), nothing))
    @test touched.methods == Set([1]) && isempty(touched.signatures)
    # A name that only ends as a recorded one is another.
    touched = R.touched(trace, R.TypeChanges(["Q.P.T"], Set(["Q.P.T"]), nothing))
    @test isempty(touched.methods) && isempty(touched.signatures)
    @test R.touched(trace, R.TypeChanges()).names == Set{String}()
end
