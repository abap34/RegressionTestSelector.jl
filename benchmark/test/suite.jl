@testitem "the catalog names each package with a patch" setup=[Bench] begin
    entries = B.read_catalog(B.CATALOG)
    @test [e.name for e in entries] == ["OrderedCollections", "Combinatorics", "DataStructures"]
    for e in entries
        @test isfile(B.patch_path(e))
        @test length(e.commit) == 40 && e.commits > 0 && e.per_group > 0
    end
end

@testitem "a suite keeps the rows and the tables of the packages that ran before" setup=[Bench] begin
    entries = B.read_catalog(B.CATALOG)
    work = mktempdir()
    table = joinpath(work, B.SuiteFiles.CATALOG)
    rows = Dict(e.name => B.catalog_row(e) for e in entries[[3, 1]])
    B.write_catalog_table(table, rows, entries)
    read = B.read_rows(table)
    @test [r["package"] for r in read] == ["OrderedCollections", "DataStructures"]
    @test read[1] == B.catalog_row(entries[1])
    @test length(read[1]["patch_sha256"]) == 64
    # Only the work directories of benchmarks that began are tabled.
    for (e, k) in ((entries[2], B.USE_OPERATORS), (entries[1], B.UNDO_COMMITS))
        mkpath(joinpath(work, B.work_name(e, k)))
        touch(joinpath(work, B.work_name(e, k), B.WorkFiles.SETUP))
    end
    mkpath(joinpath(work, B.work_name(entries[3], B.UNDO_COMMITS)))
    @test basename.(B.begun_works(work, entries)) == ["OrderedCollections-commits", "Combinatorics-operators"]
end
