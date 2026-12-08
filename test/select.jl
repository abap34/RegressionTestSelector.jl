@testsnippet Decisions begin
    # A recording of one test item `i`, which used the method 1 and the call
    # signature 1, and for whose code inference made the lookup 1, after the
    # snippet S, and passed; its code means `P.f`, which it finds through
    # `using P`, and `x` of its snippet.
    test_item(; noskip=false, body=:(@test f(x) == 1)) = R.Item("i", "t.jl", 1, [:S], noskip, Expr(:block, body))
    # What the code of the test item means: `P.f`, found through `using P`.
    const MEANS_F = R.CodeNames([Q(:P, :f)], [:f], [(:P,)], R.Query[])
    recorded(; passed=true, noskip=false, names=MEANS_F) = R.RecordedItem("i", "t.jl", 1, noskip,
        R.Outcome(1, passed ? 0 : 1, 0, 0, 0.0), [1], [0], [0], [1], [:S], R.located_text(test_item().code), names)
    function trace_with(r)
        items = r === nothing ? R.RecordedItem[] : [r]
        return R.Trace(; methods=[R.RecordedMethod(:(Tuple{typeof(P.f), P.T}), "d", "src/P.jl", 3, (:P,), [Q(:P, :T), Q(:P, :f)])],
            signatures=[R.RecordedSignature(R.FUNCTION, :(typeof(P.f)), :(Tuple{typeof(P.f), P.T}), [Q(:P, :T), Q(:P, :f)])],
            snippets=Dict(:S => "x = 1"), items,
            records=(R.Definitions() => R.DefinitionsRecord(R.Definition[], Union{Nothing,Vector{R.QualifiedName}}[[Q(:P, :C)]]),
                R.Dispatch() => R.DispatchRecord(
                    [R.RecordedSignature(R.FUNCTION, :(typeof(Base.ndims)), :(Tuple{typeof(Base.ndims), AbstractVector{Int64}}))],
                    [[1] for _ in items], Int[], [:(typeof(Base.ndims))])))
    end
    const T = R.Target(RegressionTestSelector)
    const NAMES = R.Names(T)
    # What the handlers of the core and the definitions and exports found.
    dispatch(; changed=Int[], reached=Int[], matched=Int[]) = R.Dispatch() => R.DispatchChanges(
        R.MethodChanges(Set(changed), Pair{Expr,Method}[]), Dict{Expr,Vector{Method}}(), Set{Int}(), Set(reached),
        Set(matched), R.TypeReader(NAMES), NAMES)
    definitions(; touched_methods=Int[], touched_signatures=Int[], types=Set{R.QualifiedName}()) = R.Definitions() =>
        R.DefinitionChanges(R.TypeChanges(), Set{R.QualifiedName}(), R.Touched(Set(touched_methods), Set(touched_signatures), types))
    # The names `names` whose export changed, which `using` brings in
    # differently from the modules `through` (`P`, unless said).
    exports(names; through=[Q(:P, name) for name in names]) = R.Exports() => R.ExportChanges(names, through, false)
    # Why the test item `item`, declared now with `snippets`, runs, given its
    # recording `r` (nothing: none) and what the handlers in `found` found.
    function why(found...; r=recorded(), item=test_item(), snippets=Dict(:S => "x = 1"), trace=trace_with(r))
        ctx = R.Comparison(trace, T, [item], snippets, R.Definition[], NAMES, Any[])
        c = R.Changes(R.ItemState() => R.change(R.ItemState(), ctx), found...)
        return R.select(trace, c, [item]).decisions[item.name].why
    end
    # The handler that gave the reason of the test item, as `why`.
    function by(found...; r=recorded(), item=test_item(), snippets=Dict(:S => "x = 1"), trace=trace_with(r))
        ctx = R.Comparison(trace, T, [item], snippets, R.Definition[], NAMES, Any[])
        c = R.Changes(R.ItemState() => R.change(R.ItemState(), ctx), found...)
        return R.select(trace, c, [item]).decisions[item.name].by
    end
end

@testitem "the definitions that every test item depends on" setup=[Package] begin
    ds = [R.Definition(R.OTHER_KIND, "src/a.jl", (), R.NO_NAME, "const C = 1"),
        R.Definition(R.TYPE_KIND, "src/a.jl", (), :T, "struct T end"),
        R.Definition(R.OTHER_KIND, "src/b.jl", (:M,), R.NO_NAME, "include(\"c.jl\")")]
    @test R.other_keys(ds) == [("src/a.jl", "const C = 1"), ("src/b.jl", "include(\"c.jl\")")]
end

