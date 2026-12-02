@testsnippet Command begin
    const CLI = R.CLI
    options(args...) = CLI.JobOptions(collect(String, args))
    # Options of a job in `dir`, recording into `recording`.
    job_options(dir, recording; record=CLI.RECORD_AUTO, default_branch="") =
        CLI.JobOptions(dir, recording, record, default_branch, String[])
end

@testitem "the options of a job" setup=[Package, Command] begin
    o = options("ci", "pkg", "--recording=rec")
    @test o.pkgdir == abspath("pkg") && o.recording == abspath("rec")
    @test o.record == CLI.RECORD_AUTO && o.default_branch == "" && o.ignore == String[]
    o = options("ci", "--ignore=docs/**", "pkg", "--record=always", "--recording=/tmp/rec", "--ignore=*.md",
        "--default-branch=main")
    @test o.record == CLI.RECORD_ALWAYS && o.default_branch == "main"
    @test o.ignore == ["docs/**", "*.md"]
    @test o.recording == "/tmp/rec"
    @test options("ci", "pkg", "--recording=rec", "--record=never").record == CLI.RECORD_NEVER
    # A pattern may hold `=`.
    @test options("ci", "pkg", "--recording=rec", "--ignore=a=b").ignore == ["a=b"]
    # GitHub Actions gives no default branch in the event of a scheduled run.
    @test options("ci", "pkg", "--recording=rec", "--default-branch=").default_branch == ""
end

@testitem "a wrong command line says what is wrong, and how to write it" setup=[Package, Command] begin
    for (args, problem) in ([] => "the command is `ci` or `prefix`", ["run", "pkg"] => "the command is `ci` or `prefix`",
        ["ci", "--recording=rec"] => "give one package directory",
        ["ci", "a", "b", "--recording=rec"] => "give one package directory",
        ["ci", "pkg"] => "give the directory of the recording",
        ["ci", "pkg", "--recording="] => "give the directory of the recording",
        ["ci", "pkg", "--recording=a", "--recording=b"] => "--recording is given twice",
        ["ci", "pkg", "--recording=rec", "--ignore="] => "--ignore needs a pattern",
        ["ci", "pkg", "--recording=rec", "--record=sometimes"] => "--record is one of auto, always, never",
        ["ci", "pkg", "--recording=rec", "--record=always", "--record=never"] => "--record is given twice",
        ["ci", "pkg", "--recording=rec", "--keep=1"] => "unknown option --keep",
        ["ci", "pkg", "--recording=rec", "--always-record"] => "unknown option --always-record")
        err = try
            options(args...)
            nothing
        catch e
            e
        end
        @test err isa ArgumentError
        @test err !== nothing && occursin(problem, err.msg) && occursin("usage:", err.msg)
    end
    for args in ([], ["prefix"], ["prefix", "--key"], ["prefix", "--key=a", "--key=b"], ["prefix", "key=a"])
        @test_throws "give the key" CLI.prefix_key(collect(String, args))
    end
end

@testitem "a job records on the default branch and in scheduled runs" setup=[Package, Command] begin
    forced(record, event, ref; default_branch="main") =
        CLI.forced_record(job_options("/p", "/r"; record, default_branch),
            Dict(CLI.GITHUB_EVENT_NAME => event, CLI.GITHUB_REF => ref))
    @test forced(CLI.RECORD_AUTO, "push", "refs/heads/main") == "a push to the default branch records"
    @test forced(CLI.RECORD_AUTO, "push", "refs/heads/feature") === nothing
    @test forced(CLI.RECORD_AUTO, "push", "refs/tags/v1.0") === nothing
    @test forced(CLI.RECORD_AUTO, "push", "refs/heads/main"; default_branch="") === nothing
    @test forced(CLI.RECORD_AUTO, "pull_request", "refs/pull/1/merge") === nothing
    # GitHub Actions runs a scheduled run on the default branch, and its event names no branch.
    @test forced(CLI.RECORD_AUTO, "schedule", "refs/heads/main"; default_branch="") == "a scheduled run records"
    @test forced(CLI.RECORD_ALWAYS, "pull_request", "refs/pull/1/merge") == "asked to record"
    @test forced(CLI.RECORD_NEVER, "schedule", "refs/heads/main") === nothing
    @test forced(CLI.RECORD_NEVER, "push", "refs/heads/main") === nothing
    # Outside GitHub Actions, no event forces a recording.
    @test CLI.forced_record(job_options("/p", "/r"), Dict{String,String}()) === nothing
