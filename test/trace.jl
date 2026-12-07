@testitem "fields and lists keep tabs, newlines, spaces and backslashes" setup=[Package] begin
    for s in ("plain", "a\tb", "a\nb", "a\\b", "a\\nb", "a\\\tb", "\\", "\\\\n", "a b", "", "≊ var\"x\"")
        @test R.unfield(R.field(s)) == s
        @test !occursin('\t', R.field(s)) && !occursin('\n', R.field(s))
    end
    for v in (String[], ["a"], ["a b", "c\\s", "\\", "x\\sy"], ["Tuple{typeof(f), Int64}", "Main.var\"@testitem a b\".S"])
        @test R.read_list(R.list(v)) == v
        @test R.read_list(R.unfield(R.field(R.list(v)))) == v
    end
    @test R.read_ids(R.ids([3, 1, 2])) == [3, 1, 2]
    @test R.read_ids(R.ids(Int[])) == Int[]
    # Qualified names, whose parts may hold spaces and backslashes.
    item_module = Symbol("@testitem a b")
    for q in (Q(:P, :T), Q(:x), R.QualifiedName((:Main, item_module), :S), Q(:P, Symbol("a\\sb")))
        @test R.read_name_list(R.name_list(q)) == q
    end
    names = [Q(:P, :Inner, :T), R.QualifiedName((:Main, item_module), Symbol("x y"))]
    @test R.read_names_field(R.names_field(names)) == names
    @test isempty(R.read_names_field(R.names_field(R.QualifiedName[])))
    @test R.read_path_field(R.path_field((:Main, item_module))) == (:Main, item_module)
    @test R.read_path_field(R.path_field(())) == ()
end

@testitem "a recording reads back as it was written" setup=[Package] begin
    definitions = [R.Definition(R.TYPE_KIND, "src/a.jl", (:A, :B), :T, "struct T\n    a::Int\nend", [Q(:Pkg, :A, :B, :T)]),
        R.Definition(R.OTHER_KIND, "src/a b.jl", (), R.NO_NAME, "const C = \"tab\\there\""),
        R.Definition(R.EXPORT_KIND, "src/a.jl", (:A,), R.NO_NAME, "export T"),
        R.Definition(R.OTHER_KIND, "src/a.jl", (:A,), :B, "module B")]
    bindings = [R.Binding((:Pkg,), :sqrt, Q(:Base, :sqrt)), R.Binding((:Pkg, :A), :x, R.AMBIGUOUS_BINDING)]
    methods = [R.RecordedMethod("Tuple{typeof(Pkg.f), Pkg.T}", "abc123", "src/a.jl", 3, (:Pkg, :Inner), [Q(:Pkg, :T), Q(:Pkg, :f)],
            false, :f),
        R.RecordedMethod("Tuple{typeof(Pkg.g)}", "", "src/b.jl", 10),
        R.RecordedMethod("Tuple{Pkg.var\"#@m\", LineNumberNode, Module}", "def", "src/b.jl", 12, (:Pkg,), R.QualifiedName[], true,
            Symbol("@m"))]
    signatures = [R.RecordedSignature(R.FUNCTION, "typeof(Pkg.f)", "Tuple{typeof(Pkg.f), Pkg.T}", [Q(:Pkg, :T), Q(:Pkg, :f)]),
        R.RecordedSignature(R.CONSTRUCTOR, "Type{Pkg.T}", "Tuple{Type{Pkg.T}, Int64}")]
    items = [R.RecordedItem("a test\titem", "test/a.jl", 5, false, R.Outcome(3, 1, 0, 2, 0.25), [1, 2], [0, 1], [0, 3],
            [2], [:Setup, :More], "@test f(T(1)) == 1\n@test true",
            R.CodeNames([Q(:Pkg, :T), Q(:Pkg, :f)], [:f, Symbol("a b")], [(:Pkg,), (:Pkg, :A)],
                [R.Query(R.MODULE_NAMES, Q(:Base, :names))])),
        R.RecordedItem("noskip", "test/b.jl", 1, true, R.Outcome(0, 0, 1, 0, 1.5), Int[], Int[], Int[], Int[], Symbol[], "",
            R.unknown_names(R.ModulePath[]))]
    environment = R.EnvironmentRecord("1.15.0-DEV abc", [
        R.Dependency(Base.PkgId(Base.UUID("9a3f8284-a2c9-5f02-9a11-845980a1fd5c"), "Random"), "1.11.0", R.STDLIB_CODE,
            R.LOADED_BY_TESTS),
        R.Dependency(Base.PkgId(nothing, "Main"), R.NO_VERSION, R.NO_CODE, R.LOADED_BY_TESTS),
        R.Dependency(Base.PkgId(Base.UUID("00000000-0000-0000-0000-000000000001"), "Local\tPkg"), "0.1.0",
            R.FILES_CODE * "ab12", R.LOADED_BY_ITEMS)])
    kept = (R.Environment() => environment, R.Bindings() => bindings,
        R.Definitions() => R.DefinitionsRecord(definitions,
            Union{Nothing,Vector{R.QualifiedName}}[[Q(:Pkg, :C), Q(:Pkg, :T)], nothing, R.QualifiedName[]]),
        R.LoadTime() => R.LoadRecord([2], [1], ["Extra Pkg", "Other"]),
        R.Exports() => [R.PublicName((:Pkg,), :f, true, Q(:Pkg, :Inner, :f)),
            R.PublicName((:Pkg, :A), Symbol("a b"), false, R.UNDEFINED_BINDING), R.PublicName((:Pkg,), :g, true, R.AMBIGUOUS_BINDING)],
        R.Reflection() => [[R.Query(R.MODULE_NAMES, Q(:Base, :names)), R.Query(R.MODULE_NAMES, nothing),
                R.Query(R.SOME_METHODS, Q(:Base, :which), :jl_gf_invoke_lookup)],
            R.Query[]],
        R.Dispatch() => R.DispatchRecord(
            [R.RecordedSignature(R.FUNCTION, "typeof(Base.ndims)", "Tuple{typeof(Base.ndims), AbstractVector{Int64}}"),
                R.RecordedSignature(R.OTHER_CALLEE, "F", "Tuple{F, Any} where F<:Function")],
            [[1, 2], Int[]], [2], ["typeof(Base.ndims)", "Type{T} where T<:Number"]))
    t = R.Trace(; assume=(R.ASSUME_WORKLOADS,), methods, signatures, snippets=Dict(:Setup => "const X = 1", :More => "y = 2"),
        items, extensions=["PkgExt" => "abc", "Other Ext" => "def"], timing=["preparing" => 0.5, "finishing" => 0.125],
        records=kept)
    mktempdir() do dir
        path = R.write_trace(joinpath(dir, "trace.tsv"), t)
        @test !isfile(path * ".partial")
        back = R.read_trace(path)
        @test back.assume == (R.ASSUME_WORKLOADS,)
        @test [(m.key, m.digest, m.file, m.line, m.mod, m.signature_names, m.own_callee, m.name) for m in back.methods] ==
              [(m.key, m.digest, m.file, m.line, m.mod, m.signature_names, m.own_callee, m.name) for m in methods]
        @test [(s.kind, s.callee, s.text, s.names) for s in back.signatures] ==
              [(s.kind, s.callee, s.text, s.names) for s in signatures]
        @test back.snippets == t.snippets
        @test [(i.name, i.file, i.line, i.noskip, i.outcome, i.methods, i.parents, i.through, i.signatures, i.setup, i.body)
               for i in back.items] ==
              [(i.name, i.file, i.line, i.noskip, i.outcome, i.methods, i.parents, i.through, i.signatures, i.setup, i.body)
               for i in items]
        @test [(i.names.refs, i.names.implicit, i.names.used, i.names.queries) for i in back.items] ==
              [(i.names.refs, i.names.implicit, i.names.used, i.names.queries) for i in items]
        @test R.is_macro(back, 3) && !R.is_macro(back, 1)
        @test back.extensions == t.extensions
        @test back.timing == t.timing
        # What each handler kept.
        e = R.recorded(back, R.Environment())
        @test e.julia == environment.julia && e.packages == environment.packages
        @test [(b.mod, b.name, b.owner) for b in R.recorded(back, R.Bindings())] == [(b.mod, b.name, b.owner) for b in bindings]
        d = R.recorded(back, R.Definitions())
        @test [(x.kind, x.file, x.mod, x.name, x.text, x.qualified) for x in d.definitions] ==
              [(x.kind, x.file, x.mod, x.name, x.text, x.qualified) for x in definitions]
        @test d.method_refs == last(kept[3]).method_refs
        l = R.recorded(back, R.LoadTime())
        @test (l.methods, l.calls, l.dependents) == ([2], [1], ["Extra Pkg", "Other"])
        @test R.recorded(back, R.Exports()) == last(kept[5])
        @test R.recorded(back, R.Reflection()) == last(kept[6])
        p, written = R.recorded(back, R.Dispatch()), last(kept[7])
        @test [(s.kind, s.callee, s.text, s.names) for s in p.lookups] ==
              [(s.kind, s.callee, s.text, s.names) for s in written.lookups]
        @test (p.items, p.loaded, p.extended) == (written.items, written.loaded, written.extended)
        # The handlers that keep nothing.
        @test all(h -> R.recorded(back, h) === nothing, (R.ItemState(), R.Macros(), R.Piracy()))
        @test R.trace_version(path) == R.TRACE_VERSION
        @test R.trace_assumptions(path) == (R.ASSUME_WORKLOADS,)
    end
