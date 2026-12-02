module Shapes

export Circle, Square, area, perimeter

struct Circle
    r::Float64
end

struct Square
    a::Float64
end

area(c::Circle) = pi * c.r * c.r
area(s::Square) = s.a * s.a
perimeter(s::Square) = 4 * s.a

end
