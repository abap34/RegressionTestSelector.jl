@noskip @testitem "a run that is too long is stopped, with the processes that it started" setup=[Bench] begin
    log = tempname()
    started = time()
    # A duration that no other process sleeps for, to find these by.
    f = B.run_limited(`sh -c "sleep 31.7 & sleep 31.7"`, log, B.Limits(1.0, 2^30))
    @test f.ending == B.TIMED_OUT
    @test !f.success
    @test time() - started < 10
    @test isempty(read(ignorestatus(`pgrep -fx "sleep 31.7"`), String))
end

@noskip @testitem "a run whose processes hold too much memory is stopped" setup=[Bench] begin
    script = "x = ones(UInt8, 512 * 2^20); sleep(30)"
    f = B.run_limited(`$(Base.julia_cmd()) --startup-file=no -e $script`, tempname(), B.Limits(60.0, 256 * 2^20))
    @test f.ending == B.OUT_OF_MEMORY
    @test f.peak_memory > 256 * 2^20
end

@noskip @testitem "a run that ends by itself says whether it succeeded, and keeps its output" setup=[Bench] begin
    log = tempname()
    ok = B.run_limited(addenv(`sh -c 'echo $GREETING'`, "GREETING" => "hello"), log, B.Limits(60.0, 2^30))
    @test ok.ending == B.ENDED && ok.success
    @test read(log, String) == "hello\n"
    failed = B.run_limited(`sh -c "exit 3"`, tempname(), B.Limits(60.0, 2^30))
    @test failed.ending == B.ENDED && !failed.success
end
