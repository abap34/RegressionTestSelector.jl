"""
    Environment

The Julia and the packages that the tests ran with (`Dependency`): another
one runs every test item.
"""
struct Environment <: Handler end

"""
    EnvironmentRecord

The Julia of the recorded run (`julia_version`), and the packages that were
loaded (`environment`).
"""
struct EnvironmentRecord
    julia::String
    packages::Vector{Dependency}
end

record(::Environment, run) = EnvironmentRecord(julia_version(), environment(run.target, run.before))

julia_version() = string(VERSION, " ", Base.GIT_VERSION_INFO.commit_short)

# A package of the environment, as a recording writes it (`PACKAGE_ROW`):
# its name, its UUID (`NO_UUID` when it has none), its version, its code, and
# what loaded it.
const NO_UUID = "-"

environment_fields(d::Dependency) = (field(d.id.name), d.id.uuid === nothing ? NO_UUID : string(d.id.uuid),
    field(d.version), field(d.code), LOADED_BY_VALUES[d.loaded_by])

function read_dependency(f)
    uuid = f[2] == NO_UUID ? nothing : Base.UUID(f[2])
    loaded_by = enum_of(LOADED_BY_VALUES, f[5])
    loaded_by === nothing && error("unknown loader of a package: $(repr(f[5]))")
    return Dependency(Base.PkgId(uuid, unfield(f[1])), unfield(f[3]), unfield(f[4]), loaded_by)
end

# ------------------------------------------------------------------- the rows

const ENVIRONMENT_TAG = "E"
const JULIA_ROW = "julia"
const PACKAGE_ROW = "package"

handler_tag(::Environment) = ENVIRONMENT_TAG

rows(::Environment, e::EnvironmentRecord) =
    Vector{String}[[JULIA_ROW, field(e.julia)], ([PACKAGE_ROW, environment_fields(d)...] for d in e.packages)...]

function from_rows(::Environment, rows::Vector{Vector{String}}, _)
    e = EnvironmentRecord("", Dependency[])
    for f in rows
        if f[1] == JULIA_ROW
            e = EnvironmentRecord(unfield(f[2]), e.packages)
        elseif f[1] == PACKAGE_ROW
            push!(e.packages, read_dependency(f[2:end]))
        end
    end
    return e
end

# -------------------------------------------------------------------- the changes

function change(::Environment, ctx::Comparison)
    e = recorded(ctx.trace, Environment())::EnvironmentRecord
    e.julia == julia_version() || return RunAll("another Julia: $(e.julia) was recorded")
    environment = environment_change(e.packages, ctx.t)
    return environment === nothing ? nothing : RunAll("another environment: $environment")
end
