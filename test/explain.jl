@testsnippet Explained begin
    # A recording of a package P under /p, by Julia 1.15: the test item "a"
    # reached the method f(::P.T) and called it, and its code means P.T and
    # P.f, and finds f and x through `using`; "b" reached g().
    items = [R.Item("a", "/p/test/runtests.jl", 2, Symbol[], false, :(@test f(x) == 1)),
        R.Item("b", "/p/test/runtests.jl", 5, Symbol[], false, :(@test g() == 1))]
    # Each of its methods reached from its run, unless `parents` and `through` say otherwise.
    recorded_item(item, outcome, methods, signatures; parents=zeros(Int, length(methods)), through=parents .* 0,
                  names=R.CodeNames()) =
        R.RecordedItem(item.name, item.file, item.line, false, outcome, methods, parents, through, signatures,
            item.setup, R.located_text(item.code), names)
    julia(version) = R.Environment() => R.EnvironmentRecord(version, R.Dependency[])
    const TRACE = R.Trace(; methods=[R.RecordedMethod(:(Tuple{typeof(P.f), P.T}), "d1", "/p/src/P.jl", 3),
            R.RecordedMethod(:(Tuple{typeof(P.g)}), "d2", "/p/src/P.jl", 4)],
        signatures=[R.RecordedSignature(R.FUNCTION, :(typeof(P.f)), :(Tuple{typeof(P.f), P.T}))],
        items=[recorded_item(items[1], R.Outcome(2, 0, 0, 0, 0.5), [1], [1];
                names=R.CodeNames([Q(:P, :T), Q(:P, :f)], [:f, :x], [(:P,)], R.Query[])),
            recorded_item(items[2], R.Outcome(1, 0, 0, 0, 0.25), [2], Int[])],
        records=(julia("1.15"),
            R.Definitions() => R.DefinitionsRecord(R.Definition[],
                Union{Nothing,Vector{R.QualifiedName}}[R.QualifiedName[], R.QualifiedName[]])))
    const T = R.Target(RegressionTestSelector)
    const NAMES = R.Names(T)
    # What `Dispatch` finds when the recorded methods `changed` changed; P is
    # not loaded here, so they are gone.
    dispatch(changed) = R.Dispatch() => R.DispatchChanges(R.MethodChanges(Set(changed), Pair{Expr,Method}[]),
        Dict{Expr,Vector{Method}}(), Set{Int}(), Set{Int}(), Set{Int}(), R.TypeReader(NAMES), NAMES)
    const CHANGED = R.Changes(dispatch([1]))
    lines_of(f, args...) = split(sprint(f, args...), '\n')
    # A test item "t" whose run reached f, whose code leads to g, and to h
    # past three nodes of other modules; it called f, and `sum` with g.
    const TREE = R.Trace(; methods=[R.RecordedMethod(:(Tuple{typeof(P.f), P.T}), "d1", "/p/src/P.jl", 3),
            R.RecordedMethod(:(Tuple{typeof(P.g)}), "d2", "/p/src/P.jl", 4),
            R.RecordedMethod(:(Tuple{typeof(P.h), Core.Any}), "d3", "/p/src/P.jl", 5)],
        signatures=[R.RecordedSignature(R.FUNCTION, :(typeof(P.f)), :(Tuple{typeof(P.f), P.T})),
            R.RecordedSignature(R.FUNCTION, :(typeof(Base.sum)), :(Tuple{typeof(Base.sum), typeof(P.g), Core.Array{P.T, 1}}))],
        items=[recorded_item(R.Item("t", "/p/test/runtests.jl", 8, Symbol[], false, :(@test f(x) == 1)),
            R.Outcome(1, 0, 0, 0, 0.5), [1, 2, 3], [1, 2]; parents=[0, 1, 1], through=[0, 0, 3])],
        records=(julia("1.15"),))
end

