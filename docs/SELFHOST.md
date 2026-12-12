# Self-hosting

This page describes how the compiler written in Yerux is built and verified. For what it can do today without Rust
or a C compiler, read [TOOLCHAIN_FREE.md](TOOLCHAIN_FREE.md).

## Self-hosted front end

`selfhost/lexer.yx` lexes Yerux source independently of the Rust compiler.
`yerux tokens file.yx` exposes the Rust lexer for comparison. Both emit one
canonical row per token.

- `Id`, `Str`, `Float`, and `Sym` payloads encode UTF-8 bytes as lowercase
  hex. Numeric values, suffixes, and `Char` scalar values use text.
- `Eof` terminates the stream. Lexical failures produce `Error` and `Note`
  rows with the message, line, column, span length, and notes.
- `yerux tokens-positioned file.yx` and
  `lexer file.yx --positioned` prefix each successful row with its source
  line. The parser uses lines to distinguish postfix calls and indexes from
  statements on the next line, and to attach labels to `break` and `continue`.

`selfhost/parser.yx` reads the positioned token rows and emits a canonical
source AST. Its grammar covers functions and closures, blocks, bindings,
assignments, loops, conditionals and match patterns, aggregate declarations,
traits and implementations, imports, FFI, aliases, constants, and test blocks.
Types include function, tuple, array, slice, range, generic and dynamic types.
Expression parsing handles precedence, calls, fields, indexing, slicing,
struct literals and casts. The original unpositioned fragment input remains
available alongside `yerux ast-expr` and `yerux ast-stmt`.

`if` and `match` also parse where a value is wanted (`let x = if c { a } else
{ b }`, `return match v { P => e, .. }`, as an operand). They give `IfExpr(cond,
Block, Block)` and `MatchExpr(value, [Arm])`; a bare expression after `=>` is
wrapped as `Block([Expr(e)])`, an `else if` becomes `Block([If(..)])`, and an
`if` used as a value without `else` is a syntax rejection on the `if` line. The
Rust source dump (`ast-file`, `locals-file`) emits the same nodes.

`yerux ast-file file.yx` emits the Rust comparison AST for one source file.
It reuses the compiler's expression, statement, block and pattern parser.
Source mode preserves declarations, imports, type spellings and named array
lengths before module loading and type resolution. The dump compares node
kinds, ordering, and payloads. For example, binary precedence is expressed
by nested `Bin` nodes, and a match arm contains its pattern, guard and block.
Some compiler lowerings already occur during parsing, including interpolation,
tuple literals and parallel loops, and are reflected in both dumps.

## Verification

Run `bash tests/selfhost_parser.sh`. It compares positioned token streams and
ASTs for every Git-tracked `.yx` file, including benchmarks, the prelude, the
standard library, and the self-hosted sources themselves, with no mismatch
tolerated. Lexical rejections compare the complete diagnostic rows. Syntax
rejections compare exit status and source line. The script also compares
expression and statement fragments. `tests/run_all.sh` runs this test and
the original lexer and token-format tests.

## Module and name resolution

`selfhost/resolve.yx` reads the parser's source ASTs, builds a per-module
symbol table, and walks declarations, expressions, types, and patterns for
module-qualified names. It follows imports transitively from the entry
directory, applies aliases and visibility, and resolves direct calls to
functions in the current module. It reports cycles, missing modules and
items, private items, duplicate aliases, missing qualifiers, and uses of
aliases as values or binding names.

`yerux resolve-file file.yx` traces the production Rust module loader before
type checking. Both implementations emit rows for the module graph, symbols
and visibility, resolved names and their compiler spellings, and module
errors. The entry module is written as `@`. The comparison sorts rows while
preserving repeated references. It follows the Rust loader's namespace
(`fn`, `struct`, `enum`, and `trait`) and top-level scan. Constants,
type aliases, and FFI declarations are handled later by the Rust parser.
Test bodies are omitted in the loader's normal build mode.

Run `bash tests/selfhost_resolve.sh` to build the three Yerux stages, cache
their ASTs, and compare resolution for every Git-tracked `.yx` entry.
`resolve AST_ROOT ENTRY.yx` expects files under `AST_ROOT` at their source
relative paths, including `src/std/*.yx` for the embedded standard library.
Each cached file contains the output of `parser` on the positioned token
stream. Exit status is 0 for a resolved module graph, 1 for module errors,
and 2 for an unreadable or malformed AST artifact.

Some module fixtures require a specific entry directory when compiling, so invoking each dependency directly can
produce a module rejection. `tests/run_all.sh` runs the comparison.

## Source layout

The stage programs (`lexer`, `parser`, `resolve`, `types`, `codegen`, `fmt`, `lower`, `yerux-self`, `package_tool`) and
`ir.yx`, `x64.yx`, `a64.yx`, `native.yx` are in `selfhost/`. The modules they share are in folders by role:
`selfhost/front/` (`ast`, `locals`), `selfhost/check/` (`type_terms`, `ownership`, `comptime`, generated `names`),
`selfhost/backend/` (`x64alloc`), `selfhost/pkg/` (`semver`, `package_manifest`, `package_git`, `package_resolve`),
and `selfhost/tooling/` (`doc`).
Imports are relative to the folder of the entry file (`import front.ast`), so a stage that is an entry point stays in
`selfhost/`. `bootstrap.sh` lexes and parses `selfhost/*.yx` and `selfhost/*/*.yx`. The cache mirrors the path.
See [selfhost/README.md](../selfhost/README.md) for the map.

