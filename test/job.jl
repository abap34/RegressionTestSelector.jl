@noskip @testitem "a job of CI records, selects, and records again when a file that it does not follow changes" setup=[Package, Processes, Command] begin
    mktempdir() do dir
        pkg = joinpath(dir, "Shapes")
        cp(joinpath(ROOT, "test", "fixtures", "Shapes"), pkg)
        project = joinpath(pkg, "Project.toml")
        write(project, replace(read(project, String), "path = \"../../..\"" => "path = $(repr(ROOT))"))
        output = joinpath(dir, "output")
        load_path = "@" * (Sys.iswindows() ? ";" : ":") * "@stdlib"
        # The app, from the environment of these tests, which has it.
        app = dirname(Base.active_project())
        # A job with the command line options `options` and the variables `github` of GitHub Actions.
        function job(options...; github=())
            rm(output; force=true)
            cmd = `$(Base.julia_cmd()) --startup-file=no --project=$app -m RegressionTestSelectorCLI ci $pkg $options`
            r = run_julia(cmd, CLI.GITHUB_OUTPUT => output, "JULIA_LOAD_PATH" => load_path,
                "JULIA_PKG_OFFLINE" => "true", github...)
            return (; r.ok, r.output, outputs=isfile(output) ? read(output, String) : "")
        end
        outputs(mode, updated, passed) = "mode=$mode\nupdated=$updated\npassed=$passed\n"

        first = job()
        @test first.ok
        @test first.outputs == outputs(:recorded, true, true)
        @test occursin("Every test item was run and recorded (no recording)", first.output)
        @test isfile(R.recording_file(pkg, R.TRACE_FILE)) && isfile(R.recording_file(pkg, R.FILES_FILE))
        digests = R.read_digests(R.recording_file(pkg, R.FILES_FILE))
        @test haskey(digests, "test/sides.txt")
        # The recording, in the package, is no file of it that the tests do not follow.
        @test !any(startswith(R.RECORDING_DIR), keys(digests))

        unchanged = job()
        @test unchanged.ok && unchanged.outputs == outputs(:skipped, false, true)

        edit!(pkg, "src/Shapes.jl", "area(s::Square) = s.a * s.a" => "area(s::Square) = s.a * s.a + 0")
        selected = job()
        @test selected.ok && selected.outputs == outputs(:selected, false, true)
        @test occursin("1 of 3 test items ran", selected.output)
        @test isfile(R.recording_file(pkg, R.REPORT_FILE))

        # The data that the snippet of two test items reads: every test item runs, and is recorded.
        write(joinpath(pkg, "test", "sides.txt"), "2.0\n1.0\n3.0\n")
        data = job()
        @test data.ok && data.outputs == outputs(:recorded, true, true)
        @test occursin("a file that the tests do not follow changed: test/sides.txt", data.output)

        # A file that the configuration of CI says no test reads.
        write(joinpath(pkg, "test", "sides.txt"), "2.0\n1.0\n4.0\n")
        ignored = job("--ignore=test/*.txt")
        @test ignored.ok && ignored.outputs == outputs(:skipped, false, true)
        write(joinpath(pkg, "test", "sides.txt"), "2.0\n1.0\n3.0\n")

        # A push to another branch than the default one selects; a push to the
        # default branch and a scheduled run record.
        push(branch) = (CLI.GITHUB_EVENT_NAME => CLI.EVENT_VALUES[CLI.PUSH_EVENT], CLI.GITHUB_REF => CLI.BRANCH_REF * branch)
        branch = job("--default-branch=main"; github=push("feature"))
        @test branch.ok && branch.outputs == outputs(:skipped, false, true)
        default = job("--default-branch=main"; github=push("main"))
        @test default.ok && default.outputs == outputs(:recorded, true, true)
        @test occursin("a push to the default branch records", default.output)
        scheduled = job("--default-branch="; github=(CLI.GITHUB_EVENT_NAME => CLI.EVENT_VALUES[CLI.SCHEDULE_EVENT],))
        @test scheduled.ok && scheduled.outputs == outputs(:recorded, true, true)
        @test occursin("a scheduled run records", scheduled.output)

        # A failing test item fails the job.
        edit!(pkg, "src/Shapes.jl", "s.a * s.a + 0" => "s.a * s.a + 1")
        failing = job()
        @test !failing.ok && failing.outputs == outputs(:selected, false, false)

        # A wrong command line runs nothing.
        wrong = run_julia(`$(Base.julia_cmd()) --startup-file=no --project=$app -m RegressionTestSelectorCLI ci`,
            "JULIA_LOAD_PATH" => load_path)
        @test !wrong.ok && occursin("required argument package was not provided", wrong.output)
    end
end
