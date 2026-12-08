@testsnippet Tree begin
    # Writes `files` (path => text) under `dir`.
    function write_files(dir, files)
        for (path, text) in files
            mkpath(dirname(joinpath(dir, path)))
            write(joinpath(dir, path), text)
        end
        return dir
    end
end

@testitem "the patterns of ignored files" setup=[Package] begin
    ignored(path, patterns...) = R.ignored(path, R.IgnoredPaths(collect(patterns)))
    @test ignored("docs/make.jl", "docs/**")
    @test ignored("docs/src/index.md", "docs/**")
    @test !ignored("docs", "docs/**")
    @test ignored("README.md", "*.md")
    @test !ignored("docs/README.md", "*.md")       # `*` stops at `/`
    @test ignored("docs/README.md", "**.md")
    @test ignored("LICENSE", "LICENSE*") && ignored("LICENSE.md", "LICENSE*")
    @test !ignored("src/LICENSE", "LICENSE*")      # the whole path matches
    @test ignored(".github/workflows/ci.yml", ".github/**")
    @test !ignored("xgithub/ci.yml", ".github/**") # `.` is a dot
    @test ignored("a+b(1).txt", "a+b(1).txt")      # and so is every other character
    @test !ignored("aab1.txt", "a+b(1).txt")
    @test ignored("x", "y", "x")
    @test !ignored("x")
end

@testitem "the files that the test process follows" setup=[Package] begin
    # The manifests of the version of Julia that runs the tests.
    this = string("v", VERSION.major, ".", VERSION.minor)
    for path in ("src/A.jl", "src/sub/b.jl", "ext/AExt.jl", "ext/AExt/c.jl", "Project.toml", "Manifest.toml",
        "JuliaProject.toml", "Manifest-$this.toml", "JuliaManifest-$this.toml", "test/Project.toml", "test/Manifest.toml")
        @test R.followed_file(path)
    end
    for path in ("src/data.txt", "src/A.jl.orig", "test/runtests.jl", "test/data.csv", "deps/build.jl", "docs/make.jl",
        "Artifacts.toml", "LocalPreferences.toml", "README.md", "docs/Project.toml", "test/sub/Project.toml", "A.jl")
        @test !R.followed_file(path)
    end
    # A manifest of another version of Julia is not read by this one.
    other = string("Manifest-v", VERSION.major, ".", VERSION.minor + 1, ".toml")
    @test !R.followed_file(other)
    @test R.is_test_code("test/runtests.jl") && R.is_test_code("test/sub/a.jl")
    @test !R.is_test_code("test/data.txt") && !R.is_test_code("src/A.jl")
end

@testitem "the code of a test file besides its declarations" setup=[Package] begin
    # The code of a file whose `include`s are all of files of declarations only.
    code(text) = R.unfollowed_test_code(text, Returns(true))
    @test code("""
        @testsnippet S begin
            x = 1
        end
        @testitem "a" setup=[S] begin
            @test x == 1
        end
        @noskip @testitem "b" begin
        end
        RegressionTestSelector.@testitem "c" begin
        end
        include("other.jl")
        """) == ""
    @test code("using RegressionTestSelector, P\ninclude(\"a.jl\")\n") == "using RegressionTestSelector, P"
    with_code = code("using P\nconst N = 3\n@testitem \"a\" begin\nend\n")
    @test with_code == "using P\nconst N = 3"
    # Line numbers and comments do not count; code does.
    @test code("using P\n\n# a comment\nconst N = 3\n") == with_code
    @test code("using P\nconst N = 4\n") != with_code
    # An `include` that computes its file is code.
    @test code("include(joinpath(@__DIR__, \"a.jl\"))") != ""
    @test code("for f in readdir()\n    include(f)\nend") != ""
    # An `include` of a file that holds more than declarations is code.
    @test R.unfollowed_test_code("include(\"a.jl\")\ninclude(\"b.jl\")\n", ==("a.jl")) == "include(\"b.jl\")"
    # A file that does not parse is its text.
    @test code("f(x = \n") == "f(x = \n"
    # Data that a test item reads from a `.jl` file is code.
    @test code("1, 2, 3") != ""
