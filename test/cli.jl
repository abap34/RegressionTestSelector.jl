@testsnippet Command begin
    using RegressionTestSelectorCLI
    const CLI = RegressionTestSelectorCLI
    options(args...) = CLI.parse_command(collect(String, args))
    # Options of a job of the package in `dir`.
    job_options(dir; default_branch="", assume=()) = CLI.JobOptions(dir, default_branch, String[], assume)
end

@testitem "the options of a job" setup=[Package, Command] begin
    o = options("ci", "pkg")
    @test o.pkgdir == abspath("pkg")
    @test o.default_branch == "" && o.ignore == String[] && o.assume == ()
    o = options("ci", "--ignore=docs/**", "/tmp/pkg", "--ignore=*.md", "--default-branch=main")
    @test o.pkgdir == "/tmp/pkg"
    @test o.default_branch == "main"
    @test o.ignore == ["docs/**", "*.md"]
    # A pattern may hold `=`.
    @test options("ci", "pkg", "--ignore=a=b").ignore == ["a=b"]
    # GitHub Actions gives no default branch in the event of a scheduled run.
    @test options("ci", "pkg", "--default-branch=").default_branch == ""
    @test options("ci", "pkg", "--assume=workloads").assume == (R.ASSUME_WORKLOADS,)
    @test options("ci", "pkg", "--assume=").assume == ()
end

@testitem "a wrong command line says what is wrong" setup=[Package, Command] begin
    for (args, problem) in ([] => "no command given", ["run", "pkg"] => "unknown command: run",
        ["ci"] => "required argument package was not provided",
        ["ci", "a", "b"] => "too many arguments",
        ["ci", "pkg", "--ignore="] => "--ignore needs a pattern",
        # When a job records is not an option.
        ["ci", "pkg", "--record=always"] => "unrecognized option --record",
        ["ci", "pkg", "--assume=everything"] => "--assume is a list of dependents, macros, workloads",
        ["ci", "pkg", "--always-record"] => "unrecognized option --always-record",
        ["prefix", "--keep=1"] => "unrecognized option --keep", ["prefix", "key=a"] => "too many arguments")
        err = try
            options(args...)
            nothing
        catch e
            e
        end
        @test err isa CLI.ArgParseError && occursin(problem, err.text)
    end
    # An option given twice is the last one.
    @test options("ci", "pkg", "--default-branch=main", "--default-branch=dev").default_branch == "dev"
    # The help is shown, and nothing runs.
    @test redirect_stdout(() -> options("--help"), devnull) === nothing
    @test redirect_stdout(() -> options("ci", "--help"), devnull) === nothing
end

@testitem "a job records on the default branch and in scheduled runs" setup=[Package, Command] begin
    forced(event, ref; default_branch="main") =
        CLI.forced_record(job_options("/p"; default_branch), CLI.GitHubVars(; event, ref))
    @test forced(CLI.PUSH_EVENT, "refs/heads/main") == "a push to the default branch records"
    @test forced(CLI.PUSH_EVENT, "refs/heads/feature") === nothing
    @test forced(CLI.PUSH_EVENT, "refs/tags/v1.0") === nothing
    @test forced(CLI.PUSH_EVENT, "refs/heads/main"; default_branch="") === nothing
    @test forced(CLI.OTHER_EVENT, "refs/pull/1/merge") === nothing
    # GitHub Actions runs a scheduled run on the default branch, and its event names no branch.
    @test forced(CLI.SCHEDULE_EVENT, "refs/heads/main"; default_branch="") == "a scheduled run records"
    # Outside GitHub Actions, no event forces a recording.
    @test CLI.forced_record(job_options("/p"), CLI.GitHubVars()) === nothing
end

