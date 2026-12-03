# RegressionTestSelector.jl

<p align="center">
  <img src="assets/selection.gif" alt="RegressionTestSelector.jl reads the diff and the test items, runs the test items that the change can affect, and skips the rest." width="880">
</p>

RegressionTestSelector.jl is a Julia package that skips the tests which a change cannot affect, so that a test suite runs faster.

> [!CAUTION]
> RegressionTestSelector.jl is an implementation of an experimental approach to regression test selection. I am not yet convinced of its soundness and believe that some soundness holes and bugs remain. Please bear this in mind if you are considering adopting it.

## How to use

### Requirements

- Julia 1.15 (for now, the nightly build).
  - This is just for my own fun. I think supporting 1.14 should not be difficult, and PRs for it are welcome.

### CI

Replace the step that runs the tests with the action of this repository:

```diff
       - uses: actions/checkout@v4
       - uses: julia-actions/setup-julia@v2
         with:
           version: nightly
       - uses: julia-actions/cache@v2
-      - uses: julia-actions/julia-runtest@v1
+      - uses: abap34/RegressionTestSelector.jl@main
+        with:
+          ignore: |
+            README.md
+            docs/**
```

On a push to the default branch and in a scheduled run, every test item runs, and the job saves a recording of what each one used in the cache of GitHub Actions.
Any other job, such as one of a pull request, restores the newest recording of its branch, or else of the default branch, and runs only the test items that the change can affect.
A job that cannot handle the difference runs and records every test item.

| Input | Default | Description |
| --- | --- | --- |
| `project` | `.` | Directory of the package under test: the root of the repository for a package made by PkgTemplates.jl. |
| `ignore` | | Patterns of the files that no test reads, one per line, relative to the package directory (`*` is any characters but `/`, `**` any characters). A change of any other file runs every test item, except the Julia files of `src`, `ext` and `test` and the files of the environments, which the tests follow. |
| `assume` | | What a recording may assume, separated by commas (see [Assumptions](#assumptions)). |
| `key` | | Sets apart the runs of one job that test the package differently, such as the test groups of a matrix (`matrix.group` as the key). The system, the build of Julia, the job and the project set the recordings apart already. |

### Writing tests

Write the tests as setup snippets (`@testsnippet`) and test items (`@testitem`):

```julia
# test/runtests.jl
using RegressionTestSelector, Shapes

@testsnippet Unit begin
    const UNIT = 1.0
end

@testitem "circle" setup=[Unit] begin
    @test area(Circle(UNIT)) == 3.14
end

@testitem "square" setup=[Unit] begin
    @test area(Square(2UNIT)) == 4
end

@testitem "perimeter" begin
    @test perimeter(Square(1.0)) == 4
end

# README.md is in `ignore`, so a test item that reads it has to run every time.
@noskip @testitem "readme" begin
    readme = read(joinpath(pkgdir(Shapes), "README.md"), String)
    @test occursin("area", readme)
end
```

- Each test item runs in a module of its own, which uses `Test` and the package under test. The snippets that it names in `setup` are evaluated again in that module, before its body.
- **Test items must be independent of each other**: the result of one must not depend on whether another ran. The selector does not check it (see [Independence of the test items](#independence-of-the-test-items)).
- `@noskip @testitem "name" begin ... end` declares a test item that runs every time: one that is not independent of the others, or that depends on what the selector does not follow, such as files outside the package or the network.

### Assumptions

For now, it is difficult to skip many tests within a limited time, and making some assumptions on the user's responsibility can improve the performance. These are the assumptions for now, which the input `assume` turns on:

| Assumption | What it assumes |
| --- | --- |
| `workloads` | Whether the code of a precompile workload (inside `@compile_workload` or `@setup_workload`) runs or not makes no difference to the results of the tests. |
| `dependents` | Whether the computation that a package does while it is precompiled happens or not makes no difference to the results of the tests, for a package that depends on the package under test and that the tests load. |
| `macros` | Whether the computation that a macro does while it expands happens or not makes no difference to the results of the tests. |

> [!WARNING]
> When an assumption is wrong, a test that must not be skipped may be skipped.

## How it works

**Recording.** On the first run, the selector runs each test item and records the methods and global variables that it depends on.

<p align="center">
  <img src="assets/record.png" alt="The test items circle, square and describe call methods such as area(::Circle) and describe(::Square), and describe(::Square) depends on area(::Square)." width="620">
</p>

**Selection.** The selector takes the change of the code. When it can handle the change (a simple change of a method, in most cases), it finds from the recording the test items that the change propagates to. When it cannot, it has to run every test item: see [False positives](#false-positives).

<p align="center">
  <img src="assets/select.png" alt="area(::Square) changed: square, which calls it, and describe, which depends on it through describe(::Square), run, and circle is skipped." width="660">
</p>

## Limitations

### Independence of the test items

We assume that the test items do not depend on each other, because it is very hard to show that no such dependencies exist in a practical Julia codebase.

To keep the test items independent, we provide a helper: running them in a random order. A test item whose result changes with the order depends on another one.

```sh
RTS_SHUFFLE=on julia --project -e 'using Pkg; Pkg.test()'
```

### What the selector does not follow

- `@cfunction` and `OpaqueClosure`;
- overlay method tables;
- code that depends on the line of a method (`which(f, types).line`);
- calls that the compiler folds into their results under `@assume_effects`;
- generated functions whose generators read global variables;
- tasks that a test item starts and that keep running while other test items run;
- global state of Base or of other packages that one test item changes and another reads (`setprecision`, `global_logger`).

The test items that depend on them have to be declared with `@noskip`, so that they always run.

There may also be other kinds of reflection that the selector does not follow. A robust way to detect them is still an open problem.

### False positives

When the selector cannot tell which test items a change of the code can affect, it runs every test item: this is safe, but slower than needed. These are the most common cases:

- **A change that reaches code that ran when the package loaded.** With `const TABLE = [square(i) for i in 1:10]`, a change of `square` runs every test item, because any of them may read `TABLE`.
- **A change of top-level code that is not a definition**, such as `push!(REGISTRY, Circle)`, or of a macro that such code calls.
- **Type piracy.** A method that can be called without a type of the package, such as a method of `Base.show` for `Vector{Int}`, was added, changed or is gone.

## Acknowledgments

The interface for writing tests (`@testitem`, `@testsnippet` and `setup=[...]`) is modeled after [TestItems.jl](https://github.com/julia-testitems/TestItems.jl).
