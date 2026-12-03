@testsnippet Explained begin
    # A recording of a package P under /p: the test item "a" reached the
    # method f(::P.T) and called it, after the snippet S; "b" reached g().
    items = [R.Item("a", "/p/test/runtests.jl", 2, Symbol[], false, :(@test f(x) == 1)),
        R.Item("b", "/p/test/runtests.jl", 5, Symbol[], false, :(@test g() == 1))]
    # Each of its methods reached from its run, unless `parents` and `through` say otherwise.
    recorded_item(item, outcome, methods, signatures; parents=zeros(Int, length(methods)), through=parents .* 0,
                  refs=String[], implicit=String[]) =
        R.RecordedItem(item.name, item.file, item.line, false, outcome, methods, parents, through, signatures,
            item.setup, R.located_text(item.code), String[], refs, implicit)
    const TRACE = R.Trace("1.15", String[], R.Definition[], R.Binding[],
        [R.RecordedMethod("Tuple{typeof(P.f), P.T}", "d1", "/p/src/P.jl", 3, String[]),
            R.RecordedMethod("Tuple{typeof(P.g)}", "d2", "/p/src/P.jl", 4, String[])], Int[], Int[],
        [R.RecordedSignature(R.FUNCTION, "typeof(P.f)", "Tuple{typeof(P.f), P.T}")], Dict{Symbol,String}(),
        [recorded_item(items[1], R.Outcome(2, 0, 0, 0, 0.5), [1], [1]; refs=["P.T", "P.f"], implicit=["f", "x"]),
            recorded_item(items[2], R.Outcome(1, 0, 0, 0, 0.25), [2], Int[])],
        Pair{String,Float64}[], (), String[], Pair{String,String}[])
    # What a change of the method 1 does; P is not loaded here, so that
    # method is gone.
    const CHANGED = R.Changes(nothing, R.TypeChanges(), R.MethodChanges(Set([1]), Pair{String,Method}[]), Set{Int}(),
        R.Touched(), String[], Pair{String,Vector{String}}[], String[], String[], false)
    lines_of(f, args...) = split(sprint(f, args...), '\n')
    # A test item "t" whose run reached f, whose code leads to g, and to h
    # past three nodes of other modules; it called f, and `sum` with g.
    const TREE = R.Trace("1.15", String[], R.Definition[], R.Binding[],
        [R.RecordedMethod("Tuple{typeof(P.f), P.T}", "d1", "/p/src/P.jl", 3, String[]),
            R.RecordedMethod("Tuple{typeof(P.g)}", "d2", "/p/src/P.jl", 4, String[]),
            R.RecordedMethod("Tuple{typeof(P.h), Core.Any}", "d3", "/p/src/P.jl", 5, String[])], Int[], Int[],
        [R.RecordedSignature(R.FUNCTION, "typeof(P.f)", "Tuple{typeof(P.f), P.T}"),
            R.RecordedSignature(R.FUNCTION, "typeof(Base.sum)", "Tuple{typeof(Base.sum), typeof(P.g), Core.Array{P.T, 1}}")],
        Dict{Symbol,String}(),
        [recorded_item(R.Item("t", "/p/test/runtests.jl", 8, Symbol[], false, :(@test f(x) == 1)),
            R.Outcome(1, 0, 0, 0, 0.5), [1, 2, 3], [1, 2]; parents=[0, 1, 1], through=[0, 0, 3])],
        Pair{String,Float64}[], (), String[], Pair{String,String}[])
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
    @test R.SignatureCall("Tuple{typeof(Shapes.area), Shapes.Circle}").callee == "Shapes.area"
    @test R.SignatureCall("Tuple{TypeEq{Shapes.Circle}, Core.Float64}").callee == "Shapes.Circle"
    @test R.SignatureCall("Tuple{Core.TypeEgal{Shapes.Circle}, Core.Float64}").callee == "Shapes.Circle"
    @test R.SignatureCall("Tuple{typeof(P.f), Type{T}} where T").callee == "P.f"
    @test R.SignatureCall("Tuple{Shapes.Poly, Core.Int64}").callee == "::Shapes.Poly"
    @test isempty(R.SignatureCall("Tuple{").callee)
    @test isempty(R.SignatureCall("Shapes.Circle").callee)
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
    @test R.shown(layout, "uses a changed method: P.f(::P.T) (/p/src/P.jl:3)") ==
          "uses a changed method: P.f(::P.T) (src/P.jl:3)"
    @test R.shown(layout, "/q/src/Q.jl:1") == "/q/src/Q.jl:1"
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
    failing = R.Trace(TRACE.julia, TRACE.environment, TRACE.definitions, TRACE.bindings, TRACE.methods, TRACE.loaded,
        TRACE.loaded_calls, TRACE.signatures, TRACE.snippets,
        [TRACE.items[1], recorded_item(items[2], R.Outcome(1, 1, 0, 0, 0.25), [2], Int[]),
            recorded_item(R.Item("c", "/p/test/runtests.jl", 9, Symbol[], false, :(@test h())), R.Outcome(0, 0, 1, 0, 0.125),
                Int[], Int[])], TRACE.timing, TRACE.assume, TRACE.dependents, TRACE.extensions)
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
    changes = R.Changes(nothing, R.TypeChanges(), R.MethodChanges(Set([3]), Pair{String,Method}[]), Set{Int}(),
        R.Touched(Set{Int}(), Set([2]), Set{String}()), String[], Pair{String,Vector{String}}[], String[], String[], false)
    notes = R.Notes(TREE, t, changes)
    hot = Set{Int}()
    R.leading_to_changes!(hot, R.MethodTree(TREE.items[1]), notes)
    @test 1 in hot && 3 in hot && !(2 in hot)
    lines = lines_of(R.explain, TREE, t, [item], changes, R.select(TREE, changes, [item]))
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
    lines = lines_of(R.explain, TRACE, t, items, CHANGED, s)
    @test lines[1] == "What changed since the recording"
    @test occursin(r"^    methods   ▸ P\.f\(::P\.T\)\s+src/P\.jl:3  gone$", lines[2])
    @test lines[3] == "1 of 2 test items run; the 1 skipped took 0.25 s in the recorded run"
    @test lines[4] == "  run   a  test/runtests.jl:2"
    @test occursin(r"^    why\s+uses a changed method: P\.f\(::P\.T\) \(src/P\.jl:3\)$", lines[5])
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
    recorded(digest) = R.RecordedMethod(R.method_key(names, m), digest, "src/core/explain.jl", 1, String[])
    @test !isempty(R.method_digest(names, m))
    @test R.change_note(recorded("0"), [m], names) == "its code changed"
    @test R.change_note(recorded("0"), Method[], names) == "gone"
    # A digest that is empty counts as changed, without saying that the code changed.
    @test R.change_note(recorded(""), [m], names) == "its code cannot be compared"
