# What a selection did to each test item, judged against the truth: the
# recording before the change (`base`), and a recording of every test item
# with the change (`truth`).

"""
    Verdict

What a selection did to a test item, by whether it chose it and what the
truth says of it:

- `SKIPPED`: not chosen, and its outcome and trace (`same_trace`) are the
  same with the change;
- `MISSED`: not chosen, and its outcome changed: CI would miss it;
- `MISSED_TRACE`: not chosen, its outcome is the same, and its trace
  changed, while it is deterministic (its trace is the same in every
  recording of the package without the change): it ran different code,
  which the selection did not see;
- `SKIPPED_NOISY`: not chosen, its outcome is the same, its trace changed,
  but its trace differs between recordings of the package without the
  change;
- `NEEDED`: chosen, and its outcome or trace changed;
- `WASTED`: chosen, and its outcome and trace are the same: running it
  told nothing;
- `NEW_CHOSEN`, `NEW_MISSED`: a test item that the recording before the
  change does not have, chosen or not.
"""
@enum Verdict SKIPPED MISSED MISSED_TRACE SKIPPED_NOISY NEEDED WASTED NEW_CHOSEN NEW_MISSED

const VERDICT_VALUES = Dict(SKIPPED => "skipped", MISSED => "missed", MISSED_TRACE => "missed-trace",
    SKIPPED_NOISY => "skipped-noisy", NEEDED => "needed", WASTED => "wasted", NEW_CHOSEN => "new-chosen",
    NEW_MISSED => "new-missed")

"""
    verdict(before, now, chosen, noisy) -> Verdict

What a selection did to a test item whose trace was `before` (nothing for a
new one) and is `now` with the change, which it chose or not (`chosen`),
and whose trace differs between recordings without the change or not
(`noisy`).
"""
function verdict(before::Union{Nothing,ItemTrace}, now::ItemTrace, chosen::Bool, noisy::Bool)
    before === nothing && return chosen ? NEW_CHOSEN : NEW_MISSED
    changed = !same_trace(before, now)
    if chosen
        return (changed || before.passed != now.passed) ? NEEDED : WASTED
    end
    before.passed != now.passed && return MISSED
    changed || return SKIPPED
    return noisy ? SKIPPED_NOISY : MISSED_TRACE
end

"""
    verdicts(base, truth, chosen, noisy) -> Dict{String,Verdict}

The verdict of every test item of `truth` (`verdict`), by name: `base` and
`truth` are the traces before and with the change (`item_traces`), `chosen`
the test items that the selection chose, `noisy` the ones whose traces
differ between recordings without the change.
"""
verdicts(base::Dict{String,ItemTrace}, truth::Dict{String,ItemTrace}, chosen, noisy) =
    Dict(name => verdict(get(base, name, nothing), t, name in chosen, name in noisy) for (name, t) in truth)

"""
    noisy_items(traces) -> Dict{String,Vector{String}}

The test items whose traces differ between the recordings of one package,
`traces` (`item_traces` of each), by name, with how each differs from the
first recording (`difference`).
"""
function noisy_items(traces::Vector{Dict{String,ItemTrace}})
    out = Dict{String,Vector{String}}()
    first_traces = traces[1]
    for (k, t) in enumerate(traces), (name, now) in t
        k == 1 && continue
        before = get(first_traces, name, nothing)
        before === nothing && continue
        d = difference(before, now)
        isempty(d) || append!(get!(out, name, String[]), (string("recording ", k, ": ", x) for x in d))
    end
    return out
end
