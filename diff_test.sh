#!/usr/bin/env sh
set -e

T="${TMPDIR:-/tmp}"
ARCH="$(uname -m)"
if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
    TARGET="arm64"
    LABEL="ARM64 ELF64"
else
    TARGET="x86_64"
    LABEL="x86-64 ELF64"
fi

SAMPLE="diff_sample.ti"
cat << 'TI' > "$SAMPLE"
let a = 100
let b = 7
print(a / b)
print(a % b)
let mut i = 1
let mut sum = 0
while i <= 10 {
    sum += i
    i += 1
}
if sum == 55 {
    print(sum)
} else {
    print(999)
}
if sum < 50 {
    print(111)
} else {
    print(777)
}
TI

REC="diff_rec.ti"
cat << 'TI' > "$REC"
fn fact(n: int) -> int {
    if n <= 1 {
        return 1
    }
    return n * fact(n - 1)
}
fn fib(n: int) -> int {
    if n <= 1 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}
print("Recursion on bare ELF64:")
print(fact(6))
print(fact(10))
print(fib(10))
print(fib(15))
TI

echo "[1/3] Differential test: arithmetic, loops, if/else ($ARCH)..."
./bin/ti-cli run "$SAMPLE" > "$T/ti_diff_vm.out"
./bin/titanium build "$SAMPLE" -o "$T/ti_diff_c11"
"$T/ti_diff_c11" > "$T/ti_diff_c11.out"
./bin/ti-cli build --target "$TARGET" "$SAMPLE" -o "$T/ti_diff_elf"
"$T/ti_diff_elf" > "$T/ti_diff_elf.out"
diff -u "$T/ti_diff_vm.out" "$T/ti_diff_c11.out"
diff -u "$T/ti_diff_vm.out" "$T/ti_diff_elf.out"
echo "  PASS (IR VM == C11 == $LABEL)"

echo "[2/3] Differential test: recursion & strings ($ARCH)..."
./bin/ti-cli run "$REC" > "$T/ti_rec_vm.out"
./bin/titanium build "$REC" -o "$T/ti_rec_c11"
"$T/ti_rec_c11" > "$T/ti_rec_c11.out"
./bin/ti-cli build --target "$TARGET" "$REC" -o "$T/ti_rec_elf"
"$T/ti_rec_elf" > "$T/ti_rec_elf.out"
diff -u "$T/ti_rec_vm.out" "$T/ti_rec_c11.out"
diff -u "$T/ti_rec_vm.out" "$T/ti_rec_elf.out"
echo "  PASS (IR VM == C11 == $LABEL)"

echo "[3/3] Reproducible build check (bit-for-bit identical)..."
./bin/ti-cli build --target x86_64 "$REC" -o "$T/ti_repro_x64_1"
./bin/ti-cli build --target x86_64 "$REC" -o "$T/ti_repro_x64_2"
cmp "$T/ti_repro_x64_1" "$T/ti_repro_x64_2"
./bin/ti-cli build --target arm64 "$REC" -o "$T/ti_repro_arm_1"
./bin/ti-cli build --target arm64 "$REC" -o "$T/ti_repro_arm_2"
cmp "$T/ti_repro_arm_1" "$T/ti_repro_arm_2"
echo "  PASS (x86-64 & ARM64 ELF64 bit-for-bit reproducible)"

echo "[4/4] Unified .tib IR -> ELF64 differential & repro check ($ARCH)..."
./bin/ti-cli ir-build --target "$TARGET" "$SAMPLE" -o "$T/ti_ir_sample_elf"
"$T/ti_ir_sample_elf" > "$T/ti_ir_sample.out"
diff -u "$T/ti_diff_vm.out" "$T/ti_ir_sample.out"
./bin/ti-cli ir-build --target "$TARGET" "$REC" -o "$T/ti_ir_rec_elf"
"$T/ti_ir_rec_elf" > "$T/ti_ir_rec.out"
diff -u "$T/ti_rec_vm.out" "$T/ti_ir_rec.out"
./bin/ti-cli ir-build --target x86_64 "$REC" -o "$T/ti_ir_repro_x64_1"
./bin/ti-cli ir-build --target x86_64 "$REC" -o "$T/ti_ir_repro_x64_2"
cmp "$T/ti_ir_repro_x64_1" "$T/ti_ir_repro_x64_2"
./bin/ti-cli ir-build --target arm64 "$REC" -o "$T/ti_ir_repro_arm_1"
./bin/ti-cli ir-build --target arm64 "$REC" -o "$T/ti_ir_repro_arm_2"
cmp "$T/ti_ir_repro_arm_1" "$T/ti_ir_repro_arm_2"
./bin/ti-cli ir-build --target riscv64 "$REC" -o "$T/ti_ir_repro_rv_1"
./bin/ti-cli ir-build --target riscv64 "$REC" -o "$T/ti_ir_repro_rv_2"
cmp "$T/ti_ir_repro_rv_1" "$T/ti_ir_repro_rv_2"
echo "  PASS (IR VM == unified IR->$LABEL, bit-for-bit reproducible)"
./bin/ti-cli ir-build --target wasm "$REC" -o "$T/ti_ir_repro_wasm_1.wasm"
./bin/ti-cli ir-build --target wasm "$REC" -o "$T/ti_ir_repro_wasm_2.wasm"
cmp "$T/ti_ir_repro_wasm_1.wasm" "$T/ti_ir_repro_wasm_2.wasm"
if command -v node >/dev/null 2>&1; then
    ./bin/ti-cli ir-build --target wasm "$SAMPLE" -o "$T/ti_ir_sample.wasm"
    node -e '
