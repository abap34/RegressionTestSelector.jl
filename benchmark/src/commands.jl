# The command line of the benchmarks.

const APP = "julia --project=benchmark -m RegressionTestSelectorBenchmark"
const RUN_COMMAND = "run"
const CHANGES_COMMAND = "changes"
const SUMMARY_COMMAND = "summary"
const SUITE_COMMAND = "suite"
const PACKAGE = "package"
const WORK = "work"
const WORKS = "works"
const ASSUME = "--assume"
const REPEATS = "--repeats"
const PER_GROUP = "--per-group"
const SEED = "--seed"
const LIMIT = "--limit"
const OPERATORS = "--operators"
const HISTORY = "--history"
const COMMITS = "--commits"
const ALONE_LIMIT = "--alone"
const CATALOG_OPTION = "--catalog"
const ONLY = "--only"
const KINDS = "--kinds"
const MEMORY = "--memory-gib"
const OUT = "--out"

# Where `parse_args` tells which command was given, and puts the value of an option.
const COMMAND_KEY = "%COMMAND%"
value_key(option::String) = String(lstrip(option, '-'))

# What separates the operators of `--operators`.
const LIST_SEPARATOR = ','

function command_settings()
    s = ArgParseSettings(; prog=APP, exc_handler=ArgParse.debug_handler, exit_after_help=false,
        description="Benchmarks of RegressionTestSelector: changes of a package whose tests are test items, each " *
                    "judged against a run of every test item.")
    operators = join(sort!(collect(values(OPERATOR_VALUES))), ", ")
    add_arg_table!(s,
        RUN_COMMAND, Dict(:action => :command, :help => "record the package without a change, then judge the " *
            "selection of each change; an earlier run in the work directory goes on"),
        CHANGES_COMMAND, Dict(:action => :command, :help => "list the changes that `run` would make"),
        SUMMARY_COMMAND, Dict(:action => :command, :help => "write the tables of what runs found, in Markdown"),
        SUITE_COMMAND, Dict(:action => :command, :help => "clone the real packages of a catalog, patch their tests " *
            "into test items, run their benchmarks, and write the tables; an earlier suite in the work directory goes on"))
    selection = (
        PER_GROUP, Dict(:arg_type => Int, :default => 8, :help => "at most this many changes of each operator and region"),
        SEED, Dict(:arg_type => Int, :default => 1, :help => "the random seed that draws the changes"),
        LIMIT, Dict(:arg_type => Int, :default => typemax(Int), :help => "at most this many changes in all"),
        OPERATORS, Dict(:default => "", :help => "the operators of the changes, separated by commas: $operators " *
            "(all when empty)"),
        HISTORY, Dict(:default => "", :help => "a git repository of the package: the changes undo its commits " *
            "instead, newest first, up to the one whose code the package has"),
        COMMITS, Dict(:arg_type => Int, :default => 20, :help => "with $HISTORY, at most this many commits"))
    recording = (
        ASSUME, Dict(:default => "", :help => "what the recordings assume, separated by commas"),
        REPEATS, Dict(:arg_type => Int, :default => 3, :help => "how many times the package without a change is recorded"),
        MEMORY, Dict(:arg_type => Float64, :default => 8.0, :help => "how much memory one run may hold, in GiB"),
        ALONE_LIMIT, Dict(:arg_type => Int, :default => 12, :help => "at most this many test items of a change that " *
            "the selection missed are recorded alone, without the change and with it"))
    add_arg_table!(s[RUN_COMMAND],
        PACKAGE, Dict(:required => true, :help => "the directory of the package, whose tests are test items"),
        WORK, Dict(:required => true, :help => "the work directory"),
        recording...,
        selection...)
    kinds = join(sort!(collect(values(KIND_VALUES))), ", ")
    add_arg_table!(s[SUITE_COMMAND],
        WORK, Dict(:required => true, :help => "the work directory"),
        CATALOG_OPTION, Dict(:default => CATALOG, :help => "the catalog of the packages"),
        ONLY, Dict(:default => "", :help => "the packages to benchmark, separated by commas (all when empty)"),
        KINDS, Dict(:default => "", :help => "the kinds of changes, separated by commas: $kinds (all when empty)"),
        recording...)
    add_arg_table!(s[CHANGES_COMMAND],
        PACKAGE, Dict(:required => true, :help => "the directory of the package"),
        selection...)
    add_arg_table!(s[SUMMARY_COMMAND],
        WORKS, Dict(:nargs => '+', :required => true, :help => "the work directories of runs"),
        OUT, Dict(:default => "", :help => "the file of the tables (the standard output when empty)"))
    return s
