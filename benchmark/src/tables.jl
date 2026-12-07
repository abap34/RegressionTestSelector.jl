# The tables of what benchmarks found (`summary`), in Markdown, from the
# files of their work directories (`WorkFiles`).

"""
    Benchmarked

What one benchmark wrote: its name (of its work directory), its setup, its runs
without a change, the changes that it judged, and the test items that they
did not leave as they were.
"""
struct Benchmarked
    name::String
    setup::Dict{String,String}
    baseline::Vector{Dict{String,String}}
    noisy::Set{String}
    planned::Int
    changes::Vector{Dict{String,String}}
    items::Vector{Dict{String,String}}
end

function read_benchmark(work::AbstractString)
    setup = Dict{String,String}()
    for line in eachline(joinpath(work, WorkFiles.SETUP))
        f = split(line, '\t')
        setup[RTS.unfield(String(f[1]))] = RTS.unfield(String(f[2]))
    end
    noisy = Set(r["item"] for r in read_rows(joinpath(work, WorkFiles.NOISE)))
    return Benchmarked(basename(normpath(work)), setup, read_rows(joinpath(work, WorkFiles.BASELINE)), noisy,
        length(read_rows(joinpath(work, WorkFiles.PLANNED))), read_rows(joinpath(work, WorkFiles.CHANGES)),
        read_rows(joinpath(work, WorkFiles.ITEMS)))
end

number(r::Dict{String,String}, column::String) = parse(Float64, get(r, column, "0"))
flag(r::Dict{String,String}, column::String) = r[column] == "true"
is_judged(r::Dict{String,String}) = r["status"] == STATUS_VALUES[JUDGED]

percent(x::Real) = isnan(x) ? "–" : string(round(100x; digits=1), "%")
seconds_text(x::Real) = isnan(x) ? "–" : string(round(x; digits=2))

function markdown_table(io::IO, header::Vector{String}, rows::Vector{Vector{String}})
    println(io, "| ", join(header, " | "), " |")
    println(io, "|", join(fill(" --- |", length(header))))
    for r in rows
        println(io, "| ", join((replace(x, '|' => "\\|") for x in r), " | "), " |")
    end
    println(io)
end

# How much shorter the selective runs of `changes` (judged) are than runs of
# every test item of their packages (the median of the runs without a change
# of each, `plain`), as one minus the ratio of the sums.
function reduction(changes, plain::Dict{String,Float64})
    isempty(changes) && return NaN
    selected = sum(number(c, "select_seconds") for (_, c) in changes)
    full = sum(plain[name] for (name, _) in changes)
    return 1 - selected / full
end

reduced_text(x::Real) = isnan(x) ? "–" : x > 0 ? "yes" : "no"

count_status(b::Benchmarked, s::Status) = string(count(c -> c["status"] == STATUS_VALUES[s], b.changes))

function package_row(b::Benchmarked, plain::Float64)
    record = median_of(number(r, "record_seconds") for r in b.baseline)
    items = isempty(b.baseline) ? "–" : b.baseline[1]["items"]
    selector = first(b.setup["selector_commit"], 7) * (isempty(b.setup["selector_changed_files"]) ? "" : "+")
    return [b.name, items, seconds_text(plain), seconds_text(record), percent(record / plain - 1), string(length(b.noisy)),
        string(b.planned), count_status(b, JUDGED), count_status(b, NO_TRUTH), count_status(b, NO_SELECTION),
        b.setup["julia"], selector]
end

# A row of the table of the changes by operator and region, of `changes`
# (pairs of the package and the row of a change), labeled `operator` and `region`.
function group_row(operator::String, region::String, changes, plain::Dict{String,Float64})
    judged = [(n, c) for (n, c) in changes if is_judged(c)]
    total(column) = string(sum((Int(number(c, column)) for (_, c) in judged); init=0))
    scope_count(s) = string(count(p -> p[2]["scope"] == s, judged))
    r = reduction(judged, plain)
    return [operator, region, string(length(changes)), string(length(judged)), scope_count("none"),
        scope_count("some"), scope_count("all"), total("outcome_changed"), total("missed"), total("missed_alone"),
        total("trace_changed"), total("missed_trace"), total("missed_trace_alone"), total("unchecked_alone"),
        total("skipped_noisy"), total("wasted"), string(count(p -> flag(p[2], "ci_missed"), judged)),
        percent(median_of(number(c, "chosen_share") for (_, c) in judged)), percent(r), reduced_text(r)]
end

# The verdicts of the test items that a selection chose.
const CHOSEN_VERDICTS = (VERDICT_VALUES[NEEDED], VERDICT_VALUES[WASTED], VERDICT_VALUES[NEW_CHOSEN])

# How the table of the handlers names the decisions that no handler made: of new test items.
const NO_HANDLER_TEXT = "none (new test item)"

