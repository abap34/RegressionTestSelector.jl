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
using Serialization: Serialization, Serializer, deserialize, serialize
using Test

export @noskip, @testitem, @testsnippet

# The environment variables that the test process reads.
include("env.jl")

# How tests are written, and running one test item.
include("items/items.jl")
include("items/run.jl")

# Where the files of a package are, and their digests.
include("files/layout.jl")

# The core: what a test item depends on, what changed since a recording, and
# which test items run.  Globals by the path of their module and their name.
include("core/qualified.jl")

# What a test item asks of the method tables and the names of modules
# (`Query`), which the recording finds, and the special handler `Reflection` follows.
include("core/special/queries.jl")

# What a test item depends on: the package under test, the dispatch cache,
# generated functions, and the edges of the compiled code.
include("core/package.jl")
include("core/texts.jl")
include("core/meanings.jl")
include("core/digests.jl")
include("core/cache.jl")
include("core/generated.jl")
include("core/flows.jl")
include("core/edges.jl")

# Recordings, and the handlers of what a test item depends on: those of the
# core, and those of what its run does not show.
include("core/sources.jl")
include("core/lowered.jl")
include("core/source_files.jl")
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

# Recording, and selecting.
include("core/record.jl")
include("core/select.jl")

# The files of a recording, and why a selection runs what it runs.
include("io/trace.jl")
include("io/loaded.jl")
include("io/recording.jl")
include("io/explain.jl")

# Running the declared test items when the process exits.
include("runner.jl")

# A job of a CI service: the files that the test process does not follow.
# The command line that runs the tests is the package RegressionTestSelectorCLI.
include("files/unfollowed.jl")

end # module