## Lexical resolution, type checking, and ownership

`selfhost/front/locals.yx` assigns a source-order identity to each lexical binding.
It tracks function and closure parameters, blocks, `let`/`var`, tuple
destructuring, loop variables, and match patterns and guards. Initializers
see the bindings already in scope, and shadowing introduces a fresh identity.
Reads, moves, and calls through local function values resolve to the nearest
binding. When a reference crosses closure boundaries, the pass records the
binding in each intervening closure once. It leaves nonlocal names for the
module and global symbol lookup.

`yerux locals-file file.yx` walks the Rust parser's native source AST and
exports binding, use, and capture rows. `tests/selfhost_types.sh` compares
these rows for every tracked source, including lexer and parser rejections.
The Rust checker now also computes free uses in lexical scope order, so a
local declaration inside a closure no longer hides a capture used in that
declaration's initializer or outside its block.

`selfhost/types.yx` shares the AST reader with the module resolver and uses
the binding identities to look up local types. It checks primitive literals,
`let` and `var` initializers and direct assignments, function calls and
function values, structs, and methods on concrete types with inherent
`impl` blocks. It infers basic type arguments for generic functions,
struct literals, and enum constructors, and checks function `Copy` bounds.
It checks match payloads and guards and finds missing cases in enum and
Bool patterns, including nested variants and alternatives. For `Option`
and `Result` it handles constructors, selected prelude methods, and `?`.
Arithmetic checking covers contextual numeric literals, operand types,
integer division by ranges that may contain zero, and wrapping methods.
Runtime overflow and divide-by-zero checks run in the production backends.

The ownership mode uses the same types and lexical binding identities. It
tracks moves of owned bindings and by-value receivers, use after move,
reinitialization by assignment, and the states reaching joins in branches
and loops. It checks shared and mutable loans of known arguments and
receivers within a call and protects a match subject while an arm borrows
its payloads.

For generic `Drop`, `types ownership` rejects the `Copy` bound and implicit
copies in `tests/e1967_drop_generic_copy_bound.yx` and
`tests/e1969_drop_implicit_copy.yx`. It accepts `derive Copy` in
`tests/e1968_drop_derive_copy.yx`. It also marks the whole struct family as
owned when a `Drop` impl matches only some instantiations. For example, with
`impl<T> Drop for Tag<List<T>>`, it rejects copying an otherwise Copy
`Tag<Int>`. Full parity requires checking the applicable impl for the actual
type arguments and diagnosing `derive Copy` on destructor-bearing types.

Run `types locals FILE.ast` for binding and capture rows, `types types FILE.ast`
for inferred binding types and type errors, or `types ownership FILE.ast`
for type and ownership errors. The input comes from the self-hosted parser
using positioned tokens. `yerux types-file file.yx` exposes the production
Rust checker's binding types before compile-time evaluation.
`tests/selfhost_types.sh` compares sorted binding rows on accepted type and
ownership fixtures, and principal diagnostic messages on type and ownership
rejections.
`tests/run_all.sh` includes the harness.

## C code generation

`selfhost/codegen.yx` reads the source AST and runs lexical resolution,
type checking, and ownership checking. The emitter uses binding IDs for
locals and expression types for operations. It emits C against
`src/c_runtime.h`, which the Rust C backend also embeds. Both emitters use
the same checked integer operations, panic messages, and string primitives.

The emitter specializes reachable generic functions, structs, enums, and
lists by their concrete type arguments. It supports direct calls, concrete
inherent methods, concrete `Drop` and `Equal` implementations, enums with
payloads, nested patterns and guards, `Option`, `Result`, and `?` with
matching error types. Arrays with fixed literal lengths and copyable
elements, borrowed slices, and `List<T>` support indexing and iteration.
Supported flow includes `if`, short-circuit booleans, `while`, unlabeled
integer and sequence `for` loops, `break`, and `continue`. The emitter also
handles sized integer arithmetic and comparisons, string interpolation
of scalar and text values, moves, `view` and `mut` parameters, field
replacement, and scope cleanup.

A value `if`/`match` is checked like the statement form: the last line of each
branch is its value (`Returns.want`), the first branch fixes the type and the
others must match, branches that exit (`return`, `panic`, `break`) give none,
and moves join as for `if`. Codegen declares a zero-initialised temporary
with the type's drop, assigns each branch's last line to it
(`gen.value_target`) and uses it as the expression's value. `let x = l.at(i)`
on an owned element borrows it (the binding is `View` and lowers to a pointer
into the list), as the Rust checker does; for `Copy` elements it still copies.

