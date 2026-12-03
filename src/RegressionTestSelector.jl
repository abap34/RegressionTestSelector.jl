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

The test items run when the process exits, after the test files were read:
every test item, or every one recorded (what each test item used of the
package), or only the test items that a change since the recording can
affect; environment variables choose which (see `run_declared`).

What a test item depends on is what the compiler knows: the calls that it
dispatched, followed over the edges of the compiled code.
"""
module RegressionTestSelector

using Random: Random
using SHA: sha256
using Test

export @noskip, @testitem, @testsnippet

# The environment variables that the test process and the command line read.
include("core/env.jl")

# How tests are written, and running one test item.
include("core/items.jl")
include("core/run.jl")

# Globals by the path of their module and their name.
include("core/qualified.jl")

# What a test item asks of the method tables and the names of modules
# (`Query`), which the recording finds, and the special handler `Reflection` follows.
include("core/special/queries.jl")

# What a test item depends on: the package under test, the dispatch cache,
# generated functions, and the edges of the compiled code.
include("core/package.jl")
include("core/texts.jl")
include("core/cache.jl")
include("core/generated.jl")
include("core/flows.jl")
include("core/edges.jl")

# Recordings, and the handlers of what a test item depends on: those of the
# core, and those of what its run does not show.
include("core/sources.jl")
include("core/dependencies.jl")
include("core/reach.jl")
include("core/trace.jl")
include("core/load.jl")
include("core/handler.jl")
include("core/item_state.jl")
include("core/dispatch.jl")
include("core/special/environment.jl")
include("core/special/bindings.jl")
include("core/special/definitions.jl")
include("core/special/load.jl")
include("core/special/piracy.jl")
include("core/special/macros.jl")
include("core/special/exports.jl")
include("core/special/reflection.jl")
include("core/special/names.jl")
include("core/handlers.jl")

# Recording, and why a selection runs what it runs.
include("core/record.jl")
include("core/select.jl")
include("core/explain.jl")

include("core/runner.jl")

# A job of a CI service: the files that the test process does not follow.
# The command line that runs the tests is the package RegressionTestSelectorCLI.
include("core/files.jl")

end # module
