@testitem "a field keeps tabs, newlines and backslashes" setup=[Package] begin
    for s in ("plain", "a\tb", "a\nb", "a\\b", "a\\nb", "a\\\tb", "\\", "\\\\n", "a b", "", "≊ var\"x\"")
        @test R.unfield(R.field(s)) == s
        @test !occursin('\t', R.field(s)) && !occursin('\n', R.field(s))
    end
end

@testitem "a recording reads back as it was written" setup=[Package] begin
    definitions = [R.Definition(R.TYPE_KIND, "src/a.jl", (:A, :B), :T, "struct T\n    a::Int\nend", [Q(:Pkg, :A, :B, :T)]),
        R.Definition(R.OTHER_KIND, "src/a b.jl", (), R.NO_NAME, "const C = \"tab\\there\""),
        R.Definition(R.EXPORT_KIND, "src/a.jl", (:A,), R.NO_NAME, "export T"),
        R.Definition(R.OTHER_KIND, "src/a.jl", (:A,), :B, "module B")]
    bindings = [R.Binding((:Pkg,), :sqrt, Q(:Base, :sqrt)), R.Binding((:Pkg, :A), :x, R.AMBIGUOUS_BINDING)]
    methods = [R.RecordedMethod(:(Tuple{Pkg.var"#f", Pkg.T}), "Tuple{typeof(Pkg.f), Pkg.T}", "abc123", "src/a.jl", 3,
            (:Pkg, :Inner), [Q(:Pkg, :T), Q(:Pkg, :f)], false, :f),
        R.RecordedMethod(:(Tuple{Pkg.var"#g"}), "", "src/b.jl", 10),
        R.RecordedMethod(:(Tuple{Pkg.var"#@m", Core.LineNumberNode, Core.Module}), "def", "src/b.jl", 12, (:Pkg,),
            R.QualifiedName[], true, Symbol("@m"))]
    signatures = [R.RecordedSignature(R.FUNCTION, :(Pkg.var"#f"), :(Tuple{Pkg.var"#f", Pkg.T}), "Tuple{typeof(Pkg.f), Pkg.T}",
            [Q(:Pkg, :T), Q(:Pkg, :f)], false),
        R.RecordedSignature(R.CONSTRUCTOR, :(Type{Pkg.T}), :(Tuple{Type{Pkg.T}, Core.Int64})),
        R.RecordedSignature(R.FUNCTION, :(Main.var"#1#2"), :(Tuple{Main.var"#1#2", Core.Int64}), "Tuple{var\"#1#2\", Int64}",
            R.QualifiedName[], true)]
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
            [R.RecordedSignature(R.FUNCTION, :(Base.var"#ndims"), :(Tuple{Base.var"#ndims", Core.AbstractArray{Core.Int64, 1}})),
                R.RecordedSignature(R.OTHER_CALLEE, Expr(R.UNWRITTEN, "F"),
                    :(Tuple{var"#v1", Core.Any} where var"#v1" <: Core.Function))],
            [[1, 2], Int[]], [2], [:(Base.var"#ndims"), :(Type{var"#v1"} where var"#v1" <: Core.Number)]))
    t = R.Trace(; assume=(R.ASSUME_WORKLOADS,), methods, signatures, snippets=Dict(:Setup => "const X = 1", :More => "y = 2"),
        items, extensions=["PkgExt" => "abc", "Other Ext" => "def"], timing=["preparing" => 0.5, "finishing" => 0.125],
        records=kept)
    mktempdir() do dir
        path = R.write_trace(joinpath(dir, "trace.jls"), t)
        @test !isfile(path * ".partial")
        back = R.read_trace(path)
        @test back.assume == (R.ASSUME_WORKLOADS,)
        fields(x) = [getfield(x, f) for f in fieldnames(typeof(x))]
        @test fields.(back.methods) == fields.(methods)
        @test fields.(back.signatures) == fields.(signatures)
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
        @test fields.(p.lookups) == fields.(written.lookups)
        @test (p.items, p.loaded, p.extended) == (written.items, written.loaded, written.extended)
        # The handlers that keep nothing.
        @test all(h -> R.recorded(back, h) === nothing, (R.ItemState(), R.Macros(), R.Piracy()))
        @test R.trace_version(path) == R.TRACE_VERSION
        @test R.trace_assumptions(path) == (R.ASSUME_WORKLOADS,)
        @test R.trace_item_count(path) == 2
    end
end

@testitem "a recording of another version is refused" setup=[Package, Recordings] begin
    mktempdir() do dir
        old = serialized_file(joinpath(dir, "old.jls"), "1", (), 0)
        @test R.trace_version(old) == "1"
        @test_throws "not $(R.TRACE_VERSION)" R.read_trace(old)
        # What it assumed and its test items are not read.
        @test R.trace_assumptions(old) == () && R.trace_item_count(old) === nothing
        none = joinpath(dir, "none.jls")
        @test R.trace_version(none) === nothing && R.trace_item_count(none) === nothing
        @test_throws "not a recording" R.read_trace(none)
        # A file of another format: the lines of an older recording.
        lines = joinpath(dir, "trace.tsv")
        write(lines, "V\t17\n")
        @test R.trace_version(lines) === nothing
        @test_throws "not a recording" R.read_trace(lines)
        # A stream that does not begin with a version.
        @test R.trace_version(serialized_file(joinpath(dir, "other.jls"), :other)) === nothing
    end
end

