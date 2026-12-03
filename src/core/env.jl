# The environment variables that the selector reads, and what their values
# mean: the process that runs the test items reads `EnvVars`, and the command
# line of a job of GitHub Actions reads `GitHubVars`.

# The names of the variables of `EnvVars`.
const ENV_MODE = "RTS_MODE"
const ENV_EXPLAIN = "RTS_EXPLAIN"
const ENV_SHUFFLE = "RTS_SHUFFLE"
const ENV_ASSUME = "RTS_ASSUME"

"""
    Mode

Which test items run (`ENV_MODE`): every one (`MODE_ALL`, when the variable
is not set); every one, and it is recorded (`MODE_RECORD`); the ones that a
change since the recording can affect (`MODE_SELECT`); none, after the
selection is made as with `MODE_SELECT` (`MODE_PLAN`).  The recording is a
file of the package (`TRACE_FILE` of `RECORDING_DIR`).
"""
@enum Mode MODE_ALL MODE_RECORD MODE_SELECT MODE_PLAN

# The value of `ENV_MODE` that asks for each mode but `MODE_ALL`.
const MODE_VALUES = Dict(MODE_RECORD => "record", MODE_SELECT => "select", MODE_PLAN => "plan")

"""
    Explain

Whether a selection writes for a person, before the test items run, what
changed and what each test item used (`ENV_EXPLAIN`, see `explain`): not
(`EXPLAIN_OFF`, also when the variable is not set), or so (`EXPLAIN_ON`).
"""
@enum Explain EXPLAIN_OFF EXPLAIN_ON

# The value of `ENV_EXPLAIN` that asks for each.
const EXPLAIN_VALUES = Dict(EXPLAIN_OFF => "off", EXPLAIN_ON => "on")

"""
    Shuffle

The order in which the test items run (`ENV_SHUFFLE`): the order of their
declarations (`SHUFFLE_OFF`, also when the variable is not set), or a random
order from a seed (`SHUFFLE_ON`).  A random order prints its seed, with
which it runs again.
"""
@enum Shuffle SHUFFLE_OFF SHUFFLE_ON

# The value of `ENV_SHUFFLE` that asks for each; an integer asks for
# `SHUFFLE_ON` with itself as the seed.
const SHUFFLE_VALUES = Dict(SHUFFLE_OFF => "off", SHUFFLE_ON => "on")

"""
    Assumption

What a recording may assume about the package, which it cannot check, so
that a selection runs fewer test items (`ENV_ASSUME`, a list separated by
commas; none when the variable is not set).  Without it, the selection runs
every test item that the change may affect when the assumption does not
hold.

- `ASSUME_WORKLOADS`: a precompile workload of PrecompileTools
  (`@compile_workload`, `@setup_workload`) leaves nothing behind but
  compiled code, as PrecompileTools means it to: no test item reads what it
  computed.  Then what only a workload ran is not code that ran when the
  package loaded (`loaded_without_workloads`).
- `ASSUME_DEPENDENTS`: the code of a package that depends on the package
  under test and that the tests load (`dependents`), which ran when that
  package was precompiled, computed nothing that a test item reads from the
  methods of the package under test.  Without it, a change of a method runs
  every test item when the tests load such a package.
- `ASSUME_MACROS`: a macro does nothing while it expands but return code (it
  counts nothing, registers nothing): a top-level statement that calls a
  macro of any module is classified by its expansion (`lowered`), and one
  that defines only methods is followed by them.  Without it, such a
  statement is code that ran when the package loaded, and a change of it
  runs every test item.
"""
@enum Assumption ASSUME_WORKLOADS ASSUME_DEPENDENTS ASSUME_MACROS

# The value of `ENV_ASSUME` that asks for each, and what separates them.
const ASSUME_VALUES = Dict(ASSUME_WORKLOADS => "workloads", ASSUME_DEPENDENTS => "dependents", ASSUME_MACROS => "macros")
const ASSUME_SEPARATOR = ','

