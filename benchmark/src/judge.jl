# A benchmark of one package: its recordings without a change (`Baseline`),
# then, for each change (`Change`), a recording of every test item with it
# (the truth) and a selection against the first recording without it.  The
# files of the work directory are listed in `WorkFiles`.

const GIB = 1024^3

"""
    Setup

How a benchmark runs:

- `assume`: what the recordings assume (`RegressionTestSelector.Assumption`);
- `repeats`: how many times the package without a change is recorded, and
  run without recording;
- `per_group`, `seed`: at most how many changes of each operator and region,
  drawn with the seed (`sample`); `limit`: at most how many changes in all;
- `operators`: the operators of the changes;
- `history`: a git repository of the package, whose commits are undone
  instead (`history_changes`): at most `commits` of them, before the
  commit `history_head` (the newest one whose code the package has);
- `alone_limit`: at most how many test items of a change that a selection
  missed are recorded alone (`check_alone!`);
- `memory`: how much memory the processes of one run may hold, in bytes;
- `baseline_seconds`: the time limit of a run without a change; a run with
  a change has `timeout_factor` times the longest recording without one,
  and at least `min_timeout` seconds.
"""
@kwdef struct Setup
    assume::Tuple{Vararg{RTS.Assumption}} = ()
    repeats::Int = 3
    per_group::Int = 8
    seed::Int = 1
    limit::Int = typemax(Int)
    operators::Vector{Operator} = collect(instances(Operator))
    history::String = ""
    history_head::String = "HEAD"
    commits::Int = 20
    alone_limit::Int = 12
    memory::Int = 8 * GIB
    baseline_seconds::Float64 = 1800.0
    timeout_factor::Float64 = 6.0
    min_timeout::Float64 = 120.0
end

# `s` with the fields `changed` changed.
Setup(s::Setup; changed...) = Setup(; (f => getfield(s, f) for f in fieldnames(Setup))..., changed...)

# The files of a work directory.
module WorkFiles
const PACKAGE = "pkg"               # the copy of the package
const LOGS = "logs"                 # the output of every run
const TRUTHS = "truths"             # the recordings with a change that a selection missed something of
const SETUP = "setup.tsv"           # what ran, on what
const BASELINE = "baseline.tsv"     # the runs without a change
const NOISE = "noise.tsv"           # how the traces differ between recordings without a change
const PLANNED = "planned.tsv"       # the changes, in order
const CHANGES = "changes.tsv"       # one row per judged change
const ITEMS = "items.tsv"           # one row per test item that a change did not leave as it was
const TRUTH = "truth.tsv"           # the recording with the change being judged
const ALONE = "alone"               # the copy of the package that runs one test item alone
const ALONE_RECORDINGS = "alone-recordings"   # the recordings of one test item alone
base_recording(k::Int) = "base-$k.tsv"
end

tsv_field(x) = RTS.field(string(x))
write_row(io::IO, fields) = println(io, join((tsv_field(x) for x in fields), '\t'))

function append_row(path::AbstractString, columns::Vector{String}, fields)
    new = !isfile(path)
    open(path, "a") do io
        new && write_row(io, columns)
        write_row(io, fields)
    end
    return path
end

# The rows of a table that `append_row` wrote, as dictionaries by column.
function read_rows(path::AbstractString)
    isfile(path) || return Dict{String,String}[]
    lines = readlines(path)
    isempty(lines) && return Dict{String,String}[]
    columns = split(lines[1], '\t')
    return [Dict(String(c) => RTS.unfield(String(f)) for (c, f) in zip(columns, split(line, '\t'))) for line in lines[2:end]]
end

function median_of(xs)
    s = sort!(collect(Float64, xs))
    n = length(s)
    n == 0 && return NaN
    return isodd(n) ? s[(n + 1) ÷ 2] : (s[n ÷ 2] + s[n ÷ 2 + 1]) / 2
end

"""
    Baseline

The package without a change: its recordings (`paths`, the first is what
the selections are made against), the trace of each test item in each
(`traces`), the seconds of the runs without and with recording, the
recorded seconds of each test item, and the test items whose traces differ
between the recordings (`noisy_items`).
"""
struct Baseline
    paths::Vector{String}
    traces::Vector{Dict{String,ItemTrace}}
    plain_seconds::Vector{Float64}
    record_seconds::Vector{Float64}
    item_seconds::Dict{String,Float64}
    noisy::Dict{String,Vector{String}}
end

const BASELINE_COLUMNS = ["run", "plain_passed", "plain_seconds", "record_ending", "record_passed", "record_seconds",
    "items", "failing", "peak_memory"]
const NOISE_COLUMNS = ["item", "difference"]