@testitem "a signature written as a call" setup=[Package] begin
    @test R.call_text("Tuple{typeof(Shapes.area), Shapes.Circle}") == "Shapes.area(::Shapes.Circle)"
    @test R.call_text("Tuple{typeof(Base.getproperty), Shapes.Square, Core.Symbol}") ==
          "Base.getproperty(::Shapes.Square, ::Symbol)"
    @test R.call_text("Tuple{typeof(P.g)}") == "P.g()"
    # A constructor, as a method (`TypeEq`), as a call of the dispatch cache
    # (`Core.TypeEgal`) and as `Type`.
    @test R.call_text("Tuple{TypeEq{Shapes.Circle}, Core.Float64}") == "Shapes.Circle(::Float64)"
    @test R.call_text("Tuple{Core.TypeEgal{Shapes.Circle}, Core.Float64}") == "Shapes.Circle(::Float64)"
    @test R.call_text("Tuple{Type{Shapes.Circle}, Core.Any}") == "Shapes.Circle(::Any)"
    # A callable object.
    @test R.call_text("Tuple{Shapes.Poly, Core.Int64}") == "(::Shapes.Poly)(::Int64)"
    @test R.call_text("Tuple{typeof(P.f), Type{T}, Core.Any} where T<:Core.Real") ==
          "P.f(::Type{T}, ::Any) where T <: Real"
    @test R.call_text("Tuple{typeof(P.f), Core.Array{T, 1}} where T") == "P.f(::Array{T, 1}) where T"
    # A closure of a test item.
    @test R.call_text("Tuple{typeof(Main.var\"@testitem a\".var\"#1#2\"), Core.Int64}") ==
          "Main.var\"@testitem a\".var\"#1#2\"(::Int64)"
    # Not a tuple type with a callee, or not code: the text itself.
    @test R.call_text("Shapes.Circle") == "Shapes.Circle"
    @test R.call_text("Tuple") == "Tuple"
    @test R.call_text("Tuple{}") == "Tuple{}"
    @test R.call_text("Tuple{") == "Tuple{"
    # What it calls.
    @test R.SignatureCall("Tuple{typeof(Shapes.area), Shapes.Circle}").callee == :(Shapes.area)
    @test R.SignatureCall("Tuple{TypeEq{Shapes.Circle}, Core.Float64}").callee == :(Shapes.Circle)
    @test R.SignatureCall("Tuple{Core.TypeEgal{Shapes.Circle}, Core.Float64}").callee == :(Shapes.Circle)
    @test R.SignatureCall("Tuple{typeof(P.f), Type{T}} where T").callee == :(P.f)
    @test R.SignatureCall("Tuple{Shapes.Poly, Core.Int64}").callee == :(::Shapes.Poly)
    @test R.SignatureCall("Tuple{").callee === nothing
    @test R.SignatureCall("Shapes.Circle").callee === nothing
    # A method, and a recorded method or call, from how it is shown (`shown_type`).
    @test R.call_text(which(R.read_trace, (String,))) == "RegressionTestSelector.read_trace(::AbstractString)"
    names = R.Names(R.Target(RegressionTestSelector))
    @test R.call_text(R.RecordedSignature(names, Tuple{Type{R.Item}, String})) == "RegressionTestSelector.Item(::String)"
end

@testitem "paths are written relative to the directory of every recorded file" setup=[Package, Explained] begin
    @test R.common_directory(["/p/src/P.jl", "/p/test/runtests.jl", "/p/src/a/A.jl"]) == "/p"
    @test R.common_directory(["/p/src/P.jl"]) == "/p/src"
    @test R.common_directory(["/p/P.jl", "/q/Q.jl"]) == "/"
    # Paths that are not absolute say nothing.
    @test R.common_directory(["none", "/p/src/P.jl", "t.jl"]) == "/p/src"
    @test R.common_directory(["none"]) == ""
    @test R.common_directory(String[]) == ""
    layout = R.Layout(TRACE)
    @test layout.root == "/p"
    @test layout.methods == ["P.f(::P.T)", "P.g()"] && layout.signatures == ["P.f(::P.T)"]
    @test layout.own_calls == [true]
    # The widest method, after the mark of a root.
    @test layout.width == length("P.f(::P.T)")
    @test R.location_text(layout, R.Location(("/p/src/P.jl", 3))) == "src/P.jl:3"
    @test R.location_text(layout, R.Location(("/q/src/Q.jl", 1))) == "/q/src/Q.jl:1"
    # A directory whose name only begins as the root's is not under it.
    @test R.location_text(layout, R.Location(("/pq/src/Q.jl", 1))) == "/pq/src/Q.jl:1"
