# Globals by the path of their module and their name, which a recording
# keeps and compares instead of their text.

"""
    ModulePath

The path of a module from its root module (`fullname`): `(:P, :Inner)` is `P.Inner`.
"""
const ModulePath = Tuple{Vararg{Symbol}}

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

# The order in which names are listed.
name_order(q::QualifiedName) = (q.path, q.name)

sorted_names(names) = sort!(collect(QualifiedName, names); by=name_order)
