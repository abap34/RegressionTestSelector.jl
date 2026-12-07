@testitem "a change undoes one commit of the code while the files of the commit are as it left them" setup=[Bench] begin
    repo = package_with("Project.toml" => "name = \"P\"\n", "src/P.jl" => "module P\ninclude(\"a.jl\")\nend\n",
        "src/a.jl" => "a() = 1\n")
    git(args...) = run(pipeline(`git -C $repo -c user.name=bench -c user.email=bench@localhost $args`; stdout=devnull))
    git("init", "-q")
    git("add", ".")
    git("commit", "-qm", "first")
    write(joinpath(repo, "src/a.jl"), "a() = 2\n")
    git("commit", "-qam", "change a")
    write(joinpath(repo, "notes.txt"), "no code\n")
    git("add", ".")
    git("commit", "-qm", "change no code")
    write(joinpath(repo, "src/b.jl"), "b() = 3\n")
    write(joinpath(repo, "src/P.jl"), "module P\ninclude(\"a.jl\")\ninclude(\"b.jl\")\nend\n")
    git("add", ".")
    git("commit", "-qm", "add b")
    write(joinpath(repo, "src/a.jl"), "a() = 4\n")
    git("commit", "-qam", "change a again")
    pkg = B.copy_package(repo, joinpath(mktempdir(), "P"))
    cs = B.history_changes(pkg, repo)
    # `change a` left a.jl as `a() = 2`, which changed since; `first` has no parent.
    @test [split(c.before, ' '; limit=2)[2] for c in cs] == ["change a again", "add b"]
    @test all(c -> c.operator == B.REVERT_COMMIT && c.region == B.COMMIT && c.after == B.UNDONE, cs)
    @test only(cs[1].modifications) == B.Rewrite("src/a.jl", "a() = 2\n")
    @test Set((m.file, m.text) for m in cs[2].modifications) ==
          Set([("src/b.jl", nothing), ("src/P.jl", "module P\ninclude(\"a.jl\")\nend\n")])
    @test B.change_files(cs[2]) in ("src/P.jl,src/b.jl", "src/b.jl,src/P.jl")
    @test length(B.history_changes(pkg, repo; commits=1)) == 1
    # A package whose code is at no commit of the repository.
    write(joinpath(pkg, "src/a.jl"), "a() = 5\n")
    @test_throws ErrorException B.history_changes(pkg, repo)
end
