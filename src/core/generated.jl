# The static parameters and the argument types of `mi`, as `jl_call_staged`
# passes them to the generator of `m`, with the types of a vararg in one tuple.
function generator_arguments(m::Method, mi::Core.MethodInstance)
    params = (Base.unwrap_unionall(mi.specTypes)::DataType).parameters
    args = Any[mi.sparam_vals...]
    n = Int(m.nargs)
    if m.isva
        append!(args, params[1:(n - 1)])
        push!(args, Tuple(params[n:end]))
    else
        append!(args, params[1:n])
    end
    return args
end

has_macro_call(@nospecialize(x)) = x isa Expr && (x.head === :macrocall || any(has_macro_call, x.args))

"""
    generate(mi, world)

Run the generator of the specialization `mi` as `jl_call_staged` runs it: in
the world the method was defined in.  What it throws is caught: a generator
that throws throws for every call, and what it dispatched before is still
seen.
"""
function generate(mi::Core.MethodInstance, world::UInt)
    m = mi.def::Method
    try
        args = generator_arguments(m, mi)
        gen = m.generator
        gen isa Core.GeneratedFunctionStub || return Base.invoke_in_world(m.primary_world, gen, world, m, args...)
        body = Base.invoke_in_world(m.primary_world, gen.gen, args...)
        has_macro_call(body) && macroexpand(m.module, body; legacyscope=false)
    catch err
        rethrow_interrupt(err)
    end
    return
end
