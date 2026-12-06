# Globals by the path of their module and their name, which a recording
# keeps and compares instead of their text.

"""
    ModulePath

The path of a module from its root module (`fullname`): `(:P, :Inner)` is `P.Inner`.
"""
const ModulePath = Tuple{Vararg{Symbol}}

# The modules of Julia itself, which every module sees.
const BASE_AND_CORE = (Base, Core)

"""
    QualifiedName

A global by the path of its module (`ModulePath`) and its name:
`QualifiedName((:P, :Inner), :T)` is `P.Inner.T`.
"""
struct QualifiedName
    path::ModulePath
    name::Symbol
end

QualifiedName(mod::Module, name::Symbol) = QualifiedName(fullname(mod), name)
QualifiedName(D::DataType) = QualifiedName(D.name.module, D.name.name)
QualifiedName(ref::GlobalRef) = QualifiedName(ref.mod, ref.name)

# The name for a person: `P.Inner.T`.
name_text(q::QualifiedName) = join((q.path..., q.name), '.')

"""
    constant_value(mod, name) -> Any
    constant_value(ref) -> Any

The value of the constant global `name` of `mod` (or `ref`), or nothing
when it is not a defined constant.
"""
constant_value(mod::Module, name::Symbol) = isdefinedglobal(mod, name) && isconst(mod, name) ? getglobal(mod, name) : nothing
constant_value(ref::GlobalRef) = constant_value(ref.mod, ref.name)

# The order in which names are listed.
name_order(q::QualifiedName) = (q.path, q.name)

sorted_names(names) = sort!(collect(QualifiedName, names); by=name_order)