@testitem "why a job records" setup=[Package, Command, Recordings] begin
    mktempdir() do dir
        mkpath(joinpath(dir, R.RECORDING_DIR))
        none = R.IgnoredPaths()
        no_event = CLI.GitHubVars()
        files = Dict("data.txt" => "1")
        reason(o, now, ignore=none) = CLI.record_reason(o, now, ignore, no_event)
        o = job_options(dir)
        @test reason(o, files) == "no recording"
        serialized_file(R.recording_file(dir, R.TRACE_FILE), "1")
        @test reason(o, files) == "the recording is of version 1, not $(R.TRACE_VERSION)"
        R.write_trace(R.recording_file(dir, R.TRACE_FILE), R.Trace())
        @test reason(o, files) == "the recording has no list of files"
        R.write_digests(R.recording_file(dir, R.FILES_FILE), files)
        @test reason(o, files) === nothing
        @test reason(o, Dict("data.txt" => "2")) == "a file that the tests do not follow changed: data.txt"
        @test reason(o, Dict{String,String}()) == "a file that the tests do not follow changed: data.txt"
        # A file that is ignored now does not count, also when it was recorded.
        @test reason(o, Dict{String,String}(), R.IgnoredPaths(["*.txt"])) === nothing
        # A recording that assumed what the job does not assume is recorded again.
        R.write_trace(R.recording_file(dir, R.TRACE_FILE), R.Trace(; assume=(R.ASSUME_WORKLOADS,)))
        @test reason(o, files) == "the recording assumes workloads, which this job does not"
        @test reason(job_options(dir; assume=(R.ASSUME_WORKLOADS,)), files) === nothing
        R.write_trace(R.recording_file(dir, R.TRACE_FILE), R.Trace())
        @test reason(job_options(dir; assume=(R.ASSUME_WORKLOADS,)), files) === nothing
        # A job that must record records whatever it finds.
        @test CLI.record_reason(o, files, none, CLI.GitHubVars(; event=CLI.SCHEDULE_EVENT)) == "a scheduled run records"
    end
end

@testitem "the report of a selection, read by the job" setup=[Package, Command] begin
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Expr(:block)) for n in ("a", "b", "c")]
    mktempdir() do dir
        s = R.Selection(R.SCOPE_SOME, "", Dict("a" => R.Decision(true, "new test item"), "b" => R.Decision(false, ""),
            "c" => R.Decision(true, "@noskip")))
        r = CLI.read_report(R.write_report(joinpath(dir, "some.tsv"), s, items, 0.1))
        @test r == (scope=R.SCOPE_SOME, reason="", ran=2, items=3)
        all = R.select_all(items, "another environment: X 1.0")
        @test CLI.read_report(R.write_report(joinpath(dir, "all.tsv"), all, items, 0.1)) ==
              (scope=R.SCOPE_ALL, reason="another environment: X 1.0", ran=3, items=3)
        @test CLI.read_report(joinpath(dir, "none.tsv")) === nothing
        recorded(name) = R.RecordedItem(name, "t.jl", 1, false, R.Outcome(1, 0, 0, 0, 0.0), Int[], Int[], Int[], Int[],
            Symbol[], "")
        trace = R.write_trace(joinpath(dir, "trace.jls"), R.Trace(; items=[recorded("a"), recorded("b")]))
        @test R.trace_item_count(trace) == 2
    end
end

@testitem "a recording of another version of the selector is warned of" setup=[Package, Command, Recordings] begin
    mktempdir() do dir
        trace = R.write_trace(joinpath(dir, "trace.jls"), R.Trace())
        @test CLI.version_warning(trace) === nothing
        serialized_file(trace, "1")
        w = CLI.version_warning(trace)
        @test w !== nothing && occursin("recordings are of version 1", w) && occursin("every job will record again", w)
        @test CLI.version_warning(joinpath(dir, "none.tsv")) === nothing
        # GitHub Actions shows a line `::warning::` as a warning of the run.
        @test CLI.warning_line("w", CLI.GitHubVars(; actions=true)) == "::warning::w"
        @test CLI.warning_line("w", CLI.GitHubVars()) == "Warning: w"
    end
end

@testitem "the key under which a job keeps its recordings" setup=[Package, Command] begin
    prefix(args...; job="test") = CLI.cache_prefix(options("prefix", args...), job)
    p = prefix()
    @test p == prefix("--project=.", "--key=")
    @test startswith(p, "rts-$(Sys.KERNEL)-$(Sys.ARCH)-$(VERSION)-$(Base.GIT_VERSION_INFO.commit_short)-")
    @test endswith(p, "-")
    # The job, the package directory and the key set the recordings apart, each
    # hashed to one length, so that no prefix is the start of another one.
    others = [prefix(; job="docs"), prefix(; job=""), prefix("--project=lib/A"), prefix("--project=lib/B"),
        [prefix("--key=$k") for k in ("d", "default-1", "a/b c", "a≊b")]...]
    @test allunique(vcat(p, others))
    @test all(q -> length(q) == length(p), others)
    # One package directory, however it is written.
    @test prefix("--project=lib/A") == prefix("--project=./lib/A/") == prefix("--project=$(abspath("lib/A"))")
    @test options("prefix", "--key=linux 1.15", "--project=lib/A") == CLI.PrefixOptions("lib/A", "linux 1.15")
    @test options("prefix") == CLI.PrefixOptions(CLI.DEFAULT_PROJECT, "")
    # The GitHub Action gives empty values.
    @test options("prefix", "--project=.", "--key=") == options("prefix")
    mktempdir() do dir
        output = joinpath(dir, "output")
        CLI.prefix_to_github(p, CLI.GitHubVars(; output))
        @test read(output, String) == "prefix=$p\n"
    end
