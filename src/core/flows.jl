# What a test item passes to the test items that run after it, which the
# selection takes it not to do (`Item`).  A recording looks for it while the
# test items run (`Recorder`) and tells what it found, as a random order
# tells its seed: the tests are the ones to keep their test items apart.  It
# looks only where a finding is likely to be one: not finding a flow says
# nothing.

"""
    FlowKind

How a test item passed something to one that ran after it (`Flow`):

- `FLOW_CODE`: the later one ran a method that the earlier one defined (a
  snippet of the earlier one defines `Base.show(io::IO, s::Square)`, and the
  later one prints a `Square`).
- `FLOW_VALUE`: the later one called a method with a value of a type that
  the earlier one defined, an anonymous function among them (the earlier one
  registers `x -> 2x` with the package, and the later one calls what is
  registered).
- `FLOW_STATE`: the code of the earlier one may write a global of the
  package or of `Main` that holds state (`holds_state`), and the code of
  the later one may read it (`GlobalUses`): the earlier one sets
  `UNIT[] = :cm`, and the later one calls a function that reads `UNIT`.
  The last test item before the later one that may write it is told.
- `FLOW_LEFT`: the test item left the current directory or a variable of
  `ENV` changed, for whichever runs after it.
"""
@enum FlowKind FLOW_CODE FLOW_VALUE FLOW_STATE FLOW_LEFT

# How the file of flows (`FLOWS_FILE`) writes each.
const FLOW_VALUES = Dict(FLOW_CODE => "code", FLOW_VALUE => "value", FLOW_STATE => "state", FLOW_LEFT => "left")

"""
    Flow

What the test item `from` passed to the test item `to` (`FlowKind`): `what`
names the method, the type or the global; `to` is empty for `FLOW_LEFT`,
whose `what` names the directory or the variable.
"""
struct Flow
    kind::FlowKind
    from::String
    to::String
    what::String
end

"""
    flow_text(flow) -> String

A flow for a person.
"""
function flow_text(f::Flow)
    f.kind == FLOW_CODE && return "test item \"$(f.to)\" ran $(f.what), which test item \"$(f.from)\" defined"
    f.kind == FLOW_VALUE && return "test item \"$(f.to)\" was given $(f.what), which test item \"$(f.from)\" defined"
    f.kind == FLOW_STATE && return "test item \"$(f.to)\" reads $(f.what), which test item \"$(f.from)\" writes"
    return "test item \"$(f.from)\" left $(f.what) changed"
end

# What the test process tells of the flows that a recording found.
flows_message(flows::Vector{Flow}) =
    string("RegressionTestSelector: some test items may depend on others, which the selection takes them not to do:\n",
        join(("  " * flow_text(f) for f in flows), '\n'))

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

# ------------------------------------------------------- code and values

"""
    item_name(mod) -> Union{Nothing,String}

The name of the test item whose module (`run_item`) is `mod` or holds it,
or nothing when it is not code of a test item.
"""
function item_name(mod::Module)
    while true
        parent = parentmodule(mod)
        parent === mod && return nothing
        parent === Main && break
        mod = parent
    end
    name = String(nameof(mod))
    return startswith(name, ITEM_MODULE_PREFIX) ? name[(ncodeunits(ITEM_MODULE_PREFIX) + 1):end] : nothing
end

# Calls `f` with every data type of the type `T`, its parameters among them.
function each_datatype(f::F, @nospecialize(T)) where {F}
    if T isa DataType
        f(T)
        foreach(p -> each_datatype(f, p), T.parameters)
    elseif T isa Union
        each_datatype(f, T.a)
        each_datatype(f, T.b)
    elseif T isa UnionAll
        each_datatype(f, T.var)
        each_datatype(f, T.body)
    elseif T isa TypeVar
        each_datatype(f, T.lb)
        each_datatype(f, T.ub)
    elseif T isa Core.TypeofVararg
        isdefined(T, :T) && each_datatype(f, T.T)
    end
    return
end