end

@testitem "the files of a package, as paths relative to it" setup=[Package, Tree] begin
    mktempdir() do dir
        write_files(dir, ["src/A.jl" => "", "b.txt" => "", "test/c/d.txt" => "", ".git/HEAD" => "", ".git/x/y" => "",
            "rec/trace.tsv" => "", ".github/ci.yml" => ""])
        @test R.package_files(dir) == [".github/ci.yml", "b.txt", "rec/trace.tsv", "src/A.jl", "test/c/d.txt"]
        @test R.package_files(dir; exclude=["rec"]) == [".github/ci.yml", "b.txt", "src/A.jl", "test/c/d.txt"]
        # A link is a file of its own: a linked directory is not followed.
        symlink(joinpath(dir, "test"), joinpath(dir, "linked"))
        symlink(dir, joinpath(dir, "test", "loop"))
        files = R.package_files(dir)
        @test "linked" in files && "test/loop" in files
        @test count(p -> endswith(p, "d.txt"), files) == 1
        # It is known by where it points.
        @test haskey(R.unfollowed_files(dir), "linked")
        before = R.unfollowed_files(dir)["linked"]
        rm(joinpath(dir, "linked"))
        symlink(joinpath(dir, "src"), joinpath(dir, "linked"))
        @test R.unfollowed_files(dir)["linked"] != before
    end
end

@testitem "the digests of the files that the test process does not follow" setup=[Package, Tree] begin
    mktempdir() do dir
        write_files(dir, ["src/P.jl" => "module P end", "src/table.csv" => "1,2", "ext/E.jl" => "module E end",
            "Project.toml" => "name = \"P\"", "Manifest.toml" => "", "test/Project.toml" => "",
            "test/runtests.jl" => "using P\ninclude(\"items.jl\")\n", "test/items.jl" => "@testitem \"a\" begin\nend\n",
            "test/sides.txt" => "2.0", "deps/build.jl" => "", "README.md" => "# P", ".git/HEAD" => "ref"])
        files = R.unfollowed_files(dir)
        @test sort!(collect(keys(files))) == ["README.md", "deps/build.jl", "src/table.csv", "test/runtests.jl", "test/sides.txt"]
        @test all(d -> length(d) == 64, values(files))
        @test sort!(collect(keys(R.unfollowed_files(dir; ignore=R.IgnoredPaths(["*.md", "deps/**"]))))) ==
              ["src/table.csv", "test/runtests.jl", "test/sides.txt"]
        # A test file is known by its code besides its declarations.
        before = files["test/runtests.jl"]
        # A new file of test items, and its `include`, are not.
        write(joinpath(dir, "test", "runtests.jl"), "using P\n\ninclude(\"items.jl\")\ninclude(\"more.jl\")\n")
        write(joinpath(dir, "test", "items.jl"), "@testitem \"a\" begin\n    @test true\nend\n")
        write(joinpath(dir, "test", "more.jl"), "@testitem \"b\" begin\nend\n")
        now = R.unfollowed_files(dir)
        @test now["test/runtests.jl"] == before
        @test !haskey(now, "test/items.jl") && !haskey(now, "test/more.jl")
        @test R.changed_file(files, now) === nothing
        write(joinpath(dir, "test", "sides.txt"), "3.0")
        @test R.changed_file(files, R.unfollowed_files(dir)) == "test/sides.txt"
    end
end