end

@testitem "what a job tells GitHub Actions and prints" setup=[Package, Command] begin
    mktempdir() do dir
        output, summary = joinpath(dir, "output"), joinpath(dir, "summary")
        r = CLI.JobReport(CLI.JOB_SELECTED, true, false, "", 2, 5, 12.34, nothing)
        CLI.report_to_github(r, CLI.GitHubVars(; output, step_summary=summary))
        @test read(output, String) == "mode=selected\nupdated=false\npassed=true\n"
        @test occursin("2 of 5 test items ran", read(summary, String))
        # Nothing is written where GitHub Actions gives no file.
        CLI.report_to_github(r, CLI.GitHubVars())
        @test read(output, String) == "mode=selected\nupdated=false\npassed=true\n"
    end
    text(r) = sprint(show, MIME"text/plain"(), r)
    @test text(CLI.JobReport(CLI.JOB_RECORDED, true, true, "no recording", 3, 3, 1.0, nothing)) ==
          "Every test item was run and recorded (no recording).\nThe recording was written.\nPassed in 1.0 s."
    @test occursin("the recording was not written", text(CLI.JobReport(CLI.JOB_RECORDED, false, false, "no recording", nothing,
        nothing, 1.0, nothing)))
    @test startswith(text(CLI.JobReport(CLI.JOB_SKIPPED, true, false, "nothing that the test items used changed", 0, 3, 0.5,
        nothing)), "No test item was run: nothing that the test items used changed.")
    @test endswith(text(CLI.JobReport(CLI.JOB_SELECTED, false, false, "", 1, 3, 2.0, nothing)),
        "1 of 3 test items ran.\nFailed in 2.0 s.")
    @test occursin("Warning: w\n", text(CLI.JobReport(CLI.JOB_RECORDED, true, true, "no recording", 3, 3, 1.0, "w")))
end

@testitem "the module that the GitHub Action runs is the app, with an entry point" setup=[Package, Command] begin
    action = read(joinpath(ROOT, "action.yml"), String)
    entry = match(r"-m\s+([A-Za-z_][A-Za-z_0-9.]*)\s+ci\b", action)
    @test entry !== nothing && entry.captures[1] == string(nameof(CLI))
    @test occursin("$(nameof(CLI)) prefix --project=", action)
    @test isdefined(CLI, :main)
    @test isdefined(CLI, Symbol("#__main_is_entrypoint__#"))
    # The package declares the app.
    project = Base.parsed_toml(joinpath(pkgdir(CLI), "Project.toml"))
    @test haskey(project["apps"], CLI.APP)
end

@testitem "what GitHub Actions tells a step" setup=[Package, Command] begin
    @test CLI.read_github(Dict{String,String}()) == CLI.GitHubVars()
    @test CLI.GitHubVars() == CLI.GitHubVars(false, CLI.OTHER_EVENT, "", "", "", "")
    vars = CLI.read_github(Dict(CLI.GITHUB_ACTIONS => CLI.GITHUB_ACTIONS_ON, CLI.GITHUB_EVENT_NAME => CLI.EVENT_VALUES[CLI.PUSH_EVENT],
        CLI.GITHUB_REF => CLI.BRANCH_REF * "main", CLI.GITHUB_JOB => "test", CLI.GITHUB_OUTPUT => "o",
        CLI.GITHUB_STEP_SUMMARY => "s"))
    @test vars == CLI.GitHubVars(; actions=true, event=CLI.PUSH_EVENT, ref="refs/heads/main", job="test", output="o",
        step_summary="s")
    for event in (CLI.PUSH_EVENT, CLI.SCHEDULE_EVENT)
        @test CLI.read_github(Dict(CLI.GITHUB_EVENT_NAME => CLI.EVENT_VALUES[event])).event == event
    end
    # The events that a job does not tell apart.
    for name in ("pull_request", "workflow_dispatch", "")
        @test CLI.read_github(Dict(CLI.GITHUB_EVENT_NAME => name)).event == CLI.OTHER_EVENT
    end
    @test !CLI.read_github(Dict(CLI.GITHUB_ACTIONS => "false")).actions
end
