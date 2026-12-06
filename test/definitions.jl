@testitem "the names that the code of a test item means" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    m = Module(:Item)
    Core.eval(m, :(using Test, RegressionTestSelector))
    Core.eval(m, :(using RegressionTestSelector: Decision as D, Selection, read_trace))
    Core.eval(m, :(const S = RegressionTestSelector.Trace))
    Core.eval(m, :(macro snippet_type() RegressionTestSelector.Snippet end))
    Core.eval(m, :(macro broken() error("no expansion") end))
    meant(code) = R.code_names(t, m, R.Item("x", "t.jl", 1, Symbol[], false, code))
    n = meant(quote
        Selection = 3                        # a local variable, not the type
        @test !read_trace("p") == 0          # after `!`
        @test 2D == 6                        # after a digit, imported by another name
        @test "Touched" isa String           # in a string
        @test S === RegressionTestSelector.Outcome   # a constant that holds a type, and a qualified name
        @snippet_type                        # a type that a macro wrote into the code
        sum([1])
    end)
    @test n.refs == [Q(:RegressionTestSelector, name) for name in (:Decision, :Outcome, :Snippet, :Trace, :read_trace)]
    # Found through `using`, which an export changes; not what is imported by name.
    @test :sum in n.implicit && !(:read_trace in n.implicit) && !(:D in n.implicit) && !(:S in n.implicit)
    # The modules of the package that its module uses, where the runtime
    # resolves what it finds through `using`; not `Test`, `Base` or `Core`.
    @test n.used == [(:RegressionTestSelector,)]
    # What it asks of the method tables and the names of modules, by the
    # functions that it means, not by their names.
    asks(code) = meant(code).queries
    @test asks(:(@test hasmethod(read_trace, Tuple{String}))) == [R.Query(R.SOME_METHODS, Q(:Base, :hasmethod))]
    @test asks(:(@test_throws MethodError read_trace(1))) == [R.Query(R.SOME_METHODS, Q(:Core, :MethodError))]
    @test asks(:(@test Base.isexported(RegressionTestSelector, :Item))) == [R.Query(R.MODULE_NAMES, Q(:Base, :isexported))]
    @test asks(:(@isdefined S)) == [R.Query(R.MODULE_NAMES, Q(:Base, Symbol("@isdefined")))]
    @test asks(:(m = Base.methods; m(sum))) == [R.Query(R.SOME_METHODS, Q(:Base, :methods))]     # by another name
    @test R.query_text(only(asks(:(hasmethod(sum, Tuple{}))))) == "methods: Base.hasmethod"
    @test R.query_text(R.Query(R.SOME_METHODS, Q(:Base, :which), :jl_gf_invoke_lookup)) ==
          "methods: Base.which calls jl_gf_invoke_lookup"
    @test R.query_text(R.Query(R.WHOLE_TABLE, nothing)) == "all methods: code that cannot be read"
    @test isempty(asks(:(methods = 1; x = (names = 2,); x.names)))    # a local variable, a field
    # Code whose macro cannot be expanded means every name and asks every question.
    @test meant(:(@broken)).refs === nothing
    @test length(meant(:(@broken)).queries) == length(instances(R.QueryClass))
    local_only = meant(:(x = 1))
    @test isempty(local_only.refs) && isempty(local_only.implicit)
    # Code that cannot be read still knows the modules that its module uses.
    @test meant(:(@broken)).used == [(:RegressionTestSelector,)]
end

@testitem "the names that a type names" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    @test R.type_names(t, Tuple{typeof(R.read_trace), Vector{R.Trace}, Type{R.Item}}) ==
          [Q(:RegressionTestSelector, :Item), Q(:RegressionTestSelector, :Trace), Q(:RegressionTestSelector, :read_trace)]
    @test R.type_names(t, Union{R.Item, Val{R.read_trace}}) ==
          [Q(:RegressionTestSelector, :Item), Q(:RegressionTestSelector, :read_trace)]
    @test isempty(R.type_names(t, Tuple{typeof(sum), Vector{Int}}))
end

@testitem "a qualified name is its module's path and its name" setup=[Package] begin
    @test R.QualifiedName(R.Trace) == Q(:RegressionTestSelector, :Trace)
    @test R.QualifiedName(GlobalRef(R.Tag, :ITEM)) == Q(:RegressionTestSelector, :Tag, :ITEM)
    @test R.name_text(Q(:Main, Symbol("@testitem x"), :S)) == "Main.@testitem x.S"
    @test R.sorted_names([Q(:P, :b), Q(:P, :Inner, :a), Q(:P, :a)]) == [Q(:P, :a), Q(:P, :b), Q(:P, :Inner, :a)]
end

@testitem "the constant that top-level code defines" setup=[Package] begin
    @test R.defined_constant(:(const X = 1)) === :X
    @test R.defined_constant(:(const X::Int = 1)) === :X
    @test R.defined_constant(:(global X = 1)) === nothing
    @test R.defined_constant(:(X = 1)) === nothing
    @test R.defined_constant(:(const a, b = 1, 2)) === nothing
    @test R.defined_constant(:(f(X))) === nothing
end