@testitem "the test files that hold only declarations" setup=[Package] begin
    texts = Dict(
        "test/runtests.jl" => "using P\ninclude(\"items.jl\")\ninclude(\"helpers.jl\")\n",
        "test/items.jl" => "@testitem \"a\" begin\nend\ninclude(\"sub/more.jl\")\n",
        "test/sub/more.jl" => "@testsnippet S begin\n    x = 1\nend\n",
        "test/helpers.jl" => "helper() = 1\n",
        # Files that include each other, a file that includes one of them, or a file that is not there.
        "test/a.jl" => "include(\"b.jl\")\n", "test/b.jl" => "include(\"a.jl\")\n",
        "test/c.jl" => "include(\"a.jl\")\n",
        "test/lost.jl" => "include(\"nowhere.jl\")\n",
        "test/broken.jl" => "f(x = \n")
    @test R.declarations_only(texts) == Set(["test/items.jl", "test/sub/more.jl"])
    @test R.included_file("test/sub/more.jl", "../helpers.jl") == "test/helpers.jl"
end

@testitem "an include of a file of helpers is compared, also when it is removed" setup=[Package, Tree] begin
    mktempdir() do dir
        write_files(dir, ["src/P.jl" => "module P end", "Project.toml" => "name = \"P\"",
            "test/runtests.jl" => "using RegressionTestSelector, P\ninclude(\"helpers.jl\")\ninclude(\"items.jl\")\n",
            "test/helpers.jl" => "helper() = 1\n", "test/other.jl" => "helper() = 2\n",
            "test/items.jl" => "@testitem \"a\" begin\n    @test Main.helper() == 1\nend\n"])
        files = R.unfollowed_files(dir)
        runtests(includes...) = write(joinpath(dir, "test", "runtests.jl"),
            join(["using RegressionTestSelector, P"; ["include($(repr(f)))" for f in includes]], '\n'))
        runtests("items.jl")
        @test R.changed_file(files, R.unfollowed_files(dir)) == "test/runtests.jl"
        # The other file of helpers in its place.
        runtests("other.jl", "items.jl")
        @test R.changed_file(files, R.unfollowed_files(dir)) == "test/runtests.jl"
        runtests("helpers.jl", "items.jl")
        @test R.changed_file(files, R.unfollowed_files(dir)) === nothing
    end
end

@testitem "the first file that differs" setup=[Package] begin
    @test R.changed_file(Dict("a" => "1"), Dict("a" => "1")) === nothing
    @test R.changed_file(Dict("a" => "1", "b" => "2"), Dict("a" => "1", "b" => "3")) == "b"
    @test R.changed_file(Dict("a" => "1"), Dict("a" => "1", "c" => "2")) == "c"
    @test R.changed_file(Dict("b" => "1", "c" => "2"), Dict("c" => "2")) == "b"
    @test R.changed_file(Dict{String,String}(), Dict{String,String}()) === nothing
end

@testitem "the digests of files read back as they were written" setup=[Package] begin
    mktempdir() do dir
        digests = Dict("a b/c.txt" => "00ff", "tab\there" => "11", "new\nline" => "22")
        path = R.write_digests(joinpath(dir, "files.tsv"), digests)
        @test R.read_digests(path) == digests
        @test R.read_digests(R.write_digests(joinpath(dir, "none.tsv"), Dict{String,String}())) == Dict{String,String}()
    end
end

@testitem "the project file of a package is JuliaProject.toml before Project.toml" setup=[Package] begin
    mktempdir() do dir
        @test R.project_file(dir) === nothing && R.project_toml(dir) == Dict{String,Any}()
        write(joinpath(dir, R.PROJECT_FILE), "name = \"Plain\"\n")
        @test R.project_file(dir) == joinpath(dir, R.PROJECT_FILE) && R.project_toml(dir)["name"] == "Plain"
        write(joinpath(dir, R.JULIA_PROJECT_FILE), "name = \"Julia\"\n")
        @test R.project_file(dir) == joinpath(dir, R.JULIA_PROJECT_FILE) && R.project_toml(dir)["name"] == "Julia"
    end
end
