# A test item that runs other Julia processes is `@noskip`: what those
# processes run is not what this process records.

using RegressionTestSelector

include("setup.jl")
include("sources.jl")
include("texts.jl")
include("definitions.jl")
include("trace.jl")
include("items.jl")
include("env.jl")
include("shuffle.jl")
include("select.jl")
include("explain.jl")
include("flows.jl")
include("files.jl")
include("cli.jl")
include("selection.jl")
include("regressions.jl")
include("load.jl")
include("unfollowed.jl")
include("job.jl")
