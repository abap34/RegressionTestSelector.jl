@testitem "a copy that runs one test item alone keeps the test file under another name" setup=[Bench] begin
    dir = package_with("Project.toml" => "name = \"P\"\n", "src/P.jl" => "module P\nend\n",
        "test/runtests.jl" => "@testitem \"t\" begin\nend\n")
    copy = B.alone_copy(dir, joinpath(mktempdir(), "alone"))
    @test read(joinpath(copy, B.EVERY_ITEM_FILE), String) == "@testitem \"t\" begin\nend\n"
    @test read(joinpath(copy, B.TEST_FILE), String) == B.ALONE_TEST_FILE
    @test occursin(B.ALONE_ITEM, B.ALONE_TEST_FILE)
    @test B.in_alone_copy(B.Edit(B.TEST_FILE, 1:0, "x")) == B.Edit(B.EVERY_ITEM_FILE, 1:0, "x")
    @test B.in_alone_copy(B.Rewrite("src/P.jl", nothing)) == B.Rewrite("src/P.jl", nothing)
    @test_throws ErrorException B.alone_copy(copy, joinpath(mktempdir(), "again"))
end

@testitem "the recordings alone say whether the outcome or the trace changed" setup=[Traces] begin
    @test B.alone_verdict(trace(), trace(; passed=false)) == B.ALONE_OUTCOME
    @test B.alone_verdict(trace(), trace(; code="other")) == B.ALONE_TRACE
    @test B.alone_verdict(trace(), trace()) == B.ALONE_SAME
    @test B.alone_verdict(nothing, trace()) == B.ALONE_NO_RECORDING
end

@noskip @testitem "a test item recorded alone is the only one in its recording" setup=[Bench] begin
    fixture = joinpath(pkgdir(B), "fixtures", "Inventory")
    copy = B.alone_copy(fixture, joinpath(mktempdir(), "alone"))
    runs = B.AloneRuns(copy, mktempdir())
    t = B.record_alone(runs, "heavy", "base", mktempdir(), B.Limits(600.0, 8 * 2^30), ())
    @test t !== nothing && t.passed
    @test length(readdir(runs.dir)) == 1
    traces = B.item_traces(B.RTS.read_trace(joinpath(runs.dir, only(readdir(runs.dir)))))
    @test collect(keys(traces)) == ["heavy"]
end
