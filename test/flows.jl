@testitem "the module of a test item names it" setup=[Package] begin
    m = R.empty_item_module("a test item")
    @test R.item_name(m) == "a test item"
    inner = Core.eval(m, :(module Inner end))
    @test R.item_name(inner) == "a test item"
    @test R.item_name(Main) === nothing && R.item_name(Base.Iterators) === nothing
    @test R.item_name(Core.eval(Main, :(module NotAnItem end))) === nothing
    # A module named as one, but not made for a test item, is not one.
    @test R.item_name(Module(Symbol(R.ITEM_MODULE_PREFIX, "a test item"))) === nothing
end

@testitem "the globals that hold state" setup=[Package] begin
    m = Module(:Globals)
    Core.eval(m, Meta.parseall("""
        x = 1
        const C = Ref(1)
        const D = Dict{Int,Int}()
        const N = 3
        const S = "s"
        const T = Int
        f() = 1
        global undefined
        """))
    # The globals are defined in a newer world than the one of the test item,
    # as they are for a recording, which reads them in the newest world.
    holds(name) = Base.invokelatest(R.holds_state, m, name)
    @test holds(:x) && holds(:C) && holds(:D)
    @test !holds(:N) && !holds(:S) && !holds(:T) && !holds(:f)
    @test !holds(:undefined) && !holds(:absent)
end

@testitem "the globals that lowered code reads and writes" setup=[Package] begin
    m = Module(:Uses)
    Core.eval(m, Meta.parseall("""
        const COUNT = Ref(0)
        const LIST = Int[]
        const HOLDER = Any[]
        const CACHE = Dict{Int,Int}()
        x = 1
        bump() = (COUNT[] += 1)
        add(v) = push!(LIST, v)
        total() = COUNT[] + length(LIST)
        setx() = (global x = 2)
        alias() = (r = COUNT; r[] = 3)
        module Inner
        const N = Ref(0)
        end
        inner() = Inner.N[] = 1
        hold() = push!(HOLDER, COUNT)
        memo(n) = get!(() -> n^2, CACHE, n)
        memo_do(n) = get!(CACHE, n) do
            n^2
        end
        """))
    ref(name) = GlobalRef(m, name)
    # The globals are defined in a newer world than the one of the test item.
    uses(f) = Base.invokelatest(R.method_uses, only(methods(getglobal(m, f))))
    @test uses(:bump).writes == Set([ref(:COUNT)]) && ref(:COUNT) in uses(:bump).reads
    @test uses(:add).writes == Set([ref(:LIST)])
    @test isempty(uses(:total).writes) && issubset([ref(:COUNT), ref(:LIST)], uses(:total).reads)
    @test uses(:setx).writes == Set([ref(:x)])
    # Through a local, and through the module.
    @test uses(:alias).writes == Set([ref(:COUNT)])
    @test uses(:inner).writes == Set([GlobalRef(getglobal(m, :Inner), :N)])
    # A global given as a value is read; after a function, the second argument is written.
    @test uses(:hold).writes == Set([ref(:HOLDER)]) && ref(:COUNT) in uses(:hold).reads
    @test uses(:memo).writes == Set([ref(:CACHE)]) && uses(:memo_do).writes == Set([ref(:CACHE)])

    # The code of a test item, lowered in its module, and of its snippets.
    R.declare!(R.Snippet(:FlowsSnippet, "s.jl", 1, Meta.parse("begin const LIMIT = Uses.COUNT[] end")))
    item = R.Item("a", "a.jl", 1, [:FlowsSnippet], false, Meta.parse("""
        begin
            Uses.LIST[1] = 2
            local y = 1
            @test Uses.x + y > 0
            # The body of a closure is in the lowered code of the test item.
            reset = () -> (Uses.COUNT[] = 0)
            reset()
        end
        """))
    mi = R.empty_item_module("a")
    Core.eval(mi, :(using Test))
    Core.eval(mi, :(const Uses = $m))
    u = Base.invokelatest(R.item_uses, item, mi)
    @test u.writes == Set([ref(:LIST), ref(:COUNT)])
    @test issubset([ref(:LIST), ref(:x), ref(:COUNT)], u.reads)