@testitem "a recording that could not be written leaves the one before" setup=[Package] begin
    item = R.RecordedItem("a", "t.jl", 1, false, R.Outcome(1, 0, 0, 0, 0.0), Int[], Int[], Int[], Int[], Symbol[], "",
        R.unknown_names(R.ModulePath[]))
    mktempdir() do dir
        path = R.write_trace(joinpath(dir, "trace.jls"), R.Trace(; items=[item]))
        # A running task cannot be written.
        unwritable = R.Trace(; items=[item, item], records=(R.Exports() => current_task(),))
        @test_throws "running Task" R.write_trace(path, unwritable)
        @test R.trace_item_count(path) == 1
        @test readdir(dir) == ["trace.jls"]
    end
end

@testitem "a file that does not begin as a stream of this serializer is no recording" setup=[Package, Recordings] begin
    mktempdir() do dir
        written = read(serialized_file(joinpath(dir, "written.jls"), R.TRACE_VERSION, (), 0))
        header = length(R.STREAM_HEADER)
        # Its tag, its format (the 4th byte) or the order of its bytes (the 5th) is another.
        others = Vector{UInt8}[UInt8[], written[1:(header - 1)]]
        for k in (1, 4, 5)
            bytes = copy(written)
            bytes[k] += 0x01
            push!(others, bytes)
        end
        for (k, bytes) in enumerate(others)
            path = joinpath(dir, "other-$k.jls")
            write(path, bytes)
            @test R.trace_version(path) === nothing
            @test R.trace_assumptions(path) == () && R.trace_item_count(path) === nothing
            @test_throws "not a recording" R.read_trace(path)
        end
        # As written, it is one.
        path = joinpath(dir, "same.jls")
        write(path, written)
        @test R.trace_version(path) == R.TRACE_VERSION && R.trace_item_count(path) == 0
    end
end

@testitem "a recording that was cut short is not read as a smaller one" setup=[Package] begin
    t = R.Trace(; signatures=[R.RecordedSignature(R.FUNCTION, :(Base.var"#sin"), :(Tuple{Base.var"#sin", Core.Int64}))])
    mktempdir() do dir
        path = R.write_trace(joinpath(dir, "trace.jls"), t)
        bytes = read(path)
        write(path, bytes[1:(end - 8)])
        # What comes before the recording is still there.
        @test R.trace_version(path) == R.TRACE_VERSION && R.trace_item_count(path) == 0
        @test_throws Exception R.read_trace(path)
    end
end

@testitem "a recording keeps one expression for a part that its methods and signatures share" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    # Two signatures of one function, and its method: each part is written once (`part_expr`).
    m = only(methods(R.read_trace))
    signatures = [R.RecordedSignature(names, Tuple{typeof(R.read_trace), String}),
        R.RecordedSignature(names, Tuple{typeof(R.read_trace), SubString{String}})]
    key = R.method_key(names, m)
    @test signatures[1].callee === signatures[2].callee === key.args[2] === signatures[1].signature.args[2]
    method = R.RecordedMethod(key, "d", "src/io/trace.jl", 1)
    mktempdir() do dir
        back = R.read_trace(R.write_trace(joinpath(dir, "trace.jls"), R.Trace(; methods=[method], signatures)))
        a, b = back.signatures
        @test a.callee === b.callee === a.signature.args[2] === back.methods[1].key.args[2]
        @test a.signature == signatures[1].signature && b.signature == signatures[2].signature
        @test back.methods[1].key == key
    end
end

@testitem "a recording of no run keeps of each handler what it keeps of no run" setup=[Package] begin
    t = R.Trace()
    mktempdir() do dir
        back = R.read_trace(R.write_trace(joinpath(dir, "trace.jls"), t))
        fields(x) = x isa Union{Nothing,AbstractVector} ? x : [getfield(x, f) for f in fieldnames(typeof(x))]
        for h in R.HANDLERS
            kept = R.recorded(back, h)
            @test kept isa R.record_type(h)
            @test fields(kept) == fields(R.unrecorded(h, back))
        end
        @test R.trace_item_count(joinpath(dir, "trace.jls")) == 0
    end
end

@testitem "what ran when the package loaded reads back as it was written" setup=[Package] begin
    names = R.Names(R.Target(RegressionTestSelector))
    signatures = [R.RecordedSignature(names, Tuple{typeof(R.read_trace), String})]
    lookups = [R.RecordedSignature(names, Tuple{typeof(R.read_trace), AbstractString})]
    code = R.LoadedCode([R.method_key(names, only(methods(R.read_trace)))], signatures, lookups)
    mktempdir() do dir
        path = R.write_loaded(joinpath(dir, R.LOADED_FILE), code)
        back = R.read_loaded(path)
        fields(x) = [getfield(x, f) for f in fieldnames(typeof(x))]
        @test back.methods == code.methods
        @test fields.(back.signatures) == fields.(signatures) && fields.(back.lookups) == fields.(lookups)
        @test back.signatures[1].callee === back.lookups[1].callee
        # A file that holds something else is not what ran.
        other = joinpath(dir, "other.jls")
        R.serialize(other, R.TRACE_VERSION)
        @test_throws TypeError R.read_loaded(other)
    end
end

@testitem "the code of a test item is its snippets, then its body" setup=[Package] begin
    @test R.item_code(Dict(:A => "a = 1", :B => "b = 2"), [:B, :A], "body") == "b = 2\na = 1\nbody"
    @test R.item_code(Dict(:A => "a = 1"), [:A, :Missing], "body") == "a = 1\n\nbody"
    @test R.item_code(Dict{Symbol,String}(), Symbol[], "body") == "body"
end