Function values use the same code and environment representation as the
Rust C backend. Stored closures copy Copy captures and take ownership of
moved captures. A closure passed directly to a `view fn` or `mut fn`
parameter can borrow the caller's bindings for the call. The runtime drops
captured closures through a worklist, including long chains of environments.

`Box<T>` supports borrowed access through `get()` and `*box`, ownership
transfer through `take()`, and iterative drop for recursive boxes.
Lists can contain recursive structs and enums. A shared worklist releases
cycles that pass through list buffers and ordinary struct or enum fields,
including cycles with boxes. Drop and `clear()` follow the seed compiler's
destructor order.
`Box<dyn Trait>` dispatches through a table for each concrete type and
trait. Worker closures move their captures and return results through
`join()`. Recoverable worker panics drop live owned values before
`join()` reports the failure.

`resolve --link AST_ROOT ENTRY.yx` combines cached source ASTs, validates
imports and visibility, and gives declarations unique module names before
type checking. The source driver supplies implicit `Equal` for non-generic
enums with plain, payload-free variants, including enums in imported modules.
An explicit `Equal` implementation or derive takes precedence.
The linked compiler builds `std.path` from source. Bootstrap
bindings in the C runtime provide the command-line, file, standard-stream,
and subprocess operations used by the stages from `std.env`, `std.fs`,
`std.io`, and `std.process`. Other standard modules can be linked from source
when their dependencies and constructs are supported.

### The `yerux-self` driver

From the repository root on x86-64 Linux, prepare the native stages with a 1.x
seed. Run the installed driver directly after that.

```bash
YERUX_SEED="$PWD/target/debug/yerux" bash selfhost/bootstrap-native.sh target/selfhost
target/selfhost/yerux-self check examples/12_modules/main.yx
target/selfhost/yerux-self build examples/12_modules/main.yx -o /tmp/hello
target/selfhost/yerux-self run examples/project
```

`--selfhost` selects the installed Yerux driver before Rust loads any source.
The CLI uses the executable in `YERUX_SELFHOST` if set, looks for
`yerux-self` or `selfhost/yerux-self` beside itself, tries `target/selfhost`
for Cargo's debug and release binaries, then searches PATH. Selection errors
and selfhost diagnostics are returned directly. Keep the driver, its sibling
stage binaries, and `runtime/` together when moving an installation.

`build`, `run`, `test`, and `bench` emit native code by default. They use the sibling
`lexer`, `parser`, `resolve`, `lower`, and `x64` stages. `run` builds a
temporary executable, inherits the program's standard streams, and returns its
exit status. Arguments after `--` go to the program.
`bench` compiles the selected benchmark blocks, runs one warmup per block
and reports minimum, median and mean wall time across `--runs N` processes
(five by default). `--filter TEXT` selects blocks by name.

`check` validates the linked program with the type and ownership checker in
`lower --check`. Installations without `lower` can use `codegen --check`.
Both paths exit after checking. The ELF path shares the checks for generic
function item bounds and expansion and checks user generic bodies again with
concrete types and const arguments. `ir FILE.yx --full --no-opt` prints the
unoptimized listing from `lower` to stdout. `fmt [FILE.yx|DIR ...]`
formats files in place and checks that the tokens stay the same. With no
paths it walks the current directory. Recursive discovery skips hidden
directories, `target` and `node_modules`. Use `fmt --check` to list files
that would change (exit 1), or `fmt --stdout FILE.yx` to print the formatted
text of one file.

The legacy installation from `bootstrap.sh` uses `--backend-c` for
`build`, `run`, and `test`. This mode accepts `YERUX_CC`, `YERUX_CC_FLAGS`,
`--no-opt`, and `--debug`. In either installation, `c` emits a C translation
unit to stdout or `-o FILE` and needs the C runtime headers. The driver uses
standard host utilities such as `mkdir`, `mktemp`, `mv`, and `rm`.

The resolver loads local imports relative to the entry file's directory
and standard modules from the installed `runtime` directory. Pass
`--runtime DIRECTORY` to use another runtime directory, or use
`build --emit-ast` to write the linked AST.

File builds default to the source filename with its `.yx` suffix removed.
Project builds accept a directory or its `yerux.toml` and default to the
current directory when no input is supplied. For an explicit `.yx` entry,
the driver looks for the nearest enclosing manifest. `build`, `check` and
`run` use the installed `package_tool` to resolve path and
Git dependencies. Normal project commands atomically publish the format-1
lock before compiling, under the same project lock as the Rust CLI
(`flock`). Pass `--locked` to check the existing lock and leave it unchanged.
Project builds default to `target/NAME` and compile `src/main.yx`.
Standard-library modules have priority, then the importing package's direct
dependencies, then its local modules. Dependencies cannot import packages
they do not declare. Compilation publishes the executable on success.
The compiler and resolver still use the supported selfhost language subset.

Build the stages from the repository root and feed the positioned tokens
to the parser. Compile the emitted C with GCC or Clang on Linux.