end

@testitem "flows read back as they were written, and read as a person reads them" setup=[Package] begin
    flows = [R.Flow(R.FLOW_CODE, "a", "b\tc", "show at test/x.jl:3"),
        R.Flow(R.FLOW_VALUE, "a", "b", "an anonymous function"),
        R.Flow(R.FLOW_STATE, "a", "b", "P.UNIT"), R.Flow(R.FLOW_LEFT, "a\nb", "", "ENV[\"X\"]")]
    mktempdir() do dir
        path = joinpath(dir, "flows.tsv")
        R.write_flows(path, flows)
        @test R.read_flows(path) == flows
        @test R.read_flows(joinpath(dir, "none.tsv")) == R.Flow[]
    end
    @test R.flow_text(flows[1]) == "test item \"b\tc\" ran show at test/x.jl:3, which test item \"a\" defined"
    @test R.flow_text(flows[2]) == "test item \"b\" was given an anonymous function, which test item \"a\" defined"
    @test R.flow_text(flows[3]) == "test item \"b\" reads P.UNIT, which test item \"a\" writes"
    @test R.flow_text(flows[4]) == "test item \"a\nb\" left ENV[\"X\"] changed"
    @test startswith(R.flows_message(flows[3:3]), "RegressionTestSelector: ")
    @test endswith(R.flows_message(flows[3:3]), "\n  " * R.flow_text(flows[3]))
end

@testitem "the flows between test items, from what they reached, read, wrote and left" setup=[Package] begin
    p = Module(:P)
    Core.eval(p, Meta.parseall("const UNIT = Ref(:m)\nconst LIMIT = Ref(1)\nconst N = 3"))
    # The test items a, b, c and d ran in this order, each in its module; a
    # defined a method and a type.  a writes UNIT, b reads it, c writes LIMIT
    # and UNIT, d reads LIMIT and N, which holds no state.
    codes = ("a" => "P.UNIT[] = :cm", "b" => "y = P.UNIT[]", "c" => "P.LIMIT[] = 2; P.UNIT[] = :m",
        "d" => "P.LIMIT[] + P.N")
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Meta.parse("begin $code end")) for (n, code) in codes]
    modules = [R.empty_item_module(n) for (n, _) in codes]
    foreach(m -> Core.eval(m, :(const P = $p)), modules)
    a = modules[1]
    Core.eval(a, Meta.parseall("struct Unit end\ndescribe(::Unit) = \"unit\""))
    method = only(methods(Core.eval(a, :describe)))
    unit_type = Core.eval(a, :Unit)
    environments = [Dict("A" => "1"), Dict("A" => "1"), Dict("A" => "2"), Dict("A" => "2"), Dict("A" => "2", "B" => "1")]
    watch = R.ProcessWatch(["/", "/", "/", "/tmp", "/tmp"], environments)
    reached(; methods=Method[], types=DataType[]) =
        R.Uses(IdDict{Method,R.Reached}(), Base.IdSet{Any}(), Base.IdSet{Any}(), String[],
            R.Crossing(methods, types, GlobalRef[]))
    uses = [reached(; methods=[method], types=[unit_type]),          # a: its own method and type
        reached(; methods=[method]),                                  # b: a's method
        reached(; types=[unit_type]),                                 # c: a's type
        reached()]
    flows = Base.invokelatest(R.found_flows, watch, items, modules, uses, "/", [p, Main])
    # c reads UNIT too: it takes the `Ref` out of it to write into it.
    @test flows == [R.Flow(R.FLOW_CODE, "a", "b", "describe at none:2"), R.Flow(R.FLOW_STATE, "a", "b", "Main.P.UNIT"),
        R.Flow(R.FLOW_LEFT, "b", "", "ENV[\"A\"]"), R.Flow(R.FLOW_VALUE, "a", "c", "a value of type Unit"),
        R.Flow(R.FLOW_STATE, "a", "c", "Main.P.UNIT"), R.Flow(R.FLOW_LEFT, "c", "", "the current directory"),
        R.Flow(R.FLOW_STATE, "c", "d", "Main.P.LIMIT"), R.Flow(R.FLOW_LEFT, "d", "", "ENV[\"B\"]")]
