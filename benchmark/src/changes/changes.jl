# The changes that a benchmark makes to a package: what kind of change
# (`Operator`), and where (`Region`).

"""
    Operator

What a change does:

- `TOKEN`: one token becomes another, an integer `n` becomes `n + 1`, or
  an operator or a name of `SWAPS` its pair (`<` becomes `<=`);
- `DELETE_METHOD`: a method definition is gone, with its docstring;
- `DROP_ANNOTATION`: an argument of a method loses its type (`x::Int`
  becomes `x`);
- `DROP_SUPERTYPE`: a type loses its supertype (`struct A <: B` becomes
  `struct A`);
- `UNEXPORT`: a name is no longer exported or public;
- `EXPORT_NAME`: a function of a module that it does not export is
  exported;
- `SWAP_IMPORT`: an import that renames a function imports its pair of
  `IMPORT_SWAPS` instead (`using Base: sum as total` becomes `using Base:
  prod as total`);
- `EDIT_DOCSTRING`: a docstring gets one more sentence;
- `BUMP_VERSION`: the version of the package gets one more patch;
- `SHIFT_LINES`: a comment line is added before the code of a file, which
  moves every definition after it and changes nothing else;
- `REVERT_COMMIT`: a commit of the history of the package is undone: the
  files of its code that it changed are as they were before it
  (`history_changes`).
"""
@enum Operator TOKEN DELETE_METHOD DROP_ANNOTATION DROP_SUPERTYPE UNEXPORT EXPORT_NAME SWAP_IMPORT EDIT_DOCSTRING BUMP_VERSION SHIFT_LINES REVERT_COMMIT

const OPERATOR_VALUES = Dict(TOKEN => "token", DELETE_METHOD => "delete-method", DROP_ANNOTATION => "drop-annotation",
    DROP_SUPERTYPE => "drop-supertype", UNEXPORT => "unexport", EXPORT_NAME => "export-name",
    SWAP_IMPORT => "swap-import", EDIT_DOCSTRING => "edit-docstring", BUMP_VERSION => "bump-version",
    SHIFT_LINES => "shift-lines", REVERT_COMMIT => "revert-commit")

"""
    Region

Where a change is, by what the code there is:

- `METHOD`: a method of a function of the package (its body or its
  signature);
- `OTHER_METHOD`: a method of a function of another module (`Base.show`,
  `Base.:+`);
- `GENERATED`: a generated function (`@generated`);
- `INIT`: the method `__init__`;
- `MACRO`: a macro definition;
- `CONSTANT`: the value of a `const`;
- `TYPE`: a type definition (`struct`, `abstract type`, with the
  defaults of `@kwdef`);
- `IMPORT`: `using` or `import`;
- `EXPORT`: `export` or `public`, or the end of a module where a name is
  exported;
- `DOCSTRING`: a docstring;
- `MACRO_CALL`: a top-level call of another macro;
- `WORKLOAD`: a precompile workload (`@compile_workload`,
  `@setup_workload`);
- `CONDITION`: the condition of a top-level `if`;
- `LOAD_CODE`: other top-level code, which runs when the package loads;
- `ITEM`, `SNIPPET`: the body of a test item, of a snippet;
- `PROJECT`: the project file;
- `FILE`: a file as a whole;
- `COMMIT`: the files of the code that a commit changed.
"""
@enum Region METHOD OTHER_METHOD GENERATED INIT MACRO CONSTANT TYPE IMPORT EXPORT DOCSTRING MACRO_CALL WORKLOAD CONDITION LOAD_CODE ITEM SNIPPET PROJECT FILE COMMIT

const REGION_VALUES = Dict(METHOD => "method", OTHER_METHOD => "other-method", GENERATED => "generated", INIT => "init",
    MACRO => "macro", CONSTANT => "constant", TYPE => "type", IMPORT => "import", EXPORT => "export",
    DOCSTRING => "docstring", MACRO_CALL => "macro-call", WORKLOAD => "workload", CONDITION => "condition",
    LOAD_CODE => "load-code", ITEM => "item", SNIPPET => "snippet", PROJECT => "project", FILE => "file",
    COMMIT => "commit")

"""
    Change

One change of a package: what it does (`Operator`), where (`Region`), the
modifications that make it, the line where it is (0 for a change of whole
files), and the text that it replaces (`before`) with `after`; a commit
that is undone is `before`, by its short hash and subject.
"""
struct Change
    operator::Operator
    region::Region
    modifications::Vector{Modification}
    line::Int
    before::String
    after::String
end

Change(operator::Operator, region::Region, e::Edit, line, before, after) =
    Change(operator, region, Modification[e], line, before, after)

# The files that the change `c` modifies, separated by commas.
change_files(c::Change) = join(unique!([m.file for m in c.modifications]), ",")

# How many characters of a text a description shows.
const SHOWN_CHARACTERS = 60

function shown_text(s::AbstractString)
    s = replace(s, '\n' => "\\n", '\t' => ' ')
    return length(s) <= SHOWN_CHARACTERS ? s : string(first(s, SHOWN_CHARACTERS), "...")
end

"""
    describe(c) -> String

The change `c` in one line: `src/Shapes.jl:12 s.a * s.a -> s.a + s.a`.
"""
describe(c::Change) =
    string(change_files(c), c.line == 0 ? "" : string(":", c.line), " ", shown_text(c.before), " -> ", shown_text(c.after))

"""
    sample(changes, per_group, seed) -> Vector{Change}

At most `per_group` of `changes` for each operator and region, drawn with
the random seed `seed`, in the order of the operators and regions.
"""
function sample(changes::Vector{Change}, per_group::Int, seed::Integer)
    groups = Dict{Tuple{Operator,Region},Vector{Change}}()
    for c in changes
        push!(get!(groups, (c.operator, c.region), Change[]), c)
    end
    out = Change[]
    for key in sort!(collect(keys(groups)))
        drawn = shuffle(Xoshiro(seed), groups[key])
        append!(out, drawn[1:min(per_group, length(drawn))])
    end
    return out
end
