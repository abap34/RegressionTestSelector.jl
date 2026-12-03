@testitem "the variables of the test process are read into what they ask for" setup=[Package] begin
    @test R.read_env(Dict{String,String}()) == R.EnvVars()
    @test R.EnvVars() == R.EnvVars(R.MODE_ALL, R.EXPLAIN_OFF, R.SHUFFLE_OFF, UInt64(0), ())
    vars = R.read_env(Dict(R.ENV_MODE => R.MODE_VALUES[R.MODE_SELECT], R.ENV_EXPLAIN => R.EXPLAIN_VALUES[R.EXPLAIN_ON],
        R.ENV_SHUFFLE => "42"))
    @test vars == R.EnvVars(; mode=R.MODE_SELECT, explain=R.EXPLAIN_ON, shuffle=R.SHUFFLE_ON, seed=UInt64(42))
    # Each value asks for its instance.
    for (mode, value) in R.MODE_VALUES
        @test R.read_env(Dict(R.ENV_MODE => value)).mode == mode
    end
    for (explain, value) in R.EXPLAIN_VALUES
        @test R.read_env(Dict(R.ENV_EXPLAIN => value)).explain == explain
    end
end

@testitem "a variable of the test process that asks for nothing says what it may be" setup=[Package] begin
    for value in ("all", "Record", "run")
        @test_throws "$(R.ENV_MODE) is one of plan, record, select, not $(repr(value))" R.read_env(Dict(R.ENV_MODE => value))
    end
    for value in ("1", "true", "yes", "ON")
        @test_throws "$(R.ENV_EXPLAIN) is one of off, on, not $(repr(value))" R.read_env(Dict(R.ENV_EXPLAIN => value))
    end
end

@testitem "the order of the test items, with the seed of a random one" setup=[Package] begin
    @test R.parse_shuffle("") == (R.SHUFFLE_OFF, UInt64(0))
    @test R.parse_shuffle(R.SHUFFLE_VALUES[R.SHUFFLE_OFF]) == (R.SHUFFLE_OFF, UInt64(0))
    @test R.parse_shuffle("42") == (R.SHUFFLE_ON, UInt64(42))
    @test R.parse_shuffle("0") == (R.SHUFFLE_ON, UInt64(0))
    @test R.parse_shuffle(string(typemax(UInt64))) == (R.SHUFFLE_ON, typemax(UInt64))
    @test first(R.parse_shuffle(R.SHUFFLE_VALUES[R.SHUFFLE_ON])) == R.SHUFFLE_ON
    # Drawing a seed leaves the global generator as it is.
    R.Random.seed!(1)
    state = copy(R.Random.default_rng())
    R.parse_shuffle(R.SHUFFLE_VALUES[R.SHUFFLE_ON])
    @test R.Random.default_rng() == state
    for wrong in ("-1", "1.5", "true", "ON", "random", string(typemax(UInt64)) * "0")
        @test_throws "$(R.ENV_SHUFFLE) is one of off, on or a seed" R.parse_shuffle(wrong)
    end
end

@testitem "the variables that ask another process for the same" setup=[Package] begin
    @test R.env_pairs(R.EnvVars()) == Pair{String,String}[]
    for vars in (R.EnvVars(; mode=R.MODE_RECORD), R.EnvVars(; shuffle=R.SHUFFLE_ON, seed=UInt64(0)),
        R.EnvVars(; mode=R.MODE_PLAN, explain=R.EXPLAIN_ON, shuffle=R.SHUFFLE_ON, seed=typemax(UInt64)))
        @test R.read_env(Dict(R.env_pairs(vars))) == vars
    end
    @test R.env_pairs(R.EnvVars(; mode=R.MODE_SELECT, shuffle=R.SHUFFLE_ON, seed=UInt64(7))) ==
          [R.ENV_MODE => R.MODE_VALUES[R.MODE_SELECT], R.ENV_SHUFFLE => "7"]
    assuming = R.EnvVars(; mode=R.MODE_RECORD, assume=(R.ASSUME_WORKLOADS,))
    @test R.read_env(Dict(R.env_pairs(assuming))) == assuming
    @test R.env_pairs(assuming) == [R.ENV_MODE => R.MODE_VALUES[R.MODE_RECORD], R.ENV_ASSUME => R.ASSUME_VALUES[R.ASSUME_WORKLOADS]]
end

@testitem "the assumptions of a recording, each once, and what they may be" setup=[Package] begin
    workloads = R.ASSUME_VALUES[R.ASSUME_WORKLOADS]
    @test R.parse_assumptions("") == ()
    @test R.parse_assumptions(workloads) == (R.ASSUME_WORKLOADS,)
    @test R.parse_assumptions(" $workloads , $workloads,") == (R.ASSUME_WORKLOADS,)
    @test R.read_env(Dict(R.ENV_ASSUME => workloads)).assume == (R.ASSUME_WORKLOADS,)
    @test R.assumptions_text((R.ASSUME_WORKLOADS,)) == workloads
    for wrong in ("workload", "all", "$workloads;other")
        @test_throws "$(R.ENV_ASSUME) is a list of $(R.listed(R.ASSUME_VALUES)) separated by ','" R.parse_assumptions(wrong)
    end
end

@testitem "what GitHub Actions tells a step" setup=[Package] begin
    @test R.read_github(Dict{String,String}()) == R.GitHubVars()
    @test R.GitHubVars() == R.GitHubVars(false, R.OTHER_EVENT, "", "", "", "")
    vars = R.read_github(Dict(R.GITHUB_ACTIONS => R.GITHUB_ACTIONS_ON, R.GITHUB_EVENT_NAME => R.EVENT_VALUES[R.PUSH_EVENT],
        R.GITHUB_REF => R.BRANCH_REF * "main", R.GITHUB_JOB => "test", R.GITHUB_OUTPUT => "o",
        R.GITHUB_STEP_SUMMARY => "s"))
    @test vars == R.GitHubVars(; actions=true, event=R.PUSH_EVENT, ref="refs/heads/main", job="test", output="o",
        step_summary="s")
    for event in (R.PUSH_EVENT, R.SCHEDULE_EVENT)
        @test R.read_github(Dict(R.GITHUB_EVENT_NAME => R.EVENT_VALUES[event])).event == event
    end
    # The events that a job does not tell apart.
    for name in ("pull_request", "workflow_dispatch", "")
        @test R.read_github(Dict(R.GITHUB_EVENT_NAME => name)).event == R.OTHER_EVENT
    end
    @test !R.read_github(Dict(R.GITHUB_ACTIONS => "false")).actions
end