end

@testitem "the outcome of a test item in words" setup=[Package] begin
    @test R.outcome_text(R.Outcome(2, 0, 0, 0, 0.5)) == "2 passed in 0.5 s"
    @test R.outcome_text(R.Outcome(1, 2, 3, 4, 0.12345)) == "1 passed, 2 failed, 3 errored, 4 broken in 0.12 s"
    @test R.outcome_text(R.Outcome(0, 0, 0, 0, 0.0)) == "no tests in 0.0 s"
end

@testitem "a recording shows what each test item used" setup=[Package, Explained] begin
    lines = lines_of(show, MIME"text/plain"(), TRACE)
    @test lines[1] == "A recording of 2 test items, by Julia 1.15  ✓ 2 passed"
    @test lines[2] == "  ✓ a  test/runtests.jl:2  2 passed in 0.5 s"
    @test occursin(r"^    methods     P\.f\(::P\.T\)\s+src/P\.jl:3$", lines[3])
    @test occursin(r"^    calls\s+P\.f\(::P\.T\)$", lines[4])
    @test lines[5] == "  ✓ b  test/runtests.jl:5  1 passed in 0.25 s"
    @test occursin(r"^    methods     P\.g\(\)\s+src/P\.jl:4$", lines[6])
    # A test item that made no call that involves the package.
    @test occursin(r"^    calls\s+none$", lines[7])
    # Nothing is marked.
    @test !any(l -> occursin(R.MARK, l), lines)
    # A test item that failed or errored, and the count of them.
    failing = R.Trace(; methods=TRACE.methods, signatures=TRACE.signatures,
        items=[TRACE.items[1], recorded_item(items[2], R.Outcome(1, 1, 0, 0, 0.25), [2], Int[]),
            recorded_item(R.Item("c", "/p/test/runtests.jl", 9, Symbol[], false, :(@test h())), R.Outcome(0, 0, 1, 0, 0.125),
                Int[], Int[])],
        records=(julia("1.15"),))
    lines = lines_of(show, MIME"text/plain"(), failing)
    @test lines[1] == "A recording of 3 test items, by Julia 1.15  ✓ 1 passed  ✗ 2 failed"
    @test lines[5] == "  ✗ b  test/runtests.jl:5  1 passed, 1 failed in 0.25 s"
    @test lines[8] == "  ✗ c  test/runtests.jl:9  1 errored in 0.12 s"
    # With colors: the marks are green and red.
    colored = sprint(show, MIME"text/plain"(), failing; context=:color => true)
    @test occursin("\e[32m\e[1m✓", colored) && occursin("\e[31m\e[1m✗", colored)
end