end

@testitem "why a job records" setup=[Package, Command] begin
    mktempdir() do dir
        rec = joinpath(dir, "rec")
        mkpath(rec)
        none = R.IgnoredPaths()
        no_event = Dict{String,String}()
        files = Dict("data.txt" => "1")
        reason(o, now, ignore=none) = CLI.record_reason(o, now, ignore, no_event)
        o = job_options(dir, rec)
        @test reason(job_options(dir, rec; record=CLI.RECORD_ALWAYS), files) == "asked to record"
        @test reason(o, files) == "no recording"
        write(joinpath(rec, CLI.TRACE_FILE), "V\t1\n")
        @test reason(o, files) == "the recording is of version 1, not $(R.TRACE_VERSION)"
        write(joinpath(rec, CLI.TRACE_FILE), "V\t$(R.TRACE_VERSION)\n")
        @test reason(o, files) == "the recording has no list of files"
        R.write_digests(joinpath(rec, CLI.FILES_FILE), files)
        @test reason(o, files) === nothing
        @test reason(o, Dict("data.txt" => "2")) == "a file that the tests do not follow changed: data.txt"
        @test reason(o, Dict{String,String}()) == "a file that the tests do not follow changed: data.txt"
        # A file that is ignored now does not count, also when it was recorded.
        @test reason(o, Dict{String,String}(), R.IgnoredPaths(["*.txt"])) === nothing
        # A job that must record records whatever it finds.
        @test CLI.record_reason(o, files, none, Dict(CLI.GITHUB_EVENT_NAME => "schedule")) == "a scheduled run records"
    end
end

@testitem "a recording inside the package is not a file of it" setup=[Package, Command] begin
    @test CLI.recording_inside(job_options("/p", "/p/.rts")) == [".rts"]
    @test CLI.recording_inside(job_options("/p", "/q/rts")) == String[]
    @test CLI.recording_inside(job_options("/p", "/p")) == String[]
end

@testitem "the report of a selection, read by the job" setup=[Package, Command] begin
    items = [R.Item(n, "t.jl", 1, Symbol[], false, Expr(:block)) for n in ("a", "b", "c")]
    mktempdir() do dir
        s = R.Selection(:some, "", Dict("a" => R.Decision(true, "new test item"), "b" => R.Decision(false, ""),
            "c" => R.Decision(true, "@noskip")))
        r = CLI.read_report(R.write_report(joinpath(dir, "some.tsv"), s, items, 0.1))
        @test r == (scope="some", reason="", ran=2, items=3)
        all = R.select_all(items, "another environment: X 1.0")
        @test CLI.read_report(R.write_report(joinpath(dir, "all.tsv"), all, items, 0.1)) ==
              (scope="all", reason="another environment: X 1.0", ran=3, items=3)
        @test CLI.read_report(joinpath(dir, "none.tsv")) === nothing
        trace = joinpath(dir, "trace.tsv")
        write(trace, "V\t3\nI\ta\nI\tb\nM\tI\n")
        @test CLI.count_items(trace) == 2
    end
end