"""
    EnvVars

What the environment variables ask the process that runs the test items
(`run_declared`) for: which test items run (`mode`, see `Mode`), whether a
selection explains itself (`explain`, see `Explain`), in which order the
test items run (`shuffle`, see `Shuffle`, with the `seed` of `SHUFFLE_ON`),
and what a recording assumes (`assume`, see `Assumption`, sorted).
"""
@kwdef struct EnvVars
    mode::Mode = MODE_ALL
    explain::Explain = EXPLAIN_OFF
    shuffle::Shuffle = SHUFFLE_OFF
    seed::UInt64 = 0
    assume::Tuple{Vararg{Assumption}} = ()
end

# The instance of an enum that `value` asks for, by the value that asks for
# each (`values`), or nothing.
enum_of(values::Dict{T,String}, value::AbstractString) where {T<:Enum} = findfirst(==(value), values)

# The values that ask for something, for an error that names them.
listed(values::Dict{<:Enum,String}) = join(sort!(collect(Base.values(values))), ", ")

"""
    parse_enum(name, values, unset, value) -> Enum

The instance of an enum that `value`, of the variable `name`, asks for, by
the value that asks for each (`values`): `unset` when it is empty.  Another
value is an error that names the values that ask for something.
"""
function parse_enum(name::String, values::Dict{T,String}, unset::T, value::AbstractString) where {T<:Enum}
    isempty(value) && return unset
    instance = enum_of(values, value)
    instance === nothing && error(name, " is one of ", listed(values), ", not ", repr(value))
    return instance
end

"""
    parse_shuffle(value) -> Tuple{Shuffle,UInt64}

The order that `value`, of `ENV_SHUFFLE`, asks for, with the seed of
`SHUFFLE_ON`: an integer is the seed, and the value of `SHUFFLE_ON` draws
one from `RandomDevice`, which leaves the global generator as it is.
"""
function parse_shuffle(value::AbstractString)
    seed = tryparse(UInt64, value)
    seed === nothing || return (SHUFFLE_ON, seed)
    shuffle = isempty(value) ? SHUFFLE_OFF : enum_of(SHUFFLE_VALUES, value)
    shuffle === nothing && error(ENV_SHUFFLE, " is one of ", listed(SHUFFLE_VALUES), " or a seed from 0 to ",
        typemax(UInt64), ", not ", repr(value))
    return (shuffle, shuffle == SHUFFLE_ON ? rand(Random.RandomDevice(), UInt64) : UInt64(0))
end

"""
    read_env(env) -> EnvVars

What the environment variables `env` (`ENV`, or a dictionary of them) ask
the process that runs the test items for.  A value that asks for nothing is
an error that names the values that do.
"""
function read_env(env::AbstractDict)
    shuffle, seed = parse_shuffle(get(env, ENV_SHUFFLE, ""))
    return EnvVars(; mode=parse_enum(ENV_MODE, MODE_VALUES, MODE_ALL, get(env, ENV_MODE, "")),
        explain=parse_enum(ENV_EXPLAIN, EXPLAIN_VALUES, EXPLAIN_OFF, get(env, ENV_EXPLAIN, "")), shuffle, seed,
        assume=parse_assumptions(get(env, ENV_ASSUME, "")))
end

"""
    parse_assumptions(value) -> Tuple{Vararg{Assumption}}

The assumptions that `value`, of `ENV_ASSUME`, asks for, sorted and each
once; another value is an error that names the ones that ask for something.
"""
function parse_assumptions(value::AbstractString)
    assumptions = Assumption[]
    for name in split(value, ASSUME_SEPARATOR)
        name = strip(name)
        isempty(name) && continue
        a = enum_of(ASSUME_VALUES, name)
        a === nothing && error(ENV_ASSUME, " is a list of ", listed(ASSUME_VALUES), " separated by ",
            repr(ASSUME_SEPARATOR), ", not ", repr(value))
        push!(assumptions, a)
    end
    return Tuple(sort!(unique!(assumptions)))
end

# The text of `assumptions` as `ENV_ASSUME` takes it.
assumptions_text(assumptions) = join((ASSUME_VALUES[a] for a in assumptions), ASSUME_SEPARATOR)

