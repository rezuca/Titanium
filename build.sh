#!/usr/bin/env sh
set -e
mkdir -p bin
echo "[1/7] Building seed compiler (titanium.c)..."
gcc -std=c11 -O2 -Wall -Wextra -Wpedantic titanium.c -lm -o bin/titanium-seed
echo "[2/7] Bootstrapping self-hosted compiler (titanium.ti)..."
./bin/titanium-seed build titanium.ti -o bin/ti-s1
./bin/ti-s1 build titanium.ti -o bin/titanium
echo "[3/7] Building Titanium Engine (ti_ir.ti)..."
./bin/titanium build ti_ir.ti -o bin/ti-ir
echo "[4/7] Building unified CLI driver & REPL (ti_cli.ti, ti_repl.ti)..."
./bin/titanium build ti_cli.ti -o bin/ti-cli
./bin/titanium build ti_repl.ti -o bin/ti-repl
echo "[5/7] Building ELF64 & unified IR backends (x86-64, ARM64, RISC-V 64 & WASM)..."
./bin/titanium build ti_elf.ti -o bin/ti-elf
./bin/titanium build ti_arm64_elf.ti -o bin/ti-arm64-elf
./bin/titanium build ti_ir_x64.ti -o bin/ti-ir-x64
./bin/titanium build ti_ir_arm64.ti -o bin/ti-ir-arm64
./bin/titanium build ti_ir_riscv64.ti -o bin/ti-ir-riscv64
./bin/titanium build ti_ir_wasm.ti -o bin/ti-ir-wasm
./bin/titanium build ti_ir_macho.ti -o bin/ti-ir-macho
./bin/titanium build ti_ir_pe.ti -o bin/ti-ir-pe
echo "[6/7] Building LSP, pkg, capability, doc & NLL tools (ti_lsp, ti_pkg, ti_cap, ti_doc, ti_nll)..."
./bin/titanium build ti_lsp.ti -o bin/ti-lsp
./bin/titanium build ti_pkg.ti -o bin/ti-pkg
./bin/titanium build ti_cap.ti -o bin/ti-cap
./bin/titanium build ti_doc.ti -o bin/ti-doc
./bin/titanium build ti_nll.ti -o bin/ti-nll
echo "[7/7] Running Titanium test suites & differential checks..."
./bin/ti-cli run run_engine_tests.ti
./bin/titanium build run_tests.ti -o bin/ti-tests && ./bin/ti-tests
sh diff_test.sh
echo ""
echo "Done! Binaries are in ./bin/"
ls -lh bin/
