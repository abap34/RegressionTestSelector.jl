@testsnippet Traces begin
    # A recording that holds `definitions` and nothing else.
    trace_of(definitions::Vector{R.Definition}) = R.Trace("", String[], definitions, R.Binding[], R.RecordedMethod[],
        Int[], Int[], R.RecordedSignature[], Dict{Symbol,String}(), R.RecordedItem[], Pair{String,Float64}[], (), String[], Pair{String,String}[])
    definitions_of(code::String) = R.collect!(R.Sources(), "f.jl", R.Scope(Module(:Pkg), ""), Meta.parseall(code)).definitions
end

@testitem "a name is matched whole" setup=[Package] begin
    plain = R.names_pattern(["D", "T"], false)
    @test occursin(plain, "@test D == 8")
    @test occursin(plain, "x.D")              # it may be qualified in the text
    @test occursin(plain, "Vector{T}")
    for text in ("DD", "D2", "x_D", "D!", "Dé", "TD")
        @test !occursin(plain, text)
    end
    qualified = R.names_pattern(["Pkg.T"], true)
    @test occursin(qualified, "Tuple{typeof(f), Pkg.T}")
    @test !occursin(qualified, "Other.Pkg.T")   # a module of the same name inside another one
    @test !occursin(qualified, "Pkg.TT")
    # Characters that a regular expression gives a meaning to stand for themselves.
    @test occursin(R.names_pattern(["a.b+c"], false), "(a.b+c)")
    @test !occursin(R.names_pattern(["a.b"], false), "axb")
end

@testitem "the last part of a qualified name" setup=[Package] begin
    @test R.last_part("A.B.c") == "c"
    @test R.last_part("c") == "c"
    @test R.last_part("Main.var\"@testitem x\".S") == "S"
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
    @test R.is_named("Pkg.A.T", d("A", :T))
    @test !R.is_named("Pkg.B.T", d("A", :T))
    @test R.is_named("Pkg.B.T", d("", :T))      # an included file says nothing of its module
    @test R.is_named("Pkg.T", d("Pkg", :T))
    @test !R.is_named("Pkg.TT", d("", :T))
    @test !R.is_named("Pkg.XA.T", d("A", :T))
    @test R.is_named("Pkg.A.B.T", d("A.B", :T))
    # The full name of a module that is known is the module of the type.
    @test R.is_named("Pkg.A.T", d("Pkg.A", :T))
    @test !R.is_named("Pkg.B.T", d("Pkg", :T))
end

@testitem "a constant computed from a changed name is found by the names that its code uses" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    other(text, uses) = R.Definition(R.OTHER_KIND, "f.jl", "RegressionTestSelector", R.NO_NAME, text, String[], uses)
    changed() = Set(["RegressionTestSelector.Changed"])
    # `TRACE_VERSION` is a constant of the package: computed from `Changed`, it changes with it.
    names = changed()
    @test R.computed_constants!(names, t, [other("const TRACE_VERSION = string(Changed)", [:Changed, :TRACE_VERSION, :string])]) === nothing
    @test "RegressionTestSelector.TRACE_VERSION" in names
    # Code that has the name in a string does not use it.
    names = changed()
    @test R.computed_constants!(names, t, [other("const TRACE_VERSION = \"Changed\"", [:TRACE_VERSION])]) === nothing
    @test names == changed()
    # Code that uses it and is not a constant: a reason to run every test item.
    @test R.computed_constants!(changed(), t, [other("register(Changed)", [:Changed, :register])]) isa String
end

@testitem "the names whose export changed" setup=[Package, Traces] begin
    changed(before, after) = R.changed_exports(trace_of(definitions_of(before)), definitions_of(after))
    @test changed("export a\nexport b", "export b, a") == String[]
    @test changed("export a", "export a, b") == ["b"]
    @test changed("export a, b", "export a") == ["b"]
    @test changed("export answer", "public answer") == ["answer"]
    @test changed("public answer", "export answer") == ["answer"]
    # Each module counts on its own.
    @test changed("export answer\nmodule Inner\nexport answer\nend", "module Inner\nexport answer\nend") == ["answer"]
    @test changed("module A\nexport x\nend", "module B\nexport x\nend") == ["x"]
    @test changed("export a, b", "export c") == ["a", "b", "c"]
end

@testitem "a supertype that moves is one that the type leaves and one that it joins" setup=[Package] begin
    t = R.Target(RegressionTestSelector)
    moved(before, after) = R.moved_supertypes(t, before, after)
    @test moved("struct C <: Integer end", "struct C <: Integer end") == String[]
    @test sort(moved("struct C <: Integer end", "struct C <: AbstractFloat end")) == ["Core.AbstractFloat", "Core.Integer"]
    # The parameters count: `subtypes(AbstractVector{Int})` differs.
    @test moved("struct C <: AbstractVector{Int} end", "struct C <: AbstractVector{Float64} end") == ["Core.AbstractArray"]
    @test moved("struct C end", "struct C <: Integer end") == ["Core.Integer"]
    @test moved("struct C <: Integer\n    a::Int\nend", "struct C <: Integer\n    a::Int\n    b::Int\nend") == String[]
    # A name that means no type moves nothing that can be named.
    @test moved("struct C <: NoSuchType end", "struct C end") == String[]
end

@testitem "a definition whose printed text is no syntax changes as code that runs" setup=[Package] begin
    # `expr_text` prints `@traitfn f((g::AG)::!IsDirected)` so that it does not parse again.
    @test R.parsed_text("@traitfn function articulation((g::AG)::!IsDirected) end") === nothing
    @test R.parsed_text("const C = 1") == :(const C = 1)
    @test R.defined_constant(R.parsed_text("@traitfn function articulation((g::AG)::!IsDirected) end")) === nothing
end