end

@testitem "a recording of another version is refused" setup=[Package] begin
    mktempdir() do dir
        old = joinpath(dir, "old.tsv")
        write(old, "V\t1\nJ\tjulia\n")
        @test R.trace_version(old) == "1"
        @test_throws "not $(R.TRACE_VERSION)" R.read_trace(old)
        @test R.trace_version(joinpath(dir, "none.tsv")) === nothing
        write(joinpath(dir, "other.tsv"), "something else\n")
        @test R.trace_version(joinpath(dir, "other.tsv")) === nothing
        write(joinpath(dir, "unknown.tsv"), "V\t$(R.TRACE_VERSION)\n?\tx\n")
        @test_throws "unknown record" R.read_trace(joinpath(dir, "unknown.tsv"))
    end
end

@testitem "the code of a test item is its snippets, then its body" setup=[Package] begin
    @test R.item_code(Dict(:A => "a = 1", :B => "b = 2"), [:B, :A], "body") == "b = 2\na = 1\nbody"
    @test R.item_code(Dict(:A => "a = 1"), [:A, :Missing], "body") == "a = 1\n\nbody"
    @test R.item_code(Dict{Symbol,String}(), Symbol[], "body") == "body"
end

@testitem "the records of the handlers and of the trace have distinct tags" setup=[Package] begin
    kept = filter(h -> R.record_type(h) !== Nothing, collect(R.HANDLERS))
    handler_tags = [R.handler_tag(h) for h in kept]
    trace_tags = [getglobal(R.Tag, n) for n in names(R.Tag; all=true) if getglobal(R.Tag, n) isa String]
    @test length(trace_tags) == 9
    @test allunique([handler_tags; trace_tags])
end
