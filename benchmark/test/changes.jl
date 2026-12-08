@testitem "a token of the body of a method becomes another" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\nf(x) = x + 1\nend\n")
    cs = changes_of(dir, B.TOKEN, B.METHOD)
    @test sort([(c.before, c.after) for c in cs]) == [("+", "-"), ("1", "2")]
    @test sort([edited_text(dir, c) for c in cs]) == ["module P\nf(x) = x + 2\nend\n", "module P\nf(x) = x - 1\nend\n"]
    @test all(c -> c.line == 2, cs)
end

@testitem "a call is negated only where the name is called" setup=[Bench] begin
    code = "module P\nf(x) = isempty(x)\ng(x) = map(isempty, x)\nh(x) = Base.isempty(x)\nend\n"
    dir = package_with("src/P.jl" => code)
    negated = [c for c in B.package_changes(dir) if c.after == "!isempty"]
    # `isempty(x)` only: not `isempty` as a value, nor the name after `Base.`.
    @test [c.line for c in negated] == [2]
    @test edited_text(dir, only(negated)) == replace(code, "= isempty(x)" => "= !isempty(x)")
end

@testitem "each kind of top-level statement is its region" setup=[Bench] begin
    code = """
        module P
        using Base: sum as total
        export f
        const C = 1
        abstract type A end
        struct S <: A
            x::Int
        end
        Base.@kwdef struct K
            k::Int = 2
        end
        \"\"\"
        The docstring of g.
        \"\"\"
        g(x::Int) = x * 3
        Base.length(s::S) = 4
        macro m(ex)
            :(\$(esc(ex)) + 5)
        end
        @generated h(x) = :(6)
        function __init__()
            nothing
        end
        push!([], 7)
        if 8 > 0
            q() = 9
        end
        @eval r() = 10
        end
        """
    dir = package_with("src/P.jl" => code, "Project.toml" => "name = \"P\"\nversion = \"0.1.0\"\n",
        "test/runtests.jl" => "@testsnippet S begin\n    x = 11\nend\n@noskip @testitem \"t\" begin\n    @test 12 == 12\nend\n")
    found = Set((c.operator, c.region, c.before) for c in B.package_changes(dir))
    @test (B.SWAP_IMPORT, B.IMPORT, "sum") in found
    @test (B.UNEXPORT, B.EXPORT, "export f") in found
    @test (B.TOKEN, B.CONSTANT, "1") in found
    @test (B.DROP_SUPERTYPE, B.TYPE, "S <: A") in found
    @test (B.TOKEN, B.TYPE, "2") in found
    @test (B.EDIT_DOCSTRING, B.DOCSTRING, "") in found
    @test (B.TOKEN, B.METHOD, "3") in found
    @test (B.DROP_ANNOTATION, B.METHOD, "x::Int") in found
    @test (B.TOKEN, B.OTHER_METHOD, "4") in found
    @test (B.DROP_ANNOTATION, B.OTHER_METHOD, "s::S") in found
    @test (B.TOKEN, B.MACRO, "5") in found
    @test (B.TOKEN, B.GENERATED, "6") in found
    @test (B.DELETE_METHOD, B.INIT, "function __init__()\n    nothing\nend") in found
    @test (B.TOKEN, B.LOAD_CODE, "7") in found
    @test (B.TOKEN, B.CONDITION, "8") in found
    @test (B.TOKEN, B.METHOD, "9") in found
    @test (B.TOKEN, B.MACRO_CALL, "10") in found
    @test (B.TOKEN, B.SNIPPET, "11") in found
    @test (B.TOKEN, B.ITEM, "12") in found
    @test (B.BUMP_VERSION, B.PROJECT, "0.1.0") in found
    @test (B.SHIFT_LINES, B.FILE, "") in found
    # The functions of P that it does not export, but not `__init__`.
    @test sort([c.after for c in B.package_changes(dir) if c.operator == B.EXPORT_NAME]) == ["export g\n", "export h\n", "export q\n"]
    # Every change leaves code that parses.
    for c in B.package_changes(dir)
        e = only(c.modifications)
        e.file == "src/P.jl" && @test Meta.parseall(String(B.edited(Vector{UInt8}(codeunits(code)), e))) isa Expr
    end
    @test edited_text(dir, only(changes_of(dir, B.DROP_SUPERTYPE, B.TYPE))) == replace(code, "struct S <: A" => "struct S")
end

@testitem "a deleted method takes its docstring and macros with it" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\n\"doc\"\n@inline f(x) = 1\ng(x) = 2\nend\n")
    cs = changes_of(dir, B.DELETE_METHOD, B.METHOD)
    @test sort([edited_text(dir, c) for c in cs]) == ["module P\n\ng(x) = 2\nend\n", "module P\n\"doc\"\n@inline f(x) = 1\n\nend\n"]
end

@testitem "an exported name is exported before the end of its module" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\nexport f\nf() = 1\ng() = 2\nmodule Q\nh() = 3\nend\nend\n")
    texts = sort([edited_text(dir, c) for c in changes_of(dir, B.EXPORT_NAME, B.EXPORT)])
    @test texts == ["module P\nexport f\nf() = 1\ng() = 2\nmodule Q\nh() = 3\nend\nexport g\nend\n",
        "module P\nexport f\nf() = 1\ng() = 2\nmodule Q\nh() = 3\nexport h\nend\nend\n"]
