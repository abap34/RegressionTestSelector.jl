@noskip @testitem "a job of CI records, selects, and records again when a file that it does not follow changes" setup=[Package, Processes] begin
    mktempdir() do dir
        pkg = joinpath(dir, "Shapes")
        cp(joinpath(ROOT, "test", "fixtures", "Shapes"), pkg)
        project = joinpath(pkg, "Project.toml")
        write(project, replace(read(project, String), "path = \"../../..\"" => "path = $(repr(ROOT))"))
        recording = joinpath(dir, "recording")
        output = joinpath(dir, "output")
        load_path = "@" * (Sys.iswindows() ? ";" : ":") * "@stdlib"
        # A job with the command line options `options` and the variables `github` of GitHub Actions.
        function job(options...; github=())
            rm(output; force=true)
            cmd = `$(Base.julia_cmd()) --startup-file=no --project=$ROOT -m RegressionTestSelector.CLI ci $pkg
                   --recording=$recording $options`
            r = run_julia(cmd, R.CLI.GITHUB_OUTPUT => output, "JULIA_LOAD_PATH" => load_path,
                "JULIA_PKG_OFFLINE" => "true", github...)
            return (; r.ok, r.output, outputs=isfile(output) ? read(output, String) : "")
        end
        outputs(mode, updated, passed) = "mode=$mode\nupdated=$updated\npassed=$passed\n"

        first = job()
        @test first.ok
        @test first.outputs == outputs(:recorded, true, true)
        @test occursin("Every test item was run and recorded (no recording)", first.output)
        @test isfile(joinpath(recording, R.CLI.TRACE_FILE)) && isfile(joinpath(recording, R.CLI.FILES_FILE))
        @test haskey(R.read_digests(joinpath(recording, R.CLI.FILES_FILE)), "test/sides.txt")

        unchanged = job()
        @test unchanged.ok && unchanged.outputs == outputs(:skipped, false, true)

        edit!(pkg, "src/Shapes.jl", "area(s::Square) = s.a * s.a" => "area(s::Square) = s.a * s.a + 0")
        selected = job()
        @test selected.ok && selected.outputs == outputs(:selected, false, true)
        @test occursin("1 of 3 test items ran", selected.output)

        # The data that the snippet of two test items reads: every test item runs, and is recorded.
        write(joinpath(pkg, "test", "sides.txt"), "2.0\n1.0\n3.0\n")
        data = job()
        @test data.ok && data.outputs == outputs(:recorded, true, true)
        @test occursin("a file that the tests do not follow changed: test/sides.txt", data.output)

        # A file that the configuration of CI says no test reads.
        write(joinpath(pkg, "test", "sides.txt"), "2.0\n1.0\n4.0\n")
        ignored = job("--ignore=test/*.txt")
        @test ignored.ok && ignored.outputs == outputs(:skipped, false, true)

        always = job("--record=always")
        @test always.ok && always.outputs == outputs(:recorded, true, true)
        @test occursin("asked to record", always.output)

        # A push to another branch than the default one selects; a scheduled run records.
        branch = job("--default-branch=main";
            github=(R.CLI.GITHUB_EVENT_NAME => "push", R.CLI.GITHUB_REF => "refs/heads/feature"))
        @test branch.ok && branch.outputs == outputs(:skipped, false, true)
        scheduled = job("--default-branch="; github=(R.CLI.GITHUB_EVENT_NAME => "schedule",))
        @test scheduled.ok && scheduled.outputs == outputs(:recorded, true, true)
        @test occursin("a scheduled run records", scheduled.output)

        # A failing test item fails the job.
        edit!(pkg, "src/Shapes.jl", "s.a * s.a + 0" => "s.a * s.a + 1")
        failing = job()
        @test !failing.ok && failing.outputs == outputs(:selected, false, false)

        # A wrong command line runs nothing.
        wrong = run_julia(`$(Base.julia_cmd()) --startup-file=no --project=$ROOT -m RegressionTestSelector.CLI ci $pkg`,
            "JULIA_LOAD_PATH" => load_path)
        @test !wrong.ok && occursin("give the directory of the recording", wrong.output)
    end
end