@testitem "a recording of another version of the selector is warned of" setup=[Package, Command] begin
    mktempdir() do dir
        trace = joinpath(dir, "trace.tsv")
        write(trace, "V\t$(R.TRACE_VERSION)\n")
        @test CLI.version_warning(trace) === nothing
        write(trace, "V\t1\n")
        w = CLI.version_warning(trace)
        @test w !== nothing && occursin("recordings are of version 1", w) && occursin("every job will record again", w)
        @test CLI.version_warning(joinpath(dir, "none.tsv")) === nothing
        # GitHub Actions shows a line `::warning::` as a warning of the run.
        @test CLI.warning_line("w", Dict(CLI.GITHUB_ACTIONS => "true")) == "::warning::w"
        @test CLI.warning_line("w", Dict{String,String}()) == "Warning: w"
    end
end

@testitem "the key under which a job keeps its recordings" setup=[Package, Command] begin
    p = CLI.cache_prefix("default")
    @test p == CLI.cache_prefix("default")
    @test startswith(p, "rts-$(Sys.KERNEL)-$(Sys.ARCH)-$(VERSION)-$(Base.GIT_VERSION_INFO.commit_short)-")
    @test endswith(p, "-")
    # A key is hashed to one length, so that no prefix is the start of another one.
    others = [CLI.cache_prefix(k) for k in ("", "d", "default-1", "a/b c", "a≊b")]
    @test allunique(vcat(p, others))
    @test all(q -> length(q) == length(p), others)
    @test CLI.prefix_key(["prefix", "--key=linux 1.15"]) == "linux 1.15"
    mktempdir() do dir
        output = joinpath(dir, "output")
        CLI.prefix_to_github(p, Dict(CLI.GITHUB_OUTPUT => output))
        @test read(output, String) == "prefix=$p\n"
    end
end

@testitem "what a job tells GitHub Actions and prints" setup=[Package, Command] begin
    mktempdir() do dir
        output, summary = joinpath(dir, "output"), joinpath(dir, "summary")
        r = CLI.JobReport(:selected, true, false, "", 2, 5, 12.34, nothing)
        CLI.report_to_github(r, Dict(CLI.GITHUB_OUTPUT => output, CLI.GITHUB_STEP_SUMMARY => summary))
        @test read(output, String) == "mode=selected\nupdated=false\npassed=true\n"
        @test occursin("2 of 5 test items ran", read(summary, String))
        # Nothing is written where GitHub Actions gives no file.
        CLI.report_to_github(r, Dict{String,String}())
        @test read(output, String) == "mode=selected\nupdated=false\npassed=true\n"
    end
    text(r) = sprint(show, MIME"text/plain"(), r)
    @test text(CLI.JobReport(:recorded, true, true, "no recording", 3, 3, 1.0, nothing)) ==
          "Every test item was run and recorded (no recording).\nThe recording was written.\nPassed in 1.0 s."
    @test occursin("the recording was not written", text(CLI.JobReport(:recorded, false, false, "asked to record", nothing,
        nothing, 1.0, nothing)))
    @test startswith(text(CLI.JobReport(:skipped, true, false, "nothing that the test items used changed", 0, 3, 0.5,
        nothing)), "No test item was run: nothing that the test items used changed.")
    @test endswith(text(CLI.JobReport(:selected, false, false, "", 1, 3, 2.0, nothing)),
        "1 of 3 test items ran.\nFailed in 2.0 s.")
    @test occursin("Warning: w\n", text(CLI.JobReport(:recorded, true, true, "no recording", 3, 3, 1.0, "w")))
end

@testitem "the module that the GitHub Action runs has an entry point" setup=[Package] begin
    action = read(joinpath(ROOT, "action.yml"), String)
    entry = match(r"-m\s+([A-Za-z_][A-Za-z_0-9.]*)\s+ci\b", action)
    @test entry !== nothing && entry.captures[1] == "RegressionTestSelector.CLI"
    @test occursin("RegressionTestSelector.CLI prefix --key=", action)
    @test isdefined(R.CLI, :main)
    @test isdefined(R.CLI, Symbol("#__main_is_entrypoint__#"))
end