function setup_rows(src::AbstractString, setup::Setup)
    git(dir, args...) = try
        readchomp(pipeline(`git -C $dir $args`; stderr=devnull))
    catch err
        err isa ProcessFailedException || rethrow()
        ""
    end
    return [
        "package" => abspath(src),
        "package_commit" => git(src, "rev-parse", "HEAD"),
        "selector" => PRODUCT_DIR,
        "selector_commit" => git(PRODUCT_DIR, "rev-parse", "HEAD"),
        "selector_changed_files" => replace(git(PRODUCT_DIR, "status", "--porcelain"), '\n' => "; "),
        "julia" => string(VERSION, " ", Base.GIT_VERSION_INFO.commit_short),
        "system" => string(Sys.KERNEL, " ", Sys.ARCH, " ", Sys.CPU_THREADS, " threads"),
        "assume" => RTS.assumptions_text(setup.assume),
        "repeats" => string(setup.repeats),
        "per_group" => string(setup.per_group),
        "seed" => string(setup.seed),
        "limit" => string(setup.limit),
        "operators" => join((OPERATOR_VALUES[o] for o in setup.operators), ","),
        "history" => setup.history,
        "history_commit" => isempty(setup.history) ? "" : git(setup.history, "rev-parse", setup.history_head),
        "commits" => string(setup.commits),
        "alone_limit" => string(setup.alone_limit),
        "memory_gib" => string(setup.memory / GIB),
    ]
end

"""
    baseline!(work, pkg, setup) -> Baseline

Record the package at `pkg` without a change `setup.repeats` times, each
after a run without recording, once a first run has precompiled it; or
read what an earlier benchmark in `work` recorded.
"""
function baseline!(work::AbstractString, pkg::AbstractString, setup::Setup)
    paths = [joinpath(work, WorkFiles.base_recording(k)) for k in 1:setup.repeats]
    table = joinpath(work, WorkFiles.BASELINE)
    if !(isfile(table) && all(isfile, paths))
        rm(table; force=true)
        limits = Limits(setup.baseline_seconds, setup.memory)
        logs = joinpath(work, WorkFiles.LOGS)
        run_all(pkg, joinpath(logs, "warmup.log"), limits)
        for k in 1:setup.repeats
            plain = run_all(pkg, joinpath(logs, "plain-$k.log"), limits)
            r = record(pkg, paths[k], joinpath(logs, "base-$k.log"), limits, setup.assume)
            r.path === nothing && error("the package did not record without a change: see ", joinpath(logs, "base-$k.log"))
            trace = RTS.read_trace(paths[k])
            append_row(table, BASELINE_COLUMNS, (k, plain.success, plain.seconds, ENDING_VALUES[r.finished.ending],
                r.finished.success, r.finished.seconds, length(trace.items), count(i -> !RTS.passed(i.outcome), trace.items),
                max(plain.peak_memory, r.finished.peak_memory)))
            println("baseline ", k, ": plain ", round(plain.seconds; digits=1), " s, record ",
                round(r.finished.seconds; digits=1), " s, ", length(trace.items), " test items")
        end
    end
    rows = read_rows(table)
    recordings = RTS.read_trace.(paths)
    traces = item_traces.(recordings)
    noisy = noisy_items(traces)
    noise = joinpath(work, WorkFiles.NOISE)
    rm(noise; force=true)
    for name in sort!(collect(keys(noisy))), d in noisy[name]
        append_row(noise, NOISE_COLUMNS, (name, d))
    end
    item_seconds = Dict(i.name => i.outcome.seconds for i in recordings[1].items)
    return Baseline(paths, traces, [parse(Float64, r["plain_seconds"]) for r in rows],
        [parse(Float64, r["record_seconds"]) for r in rows], item_seconds, noisy)
end

const CHANGE_COLUMNS = ["id", "operator", "region", "file", "line", "before", "after", "status", "truth_ending",
    "truth_passed", "truth_seconds", "select_ending", "select_passed", "select_seconds", "select_peak_memory", "scope",
    "reason", "items", "chosen", "chosen_seconds", "chosen_share", "outcome_changed", "trace_changed", "missed",
    "missed_trace", "skipped_noisy", "wasted", "needed", "new_chosen", "new_missed", "ci_missed", "handler",
    "missed_alone", "missed_trace_alone", "unchecked_alone"]
const ITEM_COLUMNS = ["id", "item", "verdict", "noisy", "outcome_changed", "why_chosen", "handler", "difference", "alone",
    "alone_difference"]

