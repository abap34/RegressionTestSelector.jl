using RegressionTestSelector, Inventory

@testsnippet Stock begin
    const PEN = Item("pen", 1)
    const BOOK = Item("book", 12)
end

@testitem "weight of an item" setup=[Stock] begin
    @test weight(PEN) == 1
end

@testitem "weight of a box" setup=[Stock] begin
    @test weight(Box([PEN, BOOK])) == 13
end

@testitem "capacity" setup=[Stock] begin
    @test capacity(Box([PEN])) == 9
end

@testitem "describe" setup=[Stock] begin
    @test describe(BOOK) == "Item of 12"
end

@testitem "heavy" setup=[Stock] begin
    @test heavy(BOOK)
    @test !heavy(PEN)
end

@testitem "lightest" setup=[Stock] begin
    @test Inventory.lightest(Box([BOOK, PEN])) === PEN
end

@testitem "checked" begin
    @test (@checked 2 + 3) == 5
    @test_throws ErrorException @checked(-1)
end

@testitem "pack" setup=[Stock] begin
    @test length(pack(PEN, BOOK).items) == 2
end

@testitem "settings" begin
    @test Inventory.scaled(Inventory.Settings(), 4) == 4
end

@testitem "registry" begin
    @test registered() == [:item, :box]
end

@testitem "table" begin
    @test Inventory.TABLE == [2, 4, 6]
end

@testitem "initialized" begin
    @test initialized() == 3
end

@testitem "fieldsum" setup=[Stock] begin
    @test fieldsum(BOOK) == 12
end

@testitem "symbols" begin
    @test :a + :b === :ab
end

@testitem "show" setup=[Stock] begin
    @test repr(PEN) == "Item(pen, 1)"
end

@testitem "methods of weight" begin
    @test length(methods(weight)) == 2
end

@testitem "exports" begin
    @test :capacity in names(Inventory)
end

@testitem "units" begin
    @test Inventory.Units.grams(5) == 5
end

@testitem "alias" begin
    @test Inventory.Things == Vector{Inventory.Thing}
end

@testitem "version text" begin
    @test Inventory.version_text() == "Inventory on Julia 1"
end

@testsnippet Docs begin
    using Markdown, REPL
end

@testitem "docstring" setup=[Docs] begin
    @test endswith(strip(string(@doc weight)), "in grams.")
end

@testitem "version" begin
    @test pkgversion(Inventory) == v"0.1.0"
end

@testitem "arithmetic" begin
    @test 1 + 1 == 2
end