"""
    Crossing

What the closure of what a test item dispatched (`uses`) reaches besides
the package: the methods of the code of the tests (`test_module`), those of
the modules of test items (`item_name`) among them, its own too; the data
types of the modules of test items; and the globals that the code reads or
writes (the `Core.Binding`s among the edges), as the code names them.
"""
struct Crossing
    methods::Vector{Method}
    types::Vector{DataType}
    globals::Vector{GlobalRef}
end

Crossing() = Crossing(Method[], DataType[], GlobalRef[])

function note_types!(c::Crossing, @nospecialize(T))
    each_datatype(T) do D
        item_name(D.name.module) === nothing || D in c.types || push!(c.types, D)
    end
    return c
end

# ---------------------------------------------------------------- state

"""
    holds_state(mod, name) -> Bool

Whether the global `name` of `mod` may hold what a test item leaves to the
next: it is not a constant, or its value is a constant that can change in
place (a `Ref`, a `Dict`, a mutable struct), which is not a module, a type,
a function or a string.  Only the type of the value is looked at.
"""
function holds_state(mod::Module, name::Symbol)
    isdefinedglobal(mod, name) || return false
    isconst(mod, name) || return true
    v = getglobal(mod, name)
    return ismutable(v) && !(v isa Module || v isa Type || v isa Function || v isa String)
end

"""
    GlobalUses()

The globals that some code reads and writes, as its lowered code names them
(a global of its module may be one that it imports: `owner_ref` tells whose
it is).  The code writes a global when it assigns it (also with
`setglobal!`), or passes it first to a function whose name ends with `!`,
which by the convention of Julia changes its first argument:
`push!(REGISTRY, f)`, `UNIT[] = :cm` (`setindex!`), `COUNTER.n = 1`
(`setproperty!`); after a function, second (`get!(f, CACHE, n)`).  A global
that it passes as another argument is a value that it reads
(`push!(pages, EMPTY_PAGE)`).  A global
that the code gave a local (`r = COUNT; r[] = 1`) or reached through its
module (`Counter.COUNT`) counts as itself.  The code reads every global
that it names.  The body of a closure is code of its own, of a method of
its own (`method_uses`), but in top-level code, whose lowered code holds it.
"""
struct GlobalUses
    reads::Set{GlobalRef}
    writes::Set{GlobalRef}
end

GlobalUses() = GlobalUses(Set{GlobalRef}(), Set{GlobalRef}())

# By the convention of Julia, a function whose name ends so changes what it is given.
const MUTATING_SUFFIX = '!'

# The value of the constant global `ref`, or nothing.
constant_value(ref::GlobalRef) =
    isdefinedglobal(ref.mod, ref.name) && isconst(ref.mod, ref.name) ? getglobal(ref.mod, ref.name) : nothing

# The module that the global `ref` is a constant binding of, or nothing.
function module_of(ref::GlobalRef)
    v = constant_value(ref)
    return v isa Module ? v : nothing
end

# Whether the lowered expression `x` makes a closure: `new` of a type, or a
# call of a type of a function (`var"#1#2"(captured)`).
function makes_closure(@nospecialize(x))
    Meta.isexpr(x, :new) && return true
    Meta.isexpr(x, :call) && !isempty(x.args) && x.args[1] isa GlobalRef || return false
    T = constant_value(x.args[1])
    return T isa Type && T <: Function
end

