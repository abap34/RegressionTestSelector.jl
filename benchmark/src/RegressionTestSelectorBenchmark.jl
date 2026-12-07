"""
Benchmarks of RegressionTestSelector: changes made to a package whose tests
are test items, and for each change, a selection against the recording of
the package before it, compared with a run of every test item (the truth).

    julia --project=benchmark -m RegressionTestSelectorBenchmark <command> ...

`run` makes the changes of a package and judges each selection (`judge`),
`changes` lists the changes that it would make, `summary` writes the tables
of what one or more runs found, and `suite` runs the benchmarks of the real
packages of `packages.toml` from their repositories (`run_suite`).  See
`command_settings`.
"""
module RegressionTestSelectorBenchmark

using ArgParse: ArgParse, ArgParseError, ArgParseSettings, add_arg_table!, parse_args
using Base: JuliaSyntax
using .JuliaSyntax: @K_str, SyntaxNode, kind
using Random: Xoshiro, shuffle
using RegressionTestSelector: RegressionTestSelector
using SHA: SHA
using TOML: TOML
const RTS = RegressionTestSelector

include("processes.jl")
include("workspace.jl")
include("item_traces.jl")
include("runs.jl")
include("changes/syntax.jl")
include("changes/changes.jl")
include("changes/operators.jl")
include("changes/history.jl")
include("verdicts.jl")
include("alone.jl")
include("judge.jl")
include("tables.jl")
include("suite.jl")
include("commands.jl")

end # module RegressionTestSelectorBenchmark
