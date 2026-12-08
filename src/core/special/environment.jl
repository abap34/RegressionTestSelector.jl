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

record_type(::Environment) = EnvironmentRecord

julia_version() = string(VERSION, " ", Base.GIT_VERSION_INFO.commit_short)

unrecorded(::Environment, _) = EnvironmentRecord("", Dependency[])

# -------------------------------------------------------------------- the changes

function change(::Environment, ctx::Comparison)
    e = recorded(ctx.trace, Environment())
    e.julia == julia_version() || return RunAll("another Julia: $(e.julia) was recorded")
    return environment_change(e.packages, ctx.t)
end