"""
    global_uses!(uses, code) -> GlobalUses

Add to `uses` the globals that the lowered code `code` reads and writes
(`GlobalUses`), and those of the code that it holds (the bodies of the
closures and methods that it defines).
"""
function global_uses!(u::GlobalUses, code::Core.CodeInfo)
    stmts = code.code
    ssa = Vector{Union{Nothing,GlobalRef}}(nothing, length(stmts))
    slots = Dict{Int,GlobalRef}()
    # The SSA values and locals that hold a function, made here or named.
    function_ssa = falses(length(stmts))
    function_slots = Set{Int}()
    global_of(@nospecialize(x)) = x isa GlobalRef ? x : x isa Core.SSAValue ? ssa[x.id] :
                                  x isa Core.SlotNumber ? get(slots, x.id, nothing) : nothing
    is_function(@nospecialize(x)) = x isa Function || (x isa GlobalRef && constant_value(x) isa Function) ||
                                    (x isa Core.SSAValue && function_ssa[x.id]) ||
                                    (x isa Core.SlotNumber && x.id in function_slots)
    for (i, st) in enumerate(stmts)
        reads!(u, st)
        value = Meta.isexpr(st, :(=), 2) ? st.args[2] : st
        result = global_of(value)
        makes_function = is_function(value) || makes_closure(value)
        if Meta.isexpr(value, :call) && !isempty(value.args)
            f = global_of(value.args[1])
            args = value.args[2:end]
            if f !== nothing && f.name === :getproperty && length(args) == 2 && args[2] isa QuoteNode &&
               args[2].value isa Symbol
                # `M.x`, of a module `M`.
                obj = global_of(args[1])
                mod = obj === nothing ? nothing : module_of(obj)
                if mod !== nothing
                    result = GlobalRef(mod, args[2].value::Symbol)
                    push!(u.reads, result)
                end
            elseif f !== nothing && f.name === :setglobal! && length(args) >= 3 && args[2] isa QuoteNode &&
                   args[2].value isa Symbol
                mod = args[1] isa Module ? args[1] : (g = global_of(args[1]); g === nothing ? nothing : module_of(g))
                mod === nothing || push!(u.writes, GlobalRef(mod, args[2].value::Symbol))
            elseif f !== nothing && endswith(String(f.name), MUTATING_SUFFIX) && !isempty(args)
                target = length(args) >= 2 && is_function(args[1]) ? args[2] : args[1]
                g = global_of(target)
                g === nothing || push!(u.writes, g)
            end
        end
        if Meta.isexpr(st, :(=), 2)
            lhs = st.args[1]
            lhs isa GlobalRef && push!(u.writes, lhs)
            lhs isa Core.SlotNumber && result !== nothing && (slots[lhs.id] = result)
            lhs isa Core.SlotNumber && makes_function && push!(function_slots, lhs.id)
        else
            ssa[i] = result
            function_ssa[i] = makes_function
        end
    end
    return u
end

# Every global that `x` names, and what the code that it holds reads and writes.
function reads!(u::GlobalUses, @nospecialize(x))
    if x isa GlobalRef
        push!(u.reads, x)
    elseif x isa Core.CodeInfo
        global_uses!(u, x)
    elseif x isa Expr
        foreach(a -> reads!(u, a), x.args)
    end
    return u
end

"""
    method_uses(m) -> GlobalUses

The globals that the lowered code of the method `m` reads and writes
(`GlobalUses`); none when its code is not there.
"""
function method_uses(m::Method)
    code = try
        Base.uncompressed_ir(m)
    catch
        return GlobalUses()
    end
    return global_uses!(GlobalUses(), code)
end

"""
    item_uses(item, m) -> GlobalUses

The globals that the code of `item` and of its snippets reads and writes
(`GlobalUses`), lowered in the module `m` in which it ran (`item_module`):
its body as a `let` block, whose variables are its own, as `@testset` runs
it; the statements of its snippets as the top-level code that they are.
"""
function item_uses(item::Item, m::Module)
    u = GlobalUses()
    lowered_uses!(u, m, Expr(:let, Expr(:block), item.code))
    for name in item.setup
        s = get(DECLARED_SNIPPETS, name, nothing)
        s === nothing && continue
        foreach(ex -> ex isa LineNumberNode || lowered_uses!(u, m, ex), s.code.args)
    end
    return u
end

# Lowering expands the macros of the code, in the module of the test item.
function lowered_uses!(u::GlobalUses, m::Module, @nospecialize(ex))
    lowered = try
        Meta.lower(m, ex)
    catch
        return u
    end
    return reads!(u, lowered)
end

"""
    ProcessWatch()

What of the process the test items may leave changed for the next ones,
read when the tests begin and after each test item (`observe!`): the
current directory and `ENV`.  Entry 1 of each is from when the tests began,
entry `k + 1` from after the `k`th test item.
"""
struct ProcessWatch
    directories::Vector{String}
    environments::Vector{Dict{String,String}}
end

ProcessWatch() = observe!(ProcessWatch(String[], Dict{String,String}[]))

