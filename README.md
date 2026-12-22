# Titanium

![Language](https://img.shields.io/badge/language-Titanium-1f6feb)
![Toolchain](https://img.shields.io/badge/toolchain-self--hosted-2ea043)
![Dependencies](https://img.shields.io/badge/python%20%2F%20llvm-zero-8957e5)
![License](https://img.shields.io/badge/license-Rezuca%20Titanium-informational)

A standalone, self-hosted systems programming language, optimizing IR bytecode VM, and zero-linker x86-64 / ARM64 ELF64 cross-compiler. Built to stay fast, auditable, and reliable for the long term—with zero Python and zero LLVM dependencies.

## Highlights
- **Self-hosted compiler (`titanium.ti`)**: Stage-1 -> Stage-2 fixed-point bootstrap from a single C11 seed (`titanium.c`, `ti_rt.h`).
- **Titanium Engine (`ti_ir.ti`)**: SoA typed AST, type inference, generic type-parameter unification (`error[TypeError]`), ownership (`move`/`drop`, `error[OwnershipError]`), borrow checking (`&x`/`&mut x`, `error[BorrowError]`), `comptime` constant folding, 3AC IR optimizer, and portable `.tib` bytecode VM.
- **Direct ELF64 backends (`ti_elf.ti`, `ti_arm64_elf.ti`)**: Zero-`gcc`, zero-`ld`, zero-`libc` emitters for both **x86-64** and **ARM64 (`EM_AARCH64=183`)** supporting `let`/`const`/`mut`, `+`/`-`/`*`/`/`/`%`, `if`/`else`, `while`, native `fn` calls & recursion (`return`, up to 4 register args), string literals (`.rodata` via `SYS_write`), kernel heap pages (`mmap_alloc` via `SYS_mmap`), and raw 64-bit memory access (`mem_read64` / `mem_write64`).
- **Bit-for-bit reproducible builds**: Identical source files produce identical SHA-256 ELF64 binaries on both x86-64 and ARM64.
- **Capability security (`ti_cap.ti`)**: Static auditor for ambient effects (`fs`, `net`, `shell`, `env`), enforced via `--allow` or `[capabilities]` in `titanium.toml`.
- **Full single-command toolchain (`ti_cli.ti`)**: `run`, `emit-tib`, `info`, `ir`, `build [--target x86_64|arm64]`, `check`, `fmt`, `lsp`, `pkg`, `cap`, `repl`, and `test`.
- **Editor support**: JSON-RPC Language Server (`ti_lsp.ti`) and TextMate/VS Code syntax grammar (`titanium.tmLanguage.json`).

## Quick Start

```sh
sh build.sh
```

`build.sh` compiles the C11 seed, bootstraps the self-hosted compiler, builds every toolchain binary into `./bin/`, runs both test suites (**23/23 tests**), and verifies differential backend parity + reproducible ELF64 builds.

## CLI Usage

```sh
./bin/ti-cli run example.ti
./bin/ti-cli build example.ti -o ./app
./bin/ti-cli build --target x86_64 app.ti -o ./app-x64
./bin/ti-cli build --target arm64 app.ti -o ./app-arm64
./bin/ti-cli emit-tib example.ti -o example.tib
./bin/ti-cli info example.tib
./bin/ti-cli ir example.ti
./bin/ti-cli cap app.ti --manifest titanium.toml
./bin/ti-cli lsp --check app.ti
./bin/ti-cli pkg init mylib
./bin/ti-cli test
./bin/ti-repl
```

## Measured Benchmarks (`sh bench.sh`)

| Step | Time | Output size |
| --- | ---: | ---: |
| `ti-ir emit .tib` | 2.55 ms | 575 bytes |
| `ti-ir run .tib` (VM) | 1.88 ms | — |
| `ti-cli build --target x86_64` | 8.74 ms | 449 bytes |
| Run x86-64 ELF64 binary | 0.30 ms | — |
| `ti-cli build --target arm64` | 6.91 ms | 472 bytes |
| `ti-cap audit (ti_cli.ti)` | 3.35 ms | — |

Additional verified bare-metal ELF64 sizes:
- Recursion (`fact` + `fib` + strings): **540 bytes** (x86-64), **633 bytes** (ARM64).
- Heap array (`mmap_alloc` + `mem_write64` + `mem_read64`): **518 bytes** (x86-64), **591 bytes** (ARM64).

## Documentation
- [`SPEC.md`](SPEC.md) — Core language grammar, type/generic rules, ownership/borrowing, capabilities, and stability contract.
- [`ABI.md`](ABI.md) — Native ELF64 layout, x86-64 & ARM64 calling conventions, stack alignment, and Linux syscall table.
- [`diff_test.sh`](diff_test.sh) — Differential parity (IR VM == C11 == x86-64 ELF64) and bit-for-bit reproducibility checks.
- [`LICENSE`](LICENSE) — Rezuca Titanium License.

## Author
Created by **Rishad Alam** ([`rezuca`](https://github.com/rezuca/Titanium)).

## Unified `.tib` IR Backends & Bare-Metal OS

A single `ti_ir.ti` frontend and optimizer (constant folding, `comptime`, algebraic identities, dead-code elimination) emits `.tib` 3AC IR straight to three freestanding ELF64 targets — zero C11, zero `gcc`, zero `libc`, zero linker:

```sh
./bin/ti-cli ir-build --target x86_64  os_bump.ti -o os_bump_x64
./bin/ti-cli ir-build --target arm64   os_bump.ti -o os_bump_arm64
./bin/ti-cli ir-build --target riscv64 os_bump.ti -o os_bump_rv64
```

- **Compile-time capability gate:** When `titanium.toml` is present, `ti-cli build` and `ti-cli ir-build` automatically run `ti-cap` and block compilation on unauthorized `fs`/`net`/`shell`/`env` calls.
- **Bare-metal OS intrinsics:** `mmap_alloc`, `mem_read64`, and `mem_write64` lower directly to kernel syscalls (`SYS_mmap`, raw 64-bit loads/stores) on x86-64, ARM64, and RISC-V 64.
- **Verified example:** `os_bump.ti` is a pure-Titanium page-backed bump allocator (8-byte alignment, OOM guard, O(1) reset), verified on both x86-64 and real ARM64 Termux hardware.
