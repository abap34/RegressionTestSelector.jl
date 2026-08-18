using RegressionTestSelector
using Test
using Aqua
using JET

@testset "RegressionTestSelector.jl" begin
    @testset "Code quality (Aqua.jl)" begin
        Aqua.test_all(RegressionTestSelector)
    end
    @testset "Code linting (JET.jl)" begin
        JET.test_package(RegressionTestSelector; target_defined_modules = true)
    end
    # Write your tests here.
end