"""
    Status

What a change says about the selection: it is judged (`JUDGED`), or the
recording with it was not written (`NO_TRUTH`: the package did not load,
a run crashed or hit a limit), or the selection reported nothing although
the recording was written (`NO_SELECTION`).
"""
@enum Status JUDGED NO_TRUTH NO_SELECTION

const STATUS_VALUES = Dict(JUDGED => "judged", NO_TRUTH => "no-truth", NO_SELECTION => "no-selection")

# The verdicts that keep the recording with the change, to be looked at.
const KEPT_VERDICTS = (MISSED, MISSED_TRACE, NEW_MISSED)

# The verdicts of the test items that are recorded alone (`check_alone!`).
const ALONE_VERDICTS = (MISSED, MISSED_TRACE)

count_verdicts(v::Dict{String,Verdict}, which::Verdict...) = count(x -> x in which, values(v))

"""
    judge(work, pkg, base, setup, id, change, alone) -> Status

Make the change `change` to the package at `pkg`, record every test item
with it (the truth), select against the first recording of `base`, and
write what the selection did (`CHANGE_COLUMNS`, and `ITEM_COLUMNS` for each
test item whose verdict is not `SKIPPED`) to the tables of `work`.  The
test items that it missed (`ALONE_VERDICTS`) are recorded alone in the copy
of `alone`, at most `setup.alone_limit` of them in the order of their names.
"""
function judge(work::AbstractString, pkg::AbstractString, base::Baseline, setup::Setup, id::Int, change::Change,
               alone::AloneRuns)
    timeout = max(setup.min_timeout, setup.timeout_factor * maximum(base.record_seconds))
    limits = Limits(timeout, setup.memory)
    logs = joinpath(work, WorkFiles.LOGS)
    truth_path = joinpath(work, WorkFiles.TRUTH)
    truth, selected = with_edits(pkg, change.modifications) do
        truth = record(pkg, truth_path, joinpath(logs, "truth-$id.log"), limits, setup.assume)
        selected = select(pkg, base.paths[1], joinpath(logs, "select-$id.log"), limits, setup.assume)
        truth, selected
    end
    report = selected.report
    status = truth.path === nothing ? NO_TRUTH : report === nothing ? NO_SELECTION : JUDGED
    chosen = report === nothing ? Dict{String,RTS.Decision}() : Dict(name => d for (name, d) in report.decisions if d.run)
    v = Dict{String,Verdict}()
    differences = Dict{String,Vector{String}}()
    alone_checks = Dict{String,Tuple{Alone,Vector{String}}}()
    outcome_changed = trace_changed = 0
    if status == JUDGED
        now = item_traces(RTS.read_trace(truth_path))
        v = verdicts(base.traces[1], now, keys(chosen), keys(base.noisy))
        for (name, t) in now
            before = get(base.traces[1], name, nothing)
            before === nothing && continue
            differences[name] = difference(before, t)
            outcome_changed += before.passed != t.passed
            trace_changed += !same_trace(before, t)
        end
        missed = sort!([name for (name, x) in v if x in ALONE_VERDICTS && haskey(base.traces[1], name)])
        checked = missed[1:min(setup.alone_limit, length(missed))]
        isempty(checked) ||
            merge!(alone_checks, check_alone!(alone, checked, change.modifications, "change-$id", logs, limits, setup.assume))
        for name in missed[(length(checked) + 1):end]
            alone_checks[name] = (ALONE_UNCHECKED, String[])
        end
        for (name, verdict) in sort!(collect(v); by=first)
            verdict == SKIPPED && continue
            d = get(chosen, name, nothing)
            before = get(base.traces[1], name, nothing)
            a, a_difference = get(alone_checks, name, (nothing, String[]))
            append_row(joinpath(work, WorkFiles.ITEMS), ITEM_COLUMNS, (id, name, VERDICT_VALUES[verdict],
                haskey(base.noisy, name), before !== nothing && before.passed != now[name].passed,
                d === nothing ? "" : d.why, d === nothing ? "" : RTS.handler_text(d.by),
                join(get(differences, name, String[]), "; "), a === nothing ? "" : ALONE_VALUES[a], join(a_difference, "; ")))
        end
        if any(x -> x in KEPT_VERDICTS, values(v))
            mkpath(joinpath(work, WorkFiles.TRUTHS))
            cp(truth_path, joinpath(work, WorkFiles.TRUTHS, "$id.tsv"); force=true)
        end
    end
    chosen_seconds = sum((get(base.item_seconds, name, 0.0) for name in keys(chosen)); init=0.0)
    total_seconds = sum(values(base.item_seconds); init=0.0)
    ci_missed = status == JUDGED && !truth.finished.success && selected.finished.success
    alone_count(verdict, which...) = count(((name, (a, _)),) -> v[name] == verdict && a in which, alone_checks)
    append_row(joinpath(work, WorkFiles.CHANGES), CHANGE_COLUMNS, (id, OPERATOR_VALUES[change.operator],
        REGION_VALUES[change.region], change_files(change), change.line, shown_text(change.before), shown_text(change.after),
        STATUS_VALUES[status], ENDING_VALUES[truth.finished.ending], truth.finished.success, truth.finished.seconds,
        ENDING_VALUES[selected.finished.ending], selected.finished.success, selected.finished.seconds,
        selected.finished.peak_memory, report === nothing ? "" : RTS.SCOPE_VALUES[report.scope],
        report === nothing ? "" : report.reason,
        length(base.item_seconds), length(chosen), chosen_seconds, total_seconds == 0 ? NaN : chosen_seconds / total_seconds,
        outcome_changed, trace_changed, count_verdicts(v, MISSED), count_verdicts(v, MISSED_TRACE),
        count_verdicts(v, SKIPPED_NOISY), count_verdicts(v, WASTED), count_verdicts(v, NEEDED),
        count_verdicts(v, NEW_CHOSEN), count_verdicts(v, NEW_MISSED), ci_missed,
        report === nothing ? "" : RTS.handler_text(report.by),
        alone_count(MISSED, ALONE_OUTCOME), alone_count(MISSED_TRACE, ALONE_OUTCOME, ALONE_TRACE),
        count(((_, (a, _)),) -> a == ALONE_UNCHECKED, alone_checks)))
    println("change ", id, " ", OPERATOR_VALUES[change.operator], " ", REGION_VALUES[change.region], " ", describe(change),
        ": ", STATUS_VALUES[status], ", chose ", length(chosen), "/", length(base.item_seconds),
        report === nothing ? "" : string(" (", RTS.SCOPE_VALUES[report.scope], ")"), ", missed ",
        count_verdicts(v, MISSED, NEW_MISSED),
        ", missed trace ", count_verdicts(v, MISSED_TRACE), " (alone ", alone_count(MISSED_TRACE, ALONE_OUTCOME, ALONE_TRACE),
        "/", length(alone_checks), " checked)", ", wasted ", count_verdicts(v, WASTED))
    rm(truth_path; force=true)
    return status
