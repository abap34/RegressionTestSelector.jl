# The runs of the tests of a copy of a package (`Pkg.test`): every test item
# recorded, the test items that a selection chose, or every test item.

# The variable that keeps Pkg from the network: a copy has its dependencies.
const PKG_OFFLINE = "JULIA_PKG_OFFLINE"
const PKG_OFFLINE_ON = "true"

const TEST_SCRIPT = "using Pkg; Pkg.test()"

"""
    test_command(pkg, mode, assume; env=()) -> Cmd

The command that tests the package at `pkg` with `Pkg.test`, asking the
test items for `mode` (`RegressionTestSelector.Mode`) under the assumptions
`assume`, with the variables `env` too.
"""
function test_command(pkg::AbstractString, mode::RTS.Mode, assume::Tuple{Vararg{RTS.Assumption}}; env=())
    cmd = `$(Base.julia_cmd()) --startup-file=no --project=$pkg -e $TEST_SCRIPT`
    return addenv(cmd, PKG_OFFLINE => PKG_OFFLINE_ON, RTS.env_pairs(RTS.EnvVars(; mode, assume))..., env...)
end

recording_path(pkg::AbstractString) = RTS.recording_file(pkg, RTS.TRACE_FILE)
report_path(pkg::AbstractString) = RTS.recording_file(pkg, RTS.REPORT_FILE)

"""
    Recorded

A run that records every test item: how it went, and the recording that it
wrote, copied to `path` (nothing when it wrote none).
"""
struct Recorded
    finished::Finished
    path::Union{Nothing,String}
end

"""
    record(pkg, path, log, limits, assume; env=()) -> Recorded

Run and record every test item of the package at `pkg`, with the variables
`env`, and copy the recording to `path`.
"""
function record(pkg::AbstractString, path::AbstractString, log::AbstractString, limits::Limits,
                assume::Tuple{Vararg{RTS.Assumption}}; env=())
    rm(recording_path(pkg); force=true)
    rm(path; force=true)
    finished = run_limited(test_command(pkg, RTS.MODE_RECORD, assume; env), log, limits)
    written = isfile(recording_path(pkg))
    written && cp(recording_path(pkg), path; force=true)
    return Recorded(finished, written ? path : nothing)
end

"""
    Selected

A run of the test items that a selection chose: how it went, and what the
selection reported (`RegressionTestSelector.Report`; nothing when it
reported nothing).
"""
struct Selected
    finished::Finished
    report::Union{Nothing,RTS.Report}
end

"""
    select(pkg, recording, log, limits, assume) -> Selected

Run the test items of the package at `pkg` that a selection against the
recording at `recording` chooses.
"""
function select(pkg::AbstractString, recording::AbstractString, log::AbstractString, limits::Limits,
                assume::Tuple{Vararg{RTS.Assumption}})
    mkpath(dirname(recording_path(pkg)))
    cp(recording, recording_path(pkg); force=true)
    rm(report_path(pkg); force=true)
    finished = run_limited(test_command(pkg, RTS.MODE_SELECT, assume), log, limits)
    return Selected(finished, RTS.read_report(report_path(pkg)))
end

"""
    run_all(pkg, log, limits) -> Finished

Run every test item of the package at `pkg` without recording, as CI does
without a selection.
"""
run_all(pkg::AbstractString, log::AbstractString, limits::Limits) = run_limited(test_command(pkg, RTS.MODE_ALL, ()), log, limits)