@testitem "the methods of a test item are a tree over the edges" setup=[Package, Explained] begin
    tree = R.MethodTree(TREE.items[1])
    @test R.children(tree, 0) == [1] && R.children(tree, 1) == [2, 3] && R.children(tree, 2) == Int[]
    @test tree.through == Dict(1 => 0, 2 => 0, 3 => 3)
    # A parent that the test item did not use counts as none.
    lost = R.RecordedItem("l", "t.jl", 1, false, R.Outcome(1, 0, 0, 0, 0.0), [2], [7], [0], Int[], Symbol[], "")
    @test R.children(R.MethodTree(lost), 0) == [2]
    layout = R.Layout(TREE)
    @test layout.width == length("├─ ") + length("P.h(::Any)")
    @test layout.own_calls == [true, false]
    lines = lines_of(show, MIME"text/plain"(), TREE)
    @test occursin(r"^    methods     P\.f\(::P\.T\)\s+src/P\.jl:3$", lines[3])
    @test occursin(r"^                ├─ P\.g\(\)\s+src/P\.jl:4$", lines[4])
    @test occursin(r"^                └┄ P\.h\(::Any\)\s+src/P\.jl:5  past 3 nodes of other modules$", lines[5])
    # The call of a function of another module is counted, not written.
    @test occursin(r"^    calls\s+P\.f\(::P\.T\)$", lines[6])
    @test occursin(r"^\s+1 call of functions of other modules$", lines[7])
    @test R.past_other_modules(1) == "past 1 node of other modules"
end

@testitem "an explanation marks the way from the run to what a change reaches" setup=[Package, Explained] begin
    t = R.Target(RegressionTestSelector)
    item = R.Item("t", "/p/test/runtests.jl", 8, Symbol[], false, :(@test f(x) == 1))
    # h is gone; a call of `sum` names a changed type.
    changes = R.Changes(dispatch([3]),
        R.Definitions() => R.DefinitionChanges(R.TypeChanges(), Set{R.QualifiedName}(),
            R.Touched(Set{Int}(), Set([2]), Set{R.QualifiedName}())))
    notes = R.Notes(TREE, changes)
    hot = Set{Int}()
    R.leading_to_changes!(hot, R.MethodTree(TREE.items[1]), notes)
    @test 1 in hot && 3 in hot && !(2 in hot)
    lines = lines_of(R.explain, TREE, [item], changes, R.select(TREE, changes, [item]))
    # What changed: the method, and the call of a function of another module, counted.
    @test occursin(r"^    methods   ▸ P\.h\(::Any\)\s+src/P\.jl:5  gone$", lines[2])
    @test occursin(r"^    calls     ▸ 1 call of functions of other modules\s+names a changed type$", lines[3])
    @test occursin(r"^    methods     P\.f\(::P\.T\)\s+src/P\.jl:3$", lines[8])
    @test occursin(r"^                ├─ P\.g\(\)\s+src/P\.jl:4$", lines[9])
    @test occursin(r"^              ▸ └┄ P\.h\(::Any\)\s+src/P\.jl:5  past 3 nodes of other modules  gone$", lines[10])
    @test occursin(r"^    calls\s+P\.f\(::P\.T\)$", lines[11])
    @test occursin(r"^              ▸ 1 call of functions of other modules\s+names a changed type \(1\)$", lines[12])
    @test R.counted_notes(Dict(1 => ["a", "b"], 2 => ["a"]), [1, 2, 3]) == "a (2); b (1)"
end

@testitem "an explanation marks what a change reaches" setup=[Package, Explained] begin
    t = R.Target(RegressionTestSelector)
    s = R.select(TRACE, CHANGED, items)
    lines = lines_of(R.explain, TRACE, items, CHANGED, s)
    @test lines[1] == "What changed since the recording"
    @test occursin(r"^    methods   ▸ P\.f\(::P\.T\)\s+src/P\.jl:3  gone$", lines[2])
    @test lines[3] == "1 of 2 test items run; the 1 skipped took 0.25 s in the recorded run"
    @test lines[4] == "  run   a  test/runtests.jl:2"
    # The path of the method is relative to the package, which is not under /p here.
    @test occursin(r"^    why\s+uses a changed method: P\.f\(::P\.T\) \(/p/src/P\.jl:3\)$", lines[5])
    @test lines[6] == "    recorded    ✓ 2 passed in 0.5 s"
    @test occursin(r"^    methods   ▸ P\.f\(::P\.T\)\s+src/P\.jl:3  gone$", lines[7])
    # The call is not marked: no added method may take it over.
    @test occursin(r"^    calls\s+P\.f\(::P\.T\)$", lines[8])
    @test lines[9] == "  skip  b  test/runtests.jl:5"
    @test occursin(r"^    why not\s+nothing that it used changed$", lines[10])
    # The marks of the change and of the method.
    @test count(l -> occursin(R.MARK, l), lines) == 2
