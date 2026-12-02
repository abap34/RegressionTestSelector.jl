"""
Regression test selection for Julia packages, for tests that are written as
setup snippets and test items that are independent of each other.

    using RegressionTestSelector, MyPackage

    @testsnippet Data begin
        const XS = [1, 2, 3]
    end

    @testitem "sum" setup=[Data] begin
        @test mysum(XS) == 6
    end

The test items run when the process exits, after the test files were read
(see `run_declared`).
"""
module RegressionTestSelector

using Random: Random
using Test

export @noskip, @testitem, @testsnippet

# How tests are written, and running one test item.
include("core/items.jl")
include("core/run.jl")

include("core/runner.jl")

end # module