```bash
cargo build
for stage in lexer parser codegen; do
  target/debug/yerux build "selfhost/$stage.yx" -o "/tmp/yx-$stage"
done
/tmp/yx-lexer examples/06_string.yx --positioned > /tmp/tokens
/tmp/yx-parser /tmp/tokens > /tmp/source.ast
/tmp/yx-codegen /tmp/source.ast > /tmp/source.c
cc -std=gnu11 -O2 -I src /tmp/source.c -o /tmp/program -pthread -lm
/tmp/program
```

`codegen` exits 0 after emitting C, 1 for checker diagnostics, 2 for an
artifact or invocation error, and 3 for an unsupported construct.

Run `bash tests/selfhost_codegen.sh` to bootstrap the compiler. It first
uses the Rust compiler to build seed binaries, then feeds the source for
the stage executables in `selfhost/` through the seed lexer, parser, linker
and checker/emitter. It compiles their C with `cc` and uses those binaries to
build the same executables again. The two generations must emit
byte-identical C. The rebuilt stages run the lexer, parser, resolver and
type parity suites. The harness also compares formatter output against
the seed and checks that rebuilt codegen emits the same C and diagnostics
as the seed on its corpus. It compares the resulting programs' stdout,
stderr, and exit statuses against runs from the Rust C backend.
The script prints how many programs of the corpus the self-hosted C route
matched and fails if that number drops.

Lexer and parser diagnostics: both stages report their first rejection as an
`Error:message:line:col:length` row with `Note:` rows (the parser only in
`--build` mode; its dump mode keeps `SyntaxError:N`), and the driver draws it
like the Rust compiler, including the clipped window of a very long line. The
parser words these like the Rust parser, walks over the braces of every item
first, and also rejects repeated fields, variants, parameters, methods, types
and functions. `tests/selfhost_diagnostics.sh` compares the whole text with the
goldens in `tests/expected/`. The C bootstrap links stages with
`src/c_selfhost_stage.c`, which runs them on a large stack. Native bootstraps
emit the stages with a lazily committed 256 MiB stack and a 16 MiB guard on
Linux x86-64 and AArch64. The entry point preserves the kernel argument and
environment block before switching stacks. Emitters use this startup only
with `YERUX_SELFHOST_STAGE_STACK=1`. The diagnostics script builds and runs
`nesting_near_limit` with an 8 MiB process stack limit and selects native
emission for a native installation.

Diagnostics with spans: a type error found by the self-hosted stages is drawn
like the Rust compiler's (`--> file:line:col`, the source line and `^^^^` under
the offending expression). The parser's `--build` mode adds `Pos(line,col,length)`
to literals and variables (calls and methods already had `Pos(line,col)` for panic
locations), the type stage remembers the last positioned expression it finished
and prints `span:line:col:length` after each error, and the code generator
draws it. Limits: the span is the token of that expression, not the whole
expression; errors in imported modules and in the prelude are printed without a
span. `tests/selfhost/spans/bad_*.yx` with `.err` files fix three drawings.

Error corpus: `tests/selfhost_parity.sh` compares the first error of
`yerux-self check` with `yerux check` on every program the Rust compiler
rejects or accepts. The programs that differ are listed in
`tests/selfhost_parity.known`, and a program that gets worse than listed fails
the test.

The driver links the typed `Atomic<Int>` and `Atomic<Bool>` prelude and can
build `std.sync`. It also links the four-lane `parallel for` scheduler for
integer ranges and lists. Parallel iterations borrow captures for reading
and join before the enclosing code resumes. A bare `spawn move` keeps its
handle alive until the enclosing block exits, including on an early return.
Spaces around `Atomic` and a newline between `spawn` and `move` are
accepted. The regression `conc_channel_worker_panic.yx` covers draining a
bounded channel, reporting a recoverable worker panic through `join()`,
and a fatal parallel-worker panic with its source location and exit code.

The Rust and Yerux emitters produced different C translation units for all
14 concurrency cases when comparing the output of their `c` commands.
Byte identity is verified between self-hosted generations. The comparison
against Rust checks the compiled programs' stdout, stderr, and exit status.

`bash tests/selfhost_stage2.sh` runs on Linux for pull requests and pushes to
main through the fast and full CI suites. It builds generation 1 through
`yerux --selfhost --stage2`, then calls generation 1 directly to build
generation 2. CI compares the emitted C, the stage and package executables, and the
installed runtime between those generations on the same toolchain. It also
checks that generation 2 handles source and project builds, checking, C
output, program arguments and exit status, and compile failures.

`SELFHOST_REJECTIONS=/tmp/rejections.tsv bash tests/selfhost_codegen.sh` keeps the first diagnostic of any
program the C route can not compile.

Set `SELFHOST_REJECTIONS=/tmp/rejections.tsv` to retain the first diagnostic
and category for each unsupported file.

### Migration to the default compiler

Replacing the Rust compiler as the default needs:

1. the native backend to build every program the Rust one builds
   ([current gap](TOOLCHAIN_FREE.md#what-does-not-work-yet));
2. a published signed seed, so that a fresh machine does not need Rust;
3. releases that ship the self-hosted installation;
4. the surfaces still missing in the standalone Yerux CLI: module objects,
   brief and optimized IR, the [Windows target](WINDOWS_SELFHOST.md) and DWARF.

The C bootstrap (`selfhost/bootstrap.sh`, `--stage2`) stays as a parity oracle.
It needs a C compiler: use `YERUX_SEED=/path/to/yerux bash selfhost/bootstrap.sh
target/selfhost` with a compatible seed binary to bootstrap without Cargo, and
`target/selfhost/yerux-self --stage2 -o target/stage2` to build the next
generation. The parser omits `derive` when preparing ASTs for
`--bootstrap-link`, so those compiler stages use explicit copies.
`yerux fmt --selfhost --stdout FILE` and `yerux lsp --selfhost` share the
self-hosted formatter; Linux releases ship it beside the Rust driver.

### Run unit tests with selfhost

`yerux --selfhost test [FILE.yx|DIR ...] [--filter TEXT] [--backend-c] [--no-opt] [--locked]` uses an
installed selfhost driver on Linux. It can also be run as
`target/selfhost/yerux-self test`. From a project root, omitting paths runs top-level `tests/*.yx` with
the same local and dependency imports as `build`. Outside a project,
omitting paths recursively searches the current directory. Explicit files
also use their enclosing project, when present. Each selected test is a
separate program with a 30-second timeout (when `timeout` is in `PATH`) and captured output on failure.

Run `--locked` from the project root without explicit paths. The installed
`package_tool` verifies `yerux.lock` before running any tests. A missing or
stale lock fails without rewriting it.

The native installation uses the Yerux lowering stage and emitter:

```sh
YERUX_SEED="$PWD/target/debug/yerux" bash selfhost/bootstrap-native.sh target/selfhost
target/selfhost/yerux-self build main.yx -o main
target/selfhost/yerux-self run main.yx
target/selfhost/yerux-self test
```

The driver links an AST and calls `lower` and the selected ELF emitter (`x64` or `a64`) from its installation. They read
`runtime/native-library.ast` and emit a Linux ELF without invoking `cc` or `rustc`.
The native pipeline currently emits unoptimized code. Use a separate installation
from the C bootstrap or install both into the same directory to have both backends.
The Linux CI job `selfhost-elf` runs `tests/selfhost_elf_fixedpoint.sh`, which
compares two successive generations of the compiler executables byte for byte.
It then runs `tests/selfhost_cli.sh` against the second generation with a PATH
containing only host utilities and with `YERUX_CC=/no/existe`.

The same installation can cross-compile from an x86-64 Linux host to AArch64
Linux with the experimental `a64` emitter:

```sh
target/selfhost/yerux-self build --target aarch64 main.yx -o main-arm64
qemu-aarch64 ./main-arm64
```

The cross-target option applies to `build`. See the [backend plan](plan-2.0/backend-runtime.md)
for the measured coverage and remaining AArch64 work.

`YERUX=target/debug/yerux bash tests/selfhost_test.sh /path/to/yerux-self`
checks an existing stage installation without rebuilding the stages.

#### Toolchain-free CLI audit

On Linux x86-64, `tests/selfhost_cli.sh /path/to/yerux-self` exercises a native
installation with no `cargo`, `rustc` or `cc` in PATH and
`YERUX_CC=/no/existe`. See [CLI parity](CLI_PARITY.md) for the full command
and flag inventory. The audit covers these entry points:

| Command | Result with the native installation |
| --- | --- |
| `build`, `run`, `test` | Pass with default native ELF output. The smoke test covers exit status and standard streams, project imports and a locked dependency. |
| `check` | Passes for valid input and reports a type error for invalid input. Uses `lower --check` before IR generation, or `codegen --check` before C generation if `lower` is unavailable. |
| `fmt` | Passes for files and directory trees, including `--check` and single-file `--stdout`. Uses the installed Yerux formatter and lexer. |
| `new`, `init` and package commands | `new`, `init`, `add`, `remove`, `lock` and `update` pass through the installed Yerux `package_tool`. The CLI smoke uses path dependencies. The [template test](../tests/selfhost_project_templates.sh) covers the seven templates with local Git repositories. |
| `doc` | Generates Markdown or HTML API pages and an index from source comments, including for files that do not compile. Uses the Yerux implementation linked into the driver. |
| `lsp` | A native installation supports stdio JSON-RPC, incremental document sync, syntax and checker diagnostics, definition of local bindings and items in imports resolved through the lockfile, same-file hover for top-level declarations and formatting of unsaved buffers. The checker uses open import buffers in the package and its dependencies and reports their errors at the relevant documents. See [LSP](LSP.md#selfhost-progress). |
| `c`, `--backend-c`, `--stage2` | `c` emits source with the legacy runtime headers and does not invoke a compiler. Explicit C builds fail at the `YERUX_CC` invocation when headers are available. `--stage2` is the legacy C bootstrap and also requires a C compiler. Use the binary-seed bootstrap for native installation. |

Run executable documentation examples without either toolchain using
`DOCTEST_BACKEND=selfhost-native YERUX=/path/to/yerux-self bash tests/doctests.sh`.
The audit ran just the introduction and tools chapters.

Run `yerux-self doc [--html|--markdown] [-o DIR] [FILE.yx|DIR ...]` to
generate the API reference. With no paths it scans `src/` in a project, or
the current directory outside one. By default it writes to `target/doc`.
Set `YERUX=/path/to/yerux-self` to run `tests/tool_doc.sh` against the
selfhost implementation. The fixture and 33 standard library modules
produced identical Markdown and HTML pages and indexes to Rust in a
byte-for-byte comparison (677 items across 35 modules).

The manual `selfhost-release.yml` builds both Linux archives from a signed binary seed. The `selfhost-elf` CI
job and the tagged release workflow continue to use Cargo.

### Experimental package metadata tool

Build the companion with an installed driver:

```sh
target/selfhost/yerux-self build selfhost/package_tool.yx -o /tmp/package-tool
```

From a project root, `/tmp/package-tool render-lock` prints the format-1
lock for a simple `[package]` with `name` and `version`. In
`[dependencies]`, use path shorthand or single-line inline tables with
`path` or `git`, optional `version`, and optional `tag` for Git.
Resolution checks transitive requirements and cycles, backtracks across
Git revisions, and preserves compatible pins. Pass `render-lock --update`
to reconsider the available revisions. The tool uses `realpath`, and
Git dependencies use `git` and `mktemp` to populate the same revision cache
as the Rust resolver.

`check-lock` uses recorded Git revisions and verifies the canonical
lock bytes for projects with dependencies. Both commands can restore
checkouts to the cache. `tests/selfhost_package.sh` checks lock parity
against Rust for path graphs and local Git repositories, including
annotated tags, backtracking, updates, and offline cached pins. A local
AArch64 QEMU run previously covered a dependency-free lock.

Project `build`, `check`, `run` and `test` use this resolver through the
selfhost driver. For supported manifests, `yerux --selfhost new` creates
a project, `add` adds a path or Git dependency, `remove` removes a direct
dependency, and `lock` writes or verifies the lock. `update` is an alias for `lock --update`.
These commands are also available directly through `yerux-self`. See
[package commands](PACKAGES.md#port-a-yerux-experimental) for details.

### Compile time

```bash
cargo build --release
bash selfhost/bootstrap.sh target/selfhost
python3 bench/selfhost.py target/selfhost/yerux-self
```

On Debian 13, GCC 14.2.0, and an AMD Ryzen 5 4600H, each row is the median of
five wall-clock builds per compiler after one warmup. The benchmark alternates
compiler order and measures an entire build through the `cc -O2` invocation,
excluding compiler bootstrap and execution. The Rust compiler was built in
release mode and the self-hosted stages were bootstrapped with `cc -O0`.
The ten examples are the first ten numbered programs in `examples/`.

| Program | Rust (ms) | Self-hosted (ms) |
| --- | ---: | ---: |
| `01_lists.yx` | 106.6 | 104.2 |
| `02_fast.yx` | 99.0 | 96.1 |
| `03_conditional_move.yx` | 99.1 | 95.7 |
| `04_shapes.yx` | 95.9 | 94.8 |
| `05_owned_struct.yx` | 110.1 | 103.9 |
| `06_string.yx` | 132.3 | 133.6 |
| `07_generic_list.yx` | 135.8 | 134.4 |
| `08_owned_elements.yx` | 162.8 | 172.6 |
| `09_owned_in_structs.yx` | 156.9 | 164.2 |
| `10_growth_and_aliasing.yx` | 164.4 | 168.6 |
| **Sum** | **1262.9** | **1268.0** |

The sum of the medians was 1.263 s for Rust and 1.268 s for the self-hosted
driver, a difference of 0.4% in this run.

## Signing and rehearsing a binary seed release

Everything here runs on one x86-64 Linux machine and publishes nothing. The seed format is described in the
[bootstrap plan](plan-2.0/bootstrap-y-release.md#prototipo-de-semilla-binaria-linux-x86-64), and the preview
workflow in [RELEASING](RELEASING.md#preview-the-release-from-a-binary-seed).

### The release key, once

```sh
tools/gen_release_key.sh            # asks for a passphrase
```

It writes the private key to `~/.yerux-keys/seed_ed25519` (mode 600; `YERUX_KEY_DIR` moves it, but never into a
checkout) and the public key to `keys/yerux-seed.pub`. Commit that file and set the repository variable
`YERUX_SEED_PUBLIC_KEY` to its line. Back up the private key: without it a new one has to be published. To rotate,
move both files away and run the script again.

### From a 1.x seed to a signed archive

```sh
cargo build
YERUX_SEED="$PWD/target/debug/yerux" bash selfhost/bootstrap-native.sh /tmp/rel/install
bash selfhost/binary-seed.sh pack /tmp/rel/install /tmp/rel/seed "$(cat VERSION)" "$(git rev-parse HEAD)"
tools/sign_seed.sh /tmp/rel/seed /tmp/rel/seed.tar.gz
```

`sign_seed.sh` writes `seed.tar.gz`, `seed.tar.gz.sig` and `seed.tar.gz.sha256`, refuses a key that does not match
`keys/yerux-seed.pub`, and prints the SHA-256 of the seed's `MANIFEST`. That digest is the third thing the workflow
asks for; whoever bootstraps pins it.

### What the workflow does, locally

```sh
YERUX_CC=/no/existe bash tools/build_release_selfhost.sh /tmp/rel/seed.tar.gz /tmp/rel/seed.tar.gz.sig MANIFEST_SHA256 /tmp/rel/dist
(cd /tmp/rel/dist && sha256sum -c ./*.sha256)
bash tests/install_selfhost_release.sh /tmp/rel/dist
```

The workflow restricts `PATH` to host utilities and tests clean-prefix installs on both Linux architectures.
`bash tests/seed_signing.sh` exercises the seed verifier and signer with a throwaway key.

## Remaining work

The parser's source AST remains local to each file. In particular, source mode uses the local declarations to
identify empty struct literals; for qualified empty literals it uses a known import alias and an uppercase type
name, because the definition is in another file.

The open gaps against the Rust compiler are what [TOOLCHAIN_FREE.md](TOOLCHAIN_FREE.md#what-does-not-work-yet)
lists for the native route and `tests/selfhost_parity.known` for diagnostics.

## Self-hosted formatter bootstrap

`selfhost/fmt.yx` currently reads and writes source unchanged. This is a byte-preserving
bootstrap, not yet the token-layout algorithm in `src/fmt.rs`. `tests/selfhost_fmt.sh`
compares it against `yerux fmt --stdout` across the `.yx` corpus and reports the exact
identical-file percentage and fails below 100%. (Parity has been reached: see the last status line of the formatter sections.)

The formatter port needs token source line/newline metadata and comment tokens. The current
selfhost lexer emits canonical token rows but discards comments and whitespace positions, so
those rows cannot reproduce the formatter's layout decisions. Reusing the lexer requires a
minimal token-list API that retains those fields; the parser is not a substitute because the
Rust formatter deliberately operates on tokens, including syntax the parser may reject.

Initial corpus measurement (2026-11-21): the byte-preserving bootstrap matches Rust on
347/595 files (58%); 242 format successfully but differ, and 6 cannot be formatted by the
Rust oracle because they contain invalid lexical input. These are baseline measurements, not
formatter parity. The implementation is intentionally left as an explicit bootstrap so its
current coverage is not mistaken for a completed port.

## Formatter port progress

`selfhost/fmt.yx` now tokenizes source into token kind, byte span, original line, and
newline distance, then applies token spacing, generic type spacing, block indentation,
comments, semicolon removal, and top-level separation. The Rust dirty set is obtained
once from `yerux fmt --check` inside a temporary copy; the script never rewrites the
worktree. On this checkout that set has 242 files (six more than the 227 reported in the
initial task). Current milestone: 99/242 byte-identical (40%), and 211/242 pass a
selfhost second-pass idempotence check. Remaining differences include closure bars,
operator continuation breaks, and several multiline/comment layout cases.

Formatter continuation milestone: restoring parenthesis depth across brace-delimited
literals, handling multiline generic ranges, and distinguishing closure bars from pattern
alternatives raised exact matches to 217/243 (89%) and idempotence to 234/243 on the
frozen dirty set generated from a temporary corpus copy.

Latest measured formatter status after tuple/function generic disambiguation: 217/243
byte-identical (89%) and 234/243 idempotent. The remaining 26 mismatches concentrate in
multiline block classification, range-bound generic parameters, unary-minus spacing, and
operator continuation.

Current corpus run after semicolon handling, exponent tokenization, and UTF-8-safe token
slicing: 237/243 dirty files (97%) are byte-identical, and 243/243 are idempotent.
The six mismatches are limited to nested generic/range forms and a few multiline close-brace
and closure-type spacing cases.

Current formatter status (2026-11-21): 308/308 files of the Rust dirty set are byte-identical (100%) and 308/308 are idempotent;
`tests/selfhost_fmt.sh` passes.

## Native x86-64 backend in Yerux (`selfhost/native.yx`)

The experimental direct AST emitter `native FILE.ast -o OUT` reads the same linked AST as `codegen` and writes a
static Linux ELF (one RWX `PT_LOAD`, no libc, entry `_start` calling `main` then `exit(0)`). The AST comes from
`yerux-self --emit-ast`. Design: a stack machine. Each expression leaves its value in `rax`; a binary operator
pushes the left operand, evaluates the right into `rcx` and pops the left back. Arguments are pushed left to right and
read at `rbp+16+8*k`; locals live at `rbp-8*n` (one slot per binding id from `locals.resolve`; the frame size is
patched into the prologue). Forward jumps are patched when their target is known; calls to functions and to the two
runtime routines (`print_int`, `panic_exit`) are patched after all code is placed; string data follows the code.
Only functions reachable from `main` are emitted.

Subset: `Int` and `Bool` values; functions with such parameters and results; `let`/`var`, assignment; `if`/`else`,
`while`, `for i in a..b` and `a..=b`; `break`/`continue`; calls; `return`; `+ - * / %`, comparisons, `&& || !`,
unary minus; `print` of an Int, a Bool, a `Text` or a `String`. Added in the second round: `match` (statement and
expression) over Int, Bool and enums made of unit variants, with literal, range, `_`, binding, `|` and guarded arms;
`if` as an expression; `x: T` ascriptions; `const` items (inlined); enums of unit variants (their position is the
value); text values (the address of an 8-byte length followed by the bytes), `String.from("...")` of a literal and
`.len()` of a String; structs of single-word fields, allocated from a bump heap (a zero-filled 256 MiB tail of the
image, never freed) with field reads and writes, `mut` struct parameters (passed by pointer) and by-value copies of
structs read from a place. Third round: growable `List<Int>`/`List<Bool>`/`List<String>`/`List<struct>` (a header of
length, capacity and data address, elements of 8 bytes; `new`, `push`, `len`, `at`/indexing with the same
`index out of range` panic, `for x in list`) and mutable strings (`String.new`, `String.from`, `push_str`, `push_int`,
`byte(i)`, `len`) over one `reserve` routine that regrows from the bump heap and copies; text literals share the string
header (capacity 0), string interpolation (`std__fmt_lit`/`std__fmt_val` of Int and text), and `move x`. Lists
support `List.new()`, indexed `get`, and `set` on Int and Bool elements. Strings support `push_byte` with
the same bounds check as the release backend. Text and strings compare lexicographically by unsigned byte.
Arithmetic is checked (overflow, division or modulo by zero), with a `panic: ...` line on stderr and exit 101.
Panic locations are omitted. Generics, closures, `Option`/`Result`, `Drop` impls and low-level intrinsics remain
outside this emitter's subset. Unsupported constructs exit 3 and name the construct on stderr.

`tests/selfhost_native.sh` checks the direct AST emitter against corpus goldens and requires
`nesting_near_limit.yx` to compile and run with an 8 MiB stack. Its corpus count measures the direct AST
emitter. The release driver uses `lower.yx` and `x64.yx` for native builds. The suite also checks that path
without a C compiler on deep expressions, generics, destructors and standard library conversions.

## Native lowering: known differences from the Rust IR

See [the native build audit](NATIVE_GAPS.md) for corpus coverage and current lowering rejections.

`yerux-self build` lowers with `selfhost/lower.yx`, whose IR is compared byte for byte with `yerux ir --full
--no-opt` by `tests/lower_ir.sh` over `tests/lower_ir/*.yx`. In the cases below the programs behave the same but the IR
differs. The `lists.yx` fixture normalizes a word load and store in
`flip(mut Bool)` to byte operations, which also let selfhost alias elements
of packed arrays. Other known differences:

| Case | Example | Difference |
|---|---|---|
| `clone` of a tuple | `tests/derive_basic.yx` | Rust calls `Clone__Y_Tuple2__..` from the prelude's `impl`s; `lower.yx` has no such `impl` for a tuple and clones its parts in place. |
| a method of `Iter` on a user iterator (`it.map(f)`, `it.sum()`) | `tests/iter_more.yx` | Both call `into_iter` first. Rust also binds the receiver and the result of `into_iter` to hidden variables with drop flags; `lower.yx` passes the value straight on, so frame slots and registers differ. |
| a large server program | `examples/real/panel/main.yx` | Two instances (a `Receiver` destructor and a `Locked.with` one) come out in the other order, which renumbers the functions, and two source positions are missing from the table. Not reduced yet. |
| a variant built in the argument list and lent | `f(json.Value.Null)` with `f(v: view Value)` | Rust puts the value in more frame slots than `lower.yx`. |
| `is_none()` on a call that lends a temporary and returns `Option<Int>` or `Option<Bool>` | `assert(json.get_int(v, "i").is_none())` | Rust uses one frame slot more. |
| `derive FromForm` together with `derive Clone` | `examples/real/docshare/main.yx` | `from_form` comes out before the other derived functions instead of after them, which renumbers them. |

## `run_all.sh` with the selfhost ELF driver

`YERUX_BIN=target/selfhost/yerux-self bash tests/run_all.sh --fast` runs selected
program tests through the selfhost ELF, supplies the current `src/std` sources and
C shim headers as its runtime, selects the selfhost C backend, and skips ASAN.
Auxiliary scripts are skipped until they accept the driver override.

The fast run has no failures (264 programs). It builds the runtime the programs link against from the checkout
(`prepare_selfhost_runtime`); with the copy a previous bootstrap left in `target/selfhost/runtime`, types and
functions added since then look missing. Panic positions follow the Rust compiler: a plain build reports the cold
checks, and `YERUX_LOCS`, `YERUX_BACKTRACE` or `--debug` report every one (`run_all.sh` sets `YERUX_LOCS`).

This is the `--fast` subset, not the full corpus. The generated method-name table is checked by
`tests/selfhost_names.sh`.