const fs = require("fs");
async function run(p) {
  let mem;
  const { instance } = await WebAssembly.instantiate(fs.readFileSync(p), {
    env: {
      print_int: (x) => console.log(x.toString()),
      print_str: (o, l) => console.log(Buffer.from(mem.buffer, o, l).toString("utf8"))
    }
  });
  mem = instance.exports.memory;
  instance.exports._start();
}
run(process.argv[1]).catch(e => { console.error(e); process.exit(1); });
' "$T/ti_ir_sample.wasm" > "$T/ti_ir_sample_wasm.out"
    diff -u "$T/ti_diff_vm.out" "$T/ti_ir_sample_wasm.out"
    node -e '
const fs = require("fs");
async function run(p) {
  let mem;
  const { instance } = await WebAssembly.instantiate(fs.readFileSync(p), {
    env: {
      print_int: (x) => console.log(x.toString()),
      print_str: (o, l) => console.log(Buffer.from(mem.buffer, o, l).toString("utf8"))
    }
  });
  mem = instance.exports.memory;
  instance.exports._start();
}
run(process.argv[1]).catch(e => { console.error(e); process.exit(1); });
' "$T/ti_ir_repro_wasm_1.wasm" > "$T/ti_ir_rec_wasm.out"
    diff -u "$T/ti_rec_vm.out" "$T/ti_ir_rec_wasm.out"
    echo "  PASS (IR VM == unified IR->WebAssembly .wasm via Node.js)"
else
    echo "  PASS (unified IR->WASM bit-for-bit reproducible; node not installed for exec check)"
fi


echo "[5/5] Toolchain smoke checks (TCO, CSE, NLL --emit, LSP --complete, ti-doc)..."
cat > "$T/ti_tco_smoke.ti" << 'TISRC'
fn gcd(a: int, b: int) -> int {
    if b == 0 { return a }
    return gcd(b, a % b)
}
fn sum_acc(n: int, acc: int) -> int {
    if n <= 0 { return acc }
    return sum_acc(n - 1, acc + n)
}
fn cse_test(x: int) -> int {
    let a = x + 5
    let b = x + 5
    return a + b
}
print(gcd(48, 18))
print(sum_acc(1000, 0))
print(cse_test(10))
TISRC
./bin/ti-ir "$T/ti_tco_smoke.ti" --emit-tib "$T/ti_tco_smoke.tib" --run > "$T/ti_tco_vm.txt"
if [ "$TARGET" = "arm64" ]; then
    ./bin/ti-ir-arm64 "$T/ti_tco_smoke.tib" -g -o "$T/ti_tco_smoke_elf" > /dev/null
else
    ./bin/ti-ir-x64 "$T/ti_tco_smoke.tib" -g -o "$T/ti_tco_smoke_elf" > /dev/null
fi
"$T/ti_tco_smoke_elf" > "$T/ti_tco_elf.out"
tail -n 3 "$T/ti_tco_vm.txt" > "$T/ti_tco_vm.out"
diff -u "$T/ti_tco_vm.out" "$T/ti_tco_elf.out"
grep -q "SRC|" "$T/ti_tco_smoke.tib.tiline"
./bin/ti-nll --emit "$T/os_sys_ad.ti" os_sys_demo.ti > /dev/null
grep -q "auto-drop" "$T/os_sys_ad.ti"
./bin/ti-lsp --complete std_os.ti os_vec_ | grep -q "os_vec_push"
./bin/ti-doc std_os.ti | grep -q "os_arena_new"
echo "  PASS (TCO parity, .tiline, NLL --emit, LSP --complete, ti-doc)"

echo "=== ALL DIFFERENTIAL & REPRODUCIBILITY CHECKS PASSED ==="
