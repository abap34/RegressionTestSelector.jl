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
end

@testitem "a recording reads back as it was written" setup=[Package] begin
    definitions = [R.Definition(R.TYPE_KIND, "src/a.jl", "A.B", :T, "struct T\n    a::Int\nend", ["Pkg.A.B.T"]),
        R.Definition(R.OTHER_KIND, "src/a b.jl", "", R.NO_NAME, "const C = \"tab\\there\"", String[]),
        R.Definition(R.EXPORT_KIND, "src/a.jl", "A", R.NO_NAME, "export T", String[])]
    bindings = [R.Binding("Pkg", :sqrt, "Base"), R.Binding("Pkg.A", :x, R.UNDEFINED_BINDING)]
    methods = [R.RecordedMethod("Tuple{typeof(Pkg.f), Pkg.T}", "abc123", "src/a.jl", 3, ["Pkg.C", "Pkg.T"], "Pkg.Inner",
            ["Pkg.T", "Pkg.f"], "f"),
        R.RecordedMethod("Tuple{typeof(Pkg.g)}", "", "src/b.jl", 10, [R.UNKNOWN_REFS]),
        R.RecordedMethod("Tuple{Pkg.var\"#@m\", LineNumberNode, Module}", "def", "src/b.jl", 12, String[], "Pkg",
            String[], "@m", true)]
    signatures = [R.RecordedSignature(R.FUNCTION, "typeof(Pkg.f)", "Tuple{typeof(Pkg.f), Pkg.T}", ["Pkg.T", "Pkg.f"]),
        R.RecordedSignature(R.CONSTRUCTOR, "Type{Pkg.T}", "Tuple{Type{Pkg.T}, Int64}")]
    items = [R.RecordedItem("a test\titem", "test/a.jl", 5, false, R.Outcome(3, 1, 0, 2, 0.25), [1, 2], [0, 1], [0, 3],
            [2], [:Setup, :More], "@test f(T(1)) == 1\n@test true", ["names: Pkg"], ["Pkg.T", "Pkg.f"], ["f", "a b"]),
        R.RecordedItem("noskip", "test/b.jl", 1, true, R.Outcome(0, 0, 1, 0, 1.5), Int[], Int[], Int[], Int[], Symbol[], "")]
    environment = [
        R.Dependency(Base.PkgId(Base.UUID("9a3f8284-a2c9-5f02-9a11-845980a1fd5c"), "Random"), "1.11.0", R.STDLIB_CODE,
            R.LOADED_BY_TESTS),
        R.Dependency(Base.PkgId(nothing, "Main"), R.NO_VERSION, R.NO_CODE, R.LOADED_BY_TESTS),
        R.Dependency(Base.PkgId(Base.UUID("00000000-0000-0000-0000-000000000001"), "Local\tPkg"), "0.1.0",
            R.FILES_CODE * "ab12", R.LOADED_BY_ITEMS)]
    t = R.Trace("1.15.0-DEV abc", environment, definitions, bindings, methods, [2], [1],
        signatures, Dict(:Setup => "const X = 1", :More => "y = 2"), items, ["preparing" => 0.5, "finishing" => 0.125], (R.ASSUME_WORKLOADS,),
        ["Extra Pkg", "Other"], ["PkgExt" => "abc", "Other Ext" => "def"])
    mktempdir() do dir
        path = R.write_trace(joinpath(dir, "trace.tsv"), t)
        @test !isfile(path * ".partial")
        back = R.read_trace(path)
        @test back.julia == t.julia
        @test back.environment == t.environment
        @test [(d.kind, d.file, d.mod, d.name, d.text, d.qualified) for d in back.definitions] ==
              [(d.kind, d.file, d.mod, d.name, d.text, d.qualified) for d in definitions]
        @test [(b.mod, b.name, b.owner) for b in back.bindings] == [(b.mod, b.name, b.owner) for b in bindings]
        @test [(m.key, m.digest, m.file, m.line, m.refs, m.mod, m.signature_names, m.name, m.own_callee) for m in back.methods] ==
              [(m.key, m.digest, m.file, m.line, m.refs, m.mod, m.signature_names, m.name, m.own_callee) for m in methods]
        @test back.loaded == [2]
        @test back.loaded_calls == [1]
        @test back.assume == (R.ASSUME_WORKLOADS,)
        @test back.dependents == ["Extra Pkg", "Other"]
        @test back.extensions == ["PkgExt" => "abc", "Other Ext" => "def"]
        @test [(s.kind, s.callee, s.text, s.names) for s in back.signatures] ==
              [(s.kind, s.callee, s.text, s.names) for s in signatures]
        @test back.snippets == t.snippets
        @test [(i.name, i.file, i.line, i.noskip, i.outcome, i.methods, i.parents, i.through, i.signatures, i.setup, i.body,
                i.queries, i.refs, i.implicit) for i in back.items] ==
              [(i.name, i.file, i.line, i.noskip, i.outcome, i.methods, i.parents, i.through, i.signatures, i.setup, i.body,
                i.queries, i.refs, i.implicit) for i in items]
        @test back.timing == t.timing
        @test R.trace_version(path) == R.TRACE_VERSION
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
        write(joinpath(dir, "unknown.tsv"), "V\t$(R.TRACE_VERSION)\nQ\tx\n")
        @test_throws "unknown record" R.read_trace(joinpath(dir, "unknown.tsv"))
    end
end

@testitem "the code of a test item is its snippets, then its body" setup=[Package] begin
    @test R.item_code(Dict(:A => "a = 1", :B => "b = 2"), [:B, :A], "body") == "b = 2\na = 1\nbody"
    @test R.item_code(Dict(:A => "a = 1"), [:A, :Missing], "body") == "a = 1\n\nbody"
    @test R.item_code(Dict{Symbol,String}(), Symbol[], "body") == "body"
end
