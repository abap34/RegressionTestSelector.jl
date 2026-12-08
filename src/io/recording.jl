# What the selector keeps in the directory `RECORDING_DIR` of the package
# under test: the recording (`TRACE_FILE`, see `write_trace`), which
# `MODE_RECORD` writes and `MODE_SELECT` and `MODE_PLAN` read; the report of
# the last selection (`REPORT_FILE`, see `write_report`); the flows between
# the test items that the recording found (`FLOWS_FILE`, see `write_flows`);
# and the digests of the files that the tests do not follow when the
# recording was made (`FILES_FILE`, see `write_digests`), which the command
# line of a job writes.
const RECORDING_DIR = ".rts"
const TRACE_FILE = "trace.jls"
const REPORT_FILE = "report.tsv"
const FLOWS_FILE = "flows.tsv"
const FILES_FILE = "files.tsv"

# The file `name` of `RECORDING_DIR` of the package in the directory `pkgdir`.
recording_file(pkgdir::AbstractString, name::AbstractString) = joinpath(pkgdir, RECORDING_DIR, name)

# A string as a field of a line of the files separated by tabs, and back.
field(s::AbstractString) = replace(s, '\\' => "\\\\", '\t' => "\\t", '\n' => "\\n")
unfield(s::AbstractString) = replace(s, "\\n" => '\n', "\\t" => '\t', "\\\\" => '\\')

# ---------------------------------------------------------------------- report

# The report of a selection (`REPORT_FILE`): a line of its scope, then a line
# for each test item, separated by tabs; a handler is named by its type, and
# is empty when no handler gave the reason:
#
#   scope  <scope> <reason> <seconds> <handler>
#   item   <name> run|skip <why> <handler>
const REPORT_SCOPE = "scope"
const REPORT_ITEM = "item"
const REPORT_RUN = "run"
const REPORT_SKIP = "skip"

# The name of a handler in a report, and the handler of a name.
handler_text(::Nothing) = ""
handler_text(h::Handler) = String(nameof(typeof(h)))
handler_named(name::AbstractString) = isempty(name) ? nothing : HANDLERS[findfirst(h -> handler_text(h) == name, HANDLERS)]

function write_report(path::AbstractString, s::Selection, items::Vector{Item}, seconds::Float64)
    open(path, "w") do io
        println(io, REPORT_SCOPE, '\t', SCOPE_VALUES[s.scope], '\t', field(s.reason), '\t', seconds, '\t', handler_text(s.by))
        for item in items
            d = s.decisions[item.name]
            println(io, REPORT_ITEM, '\t', field(item.name), '\t', d.run ? REPORT_RUN : REPORT_SKIP, '\t', field(d.why), '\t',
                handler_text(d.by))
        end
    end
    return path
end

"""
    Report

The report of a selection as `read_report` reads it: how many test items
ran (`scope`), why every one or none did (`reason`), how many seconds the
selection took, and its decision for each test item, by name, in the order
of the test items.
"""
struct Report
    scope::SelectionScope
    reason::String
    seconds::Float64
    by::Union{Nothing,Handler}
    decisions::Vector{Pair{String,Decision}}
end

"""
    read_report(path) -> Union{Nothing,Report}

The report that `write_report` wrote at `path`, or nothing when there is none.
"""
function read_report(path::AbstractString)
    isfile(path) || return nothing
    scope, reason, seconds, by = SCOPE_NONE, "", NaN, nothing
    decisions = Pair{String,Decision}[]
    for line in eachline(path)
        f = split(line, '\t')
        if f[1] == REPORT_SCOPE
            scope, reason, seconds, by = enum_of(SCOPE_VALUES, f[2]), unfield(f[3]), parse(Float64, f[4]), handler_named(f[5])
        elseif f[1] == REPORT_ITEM
            push!(decisions, unfield(f[2]) => Decision(f[3] == REPORT_RUN, unfield(f[4]), handler_named(f[5])))
        end
    end
    return Report(scope, reason, seconds, by, decisions)
end

# ----------------------------------------------------------------------- flows

function write_flows(path::AbstractString, flows::Vector{Flow})
    open(path, "w") do io
        for f in flows
            println(io, FLOW_VALUES[f.kind], '\t', field(f.from), '\t', field(f.to), '\t', field(f.what))
        end
    end
    return path
end

"""
    read_flows(path) -> Vector{Flow}

The flows that a recording wrote (`write_flows`); none when there is no file.
"""
function read_flows(path::AbstractString)
    isfile(path) || return Flow[]
    flows = Flow[]
    for line in eachline(path)
        kind, from, to, what = split(line, '\t')
        k = enum_of(FLOW_VALUES, kind)
        k === nothing && error("$path: unknown flow $(repr(kind))")
        push!(flows, Flow(k, unfield(from), unfield(to), unfield(what)))
    end
    return flows
end

# --------------------------------------------------------------------- digests

"""
    write_digests(path, digests)

Write the digests of files, one `<path>\\t<digest>` per line in sorted order.
"""
function write_digests(path::AbstractString, digests::AbstractDict{String,String})
    open(path, "w") do io
        for rel in sort!(collect(keys(digests)))
            println(io, field(rel), '\t', digests[rel])
        end
    end
    return path
end

function read_digests(path::AbstractString)
    out = Dict{String,String}()
    for line in eachline(path)
        rel, d = split(line, '\t')
        out[unfield(rel)] = String(d)
    end
    return out
end
