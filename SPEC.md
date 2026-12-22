# Titanium Language Specification

Titanium (`.ti`) is a standalone, self-hosted, general-purpose systems programming language designed for zero-dependency bootstrapping, dual-mode execution (`.tib` bytecode VM + direct native ELF64), compile-time memory safety, and capability-based security.

## 1. Design Guarantees
- **Zero external toolchain required**: Bootstraps from a single C11 seed (`titanium.c`) with zero Python or LLVM dependencies.
- **Stable core**: Existing valid `.ti` programs must continue to compile as new backends and optimizations are added.
- **Single-command toolchain**: `ti-cli` drives `run`, `emit-tib`, `info`, `ir`, `build [--target x86_64|arm64]`, `check`, `fmt`, `lsp`, `pkg`, `cap`, and `test`.
- **Default capability safety**: Ambient effects (`fs`, `net`, `shell`, `env`) are statically auditable and enforceable via `titanium.toml` `[capabilities]`.

## 2. Lexical Grammar & Tokens
- **Comments**: Line comments begin with `//` and run to `\n`.
- **Identifiers**: `[A-Za-z_][A-Za-z0-9_]*`.
- **Literals**: Signed/unsigned decimal integers, double-quoted strings with escapes (`\n`, `\r`, `\t`, `\"`, `\\`), booleans (`true`, `false`).
- **String interpolation**: `"{ident}"` inside double-quoted strings desugars to string concatenation; raw JSON objects remain untouched.
- **Operators**: `+`, `-`, `*`, `/`, `%`, `=`, `+=`, `-=`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `and`, `or`, `not`, `..`, `..=`, `->`, `=>`.

## 3. Types & Generics
- **Core primitive types**: `int` (64-bit signed), `str`, `bool`.
- **Collections & records**: `Vec`, `SVec`, `Map`, user-defined `struct` and `impl` blocks.
- **Generics**: Functions declare type parameters with `fn name<T, U>(a: T, b: T) -> T`. Generic parameters unify at every call site; mismatches fail at compile time with `error[TypeError]`.

## 4. Bindings, Mutability, Ownership & Borrowing
- `const` bindings are immutable. `let` bindings are immutable unless declared `let mut`. Reassigning an immutable binding fails with `error[MutabilityError]`.
- `move x` transfers ownership; `drop(x)` releases `x`. Using a moved value or double-dropping fails with `error[OwnershipError]`.
- `&x` creates a shared borrow; `&mut x` creates an exclusive mutable borrow. Taking `&mut` of a `const`, taking `&mut` while already borrowed, or mutating a borrowed binding fails with `error[BorrowError]`.
- `defer` executes cleanup statements in LIFO order before function return.

## 5. Compile-Time Evaluation & Effects
- `comptime <expr>` marks expressions for compile-time constant folding in the AST/IR pipeline.
- Ambient effects are classified into four capability domains:
  - `fs`: `fs_read`, `fs_write`, `fs_remove`, `fs_list_dir`, `fs_exists`
  - `net`: `http_get`, `http_post`
  - `shell`: `shell`
  - `env`: `env_get`
- `ti-cap` rejects unpermitted calls with `error[CapabilityError]` when enforcing `--allow` or `[capabilities] allow = [...]`.

## 6. Intermediate Representation (`.tib`) & Backends
- **Pipeline**: Lex -> SoA Typed AST -> Type Inference / Ownership / Borrow / Generic Unification -> Constant Folding -> 3AC IR -> Optimizer (propagation, dead-register elimination) -> Target Backend.
- **Targets**:
  1. **IR VM (`.tib`)**: Portable register-windowed bytecode (64 registers/frame, recursive calls).
  2. **C11 Native (`titanium`)**: Self-hosted ahead-of-time C11 backend (stage-1/stage-2 fixed point).
  3. **Direct x86-64 ELF64 (`ti-elf`)**: Zero-linker runtime ELF64 machine code emitter (`if`/`else`, `while`, `/`, `%`, `print_int` syscall).
  4. **Direct ARM64 ELF64 (`ti-arm64-elf`)**: Zero-linker runtime AArch64 (`EM_AARCH64=183`) ELF64 machine code emitter (`if`/`else`, `while`, `sdiv`/`msub`, `print_int` syscall).

## 7. Stability Contract
- Any compiler change must pass:
  1. Stage-1 to Stage-2 self-hosted bootstrap.
  2. Engine bytecode suite (`run_engine_tests.ti`) and native language suite (`run_tests.ti`).
  3. Differential verification across IR VM, C11 native, and direct ELF64 backends (`diff_test.sh`).
