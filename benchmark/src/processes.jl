# A command run with limits on its time and on the memory of its processes,
# at a low priority, leaving none of its processes behind.

"""
    Limits(seconds, memory)

How long a command may run, in seconds, and how much memory its processes
may hold together (their resident sets, in bytes).
"""
struct Limits
    seconds::Float64
    memory::Int
end

"""
    Ending

How a limited run ended: by itself (`ENDED`), or stopped at its time limit
(`TIMED_OUT`) or at its memory limit (`OUT_OF_MEMORY`).
"""
@enum Ending ENDED TIMED_OUT OUT_OF_MEMORY

# How the tables write each.
const ENDING_VALUES = Dict(ENDED => "ended", TIMED_OUT => "timed-out", OUT_OF_MEMORY => "out-of-memory")

"""
    Finished

A limited run that is over: how it ended (`Ending`), whether it exited with
0, how long it ran, and the most memory that its processes held together.
"""
struct Finished
    ending::Ending
    success::Bool
    seconds::Float64
    peak_memory::Int
end

# How often the processes of a run are looked at, in seconds.
const POLL_SECONDS = 0.5

# How long a stopped run has to end after SIGTERM, before SIGKILL.
const GRACE_SECONDS = 10.0

# The priority of a run (`nice`): lower than the priority of anything else.
const NICENESS = 10

# The signals that stop a run, as `kill -s` names them.
const STOP_SIGNAL = "TERM"
const KILL_SIGNAL = "KILL"

# `ps` writes resident sets in KiB.
const KIB = 1024

# The processes of the process group `pgid`.
group_pids(pgid::Integer) = parse.(Int, split(read(ignorestatus(`pgrep -g $pgid`), String)))

# How much memory the processes `pids` hold together, in bytes.
function resident_memory(pids::Vector{Int})
    isempty(pids) && return 0
    out = read(ignorestatus(`ps -o rss= -p $(join(pids, ','))`), String)
    return KIB * sum(parse.(Int, split(out)); init=0)
end

signal_group(pgid::Integer, signal::String) = run(ignorestatus(`kill -s $signal -- -$pgid`))

"""
    run_limited(cmd, log, limits) -> Finished

Run `cmd` at a low priority (`NICENESS`) in a process group of its own,
which holds the processes that it starts, writing its output to the file
`log`.  When the run is longer than `limits` allows or its processes hold
more memory together, the group gets SIGTERM, and SIGKILL `GRACE_SECONDS`
later.  No process of the group is left when it returns.
"""
function run_limited(cmd::Cmd, log::AbstractString, limits::Limits)
    started = time()
    ending, peak = ENDED, 0
    niced = Cmd(Cmd(["nice", "-n", string(NICENESS), cmd.exec...]); env=cmd.env, dir=cmd.dir)
    p = open(log, "w") do io
        p = run(pipeline(detach(niced); stdout=io, stderr=io); wait=false)
        pgid = getpid(p)
        stopped = 0.0
        while process_running(p)
            peak = max(peak, resident_memory(group_pids(pgid)))
            if stopped == 0.0
                time() - started > limits.seconds && (ending = TIMED_OUT)
                peak > limits.memory && (ending = OUT_OF_MEMORY)
                if ending != ENDED
                    signal_group(pgid, STOP_SIGNAL)
                    stopped = time()
                end
            elseif time() - stopped > GRACE_SECONDS
                signal_group(pgid, KILL_SIGNAL)
            end
            sleep(POLL_SECONDS)
        end
        # The processes that outlived the first one.
        isempty(group_pids(pgid)) || signal_group(pgid, KILL_SIGNAL)
        p
    end
    return Finished(ending, ending == ENDED && success(p), time() - started, peak)
end
