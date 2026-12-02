using RegressionTestSelector, Shapes

@testsnippet Radius begin
    const RADIUS = 1.0
end

@testitem "circle" setup=[Radius] begin
    @test area(Circle(RADIUS)) > 3
end

include("square.jl")