end

const PLANNED_COLUMNS = ["id", "operator", "region", "change"]

"""
    run_benchmark(src, work, setup) -> String

Benchmark the package at `src` (`Setup`): copy it into `work`, record it
without a change (`baseline!`), and judge each of its changes (`judge`):
the commits of `setup.history` undone, or else the changes of the
operators, drawn.  The changes that an earlier run in `work` judged are
kept, and the next ones are judged.  The path of the table of the changes.
"""
function run_benchmark(src::AbstractString, work::AbstractString, setup::Setup)
    mkpath(joinpath(work, WorkFiles.LOGS))
    # A fresh copy: a run that was killed may have left a change in the old one.
    pkg = copy_package(src, joinpath(work, WorkFiles.PACKAGE))
    open(joinpath(work, WorkFiles.SETUP), "w") do io
        foreach(p -> write_row(io, (p.first, p.second)), setup_rows(src, setup))
    end
    base = baseline!(work, pkg, setup)
    isempty(base.noisy) || println(length(base.noisy), " test items have traces that differ between recordings: see ",
        joinpath(work, WorkFiles.NOISE))
    if isempty(setup.history)
        all_changes = filter(c -> c.operator in setup.operators, package_changes(pkg))
        changes = sample(all_changes, setup.per_group, setup.seed)
    else
        all_changes = changes = history_changes(pkg, setup.history; head=setup.history_head, commits=setup.commits)
    end
    changes = changes[1:min(setup.limit, length(changes))]
    alone = AloneRuns(alone_copy(pkg, joinpath(work, WorkFiles.ALONE)), joinpath(work, WorkFiles.ALONE_RECORDINGS))
    planned = joinpath(work, WorkFiles.PLANNED)
    rm(planned; force=true)
    for (id, c) in enumerate(changes)
        append_row(planned, PLANNED_COLUMNS, (id, OPERATOR_VALUES[c.operator], REGION_VALUES[c.region], describe(c)))
    end
    done = Set(parse(Int, r["id"]) for r in read_rows(joinpath(work, WorkFiles.CHANGES)))
    println(length(changes), " changes of ", length(all_changes), ", ", length(done), " judged before")
    for (id, c) in enumerate(changes)
        id in done && continue
        judge(work, pkg, base, setup, id, c, alone)
    end
    return joinpath(work, WorkFiles.CHANGES)
end
