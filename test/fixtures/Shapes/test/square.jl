@testsnippet Sides begin
    const SIDES = parse.(Float64, readlines(joinpath(@__DIR__, "sides.txt")))
end

@testitem "square" setup=[Sides] begin
    @test area(Square(SIDES[1])) == 4.0
end

@testitem "perimeter" setup=[Sides] begin
    @test perimeter(Square(SIDES[2])) == 4.0
end