end

# It records a package in another Julia process: the test item is `@noskip`.
@noskip @testitem "a recording finds and writes the flows between the test items" setup=[Package, Processes] begin
    mktempdir() do dir
        source = """
            struct Square
                a::Int
            end
            area(s::Square) = s.a^2
            const REGISTRY = Any[]
            register!(f) = (push!(REGISTRY, f); nothing)
            apply_all(x) = [f(x) for f in REGISTRY]
            const UNIT = Ref(:m)
            unit() = UNIT[]
            const CACHE = Dict{Int,Int}()
            cached(n) = get!(() -> n^2, CACHE, n)
            export Square, area, register!, apply_all, unit, cached
            """
        tests = """
            @testsnippet Pretty begin
                Base.show(io::IO, s::FlowPkg.Square) = print(io, "□", s.a)
            end
            @testitem "pretty" setup=[Pretty] begin
                @test repr(Square(1)) == "□1"
            end
            @testitem "plain" begin
                @test repr(Square(2)) == "□2"
            end
            @testitem "registers" begin
                register!(x -> 2x)
                @test length(FlowPkg.REGISTRY) == 1
            end
            @testitem "applies" begin
                @test apply_all(1) == [2]
            end
            @testitem "sets unit" begin
                FlowPkg.UNIT[] = :cm
                @test unit() == :cm
            end
            @testitem "reads unit" begin
                @test unit() == :cm
            end
            @testitem "fills cache" begin
                @test cached(3) == 9
            end
            @testitem "reads cache" begin
                @test cached(3) == 9
            end
            @testitem "moves" begin
                cd(mktempdir())
                @test true
            end
            @testitem "sets a variable" begin
                ENV["FLOWPKG_MODE"] = "fast"
                @test true
            end
            @testitem "independent" begin
                @test area(Square(2)) == 4
            end
            """
        pkg = fixture(dir, "FlowPkg", source, tests)
        r = record!(pkg)
        @test r.ok
        flows = R.read_flows(R.recording_file(pkg, R.FLOWS_FILE))
        @test flows == [
            R.Flow(R.FLOW_CODE, "pretty", "plain", "show at test/runtests.jl:3"),
            R.Flow(R.FLOW_CODE, "registers", "applies", "an anonymous function at test/runtests.jl:12"),
            R.Flow(R.FLOW_VALUE, "registers", "applies", "an anonymous function"),
            R.Flow(R.FLOW_STATE, "registers", "applies", "FlowPkg.REGISTRY"),
            R.Flow(R.FLOW_STATE, "sets unit", "reads unit", "FlowPkg.UNIT"),
            # A cache that gives what it would compute: a flow that changes nothing, told all the same.
            R.Flow(R.FLOW_STATE, "fills cache", "reads cache", "FlowPkg.CACHE"),
            R.Flow(R.FLOW_LEFT, "moves", "", "the current directory"),
            R.Flow(R.FLOW_LEFT, "sets a variable", "", "ENV[\"FLOWPKG_MODE\"]")]
        @test occursin("some test items may depend on others", r.output)
        @test all(f -> occursin(R.flow_text(f), r.output), flows)
        # The phases of the recording that look for them.
        phases = first.(recording(pkg).timing)
        @test "watching the process" in phases && "finding the flows" in phases
    end
end
