# The file of a recording (`TRACE_FILE`): a stream of `Serialization` that
# holds, in order, the version of the recording, what it assumed, the count
# of its test items, and the recording (`Trace`).  A job reads what comes
# before the recording without it; of a recording of another version, whose
# parts this one may not read, only the version.

const TRACE_VERSION = "19"

# How a stream of `Serialization` begins (`Serialization.writeheader`): its
# tag, the format of this Julia, and the order of its bytes.  A file that
# does not begin so is not read: it is of another format, or of a serializer
# that this one does not read as it wrote it.
const STREAM_HEADER = let io = IOBuffer()
    Serialization.writeheader(Serializer(io))
    take!(io)
end

"""
    write_trace(path, trace)

Write `trace` to `path` (first to a temporary file, then renamed): a write
that fails leaves what was at `path`, and no temporary file.
"""
function write_trace(path::AbstractString, t::Trace)
    partial = path * ".partial"
    try
        open(partial, "w") do io
            s = Serializer(io)
            Serialization.writeheader(s)
            foreach(x -> serialize(s, x), (TRACE_VERSION, t.assume, length(t.items), t))
        end
    catch
        rm(partial; force=true)
        rethrow()
    end
    mv(partial, path; force=true)
    return path
end

# `f(version, s)` with the version of the recording at `path` and the
# serializer of what follows it; nothing when there is no recording there.
function with_recording(f, path::AbstractString)
    isfile(path) || return nothing
    return open(path) do io
        read(io, length(STREAM_HEADER)) == STREAM_HEADER || return nothing
        s = Serializer(io)
        version = deserialize(s)
        return version isa String ? f(version, s) : nothing
    end
end

"""
    read_trace(path) -> Trace

Read a recording; an error when it is of another version, or when there is none.
"""
function read_trace(path::AbstractString)
    t = with_recording(path) do version, s
        version == TRACE_VERSION || error("$path is a recording of version $version, not $TRACE_VERSION")
        deserialize(s)    # what it assumed
        deserialize(s)    # the count of its test items
        return deserialize(s)::Trace
    end
    t === nothing && error("$path is not a recording")
    return t
end

"""
    trace_version(path) -> Union{Nothing,String}

The version of the recording at `path`, or nothing when there is no
recording there.
"""
trace_version(path::AbstractString) = with_recording((version, _) -> version, path)

"""
    trace_assumptions(path) -> Tuple{Vararg{Assumption}}

What the recording at `path`, of this version, assumed (`Assumption`); none
when there is no such recording.
"""
trace_assumptions(path::AbstractString) =
    something(with_recording((version, s) -> version == TRACE_VERSION ? deserialize(s) : nothing, path), ())

"""
    trace_item_count(path) -> Union{Nothing,Int}

The count of the test items of the recording at `path`, of this version;
nothing when there is no such recording.
"""
function trace_item_count(path::AbstractString)
    return with_recording(path) do version, s
        version == TRACE_VERSION || return nothing
        deserialize(s)    # what it assumed
        return deserialize(s)::Int
    end
end
