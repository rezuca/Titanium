#!/usr/bin/env sh
set -e

SAMPLE="diff_sample.ti"
cat << 'EOF' > "$SAMPLE"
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
EOF

REC="diff_rec.ti"
cat << 'EOF' > "$REC"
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
EOF

echo "[1/3] Differential test: arithmetic, loops, if/else..."
./bin/ti-cli run "$SAMPLE" > /tmp/ti_diff_vm.out
./bin/titanium build "$SAMPLE" -o /tmp/ti_diff_c11
/tmp/ti_diff_c11 > /tmp/ti_diff_c11.out
./bin/ti-cli build --target x86_64 "$SAMPLE" -o /tmp/ti_diff_elf
/tmp/ti_diff_elf > /tmp/ti_diff_elf.out
diff -u /tmp/ti_diff_vm.out /tmp/ti_diff_c11.out
diff -u /tmp/ti_diff_vm.out /tmp/ti_diff_elf.out
echo "  PASS (IR VM == C11 == x86-64 ELF64)"

echo "[2/3] Differential test: recursion & strings..."
./bin/ti-cli run "$REC" > /tmp/ti_rec_vm.out
./bin/titanium build "$REC" -o /tmp/ti_rec_c11
/tmp/ti_rec_c11 > /tmp/ti_rec_c11.out
./bin/ti-cli build --target x86_64 "$REC" -o /tmp/ti_rec_elf
/tmp/ti_rec_elf > /tmp/ti_rec_elf.out
diff -u /tmp/ti_rec_vm.out /tmp/ti_rec_c11.out
diff -u /tmp/ti_rec_vm.out /tmp/ti_rec_elf.out
echo "  PASS (IR VM == C11 == x86-64 ELF64)"

echo "[3/3] Reproducible build check (bit-for-bit identical)..."
./bin/ti-cli build --target x86_64 "$REC" -o /tmp/ti_repro_x64_1
./bin/ti-cli build --target x86_64 "$REC" -o /tmp/ti_repro_x64_2
cmp /tmp/ti_repro_x64_1 /tmp/ti_repro_x64_2
./bin/ti-cli build --target arm64 "$REC" -o /tmp/ti_repro_arm_1
./bin/ti-cli build --target arm64 "$REC" -o /tmp/ti_repro_arm_2
cmp /tmp/ti_repro_arm_1 /tmp/ti_repro_arm_2
echo "  PASS (x86-64 & ARM64 ELF64 bit-for-bit reproducible)"

echo "=== ALL DIFFERENTIAL & REPRODUCIBILITY CHECKS PASSED ==="