@testitem "why a test item runs, in order" setup=[Package, Decisions] begin
    @test why() == ""
    @test why(; r=nothing) == "new test item"
    @test why(; item=test_item(body=:(@test f(x) == 2))) == "its code changed"
    # A snippet is part of the code.
    @test why(; snippets=Dict(:S => "x = 2")) == "its code changed"
    @test why(; r=recorded(passed=false)) == "failed in the recorded run"
    @test why(; item=test_item(noskip=true)) == "@noskip"
    @test startswith(why(dispatch(changed=[1])), "uses a changed method: P.f(::P.T) (src/P.jl:3)")
    @test why(dispatch(changed=[2])) == ""       # a method that it did not use
    @test why(dispatch(reached=[1])) == "its calls may reach an added method"
    @test why(dispatch(matched=[1])) == "inference of its code made a lookup that an added method may match"
    @test why(dispatch(matched=[2])) == ""      # a lookup that it did not make
    @test why(definitions(touched_methods=[1])) == "uses a method that reads a changed type or constant: P.f(::P.T)"
    @test why(definitions(touched_signatures=[1])) == "its calls involve a changed type"
    @test why(definitions(types=Set([Q(:P, :f)]))) == "its code names a name that a changed type or constant reaches"
    @test why(definitions(types=Set([Q(:P, :g)]))) == ""
    @test why(exports([:f])) == "its code finds P.f through `using`, whose export changed"
    # `x` is a global of its snippet, which no export changes.
    @test why(exports([:x])) == ""
    # An export of a module that its module does not use, and a name made
    # only `public`, change nothing that it finds.
    @test why(exports([:f]; through=[Q(:P, :Inner, :f)])) == ""
    @test why(exports([:f]; through=R.QualifiedName[])) == ""
    # Code that could not be read means every name.
    unknown = trace_with(recorded(names=R.unknown_names(R.ModulePath[(:P,)])))
    @test why(definitions(types=Set([Q(:P, :g)])); trace=unknown) == "its code names a name that a changed type or constant reaches"
    @test why(exports([:x]); trace=unknown) == "its code could not be read, and the export of a module that it uses changed: P.x"
    @test why(exports([:x]; through=[Q(:Other, :x)]); trace=unknown) == ""
    @test why(; trace=unknown) == ""
    # The first reason is given, in the order of the handlers.
    @test why(dispatch(changed=[1], reached=[1]); r=recorded(passed=false)) == "failed in the recorded run"
    @test startswith(why(dispatch(changed=[1]), definitions(touched_methods=[1])), "uses a changed method")
    # The handler that gave the reason comes with it; a new test item has none.
    @test by() === nothing
    @test by(; r=nothing) === nothing
    @test by(; item=test_item(noskip=true)) == R.ItemState()
    @test by(dispatch(changed=[1])) == R.Dispatch()
    @test by(definitions(touched_signatures=[1])) == R.Definitions()
    @test by(exports([:f])) == R.Exports()
    @test by(dispatch(changed=[1]), definitions(touched_methods=[1])) == R.Dispatch()
end

@testitem "a selection that runs everything says why for every test item" setup=[Package, Decisions] begin
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Expr(:block)) for n in ("a", "b")]
    # Directly, and for a change that the selection does not follow, also
    # where nothing else changed.
    for s in (R.select_all(items, "because", R.Piracy()), R.select(trace_with(recorded()), R.RunAll("because", R.Piracy()), items))
        @test s.scope === R.SCOPE_ALL && s.reason == "because" && s.by == R.Piracy()
        @test all(d -> d.run && d.why == "because" && d.by == R.Piracy(), values(s.decisions))
        @test sort!(collect(keys(s.decisions))) == ["a", "b"]
    end
    # Without a reason, the same test items are decided one by one: new ones.
    @test R.select(trace_with(nothing), R.Changes(), items).scope === R.SCOPE_SOME
end

@testitem "the report of a selection" setup=[Package] begin
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Expr(:block)) for n in ("a\tb", "c")]
    s = R.Selection(R.SCOPE_SOME, "", Dict("a\tb" => R.Decision(true, "its code changed", R.ItemState()),
        "c" => R.Decision(false, "")))
    mktempdir() do dir
        path = R.write_report(joinpath(dir, "report.tsv"), s, items, 0.5)
        lines = [split(l, '\t') for l in eachline(path)]
        @test lines[1][1:3] == [R.REPORT_SCOPE, "some", ""]
        @test [(R.unfield(l[2]), l[3], R.unfield(l[4]), l[5]) for l in lines[2:end]] ==
              [("a\tb", R.REPORT_RUN, "its code changed", "ItemState"), ("c", R.REPORT_SKIP, "", "")]
        r = R.read_report(path)
        @test (r.scope, r.reason, r.seconds, r.by) == (R.SCOPE_SOME, "", 0.5, nothing)
        @test [(name, d.run, d.why, d.by) for (name, d) in r.decisions] ==
              [("a\tb", true, "its code changed", R.ItemState()), ("c", false, "", nothing)]
        every = R.select_all(items, "another Julia", R.Environment())
        r = R.read_report(R.write_report(joinpath(dir, "all.tsv"), every, items, 0.5))
        @test (r.scope, r.reason, r.by) == (R.SCOPE_ALL, "another Julia", R.Environment())
        @test all(((_, d),) -> d.run && d.by == R.Environment(), r.decisions)
        @test R.read_report(joinpath(dir, "none.tsv")) === nothing
    end
end

