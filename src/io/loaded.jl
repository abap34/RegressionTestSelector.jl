# The file in which another process writes what ran when the package loaded
# (`loaded_without_workloads`): a stream of `Serialization` of `LoadedCode`,
# which this process reads with the same Julia and selector.

write_loaded(path::AbstractString, code::LoadedCode) = (serialize(path, code); path)

read_loaded(path::AbstractString) = deserialize(path)::LoadedCode
