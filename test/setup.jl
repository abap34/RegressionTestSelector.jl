@testsnippet Package begin
    const R = RegressionTestSelector
    const ROOT = pkgdir(RegressionTestSelector)
    # The global `parts[end]` of the module whose path is the rest: `Q(:P, :T)` is `P.T`.
    Q(parts::Symbol...) = R.QualifiedName(parts[1:(end - 1)], parts[end])
end

@testsnippet Recordings begin
    # A file at `path` that begins as a recording does, with the header of
    # `Serialization`, and holds `values`, the first its version.
    function serialized_file(path, values...)
        open(path, "w") do io
            s = R.Serializer(io)
            R.Serialization.writeheader(s)
            foreach(v -> R.serialize(s, v), values)
        end
        return path
    end
end

@testsnippet Quiet begin
    # A test set that keeps what the test sets inside it found and reports
    # none of it to the test set around it: for a test item whose tests are
    # meant to fail.
    mutable struct Quiet <: Test.AbstractTestSet
        description::String
        results::Vector{Any}
        Quiet(description::AbstractString; _...) = new(String(description), Any[])
    end
    Test.record(ts::Quiet, result) = (push!(ts.results, result); result)
    Test.finish(ts::Quiet) = ts

    # The outcome of running `item` (`R.run_item`) apart from the test set
    # around it.  `TESTSET_PRINT_ENABLE` is not public; it keeps the failures
    # that are meant here from being printed.
    function quietly_run(item)
        outcome = Ref{Any}(nothing)
        Base.ScopedValues.@with Test.TESTSET_PRINT_ENABLE => false begin
            @testset Quiet "quietly" begin
                outcome[] = R.run_item(item, RegressionTestSelector)
            end
        end
        return outcome[]
    end

    # What a declaration (`@testitem`, `@noskip @testitem`, `@testsnippet`)
    # declares, without declaring it.
    declared(ex::Expr) = macroexpand(@__MODULE__, ex; recursive=false).args[2]

    # A test item that runs `body`, named `name`, after the snippets `setup`.
    item(name, body; setup=Symbol[]) = R.Item(name, "items.jl", 1, setup, false, Expr(:block, body))
end

@testsnippet Processes begin
    # The variables with which this process runs would make another Julia use
    # its environment, or its mode or order, or tell it that it runs in a job
    # of GitHub Actions (when these tests do).
    using RegressionTestSelectorCLI: RegressionTestSelectorCLI
    const INHERITED = ("JULIA_LOAD_PATH", "JULIA_PROJECT", R.ENV_MODE, R.ENV_EXPLAIN, R.ENV_SHUFFLE,
        RegressionTestSelectorCLI.GITHUB_ACTIONS, RegressionTestSelectorCLI.GITHUB_EVENT_NAME,
        RegressionTestSelectorCLI.GITHUB_REF, RegressionTestSelectorCLI.GITHUB_OUTPUT,
        RegressionTestSelectorCLI.GITHUB_STEP_SUMMARY)
    clean_env() = Dict(k => v for (k, v) in ENV if !(k in INHERITED))

    # Runs `cmd` with the variables `env` and none of the inherited ones:
    # whether it succeeded, and its output.
    function run_julia(cmd::Cmd, env::Pair{String,String}...)
        output = IOBuffer()
        ok = success(pipeline(addenv(setenv(cmd, clean_env()), env...); stdout=output, stderr=output))
        return (; ok, output=String(take!(output)))
    end

    fixture_uuid(name) = Base.UUID(parse(UInt128, bytes2hex(R.sha256(name))[1:32]; base=16))

    """
        fixture(dir, name, source, tests; imports="") -> String

    The directory of a package `name` under `dir`: its module holds
    `source`, and its `test/runtests.jl` uses it (and `imports`, as `, A, B`)
    and declares `tests`, which run when the process exits.  It needs no
    environment of its own: `run_tests` loads it with this checkout and the
    standard libraries.
    """
    function fixture(dir, name, source, tests; imports="")
        pkg = joinpath(dir, name)
        mkpath(joinpath(pkg, "src"))
        mkpath(joinpath(pkg, "test"))
        write(joinpath(pkg, "Project.toml"), "name = \"$name\"\nuuid = \"$(fixture_uuid(name))\"\nversion = \"0.1.0\"\n")
        write(joinpath(pkg, "src", "$name.jl"), "module $name\n$source\nend\n")
        write(joinpath(pkg, "test", "runtests.jl"), "using RegressionTestSelector, $name$imports\n$tests\n")
        return pkg
    end

    # Runs the tests of the package at `pkg` (`test/runtests.jl`, not through
    # `Pkg.test`), as `vars` asks.  `extra` are more environments to load
    # packages from.
    function run_tests(pkg, vars::R.EnvVars=R.EnvVars(); extra=String[])
        load_path = join([ROOT, pkg, extra..., "@stdlib"], Sys.iswindows() ? ';' : ':')
        cmd = `$(Base.julia_cmd()) --startup-file=no --project=$pkg $(joinpath(pkg, "test", "runtests.jl"))`
        return run_julia(cmd, "JULIA_LOAD_PATH" => load_path, R.env_pairs(vars)...)
    end

    # Records the package at `pkg`, into its recording directory.
    record!(pkg; extra=String[]) = run_tests(pkg, R.EnvVars(; mode=R.MODE_RECORD); extra)

    # The recording of the package at `pkg`.
    recording(pkg) = R.read_trace(R.recording_file(pkg, R.TRACE_FILE))
    # What the recorded test item `name` asks of the method tables or the names of modules.
    queries_of(trace, name) = R.recorded(trace, R.Reflection())[findfirst(i -> i.name == name, trace.items)]

    """
        read_plan(report) -> NamedTuple

    The scope of a selection, its reason, and the test items that run, by
    name with why, from its report.
    """
    function read_plan(report)
        r = R.read_report(report)
        return (; scope=R.SCOPE_VALUES[r.scope], r.reason, items=Dict(name => d.why for (name, d) in r.decisions if d.run))
    end

    # Applies `edit` (`old => new`, once) to the file `file` of `pkg`.
    function edit!(pkg, file, edit::Pair)
        path = joinpath(pkg, file)
        text = read(path, String)
        occursin(edit.first, text) || error("$file has no $(repr(edit.first))")
        write(path, replace(text, edit; count=1))
        return path
    end

    """
        planned(pkg, edits...; extra=String[]) -> NamedTuple

    What a selection against the recording of `pkg` runs (`read_plan`) after
    `edits` (`file => (old => new)`) of the files of `pkg`.  The files are
    as they were afterwards.
    """
    function planned(pkg, edits::Pair{String,<:Pair}...; extra=String[])
        originals = Dict(file => read(joinpath(pkg, file), String) for (file, _) in edits)
        report = R.recording_file(pkg, R.REPORT_FILE)
        rm(report; force=true)
        try
            foreach(((file, edit),) -> edit!(pkg, file, edit), edits)
            result = run_tests(pkg, R.EnvVars(; mode=R.MODE_PLAN); extra)
            result.ok || error("the selection failed:\n$(result.output)")
        finally
            foreach(((file, text),) -> write(joinpath(pkg, file), text), originals)
        end
        return read_plan(report)
    end

    # The names of the test items that a selection runs, sorted.
    chosen(plan) = sort!(collect(keys(plan.items)))
end
