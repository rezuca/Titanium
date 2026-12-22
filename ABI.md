# Titanium Native ABI Specification

This document defines the binary interface emitted directly by Titanium's zero-linker ELF64 backends (`ti_elf.ti` for x86-64 and `ti_arm64_elf.ti` for ARM64).

## 1. Executable Container (ELF64)
- **Format**: Static `ET_EXEC` ELF64, single `PT_LOAD` segment (`PF_R | PF_X`).
- **Base virtual address**: `0x400000` (`4194304`).
- **Header + Program Header size**: `120` bytes (`64` + `56`).
- **Entry point (`e_entry`)**: `0x400078` (`base_vaddr + 120`).
- **Layout**: `[ELF64 Header (64B)] [PT_LOAD Header (56B)] [Machine Code] [.rodata strings]`.
- **Reproducibility**: No timestamps, host paths, or random padding. Identical inputs always produce bit-for-bit identical binaries.

## 2. x86-64 Calling Convention (`ti_elf.ti`, `EM_X86_64 = 62`)
- **Arguments (first 4)**: `rdi`, `rsi`, `rdx`, `rcx` (64-bit signed integers or pointers).
- **Return value**: `rax`.
- **Frame layout**: `push rbp; mov rbp, rsp; sub rsp, N` (`N = 256` entry, `N = 128` functions). Local variables live at `[rbp - (idx + 1) * 8]`.
- **Epilogue**: `mov rsp, rbp; pop rbp; ret`.
- **Linux Syscalls used**:
  - `SYS_write` (`rax = 1`): `rdi = fd`, `rsi = buf`, `rdx = len`.
  - `SYS_mmap` (`rax = 9`): `rdi = 0`, `rsi = len`, `rdx = PROT_READ|PROT_WRITE (3)`, `r10 = MAP_PRIVATE|MAP_ANONYMOUS (0x22)`, `r8 = -1`, `r9 = 0` -> returns virtual address in `rax`.
  - `SYS_exit` (`rax = 60`): `rdi = status`.

## 3. ARM64 Calling Convention (`ti_arm64_elf.ti`, `EM_AARCH64 = 183`)
- **Arguments (first 4)**: `x0`, `x1`, `x2`, `x3` (64-bit signed integers or pointers).
- **Return value**: `x0`.
- **Frame layout**: `stp x29, x30, [sp, #-16]!; sub sp, sp, #128; mov x29, sp` (16-byte stack alignment strictly preserved). Local variables live at `[x29, #(idx * 8)]`.
- **Temporary stack push/pop**: `str x0, [sp, #-16]!` / `ldr x<r>, [sp], #16`.
- **Epilogue**: `mov sp, x29; ldp x29, x30, [sp], #16; ret`.
- **String addressing**: PC-relative `adr x1, #delta` pointing directly into `.rodata`.
- **Linux Syscalls used**:
  - `SYS_write` (`x8 = 64`): `x0 = fd`, `x1 = buf`, `x2 = len`.
  - `SYS_mmap` (`x8 = 222`): `x0 = 0`, `x1 = len`, `x2 = PROT_READ|PROT_WRITE (3)`, `x3 = MAP_PRIVATE|MAP_ANONYMOUS (0x22)`, `x4 = -1`, `x5 = 0` -> returns virtual address in `x0`.
  - `SYS_exit` (`x8 = 93`): `x0 = status`.

## 4. Primitive Value Representation
- `int`: 64-bit two's-complement signed integer.
- `bool`: `0` (`false`) or `1` (`true`).
- `str` literals: raw UTF-8 bytes stored in `.rodata` with trailing newline for `print(...)`.
- Heap allocations (`mmap_alloc(bytes)`): raw 64-bit virtual address returned directly by the kernel (`MAP_PRIVATE | MAP_ANONYMOUS`, page-aligned).
