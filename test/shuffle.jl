@testsnippet Order begin
    order_names(items) = [i.name for i in items]
    # Test items named `names`, which do nothing.
    named(names) = [item(n, :(nothing)) for n in names]
end

@testitem "a seed shuffles the test items, the same way every time" setup=[Package, Quiet, Order] begin
    declared = string.('a':'t')
    items = named(declared)
    @test order_names(R.run_order(items, R.SHUFFLE_OFF, UInt64(0))) == declared
    @test R.run_order(items, R.SHUFFLE_OFF, UInt64(0)) !== items
    shuffled = order_names(R.run_order(items, R.SHUFFLE_ON, UInt64(7)))
    @test shuffled == order_names(R.run_order(items, R.SHUFFLE_ON, UInt64(7)))
    @test sort(shuffled) == declared
    @test shuffled != declared
    @test shuffled != order_names(R.run_order(items, R.SHUFFLE_ON, UInt64(8)))
    @test order_names(items) == declared
    # The global generator is left as it is.
    R.Random.seed!(1)
    state = copy(R.Random.default_rng())
    R.run_order(items, R.SHUFFLE_ON, UInt64(7))
    @test R.Random.default_rng() == state
end

# It runs the tests of a package in other Julia processes: the test item is `@noskip`.
@noskip @testitem "the test items run in the order of the seed, and a selection in the same order" setup=[Package, Quiet, Processes, Order] begin
    mktempdir() do dir
        log = joinpath(dir, "order.txt")
        name = "Shuffled"
        seed = UInt64(12345)
        declared = string.('a':'f')
        # Every test item writes its name when it runs; a, c and e use `f`, b, d and f use `g`.
        source = """
            export f, g, note
            f(x) = x + 1
            g(x) = 2x
            note(name) = open(io -> println(io, name), $(repr(log)), "a")
            """
        tests = join(("@testitem \"$n\" begin\n    note(\"$n\")\n    @test $(isodd(i) ? "f" : "g")(1) > 0\nend\n"
                      for (i, n) in enumerate(declared)))
        pkg = fixture(dir, name, source, tests)
        # The test items in the order in which they ran, as `vars` asks.
        function ran(vars::R.EnvVars)
            rm(log; force=true)
            r = run_tests(pkg, vars)
            r.ok || error("the tests failed:\n$(r.output)")
            return (; order=readlines(log), r.output)
        end
        expected = order_names(R.run_order(named(declared), R.SHUFFLE_ON, seed))
        uses_f = ("a", "c", "e")
        @test expected != declared
        @test filter(in(uses_f), expected) != filter(in(uses_f), declared)

        plain = ran(R.EnvVars())
        @test plain.order == declared
        @test !occursin(R.ENV_SHUFFLE, plain.output)

        shuffled = ran(R.EnvVars(; shuffle=R.SHUFFLE_ON, seed))
        @test shuffled.order == expected
        @test occursin("$(R.ENV_SHUFFLE)=$seed", shuffled.output)

        recorded = ran(R.EnvVars(; mode=R.MODE_RECORD, shuffle=R.SHUFFLE_ON, seed))
        @test recorded.order == expected
        @test sort([i.name for i in recording(pkg).items]) == declared

        # A selection runs the test items that use `f`, in the order in which all of them run.
        edit!(pkg, joinpath("src", "$name.jl"), "f(x) = x + 1" => "f(x) = x + 2")
        selected = ran(R.EnvVars(; mode=R.MODE_SELECT, shuffle=R.SHUFFLE_ON, seed))
        @test selected.order == filter(in(uses_f), expected)
        @test occursin("3 of 6 test items run", selected.output)
    end
end