"""
    handler_table(io, benchmarks)

The table of what each handler of the selector (`HANDLERS`) did over the
judged changes of `benchmarks`, by the handlers that the reports name: how
many selections it ran every test item in, how many of the others it chose
some test item in, and the test items that it chose, with how many of them
a change changed (needed), changed in outcome, or left as they were
(wasted).
"""
function handler_table(io::IO, benchmarks::Vector{Benchmarked})
    println(io, "## Handlers\n")
    rows = Vector{String}[]
    for name in [[RTS.handler_text(h) for h in RTS.HANDLERS]; RTS.handler_text(nothing)]
        all_count = some_count = chosen = needed = outcome = wasted = 0
        for b in benchmarks
            judged = Dict(c["id"] => c for c in b.changes if is_judged(c))
            all_count += count(c -> c["scope"] == "all" && c["handler"] == name, values(judged))
            ids = Set{String}()
            for item in b.items
                haskey(judged, item["id"]) && item["verdict"] in CHOSEN_VERDICTS && item["handler"] == name || continue
                chosen += 1
                judged[item["id"]]["scope"] == "some" && push!(ids, item["id"])
                needed += item["verdict"] == VERDICT_VALUES[NEEDED]
                outcome += flag(item, "outcome_changed")
                wasted += item["verdict"] == VERDICT_VALUES[WASTED]
            end
            some_count += length(ids)
        end
        push!(rows, [isempty(name) ? NO_HANDLER_TEXT : name, string(all_count), string(some_count), string(chosen),
            string(needed), string(outcome), string(wasted)])
    end
    markdown_table(io, ["Handler", "Ran every test item (changes)", "Chose some (changes)", "Test items chosen",
        "Needed", "Outcome changed", "Wasted"], rows)
end

"""
    summary(io, works)

Write the tables of the benchmarks in the work directories `works`: their
packages, what each operator and region of the changes found, the
selections that ran every test item by reason, and every test item that a
selection missed.
"""
function summary(io::IO, works::Vector{String})
    benchmarks = read_benchmark.(works)
    plain = Dict(b.name => median_of(number(r, "plain_seconds") for r in b.baseline) for b in benchmarks)

    println(io, "## Packages\n")
    markdown_table(io, ["Package", "Test items", "Run (s)", "Recording (s)", "Recording overhead", "Noisy test items",
            "Changes", "Judged", "No truth", "No selection", "Julia", "Selector"],
        [package_row(b, plain[b.name]) for b in benchmarks])

    all_changes = [(b.name, c) for b in benchmarks for c in b.changes]
    groups = Dict{Tuple{String,String},Vector{Tuple{String,Dict{String,String}}}}()
    for (name, c) in all_changes
        push!(get!(groups, (c["operator"], c["region"]), Tuple{String,Dict{String,String}}[]), (name, c))
    end
    println(io, "## Changes by operator and region\n")
    println(io, "Items count test items over the judged changes.  Missed: not chosen, and the outcome changed.  ",
        "Missed trace: not chosen, the same outcome, a different trace, and the trace does not differ between ",
        "recordings without the change.  Alone: of those, the ones whose outcome (missed) or trace (missed trace) ",
        "also changed when the test item was recorded alone, without the change and with it; unchecked: past the ",
        "limit of a change.  Wasted: chosen, and neither outcome nor trace changed.  CI missed: the run ",
        "of every test item failed and the selective run passed.  Reduction: one minus the seconds of the selective ",
        "runs over the seconds of runs of every test item.\n")
    rows = [group_row(key[1], key[2], groups[key], plain) for key in sort!(collect(keys(groups)))]
    push!(rows, group_row("all", "", all_changes, plain))
    markdown_table(io, ["Operator", "Region", "Changes", "Judged", "None", "Some", "All", "Outcome changed", "Missed",
        "Missed alone", "Trace changed", "Missed trace", "Missed trace alone", "Unchecked", "Skipped noisy", "Wasted",
        "CI missed", "Chosen share (median)", "Reduction", "Reduced"], rows)

    handler_table(io, benchmarks)

    judged = [(n, c) for (n, c) in all_changes if is_judged(c)]
    println(io, "## Selections that ran every test item, by reason\n")
    reasons = Dict{String,Vector{Tuple{String,Dict{String,String}}}}()
    for (name, c) in judged
        c["scope"] == "all" && push!(get!(reasons, c["reason"], Tuple{String,Dict{String,String}}[]), (name, c))
    end
    markdown_table(io, ["Reason", "Handler", "Changes", "Wasted test items", "Benchmarks"],
        [[shown_text(reason), first(cs)[2]["handler"], string(length(cs)),
            string(sum(Int(number(c, "wasted")) for (_, c) in cs)), join(sort!(unique!([n for (n, _) in cs])), ", ")]
         for (reason, cs) in sort!(collect(reasons); by=p -> -length(p.second))])

    println(io, "## Test items that a selection missed\n")
    missed_verdicts = (VERDICT_VALUES[MISSED], VERDICT_VALUES[MISSED_TRACE], VERDICT_VALUES[NEW_MISSED])
    rows = Vector{String}[]
    for b in benchmarks
        by_id = Dict(c["id"] => c for c in b.changes)
        for item in b.items
            item["verdict"] in missed_verdicts || continue
            c = by_id[item["id"]]
            push!(rows, [b.name, item["id"], c["operator"], c["region"],
                string(c["file"], ":", c["line"], " ", c["before"], " -> ", c["after"]), item["item"], item["verdict"],
                get(item, "alone", ""), item["difference"], get(item, "alone_difference", "")])
        end
    end
    markdown_table(io, ["Package", "Change", "Operator", "Region", "Change", "Test item", "Verdict", "Alone",
        "Difference", "Difference alone"], rows)
    return io
end
