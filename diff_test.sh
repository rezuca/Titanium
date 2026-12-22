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

echo "=== ALL DIFFERENTIAL & REPRODUCIBILITY CHECKS PASSED ==="
