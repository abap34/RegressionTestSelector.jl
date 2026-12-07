"""
Items and boxes: an example package of the benchmarks, with every kind of
definition that the selector follows, each used by some test items.
"""
module Inventory

using Base: sum as total

export Item, Box, weight, capacity, describe, heavy, pack, registered, initialized, fieldsum, @checked

const UNIT = 2
const LIMITS = (low = 1, high = 10)
const TABLE = [i * UNIT for i in 1:3]

abstract type Thing end

struct Item <: Thing
    name::String
    mass::Int
end

struct Box <: Thing
    items::Vector{Item}
end

Base.@kwdef struct Settings
    strict::Bool = false
    scale::Int = 1
end

const Things = Vector{Thing}

module Units
const GRAM = 1
grams(x) = x * GRAM
end

"""
    weight(x)

The weight of `x`, in grams.
"""
weight(i::Item) = Units.grams(i.mass)
weight(b::Box) = total(weight, b.items)

capacity(b::Box) = LIMITS.high - length(b.items)

describe(t::Thing) = string(nameof(typeof(t)), " of ", weight(t))

heavy(i::Item) = i.mass > 5 * UNIT

function lightest(b::Box)
    isempty(b.items) && return nothing
    return first(sort(b.items; by=weight))
end

macro checked(ex)
    return quote
        local v = $(esc(ex))
        v >= 0 || error("negative: ", v)
        v
    end
end

pack(items::Item...) = @checked(length(items)) > 0 ? Box(collect(items)) : Box(Item[])

scaled(s::Settings, x) = s.strict ? x : s.scale * x

const REGISTRY = Symbol[]
push!(REGISTRY, :item)
push!(REGISTRY, :box)
registered() = copy(REGISTRY)

const STATE = Ref(0)
function __init__()
    STATE[] = 3
end
initialized() = STATE[]

@generated function fieldsum(x)
    terms = [:(getfield(x, $(QuoteNode(n)))) for n in fieldnames(x) if fieldtype(x, n) <: Integer]
    return isempty(terms) ? 0 : :(+($(terms...)))
end

Base.:+(a::Symbol, b::Symbol) = Symbol(a, b)

Base.show(io::IO, i::Item) = print(io, "Item(", i.name, ", ", i.mass, ")")

if VERSION >= v"1.0"
    version_text() = string("Inventory on Julia ", VERSION.major)
end

end