end

@testitem "a name that is no longer exported leaves the others" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\nexport f, @m\npublic g\nend\n")
    texts = sort([edited_text(dir, c) for c in changes_of(dir, B.UNEXPORT, B.EXPORT)])
    @test texts == ["module P\nexport @m\npublic g\nend\n", "module P\nexport f\npublic g\nend\n",
        "module P\nexport f, @m\n\nend\n"]
end

@testitem "a docstring gets a sentence inside its string" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\n\"\"\"\n    f(x)\n\nThe f.\n\"\"\"\nf(x) = 1\n\"g\" g(x) = 2\nend\n")
    cs = changes_of(dir, B.EDIT_DOCSTRING, B.DOCSTRING)
    @test length(cs) == 2
    for c in cs
        m = Module()
        Core.eval(m, Meta.parseall(edited_text(dir, c)))
        docs = [string(d.text...) for (_, multi) in Base.Docs.meta(m.P) for d in values(multi.docs)]
        @test count(d -> occursin(strip(B.DOCSTRING_EDIT), d), docs) == 1
    end
end

@testitem "an import that renames a function imports its pair" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\nusing Base: sum as total, max as top, length\nend\n")
    texts = sort([edited_text(dir, c) for c in changes_of(dir, B.SWAP_IMPORT, B.IMPORT)])
    @test texts == ["module P\nusing Base: prod as total, max as top, length\nend\n",
        "module P\nusing Base: sum as total, min as top, length\nend\n"]
end

@testitem "the version of the package gets one more patch" setup=[Bench] begin
    dir = package_with("Project.toml" => "version = \"1.2.3-DEV\"\nname = \"P\"\n", "src/P.jl" => "module P\nend\n")
    c = only(changes_of(dir, B.BUMP_VERSION, B.PROJECT))
    # The project file is written with its keys sorted, as the copies write it.
    @test edited_text(dir, c) == "name = \"P\"\nversion = \"1.2.4-DEV\"\n"
    @test (c.before, c.after) == ("1.2.3-DEV", "1.2.4-DEV")
end

@testitem "an edit leaves the file as it was afterwards" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\nf(x) = x + 1\nend\n")
    c = first(changes_of(dir, B.TOKEN, B.METHOD))
    seen = B.with_edits(() -> read(joinpath(dir, "src/P.jl"), String), dir, c.modifications)
    @test seen == edited_text(dir, c)
    @test_throws ErrorException B.with_edits(() -> error("in the edit"), dir, c.modifications)
    @test read(joinpath(dir, "src/P.jl"), String) == "module P\nf(x) = x + 1\nend\n"
end

@testitem "rewrites make, replace and remove whole files, and leave them as they were" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\ninclude(\"a.jl\")\nend\n", "src/a.jl" => "a() = 1\n")
    rewrites = B.Modification[B.Rewrite("src/a.jl", nothing), B.Rewrite("src/b/c.jl", "c() = 3\n"),
        B.Rewrite("src/P.jl", "module P\ninclude(\"b/c.jl\")\nend\n")]
    seen = B.with_edits(dir, rewrites) do
        (isfile(joinpath(dir, "src/a.jl")), read(joinpath(dir, "src/b/c.jl"), String), read(joinpath(dir, "src/P.jl"), String))
    end
    @test seen == (false, "c() = 3\n", "module P\ninclude(\"b/c.jl\")\nend\n")
    @test read(joinpath(dir, "src/a.jl"), String) == "a() = 1\n"
    @test !isfile(joinpath(dir, "src/b/c.jl"))
    @test read(joinpath(dir, "src/P.jl"), String) == "module P\ninclude(\"a.jl\")\nend\n"
end

@testitem "sampling draws at most so many changes of each operator and region, the same with the seed" setup=[Bench] begin
    dir = package_with("src/P.jl" => "module P\nf(x) = 1 + 2 + 3 + 4\ng(x::Int) = 5\nend\n")
    all_changes = B.package_changes(dir)
    drawn = B.sample(all_changes, 2, 7)
    @test count(c -> c.operator == B.TOKEN && c.region == B.METHOD, drawn) == 2
    @test count(c -> c.operator == B.DROP_ANNOTATION, drawn) == 1
    @test B.describe.(drawn) == B.describe.(B.sample(all_changes, 2, 7))
end

@testitem "a copy of a package loads this checkout of the selector" setup=[Bench] begin
    dir = package_with("Project.toml" => "name = \"P\"\n\n[sources]\nRegressionTestSelector = {path = \"../..\"}\n",
        "test/Project.toml" => "[sources]\nRegressionTestSelector = {path = \"..\"}\n", "src/P.jl" => "module P\nend\n",
        joinpath(B.RTS.RECORDING_DIR, B.RTS.TRACE_FILE) => "", "Manifest.toml" => "")
    dest = joinpath(mktempdir(), "copy")
    B.copy_package(dir, dest)
    for project in ("Project.toml", joinpath("test", "Project.toml"))
        @test B.TOML.parsefile(joinpath(dest, project))["sources"]["RegressionTestSelector"] == Dict("path" => B.PRODUCT_DIR)
    end
    @test !isdir(joinpath(dest, ".rts"))
    @test !isfile(joinpath(dest, "Manifest.toml"))
end
