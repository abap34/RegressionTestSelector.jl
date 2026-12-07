@testsnippet Traces begin
    const B = RegressionTestSelectorBenchmark

    trace(; passed=true, methods=Dict("area(::Square)" => "d1"), signatures=Set(["area(::Square)"]), code="area(s)",
          queries=Set{String}()) = B.ItemTrace(passed, methods, signatures, code, queries)
end

@testitem "a verdict says what a selection did to a test item" setup=[Traces] begin
    same = trace()
    failing = trace(; passed=false)
    other = trace(; methods=Dict("area(::Square)" => "d1", "perimeter(::Square)" => "d2"))
    @test B.verdict(same, trace(), false, false) == B.SKIPPED
    @test B.verdict(same, failing, false, false) == B.MISSED
    @test B.verdict(same, failing, false, true) == B.MISSED
    @test B.verdict(same, other, false, false) == B.MISSED_TRACE
    @test B.verdict(same, other, false, true) == B.SKIPPED_NOISY
    @test B.verdict(same, other, true, false) == B.NEEDED
    @test B.verdict(same, failing, true, false) == B.NEEDED
    @test B.verdict(same, trace(), true, false) == B.WASTED
    @test B.verdict(nothing, same, true, false) == B.NEW_CHOSEN
    @test B.verdict(nothing, same, false, false) == B.NEW_MISSED
end

@testitem "a method whose digest changed is a different trace" setup=[Traces] begin
    @test !B.same_trace(trace(), trace(; methods=Dict("area(::Square)" => "d2")))
    @test B.same_trace(trace(; passed=false), trace())
    @test B.difference(trace(), trace(; methods=Dict("area(::Square)" => "d2"), passed=false)) ==
          ["~outcome fails", "~method area(::Square)"]
    @test B.difference(trace(), trace(; signatures=Set(["area(::Circle)"]), queries=Set(["1 P f"]), code="x")) ==
          ["~code", "+call area(::Circle)", "-call area(::Square)", "+query 1 P f"]
end

@testitem "verdicts judge the test items of the truth" setup=[Traces] begin
    base = Dict("a" => trace(), "b" => trace(), "c" => trace())
    truth = Dict("a" => trace(; passed=false), "b" => trace(), "c" => trace(; code="changed"), "d" => trace())
    v = B.verdicts(base, truth, Set(["c"]), Set{String}())
    @test v == Dict("a" => B.MISSED, "b" => B.SKIPPED, "c" => B.NEEDED, "d" => B.NEW_MISSED)
end

@testitem "the test items whose traces differ between recordings are noisy" setup=[Traces] begin
    first_recording = Dict("a" => trace(), "b" => trace())
    second = Dict("a" => trace(), "b" => trace(; signatures=Set(["area(::Circle)"])))
    noisy = B.noisy_items([first_recording, second, first_recording])
    @test noisy == Dict("b" => ["recording 2: +call area(::Circle)", "recording 2: -call area(::Square)"])
end
