# The file in which another process writes what ran when the package loaded
# (`loaded_without_workloads`): a record per method, per call signature, and
# per abstract lookup.

function write_loaded(path::AbstractString, code::LoadedCode)
    open(path, "w") do io
        foreach(key -> write_line(io, Tag.METHOD, field(key)), code.methods)
        foreach(s -> write_line(io, Tag.SIGNATURE, signature_fields(s)...), code.signatures)
        foreach(s -> write_line(io, Tag.LOOKUP, signature_fields(s)...), code.lookups)
    end
    return path
end

function read_loaded(path::AbstractString)
    methods, signatures, lookups = String[], RecordedSignature[], RecordedSignature[]
    for line in eachline(path)
        f = split(line, '\t')
        if f[1] == Tag.METHOD
            push!(methods, unfield(f[2]))
        elseif f[1] == Tag.SIGNATURE
            push!(signatures, read_signature(f[2:end]))
        elseif f[1] == Tag.LOOKUP
            push!(lookups, read_signature(f[2:end]))
        end
    end
    return LoadedCode(methods, signatures, lookups)
end