function observe!(w::ProcessWatch)
    push!(w.directories, pwd())
    push!(w.environments, Dict(ENV))
    return w
end

# The name of an anonymous function and of its type start with `#`.
const ANONYMOUS_PREFIX = '#'
const ANONYMOUS_TEXT = "an anonymous function"

# A method for a person: its name and where it is, relative to the
# directory `dir` (a real path) when it is under it.
function method_text(m::Method, dir::AbstractString)
    file = String(m.file)
    isfile(file) && inside(realpath(file), dir) && (file = relpath(realpath(file), dir))
    name = startswith(String(m.name), ANONYMOUS_PREFIX) ? ANONYMOUS_TEXT : String(m.name)
    return string(name, " at ", file, ":", m.line)
end

# A type of a test item for a person, by its name in the module of the test item.
type_text(T::DataType) = startswith(String(T.name.name), ANONYMOUS_PREFIX) ? ANONYMOUS_TEXT :
    string("a value of type ", sprint(show, T; context=:module => T.name.module))

"""
    found_flows(watch, items, modules, uses, dir, stateful) -> Vector{Flow}

The flows between `items`, in the order in which they ran, given what each
left in the process (`watch`), the modules in which they ran (`modules`,
`item_module`) and what the closure of what each dispatched reaches
(`uses`).  The globals that may hold state are those of the modules
`stateful` (of the package, and `Main`).  Each kind of flow between two
test items is told once.  `dir` is the directory of the package, against
which the files of methods are told.
"""
function found_flows(w::ProcessWatch, items::Vector{Item}, modules::Vector{Module}, uses::AbstractVector,
                     dir::AbstractString, stateful::Vector{Module})
    flows = Flow[]
    told = Set{Tuple{FlowKind,String,String,String}}()
    function tell!(kind, from, to, what)
        key = (kind, from, to, kind == FLOW_LEFT ? what : "")
        key in told && return
        push!(told, key)
        push!(flows, Flow(kind, from, to, what))
        return
    end
    # What each test item may write and read of the globals that hold state.
    owners = Dict{GlobalRef,Union{Nothing,GlobalRef}}()
    by_method = IdDict{Method,GlobalUses}()
    function state!(out::Set{GlobalRef}, refs)
        for ref in refs
            owner = get!(() -> owner_ref(ref), owners, ref)
            owner === nothing && continue
            (owner.mod in stateful && holds_state(owner.mod, owner.name)) && push!(out, owner)
        end
        return out
    end
    writes, reads = Set{GlobalRef}[], Set{GlobalRef}[]
    for (item, m, u) in zip(items, modules, uses)
        code = [item_uses(item, m); [get!(() -> method_uses(x), by_method, x) for x in keys(u.methods)];
                [get!(() -> method_uses(x), by_method, x) for x in u.crossing.methods]]
        push!(writes, state!(Set{GlobalRef}(), (g for c in code for g in c.writes)))
        push!(reads, state!(state!(Set{GlobalRef}(), (g for c in code for g in c.reads)), u.crossing.globals))
    end
    for (k, (item, u)) in enumerate(zip(items, uses))
        to = item.name
        for m in u.crossing.methods
            from = item_name(m.module)
            (from === nothing || from == to) || tell!(FLOW_CODE, from, to, method_text(m, dir))
        end
        for T in u.crossing.types
            from = item_name(T.name.module)
            (from === nothing || from == to) || tell!(FLOW_VALUE, from, to, type_text(T))
        end
        for ref in sort!(collect(reads[k]); by=string)
            i = findlast(i -> ref in writes[i], 1:(k - 1))
            i === nothing || tell!(FLOW_STATE, items[i].name, to, string(ref))
        end
        w.directories[k] == w.directories[k + 1] || tell!(FLOW_LEFT, to, "", "the current directory")
        before, after = w.environments[k], w.environments[k + 1]
        for key in sort!(collect(union(keys(before), keys(after))))
            get(before, key, nothing) == get(after, key, nothing) || tell!(FLOW_LEFT, to, "", "ENV[$(repr(key))]")
        end
    end
    return flows
end