end

@testitem "a changed method is gone, or its code changed, or its code cannot be compared" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    names = R.Names(t)
    m = only(methods(R.outcome_text))
    recorded(digest) = R.RecordedMethod(R.method_key(names, m), digest, "src/io/explain.jl", 1)
    @test R.method_digest(names, m) != R.UNKNOWN_DIGEST
    @test R.change_note(recorded("0"), [m], names) == "its code changed"
    @test R.change_note(recorded("0"), Method[], names) == "gone"
    # A digest that is not known counts as changed, without saying that the code changed.
    @test R.change_note(recorded(R.UNKNOWN_DIGEST), [m], names) == "its code cannot be compared"
end

@testitem "an explanation of a change that runs every test item says why" setup=[Package, Explained] begin
    t = R.Target(RegressionTestSelector)
    reason = "a definition that is not a method changed: src/P.jl: const C = 2"
    changes = R.RunAll(reason)
    lines = lines_of(R.explain, TRACE, items, changes, R.select(TRACE, changes, items))
    @test lines[1] == "What changed since the recording"
    @test occursin(Regex("^    reason    ▸ \\Q$reason\\E  not followed\$"), lines[2])
    @test lines[3] == "Every one of the 2 test items runs"
    @test lines[4:5] == ["  run   a  test/runtests.jl:2", "  run   b  test/runtests.jl:5"]
end

@testitem "an explanation says what changed in the code of a test item" setup=[Package, Explained] begin
    item(; setup=Symbol[], code=:(@test f(x) == 1)) = R.Item("a", "/p/test/runtests.jl", 2, setup, false, code)
    # The rows of the first recorded test item, declared now as `i` with
    # `snippets`, given what the handlers in `found` found.
    function rows(i; snippets=Dict{Symbol,String}(), found=(), trace=TRACE)
        ctx = R.Comparison(trace, T, [i], snippets, R.Definition[], NAMES, Any[])
        c = R.Changes(R.ItemState() => R.change(R.ItemState(), ctx), found...)
        return [(text=x.text, note=x.note) for x in R.code_rows(trace, 1, c)]
    end
    @test rows(item()) == []
    @test rows(item(code=:(@test f(x) == 2))) == [(text="its body", note="changed")]
    @test rows(item(setup=[:S]); snippets=Dict(:S => "x = 1")) ==
          [(text="its setup", note="changed from [] to [S]")]
    # A snippet that it names in both changed.
    r = TRACE.items[1]
    with_snippet = R.Trace(; methods=TRACE.methods, signatures=TRACE.signatures, snippets=Dict(:S => "x = 1"),
        items=[R.RecordedItem("a", r.file, r.line, false, r.outcome, r.methods, r.parents, r.through, r.signatures, [:S],
            r.body)])
    @test rows(item(setup=[:S]); snippets=Dict(:S => "x = 2"), trace=with_snippet) ==
          [(text="the snippet S", note="changed")]
    @test rows(item(setup=[:S]); snippets=Dict(:S => "x = 1"), trace=with_snippet) == []
    # The names in its code that a change reaches.
    names_f = (R.Definitions() => R.DefinitionChanges(R.TypeChanges(), Set{R.QualifiedName}(),
            R.Touched(Set{Int}(), Set{Int}(), Set([Q(:P, :f), Q(:P, :T), Q(:P, :g)]))),
        R.Exports() => R.ExportChanges([:x, :y], [Q(:P, :x), Q(:P, :y)], false))
    @test rows(item(); found=names_f) ==
          [(text="names P.T, P.f", note="which a changed type reaches"), (text="finds P.x", note="through `using`, whose export changed")]
end