end

function parse_operators(value::AbstractString)
    names = filter(!isempty, strip.(split(value, LIST_SEPARATOR)))
    isempty(names) && return collect(instances(Operator))
    return map(names) do name
        o = findfirst(==(name), OPERATOR_VALUES)
        o === nothing && throw(ArgParseError("$OPERATORS takes $(join(sort!(collect(values(OPERATOR_VALUES))), ", ")), not $name"))
        o
    end
end

# The values of an option that lists them, separated by commas.
listed(value::AbstractString) = String.(filter!(!isempty, strip.(split(value, LIST_SEPARATOR))))

function parse_kinds(value::AbstractString)
    names = listed(value)
    isempty(names) && return collect(instances(Kind))
    return map(names) do name
        k = findfirst(==(name), KIND_VALUES)
        k === nothing && throw(ArgParseError("$KINDS takes $(join(sort!(collect(values(KIND_VALUES))), ", ")), not $name"))
        k
    end
end

# The setup of the options of `run` or `suite`, `o`, before what the command or the catalog changes.
recording_setup(o::Dict{String,Any}) = Setup(; assume=RTS.parse_assumptions(o[value_key(ASSUME)]),
    repeats=o[value_key(REPEATS)], memory=round(Int, o[value_key(MEMORY)] * GIB), alone_limit=o[value_key(ALONE_LIMIT)])

function list_changes(io::IO, pkg::AbstractString, o::Dict{String,Any})
    operators = parse_operators(o[value_key(OPERATORS)])
    history = o[value_key(HISTORY)]
    if isempty(history)
        all_changes = filter(c -> c.operator in operators, package_changes(pkg))
        changes = sample(all_changes, o[value_key(PER_GROUP)], o[value_key(SEED)])
    else
        all_changes = changes = history_changes(pkg, abspath(history); commits=o[value_key(COMMITS)])
    end
    changes = changes[1:min(o[value_key(LIMIT)], length(changes))]
    counts = Dict{Tuple{Operator,Region},Tuple{Int,Int}}()
    for c in all_changes
        n, m = get(counts, (c.operator, c.region), (0, 0))
        counts[(c.operator, c.region)] = (n + 1, m)
    end
    for c in changes
        n, m = counts[(c.operator, c.region)]
        counts[(c.operator, c.region)] = (n, m + 1)
    end
    markdown_table(io, ["Operator", "Region", "Changes", "Drawn"],
        [[OPERATOR_VALUES[k[1]], REGION_VALUES[k[2]], string(n), string(m)] for (k, (n, m)) in sort!(collect(counts))])
    for (id, c) in enumerate(changes)
        println(io, id, '\t', OPERATOR_VALUES[c.operator], '\t', REGION_VALUES[c.region], '\t', describe(c))
    end
    return io
end

function (@main)(args::Vector{String})
    parsed = try
        parse_args(args, command_settings())
    catch err
        err isa ArgParseError || rethrow()
        println(stderr, err.text, "\nSee `$APP --help`.")
        return 2
    end
    parsed === nothing && return 0
    command = parsed[COMMAND_KEY]
    o = parsed[command]
    try
        if command == RUN_COMMAND
            history = o[value_key(HISTORY)]
            setup = Setup(recording_setup(o); per_group=o[value_key(PER_GROUP)], seed=o[value_key(SEED)],
                limit=o[value_key(LIMIT)], operators=parse_operators(o[value_key(OPERATORS)]),
                history=isempty(history) ? history : abspath(history), commits=o[value_key(COMMITS)])
            run_benchmark(abspath(o[PACKAGE]), abspath(o[WORK]), setup)
        elseif command == SUITE_COMMAND
            println("tables: ", run_suite(abspath(o[WORK]), recording_setup(o); catalog=abspath(o[value_key(CATALOG_OPTION)]),
                only=listed(o[value_key(ONLY)]), kinds=parse_kinds(o[value_key(KINDS)])))
        elseif command == CHANGES_COMMAND
            list_changes(stdout, abspath(o[PACKAGE]), o)
        else
            out = o[value_key(OUT)]
            works = Vector{String}(o[WORKS])
            isempty(out) ? summary(stdout, works) : open(io -> summary(io, works), out, "w")
        end
    catch err
        err isa ArgParseError || rethrow()
        println(stderr, err.text)
        return 2
    end
    return 0
end