@testitem "a type definition names the types of its modules" setup=[Package] begin
    d(mod, name) = R.Definition(R.TYPE_KIND, "f.jl", mod, name, "")
    @test R.is_named(Q(:Pkg, :A, :T), d((:A,), :T))
    @test !R.is_named(Q(:Pkg, :B, :T), d((:A,), :T))
    @test R.is_named(Q(:Pkg, :B, :T), d((), :T))      # an included file says nothing of its module
    @test R.is_named(Q(:Pkg, :T), d((:Pkg,), :T))
    @test !R.is_named(Q(:Pkg, :TT), d((), :T))
    @test !R.is_named(Q(:Pkg, :XA, :T), d((:A,), :T))
    @test R.is_named(Q(:Pkg, :A, :B, :T), d((:A, :B), :T))
    @test !R.is_named(Q(:T), d((:A,), :T))
    # The full name of a module that is known is the module of the type.
    @test R.is_named(Q(:Pkg, :A, :T), d((:Pkg, :A), :T))
    @test !R.is_named(Q(:Pkg, :B, :T), d((:Pkg,), :T))
end

@testitem "a constant computed from a changed name is found by the names that its code uses" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    other(text, uses) = R.Definition(R.OTHER_KIND, "f.jl", (:RegressionTestSelector,), R.NO_NAME, text, R.QualifiedName[], uses)
    changed() = Set([Q(:RegressionTestSelector, :Changed)])
    # `TRACE_VERSION` is a constant of the package: computed from `Changed`, it changes with it.
    names = changed()
    @test R.computed_constants!(names, t, [other("const TRACE_VERSION = string(Changed)", [:Changed, :TRACE_VERSION, :string])]) === nothing
    @test Q(:RegressionTestSelector, :TRACE_VERSION) in names
    # Code that has the name in a string does not use it.
    names = changed()
    @test R.computed_constants!(names, t, [other("const TRACE_VERSION = \"Changed\"", [:TRACE_VERSION])]) === nothing
    @test names == changed()
    # Code that uses it and is not a constant: a reason to run every test item.
    @test R.computed_constants!(changed(), t, [other("register(Changed)", [:Changed, :register])]) isa R.RunAll
end

@testitem "the names whose export changed" setup=[Package] begin
    # A name that the module `mod` exports (or only declares public), meaning
    # the global of its own module unless said.
    p(mod, name; exported=true, meaning=R.QualifiedName(mod, name)) = R.PublicName(mod, name, exported, meaning)
    changed(before, now) = (R.changed_public_names(before, now), R.changed_through_using(before, now))
    a, b = p((:P,), :a), p((:P,), :b)
    @test changed([a, b], [b, a]) == (Symbol[], R.QualifiedName[])
    @test changed([a], [a, b]) == ([:b], [Q(:P, :b)])
    @test changed([a, b], [a]) == ([:b], [Q(:P, :b)])
    # `using` brings in the exported names only.
    @test changed([a], [p((:P,), :a; exported=false)]) == ([:a], [Q(:P, :a)])
    @test changed([p((:P,), :a; exported=false)], [a]) == ([:a], [Q(:P, :a)])
    @test changed([a], [a, p((:P,), :c; exported=false)]) == ([:c], R.QualifiedName[])
    # An exported name that means another global now.
    @test changed([a], [p((:P,), :a; meaning=Q(:Base, :a))]) == ([:a], [Q(:P, :a)])
    @test changed([a], [p((:P,), :a; meaning=R.AMBIGUOUS_BINDING)]) == ([:a], [Q(:P, :a)])
    # Each module counts on its own: a submodule that exports the name too
    # does not hide that the parent no longer does.
    inner = p((:P, :Inner), :a)
    @test changed([a, inner], [inner]) == ([:a], [Q(:P, :a)])
    @test changed([a], [a, inner]) == ([:a], [Q(:P, :Inner, :a)])
end

@testitem "the names that the modules of the package declare public are read from their bindings" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    public = R.public_names(t)
    @test !isempty(public)
    for x in public
        m = foldl(getproperty, x.mod[2:end]; init=RegressionTestSelector)
        @test x.exported == Base.isexported(m, x.name) && Base.ispublic(m, x.name)
        @test x.meaning == R.binding_meaning(GlobalRef(m, x.name))
    end
    @test issorted(public; by=x -> (x.mod, x.name))
end

@testitem "a supertype that moves is one that the type leaves and one that it joins" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    moved(before, after) = R.moved_supertypes(t, before, after)
    @test moved("struct C <: Integer end", "struct C <: Integer end") == R.QualifiedName[]
    @test Set(moved("struct C <: Integer end", "struct C <: AbstractFloat end")) == Set([Q(:Core, :AbstractFloat), Q(:Core, :Integer)])
    # The parameters count: `subtypes(AbstractVector{Int})` differs.
    @test moved("struct C <: AbstractVector{Int} end", "struct C <: AbstractVector{Float64} end") == [Q(:Core, :AbstractArray)]
    @test moved("struct C end", "struct C <: Integer end") == [Q(:Core, :Integer)]
    @test moved("struct C <: Integer\n    a::Int\nend", "struct C <: Integer\n    a::Int\n    b::Int\nend") == R.QualifiedName[]
    # A name that means no type moves nothing that can be named.
    @test moved("struct C <: NoSuchType end", "struct C end") == R.QualifiedName[]
end

@testitem "a definition whose printed text is no syntax changes as code that runs" setup=[Package] begin
    # `expr_text` prints `@traitfn f((g::AG)::!IsDirected)` so that it does not parse again.
    @test R.parsed_text("@traitfn function articulation((g::AG)::!IsDirected) end") === nothing
    @test R.parsed_text("const C = 1") == :(const C = 1)
    @test R.defined_constant(R.parsed_text("@traitfn function articulation((g::AG)::!IsDirected) end")) === nothing
end
