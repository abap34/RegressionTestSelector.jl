"""
    Outcome

What one run of a test item did: the counts of its `Test` results and its
time.  An error outside any `@test`, also one in a snippet, counts as an error.
"""
struct Outcome
    passes::Int
    fails::Int
    errors::Int
    broken::Int
    seconds::Float64
end

"""
    passed(outcome) -> Bool

Whether the test item had neither failures nor errors.
"""
passed(o::Outcome) = o.fails == 0 && o.errors == 0

using_package(package::Module) = Expr(:using, Expr(:., fullname(package)...))

# The start of the name of the module of a test item.
const ITEM_MODULE_PREFIX = "@testitem "

# The setup of a test item at the top level of its module: `using`, `struct`
# and `const` are only allowed there.  `nothing` when it went well, else the
# exception, which the body then reports inside the test set.
function evaluate_setup(m::Module, item::Item)
    try
        for name in item.setup
            Core.eval(m, Expr(:toplevel, snippet(name).code.args...))
        end
        return nothing
    catch err
        rethrow_interrupt(err)
        return err
    end
end

# The modules of the test items of this process (`item_module`), with the
# names of their test items.
const ITEM_MODULES = IdDict{Module,String}()

# A new empty module for the test item named `name`.
function empty_item_module(name::String)
    # A module binds its own name, so the name of the test item, which the
    # tests may use for something else, is not its name.  The
    # name is the same in every run: signatures can mention its types.
    m = Module(Symbol(ITEM_MODULE_PREFIX, name))
    ITEM_MODULES[m] = name
    return m
end

"""
    item_module(item, package) -> Module

A new module for `item` to run in, which uses `Test` and `package`.
"""
function item_module(item::Item, package::Module)
    m = empty_item_module(item.name)
    Core.eval(m, :(using Test))
    Core.eval(m, using_package(package))
    return m
end

"""
    run_item(item, package, m=item_module(item, package)) -> Outcome

Evaluate `item` in the module `m`, new and of `item` (`item_module`), after
the snippets that it names, inside a `@testset` named as the test item.
Call it inside an outer `@testset`, which reports and throws at its end.
"""
function run_item(item::Item, package::Module, m::Module=item_module(item, package))
    started = time_ns()
    # The snippets draw the numbers that `@testset` would give its body: the
    # seed of the task is copied into the generator, as `@testset` copies it.
    # `Random.seed!` would draw the new state from the seed and change it, so
    # that the numbers would depend on how many test items ran before.  The
    # generator is left as it was, as `@testset` leaves it.
    rng = Random.default_rng()
    saved = copy(rng)
    copy!(rng, Random.get_tls_seed())
    ts = try
        failed_setup = evaluate_setup(m, item)
        body = failed_setup === nothing ? item.code : :(throw($failed_setup))
        # A test set inside another one is of the type of that one, unless it
        # says its type: the counts are those of `DefaultTestSet`.  `Test` is
        # the module itself, not its name in `m`, which the package or the
        # snippets may make mean another (`using Graphs.Test`).
        Core.eval(m, Expr(:macrocall, GlobalRef(Test, Symbol("@testset")), LineNumberNode(0, Symbol(item.file)),
            Expr(:., Test, QuoteNode(:DefaultTestSet)), item.name, Expr(:block, body)))
    finally
        copy!(rng, saved)
    end
    # `get_test_counts` is not public; it is the count that `Test` prints,
    # with the nested test sets of the body in the `cumulative_` fields.
    c = Test.get_test_counts(ts)
    return Outcome(c.passes + c.cumulative_passes, c.fails + c.cumulative_fails, c.errors + c.cumulative_errors,
        c.broken + c.cumulative_broken, (time_ns() - started) / 1e9)
end
