# Titanium Native ABI Specification

This document defines the binary interfaces emitted directly by Titanium's zero-linker ELF64 (`ti_ir_x64.ti`, `ti_ir_arm64.ti`, `ti_ir_riscv64.ti`, `ti_elf.ti`, `ti_arm64_elf.ti`) and WebAssembly (`ti_ir_wasm.ti`) backends.

## 1. Executable Container (Unified IR ELF64)
- **Format**: Static `ET_EXEC` ELF64.
- **W^X split segments**:
  - `PT_LOAD` (`PF_R | PF_X`, `0x1000` align): ELF headers + machine code (`.text`).
  - `PT_LOAD` (`PF_R`, `0x1000` align, emitted when `.rodata > 0`): read-only null-terminated strings.
  - `PT_GNU_STACK` (`PF_R | PF_W`, `0x10` align): non-executable stack.
- **Base virtual addresses**: `0x400000` (x86-64, ARM64), `0x10000` (RISC-V 64).
- **Optional debug sections (`-g` / `--debug`)**:
  - `.debug_line` (DWARF v4): Reads `<input>.tiline` (`SRC|<orig.ti>` + `L|<line>` rows) to map `.text` addresses to non-comment `.ti` statement lines.
  - `.symtab` + `.strtab` + `.shstrtab` (`shnum = 6`, `shstrndx = 5`): 24-byte `Elf64_Sym` entries for `_start` and all user functions.
- **Reproducibility**: No timestamps, host paths (unless `-g` embeds `.tiline` source name), or random padding. Identical inputs always produce bit-for-bit identical binaries across all targets.

## 2. x86-64 Calling Convention (`EM_X86_64 = 62`)
- **Arguments**: `rdi`, `rsi`, `rdx`, `rcx`, `r8`, `r9`.
- **Return value**: `rax`.
- **Callee-saved linear-scan pool (5 regs)**: `rbx`, `r12`, `r13`, `r14`, `r15` (loop-aware live interval extension across backward jumps).
- **Linux Syscalls**:
  - `SYS_read` (`rax = 0`), `SYS_write` (`rax = 1`), `SYS_mmap` (`rax = 9`), `SYS_munmap` (`rax = 11`), `SYS_exit` (`rax = 60`).

## 3. ARM64 Calling Convention (`EM_AARCH64 = 183`)
- **Arguments**: `x0`–`x5`.
- **Return value**: `x0`.
- **Callee-saved linear-scan pool (5 regs)**: `x19`–`x23` (`stp`/`ldp` save/restore, `orr` moves, 16-byte stack alignment preserved).
- **Linux Syscalls (`svc #0`, number in `x8`)**:
  - `SYS_read` (`63`), `SYS_write` (`64`), `SYS_munmap` (`215`), `SYS_mmap` (`222`), `SYS_exit` (`93`).

## 4. RISC-V 64 Calling Convention (`EM_RISCV = 243`)
- **Arguments**: `a0`–`a5` (`x10`–`x15`).
- **Return value**: `a0`.
- **Callee-saved linear-scan pool (5 regs)**: `s1`–`s5` (`x9`, `x18`–`x21`, `sd`/`ld` save/restore, `mv` moves).
- **Linux Syscalls (`ecall`, number in `a7`)**:
  - `SYS_read` (`63`), `SYS_write` (`64`), `SYS_munmap` (`215`), `SYS_mmap` (`222`), `SYS_exit` (`93`).

## 5. WebAssembly MVP (`ti_ir_wasm.ti`)
- **Format**: Standalone `.wasm` binary (no LLVM, Emscripten, or `wasm-ld`).
- **Exports**: `memory` (linear memory with null-terminated `.data` strings) and `_start`.
- **Host imports (`env`)**: `print_int`, `print_str` (and optional `print_bool`, `print_str_z`).
- **Inline intrinsics**: `len(s)`, `char_at(s, i)`, and `streq(a, b)` operate directly on linear memory.

## 6. Primitive Value Representation
- `int`: 64-bit two's-complement signed integer.
- `bool`: `0` (`false`) or `1` (`true`).
- `str` literals: null-terminated UTF-8 bytes stored in `.rodata` (ELF64) or linear `.data` (WASM).
- Heap allocations (`mmap_alloc(bytes)`): raw 64-bit virtual address returned directly by the kernel (`MAP_PRIVATE | MAP_ANONYMOUS`, page-aligned).

## 7. Cross-OS Emitters (`ti_ir_macho.ti`, `ti_ir_pe.ti`)
- **Mach-O 64 (macOS ARM64)**: `MH_MAGIC_64` (`0xFEEDFACF`), `CPU_TYPE_ARM64`, `__PAGEZERO`, `__TEXT`/`__text` (32 KB segment), `LC_MAIN` (`entryoff = 0x1000`), BSD `SYS_write` (`0x2000004`) strings + signed `print_int`, `SYS_exit` (`0x2000001`, `svc #0x80`), `FUNC`/`CALL`/`RET`, 2-pass branches, `MOD` zero guard, and opcodes `28..30` (`AND`/`ORR`/`NOT`).
- **PE32+ (Windows x86-64)**: `MZ` + `PE\0\0`, `IMAGE_FILE_MACHINE_AMD64` (`0x8664`), Optional Header `0x020B`, `.text` + `.idata` (1024 bytes importing `kernel32.dll`: `ExitProcess`, `GetStdHandle`, `WriteFile`), Microsoft x64 ABI (`rcx`, `rdx`, `r8`, `r9`, 16-byte stack alignment), signed `print_int`, `FUNC`/`CALL`/`RET`, 2-pass signed `rel32` branches, and opcodes `28..30` (`AND`/`ORR`/`NOT`). Verified on Windows x86-64 CI executing recursive `fact(5)` with stdout `120 42` and exit code `42`.