@testitem "no method of the package takes a call of a function of the code of the tests" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    names = R.Names(t)
    reader = R.TypeReader(names)
    m = which(R.read_trace, (String,))
    key = R.method_key(names, m)
    # Whether a callee is of the code of the tests is known when it is recorded.
    @test R.test_callee(typeof(x -> x))
    @test R.test_callee(Type{Val{x -> x}}) == false && R.test_callee(Type{typeof(x -> x)})
    @test !R.test_callee(typeof(R.read_trace)) && !R.test_callee(Type{R.Item}) && !R.test_callee(Function)
    # A call of a callee of the code of the tests, which does not exist here.
    test_call(kind, callee, arguments...) =
        R.RecordedSignature(kind, callee, Expr(:curly, :Tuple, callee, arguments...), "", R.QualifiedName[], true)
    for callee in (:(Main.anonymous.var"#1#2"), :(Main.var"@testitem a".var"#3#4"), :(Main.var"#helper"))
        @test !R.may_reach(reader, m, key, test_call(R.FUNCTION, callee, :(Core.String)))
    end
    own = R.RecordedSignature(names, Tuple{typeof(R.read_trace), String})
    @test !own.test_callee && R.may_reach(reader, m, key, own)
    # A callee that cannot be read but is not of the tests (a function that
    # is gone) may be anything.
    gone = R.RecordedSignature(R.FUNCTION, :(RegressionTestSelector.var"#gone"),
        :(Tuple{RegressionTestSelector.var"#gone", Core.String}))
    @test R.may_reach(reader, m, key, gone)
    # A callee of the tests is not a function of the package.  A method of an
    # abstract callee may be its method, and the arguments decide.
    closure = :(Main.anonymous.var"#1#2")
    @test !R.may_reach(reader, m, key, test_call(R.OTHER_CALLEE, closure, :(Core.String)))
    holder = Module(:Holder)
    Core.eval(holder, :(abstract type Callable end))
    Core.eval(holder, :(struct Concrete <: Callable end))
    Core.eval(holder, :((c::Callable)(x::String) = 1))
    callable = Base.invokelatest(() -> which(getglobal(holder, :Concrete)(), (String,)))
    callable_key = R.method_key(names, callable)
    for (arguments, reaches) in (((:(Core.Module), :(Core.Float64)), false), ((:(Core.String),), true))
        @test R.may_reach(reader, callable, callable_key, test_call(R.OTHER_CALLEE, closure, arguments...)) == reaches
    end
end

@testitem "a recorded method of an extension is known by its file, else by the names in its signature" setup=[Package] begin
    method(key, file, signature_names) = R.RecordedMethod(key, "digest", file, 1, (), signature_names)
    names = ["PkgMakieExt", "PkgRandomExt"]
    @test R.extension_of(method(:(Tuple{typeof(PkgMakieExt.f), Int}), "/p/ext/PkgMakieExt.jl", [Q(:PkgMakieExt, :f)]), names) == "PkgMakieExt"
    @test R.extension_of(method(:(Tuple{typeof(PkgMakieExt.f), Int}), "/p/ext/PkgMakieExt/a.jl", R.QualifiedName[]), names) == "PkgMakieExt"
    # A file of the package, as the definitions name it.
    @test R.extension_of("ext/PkgRandomExt.jl", names) == "PkgRandomExt"
    @test R.extension_of("ext/PkgRandomExt.txt", names) === nothing
    @test R.extension_of("src/PkgRandomExt.jl", names) === nothing
    # A macro of another package wrote it there, with the file of that package.
    @test R.extension_of(method(:(Tuple{typeof(Core.kwcall), NamedTuple, typeof(PkgMakieExt.plot), Vararg{Any}}), "/d/Makie/src/recipes.jl",
        [Q(:PkgMakieExt, :plot)]), names) == "PkgMakieExt"
    # A type of another package whose name ends as the extension's is none of it.
    @test R.extension_of(method(:(Tuple{typeof(Pkg.f), OtherPkgMakieExt.T}), "/p/src/Pkg.jl", [Q(:Pkg, :f)]), names) === nothing
    # Or by its module: a method whose signature names functions of others alone.
    scalar_rule = R.RecordedMethod(:(Tuple{typeof(ChainRulesCore.derivatives_given_output), Any, typeof(Pkg.f), Number}), "digest",
        "/d/ChainRulesCore/src/rule_definition_tools.jl", 1, (:PkgRandomExt,), [Q(:Pkg, :f)])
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
    touched = R.touched(trace, Set([Q(:P, :T)]))
    @test touched.methods == Set([1]) && touched.signatures == Set([1]) && touched.names == Set([Q(:P, :T)])
    # The method reads the constant `P.C`; no signature names it.
    touched = R.touched(trace, Set([Q(:P, :C)]))
    @test touched.methods == Set([1]) && isempty(touched.signatures)
    # A name that only ends as a recorded one is another.
    touched = R.touched(trace, Set([Q(:Q, :P, :T)]))
    @test isempty(touched.methods) && isempty(touched.signatures)
    @test R.touched(trace, Set{R.QualifiedName}()).names == Set{R.QualifiedName}()
end