"""
    env_pairs(vars) -> Vector{Pair{String,String}}

The environment variables that ask another process for `vars`
(`read_env`): the ones whose value differs from what an unset variable
means.  A random order is asked for with its seed.
"""
function env_pairs(v::EnvVars)
    pairs = Pair{String,String}[]
    v.mode == MODE_ALL || push!(pairs, ENV_MODE => MODE_VALUES[v.mode])
    v.explain == EXPLAIN_OFF || push!(pairs, ENV_EXPLAIN => EXPLAIN_VALUES[v.explain])
    v.shuffle == SHUFFLE_ON && push!(pairs, ENV_SHUFFLE => string(v.seed))
    isempty(v.assume) || push!(pairs, ENV_ASSUME => assumptions_text(v.assume))
    return pairs
end

# The names of the variables of `GitHubVars`, which GitHub Actions sets for
# every step.
const GITHUB_ACTIONS = "GITHUB_ACTIONS"
const GITHUB_EVENT_NAME = "GITHUB_EVENT_NAME"
const GITHUB_REF = "GITHUB_REF"
const GITHUB_JOB = "GITHUB_JOB"
const GITHUB_OUTPUT = "GITHUB_OUTPUT"
const GITHUB_STEP_SUMMARY = "GITHUB_STEP_SUMMARY"

# The value of `GITHUB_ACTIONS` in GitHub Actions.
const GITHUB_ACTIONS_ON = "true"

"""
    GitHubEvent

The event that started a workflow of GitHub Actions (`GITHUB_EVENT_NAME`), as
far as a job tells them apart: a push (`PUSH_EVENT`), a scheduled run
(`SCHEDULE_EVENT`), or another one (`OTHER_EVENT`, also outside GitHub
Actions).
"""
@enum GitHubEvent OTHER_EVENT PUSH_EVENT SCHEDULE_EVENT

# The value of `GITHUB_EVENT_NAME` for each event but `OTHER_EVENT`.
const EVENT_VALUES = Dict(PUSH_EVENT => "push", SCHEDULE_EVENT => "schedule")

# The start of `GITHUB_REF` for a branch: `refs/heads/main`.
const BRANCH_REF = "refs/heads/"

"""
    GitHubVars

What GitHub Actions tells a step in its environment, which the command line
of a job reads (`RegressionTestSelectorCLI`):

- `actions`: whether the step runs in GitHub Actions (`GITHUB_ACTIONS` is
  `GITHUB_ACTIONS_ON`), where a line `::warning::<message>` of the output
  shows as a warning of the run.
- `event`: the event that started the workflow (`GITHUB_EVENT_NAME`, see
  `GitHubEvent`).
- `ref`: the branch or tag of the run, as `refs/heads/main` (`GITHUB_REF`).
- `job`: the id of the job in its workflow (`GITHUB_JOB`), or "".
- `output`: the file of what the step hands to the steps after it
  (`GITHUB_OUTPUT`), or "".
- `step_summary`: the file of what the page of the run shows
  (`GITHUB_STEP_SUMMARY`), or "".
"""
@kwdef struct GitHubVars
    actions::Bool = false
    event::GitHubEvent = OTHER_EVENT
    ref::String = ""
    job::String = ""
    output::String = ""
    step_summary::String = ""
end

"""
    read_github(env) -> GitHubVars

What GitHub Actions tells a step in the environment variables `env` (`ENV`,
or a dictionary of them).  Outside GitHub Actions, none is set.
"""
function read_github(env::AbstractDict)
    event = something(enum_of(EVENT_VALUES, get(env, GITHUB_EVENT_NAME, "")), OTHER_EVENT)
    return GitHubVars(; actions=get(env, GITHUB_ACTIONS, "") == GITHUB_ACTIONS_ON, event,
        ref=get(env, GITHUB_REF, ""), job=get(env, GITHUB_JOB, ""), output=get(env, GITHUB_OUTPUT, ""),
        step_summary=get(env, GITHUB_STEP_SUMMARY, ""))
end