end

@testitem "an explanation of a change that runs every test item says why" setup=[Package, Explained] begin
    t = R.Target(RegressionTestSelector)
    reason = "a definition that is not a method changed: src/P.jl: const C = 2"
    changes = R.unfollowed(reason)
    lines = lines_of(R.explain, TRACE, t, items, changes, R.select(TRACE, changes, items))
    @test lines[1] == "What changed since the recording"
    @test occursin(Regex("^    reason    ▸ \\Q$reason\\E  not followed\$"), lines[2])
    @test lines[3] == "Every one of the 2 test items runs"
    @test lines[4:5] == ["  run   a  test/runtests.jl:2", "  run   b  test/runtests.jl:5"]
end

@testitem "an explanation says what changed in the code of a test item" setup=[Package, Explained] begin
    r = TRACE.items[1]
    item(; setup=Symbol[], code=:(@test f(x) == 1)) = R.Item("a", "/p/test/runtests.jl", 2, setup, false, code)
    none = Dict{Symbol,String}()
    rows(i; snippets=none, c=CHANGED, trace=TRACE) = R.code_rows(trace, r, i, snippets, c)
    @test rows(item()) == []
    @test rows(item(code=:(@test f(x) == 2))) == [(text="its body", note="changed")]
    @test rows(item(setup=[:S]); snippets=Dict(:S => "x = 1")) ==
          [(text="its setup", note="changed from [] to [S]")]
    # A snippet that it names in both changed.
    with_snippet = R.Trace(TRACE.julia, TRACE.environment, TRACE.definitions, TRACE.bindings, TRACE.methods,
        TRACE.loaded, TRACE.loaded_calls, TRACE.signatures, Dict(:S => "x = 1"),
        [R.RecordedItem("a", r.file, r.line, false, r.outcome, r.methods, r.parents, r.through, r.signatures, [:S],
            r.body)], TRACE.timing, TRACE.assume, TRACE.dependents, TRACE.extensions)
    r = with_snippet.items[1]
    @test rows(item(setup=[:S]); snippets=Dict(:S => "x = 2"), trace=with_snippet) ==
          [(text="the snippet S", note="changed")]
    @test rows(item(setup=[:S]); snippets=Dict(:S => "x = 1"), trace=with_snippet) == []
    # The names in its code that a change reaches.
    r = TRACE.items[1]
    names_f = R.Changes(nothing, R.TypeChanges(), CHANGED.methods, Set{Int}(), R.Touched(Set{Int}(), Set{Int}(),
        Set(["P.f", "P.T", "P.g"])), ["x", "y"], Pair{String,Vector{String}}[], String[], String[], false)
    @test rows(item(); c=names_f) ==
          [(text="names P.T, P.f", note="which a changed type reaches"), (text="names x", note="whose export changed")]
end
