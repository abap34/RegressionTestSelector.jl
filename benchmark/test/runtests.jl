using RegressionTestSelector, RegressionTestSelectorBenchmark

@testsnippet Bench begin
    const B = RegressionTestSelectorBenchmark

    # A package at a new directory with the files `files` (path => text).
    function package_with(files::Pair{String,String}...)
        dir = mktempdir()
        for (path, text) in files
            mkpath(dirname(joinpath(dir, path)))
            write(joinpath(dir, path), text)
        end
        return dir
    end

    # The text of the file of `c` in the package at `dir` with its edit.
    edited_text(dir, c) = (m = only(c.modifications); String(something(B.modified(B.file_bytes(joinpath(dir, m.file)), m))))

    changes_of(dir, operator, region) = [c for c in B.package_changes(dir) if c.operator == operator && c.region == region]
end

include("changes.jl")
include("verdicts.jl")
include("processes.jl")
include("history.jl")
include("alone.jl")
include("suite.jl")
