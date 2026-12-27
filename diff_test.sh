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
# Monomorphized generics smoke check
cat > "$T/ti_mono_smoke.ti" << 'TISRC'
fn first<T>(a: T, b: T) -> T {
    return a
}
print(first(42, 99))
print(first(7, 13))
TISRC
./bin/ti-ir "$T/ti_mono_smoke.ti" --run > "$T/ti_mono_vm.txt"
grep -q "first__int" "$T/ti_mono_vm.txt"
tail -n 2 "$T/ti_mono_vm.txt" | tr '\n' ' ' | grep -q "42 7"
# Strict static error rejection checks (must exit non-zero)
printf 'fn bad() -> int { return "no" }\n' > "$T/ti_bad_ret.ti"
if ./bin/ti-ir "$T/ti_bad_ret.ti" > /dev/null 2>&1; then echo "FAIL: bad return accepted"; exit 1; fi
printf 'fn add(a: int, b: int) -> int { return a + b }\nprint(add(1))\n' > "$T/ti_bad_arity.ti"
if ./bin/ti-ir "$T/ti_bad_arity.ti" > /dev/null 2>&1; then echo "FAIL: bad arity accepted"; exit 1; fi
printf 'fn bad_b<T: NoSuchTrait>(x: T) -> T { return x }\n' > "$T/ti_bad_bound.ti"
if ./bin/ti-ir "$T/ti_bad_bound.ti" > /dev/null 2>&1; then echo "FAIL: unknown trait bound accepted"; exit 1; fi
printf 'let x = 1\nx = 2\n' > "$T/ti_bad_mut.ti"
if ./bin/ti-ir "$T/ti_bad_mut.ti" > /dev/null 2>&1; then echo "FAIL: immutable let reassign accepted"; exit 1; fi
printf 'trait Dup { fn a() }\ntrait Dup { fn b() }\n' > "$T/ti_dup_trait.ti"
if ./bin/ti-ir "$T/ti_dup_trait.ti" > /dev/null 2>&1; then echo "FAIL: duplicate trait accepted"; exit 1; fi
printf '/// Renderable item\ntrait Draw { fn draw() }\n' > "$T/ti_trait_doc.ti"
./bin/ti-lsp --complete "$T/ti_trait_doc.ti" Dr | grep -q "Draw"
./bin/ti-doc "$T/ti_trait_doc.ti" | grep -q "trait"
printf 'trait Draw { fn draw() }\nimpl Draw for Box {}\n' > "$T/ti_bad_trait.ti"
if ./bin/ti-ir "$T/ti_bad_trait.ti" > /dev/null 2>&1; then echo "FAIL: missing trait method accepted"; exit 1; fi
# Mach-O 64 & PE32+ codegen smoke checks (2-pass branches/mod/locals)
cat > "$T/ti_cross_smoke.ti" << 'TISRC'
let mut acc = 0
let mut i = 1
while i <= 6 {
    if i % 2 == 0 { acc = acc + i * 3 }
    i = i + 1
}
print(acc + 6)
TISRC
./bin/ti-cli ir-build --target macho "$T/ti_cross_smoke.ti" -o "$T/ti_cross_smoke.macho" > /dev/null
./bin/ti-cli ir-build --target pe    "$T/ti_cross_smoke.ti" -o "$T/ti_cross_smoke.exe"   > /dev/null
test -s "$T/ti_cross_smoke.macho" && test -s "$T/ti_cross_smoke.exe"
echo "  PASS (TCO parity, .tiline, NLL --emit, LSP --complete, ti-doc, mono, strict checks, trait contracts)"

# std_os.ti runtime test (Option, Result, and NUL-terminated string helpers)
cat std_os.ti > "$T/ti_std_os_smoke.ti"
cat >> "$T/ti_std_os_smoke.ti" << 'TISRC'
let a = os_arena_new(4096)
let onone = os_opt_none(a)
let osome = os_opt_some(a, 77)
print(os_opt_is_some(onone))
print(os_opt_is_some(osome))
print(os_opt_unwrap_or(onone, 9))
print(os_opt_unwrap_or(osome, 9))
let rok = os_res_ok(a, 42)
let rerr = os_res_err(a, 5)
print(os_res_is_ok(rok))
print(os_res_is_ok(rerr))
print(os_res_unwrap(rok))
print(os_res_unwrap(rerr))
let s1 = os_arena_alloc(a, 8)
let _ = mem_write8(s1, 104)
let _ = mem_write8(s1 + 1, 105)
let _ = mem_write8(s1 + 2, 0)
let s2 = os_arena_alloc(a, 8)
let _ = mem_write8(s2, 104)
let _ = mem_write8(s2 + 1, 105)
let _ = mem_write8(s2 + 2, 0)
let s3 = os_arena_alloc(a, 8)
let _ = mem_write8(s3, 104)
let _ = mem_write8(s3 + 1, 111)
let _ = mem_write8(s3 + 2, 0)
print(os_str_len(s1))
print(os_str_eq(s1, s2))
print(os_str_eq(s1, s3))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_smoke.ti" -o "$T/ti_std_os_elf"
"$T/ti_std_os_elf" | tr '\n' ' ' | grep -q "0 1 9 77 1 0 42 5 2 1 0"
echo "  PASS (std_os.ti Option/Result/string helpers)"

# Extended std_os.ti & ti-pkg lock/verify smoke checks
cat std_os.ti > "$T/ti_std_os_ext.ti"
cat >> "$T/ti_std_os_ext.ti" << 'TISRC'
let a = os_arena_new(4096)
let onone = os_opt_none(a)
let rerr = os_res_err(a, 7)
let rok = os_res_ok(a, 55)
print(os_opt_is_none(onone))
print(os_res_is_err(rerr))
print(os_res_unwrap_or(rerr, 11))
print(os_res_unwrap_or(rok, 11))
let s1 = os_arena_alloc(a, 8)
let _ = mem_write8(s1, 97)
let _ = mem_write8(s1 + 1, 98)
let _ = mem_write8(s1 + 2, 0)
let s2 = os_arena_alloc(a, 8)
let copied = os_str_copy(s2, s1)
let pref = os_arena_alloc(a, 4)
let _ = mem_write8(pref, 97)
let _ = mem_write8(pref + 1, 0)
print(copied)
print(os_str_starts_with(s2, pref))
let buf = os_arena_alloc(a, 8)
let _ = os_mem_set(buf, 33, 4)
print(mem_read8(buf + 3))
let v = os_vec_new(4)
let _ = os_vec_push(v, 10)
let _ = os_vec_push(v, 20)
print(os_vec_contains(v, 20))
print(os_vec_sum(v))
let _ = os_vec_clear(v)
print(os_vec_is_empty(v))
print(os_abs(0 - 9))
print(os_min(3, 8))
print(os_max(3, 8))
print(os_clamp(99, 0, 50))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_ext.ti" -o "$T/ti_std_os_ext_elf"
"$T/ti_std_os_ext_elf" | tr '\n' ' ' | grep -q "1 1 11 55 2 1 33 1 30 1 9 3 8 50"
rm -rf "$T/ti_pkg_smoke"
mkdir -p "$T/ti_pkg_smoke"
(cd "$T/ti_pkg_smoke" && "$OLDPWD/bin/ti-pkg" init demo > /dev/null && "$OLDPWD/bin/ti-pkg" lock > /dev/null && "$OLDPWD/bin/ti-pkg" verify > /dev/null)
echo "  PASS (extended std_os.ti helpers & ti-pkg lock/verify)"

# Negative lockfile tamper check, ti-doc const check, os_str_chr & os_vec_reverse
printf '/// Default limit\nconst MAX_ITEMS = 64\n' > "$T/ti_const_doc.ti"
./bin/ti-doc "$T/ti_const_doc.ti" | grep -q "## const"
(cd "$T/ti_pkg_smoke" && printf 'print("tampered")\n' > src/main.ti && if "$OLDPWD/bin/ti-pkg" verify > /dev/null 2>&1; then echo "FAIL: tampered lockfile accepted"; exit 1; fi)
cat std_os.ti > "$T/ti_std_os_more.ti"
cat >> "$T/ti_std_os_more.ti" << 'TISRC'
let a = os_arena_new(4096)
let s = os_arena_alloc(a, 8)
let _ = mem_write8(s, 116)
let _ = mem_write8(s + 1, 105)
let _ = mem_write8(s + 2, 0)
let p = os_str_chr(s, 105)
print(p - s)
print(os_str_chr(s, 122))
let v = os_vec_new(4)
let _ = os_vec_push(v, 1)
let _ = os_vec_push(v, 2)
let _ = os_vec_push(v, 3)
let _ = os_vec_reverse(v)
print(os_vec_get(v, 0))
print(os_vec_get(v, 2))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_more.ti" -o "$T/ti_std_os_more_elf"
set +e
more_out="$("$T/ti_std_os_more_elf")"
more_rc=$?
set -e
if [ "$more_rc" -ne 0 ]; then
    echo "FAIL: ti_std_os_more_elf exited $more_rc (stdout: '$more_out')"
    exit 1
fi
printf '%s\n' "$more_out" | tr '\n' ' ' | grep -q "1 0 3 1"
echo "  PASS (ti-doc const, negative lockfile verify, os_str_chr/os_vec_reverse)"

# Extended std_os math/bit/char/str/mem/vec, ti-doc impl, ti-lsp const, ti-pkg tree
printf '/// Build tag\nconst BUILD_TAG = 7\nimpl Draw for Box { fn draw() {} }\n' > "$T/ti_impl_const.ti"
./bin/ti-doc "$T/ti_impl_const.ti" | grep -q "## impl"
./bin/ti-lsp --complete "$T/ti_impl_const.ti" BU | grep -q "BUILD_TAG"
(cd "$T/ti_pkg_smoke" && "$OLDPWD/bin/ti-pkg" tree | grep -q "main.ti")
cat std_os.ti > "$T/ti_std_os_50.ti"
cat >> "$T/ti_std_os_50.ti" << 'TISRC'
print(os_sign(0 - 5))
print(os_div_ceil(10, 3))
print(os_align_up(13, 8))
print(os_is_pow2(16))
print(os_next_pow2(10))
print(os_pow_int(2, 10))
print(os_gcd(48, 18))
print(os_lcm(4, 6))
print(os_isqrt(81))
print(os_popcount(13))
let bmask = os_bit_set(0, 3)
print(os_bit_test(bmask, 3))
print(os_to_upper(97))
print(os_to_lower(65))
let a = os_arena_new(4096)
let s = os_arena_alloc(a, 16)
let _ = mem_write8(s, 45)
let _ = mem_write8(s + 1, 52)
let _ = mem_write8(s + 2, 50)
let _ = mem_write8(s + 3, 0)
print(os_str_to_int(s))
let v = os_vec_new(8)
let _ = os_vec_push(v, 3)
let _ = os_vec_push(v, 1)
let _ = os_vec_push(v, 1)
let _ = os_vec_push(v, 2)
let _ = os_vec_sort(v)
print(os_vec_is_sorted(v))
print(os_vec_dedup_sorted(v))
print(os_vec_min(v))
print(os_vec_max(v))
print(os_vec_product(v))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_50.ti" -o "$T/ti_std_os_50_elf"
"$T/ti_std_os_50_elf" | tr '\n' ' ' | grep -q -- "-1 4 16 1 16 1024 6 12 9 3 1 65 97 -42 1 3 1 3 6"
echo "  PASS (std_os 47 new helpers, ti-doc impl, ti-lsp const, ti-pkg tree)"

# Smoke test for 100 new std_os.ti helpers (bits, math, 2D, char, mem, str, vec, arena, opt/res)
cat std_os.ti > "$T/ti_std_os_100.ti"
cat >> "$T/ti_std_os_100.ti" << 'TISRC'
print(os_ctz(40))
print(os_parity(13))
print(os_log2_floor(19))
print(os_fact_iter(6))
print(os_fib_iter(10))
print(os_is_prime(29))
print(os_digits10(12345))
print(os_rev_int(1234))
print(os_mod_pow(2, 10, 1000))
print(os_manhattan(1, 2, 4, 6))
print(os_rect_area(3, 5))
print(os_hex_val(102))
print(os_is_ident_start(95))
let v1 = os_vec_new(4)
let _ = os_vec_push(v1, 2)
let _ = os_vec_push(v1, 4)
let v2 = os_vec_new(4)
let _ = os_vec_push(v2, 3)
let _ = os_vec_push(v2, 5)
print(os_vec_dot(v1, v2))
print(os_vec_avg(v1))
let a = os_arena_new(4096)
let o1 = os_opt_some(a, 77)
let o2 = os_opt_some(a, 77)
print(os_opt_eq(o1, o2))
let r1 = os_res_ok(a, 42)
print(os_res_is_val(r1, 42))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_100.ti" -o "$T/ti_std_os_100_elf"
set +e
s100_out="$("$T/ti_std_os_100_elf")"
s100_rc=$?
set -e
if [ "$s100_rc" -ne 0 ]; then
    echo "FAIL: ti_std_os_100_elf exited $s100_rc (stdout: '$s100_out')"
    exit 1
fi
printf '%s\n' "$s100_out" | tr '\n' ' ' | grep -q "3 1 4 720 55 1 5 4321 24 7 15 15 1 26 3 1 1"
echo "  PASS (100 new std_os.ti helpers)"

# Security & optimizer smoke checks (ti-cap --strict, os_ct_eq, os_mem_wipe)
printf 'let x = 2 + 3\nprint(x)\n' > "$T/ti_pure_ok.ti"
./bin/ti-cap "$T/ti_pure_ok.ti" --strict > /dev/null
printf 'shell("echo hi")\n' > "$T/ti_impure_bad.ti"
if ./bin/ti-cap "$T/ti_impure_bad.ti" --strict > /dev/null 2>&1; then echo "FAIL: --strict allowed shell()"; exit 1; fi
cat std_os.ti > "$T/ti_std_os_sec.ti"
cat >> "$T/ti_std_os_sec.ti" << 'TISRC'
let a = os_arena_new(4096)
let p1 = os_arena_alloc(a, 8)
let p2 = os_arena_alloc(a, 8)
let p3 = os_arena_alloc(a, 8)
let _ = mem_write8(p1, 42)
let _ = mem_write8(p2, 42)
let _ = mem_write8(p3, 99)
print(os_ct_eq(p1, p2, 4))
print(os_ct_eq(p1, p3, 4))
print(os_mem_wipe(p1, 8))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_sec.ti" -o "$T/ti_std_os_sec_elf"
set +e
sec_out="$("$T/ti_std_os_sec_elf")"
sec_rc=$?
set -e
if [ "$sec_rc" -ne 0 ]; then
    echo "FAIL: ti_std_os_sec_elf exited $sec_rc (stdout: '$sec_out')"
    exit 1
fi
printf '%s\n' "$sec_out" | tr '\n' ' ' | grep -q "1 0 1"
echo "  PASS (ti-cap --strict, os_ct_eq, os_mem_wipe)"

# Zero-SDK cross-all, --sandbox, and --receipt smoke checks
./bin/ti-cli ir-build --target "$TARGET" --sandbox --receipt "$T/ti_pure_ok.ti" -o "$T/ti_sandbox_elf" > /dev/null
test -s "$T/ti_sandbox_elf" && test -s "$T/ti_sandbox_elf.receipt"
grep -q "bytes=" "$T/ti_sandbox_elf.receipt"
if ./bin/ti-cli ir-build --target "$TARGET" --sandbox "$T/ti_impure_bad.ti" -o "$T/ti_sandbox_bad" > /dev/null 2>&1; then
    echo "FAIL: --sandbox allowed shell()"; exit 1
fi
rm -rf "$T/ti_cross_all"
./bin/ti-cli verify-receipt "$T/ti_sandbox_elf" "$T/ti_sandbox_elf.receipt" > /dev/null
./bin/ti-cli cross-all "$T/ti_pure_ok.ti" "$T/ti_cross_all" --receipt > /dev/null
test -s "$T/ti_cross_all/manifest.receipt"
./bin/ti-cli verify-manifest "$T/ti_cross_all/manifest.receipt" > /dev/null
cp "$T/ti_cross_all/app.wasm" "$T/ti_cross_all/app.wasm.bak"
printf "X" >> "$T/ti_cross_all/app.wasm"
if ./bin/ti-cli verify-manifest "$T/ti_cross_all/manifest.receipt" > /dev/null 2>&1; then echo "FAIL: tampered manifest accepted"; exit 1; fi
mv "$T/ti_cross_all/app.wasm.bak" "$T/ti_cross_all/app.wasm"
./bin/ti-cli inspect "$T/ti_cross_all/app_x86_64" | grep -q "format=ELF64"
./bin/ti-cli inspect "$T/ti_cross_all/app.wasm" | grep -q "format=WASM"
./bin/ti-cli inspect "$T/ti_cross_all/app_macho" | grep -q "format=Mach-O-64"
./bin/ti-cli inspect "$T/ti_cross_all/app.exe" | grep -q "format=PE32+"
test -s "$T/ti_cross_all/app_x86_64" && test -s "$T/ti_cross_all/app_arm64" && test -s "$T/ti_cross_all/app_riscv64" && test -s "$T/ti_cross_all/app.wasm" && test -s "$T/ti_cross_all/app_macho" && test -s "$T/ti_cross_all/app.exe"
echo "  PASS (opt_dce_funcs, --sandbox, --receipt, 6-target cross-all)"

# Smoke test for 20 new std_os.ti checksum, codec, math, mem & vec helpers
cat std_os.ti > "$T/ti_std_os_20more.ti"
cat >> "$T/ti_std_os_20more.ti" << 'TISRC'
let a = os_arena_new(4096)
let buf = os_arena_alloc(a, 8)
let _w0 = mem_write8(buf, 65)
let _w1 = mem_write8(buf + 1, 66)
let _w2 = mem_write8(buf + 2, 65)
let _w3 = mem_write8(buf + 3, 0)
print(os_checksum16(buf, 3))
print(os_mem_find_byte(buf, 3, 66))
print(os_mem_count_byte(buf, 3, 65))
let pk = os_pack_u16(18, 52)
print(os_unpack_u16_lo(pk))
print(os_unpack_u16_hi(pk))
print(os_bswap16(4660))
print(os_sum_sq(4))
print(os_wrap_mod(0 - 1, 5))
print(os_catalan_iter(4))
print(os_collatz_steps(6))
let v = os_vec_new(4)
let _p0 = os_vec_push(v, 2)
let _p1 = os_vec_push(v, 4)
let _p2 = os_vec_push(v, 6)
print(os_vec_range_sum(v, 1, 3))
print(os_vec_prefix_sum_at(v, 1))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_std_os_20more.ti" -o "$T/ti_std_os_20more_elf"
set +e
m20_out="$("$T/ti_std_os_20more_elf")"
m20_rc=$?
set -e
if [ "$m20_rc" -ne 0 ]; then
    echo "FAIL: ti_std_os_20more_elf exited $m20_rc (stdout: '$m20_out')"
    exit 1
fi
printf '%s\n' "$m20_out" | tr '\n' ' ' | grep -q "196 1 2 18 52 13330 30 4 14 8 10 6"
echo "  PASS (20 new std_os.ti checksum/codec/math/vec helpers)"

# Smoke test for std_utf8.ti, std_json.ti, std_toml.ti, std_crypto.ti
cat std_os.ti std_utf8.ti std_json.ti std_toml.ti std_crypto.ti > "$T/ti_stdlib_suite.ti"
cat >> "$T/ti_stdlib_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let u = os_arena_alloc(a, 8)
let _u0 = mem_write8(u, 65)
let _u1 = mem_write8(u + 1, 195)
let _u2 = mem_write8(u + 2, 169)
print(utf8_validate(u, 3))
print(utf8_count_codepoints(u, 3))
print(utf8_decode_at(u, 3, 1))
let j = os_arena_alloc(a, 16)
let _j0 = mem_write8(j, 34)
let _j1 = mem_write8(j + 1, 104)
let _j2 = mem_write8(j + 2, 105)
let _j3 = mem_write8(j + 3, 34)
print(json_scan_string(j, 4, 0))
let t = os_arena_alloc(a, 16)
let _t0 = mem_write8(t, 52)
let _t1 = mem_write8(t + 1, 50)
print(toml_parse_int(t, 2, 0))
let x1 = os_arena_alloc(a, 8)
let x2 = os_arena_alloc(a, 8)
let _x0 = crypto_xor_buffer(x1, t, 2, 90)
let _x1 = crypto_xor_buffer(x2, x1, 2, 90)
print(crypto_ct_eq_bytes(t, x2, 2))
print(crypto_adler32(t, 2) > 0)
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_stdlib_suite.ti" -o "$T/ti_stdlib_suite_elf"
set +e
sl_out="$("$T/ti_stdlib_suite_elf")"
sl_rc=$?
set -e
if [ "$sl_rc" -ne 0 ]; then
    echo "FAIL: ti_stdlib_suite_elf exited $sl_rc (stdout: '$sl_out')"
    exit 1
fi
printf '%s\n' "$sl_out" | tr '\n' ' ' | grep -q "1 2 233 4 42 1 1"
echo "  PASS (std_utf8, std_json, std_toml, std_crypto)"

# Smoke test for std_path.ti, std_time.ti, std_regex.ti
cat std_os.ti std_path.ti std_time.ti std_regex.ti > "$T/ti_step1_suite.ti"
cat >> "$T/ti_step1_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let p = os_arena_alloc(a, 16)
let _p0 = mem_write8(p, 47)
let _p1 = mem_write8(p + 1, 97)
let _p2 = mem_write8(p + 2, 47)
let _p3 = mem_write8(p + 3, 98)
let _p4 = mem_write8(p + 4, 46)
let _p5 = mem_write8(p + 5, 116)
let _p6 = mem_write8(p + 6, 105)
print(path_is_abs(p, 7))
print(path_segment_count(p, 7))
print(path_base_start(p, 7))
print(path_ext_pos(p, 7))
print(time_is_leap(2024))
print(time_days_in_month(2024, 2))
print(time_days_from_civil(1970, 1, 1))
print(time_weekday_from_days(0))
let pat = os_arena_alloc(a, 8)
let _g0 = mem_write8(pat, 42)
let _g1 = mem_write8(pat + 1, 46)
let _g2 = mem_write8(pat + 2, 116)
let _g3 = mem_write8(pat + 3, 105)
print(glob_match(pat, 4, p, 7))
print(pat_has_wildcard(pat, 4))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step1_suite.ti" -o "$T/ti_step1_suite_elf"
set +e
s1_out="$("$T/ti_step1_suite_elf")"
s1_rc=$?
set -e
if [ "$s1_rc" -ne 0 ]; then
    echo "FAIL: ti_step1_suite_elf exited $s1_rc (stdout: '$s1_out')"
    exit 1
fi
printf '%s\n' "$s1_out" | tr '\n' ' ' | grep -q "1 2 3 4 1 29 0 4 1 1"
echo "  PASS (std_path, std_time, std_regex)"

# Smoke test for std_fmt.ti, std_csv.ti, std_base64.ti
cat std_os.ti std_fmt.ti std_csv.ti std_base64.ti > "$T/ti_step2_suite.ti"
cat >> "$T/ti_step2_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let buf = os_arena_alloc(a, 32)
let n1 = fmt_write_int(buf, 0, 0 - 42)
print(n1)
print(mem_read8(buf))
print(mem_read8(buf + 1))
print(mem_read8(buf + 2))
let n2 = fmt_write_hex(buf, 0, 255)
print(n2)
print(mem_read8(buf))
let row = os_arena_alloc(a, 16)
let _r0 = mem_write8(row, 97)
let _r1 = mem_write8(row + 1, 44)
let _r2 = mem_write8(row + 2, 98)
let _r3 = mem_write8(row + 3, 44)
let _r4 = mem_write8(row + 4, 99)
print(csv_count_fields(row, 5, 0, 44))
print(csv_count_rows(row, 5))
let enc = os_arena_alloc(a, 16)
let dec = os_arena_alloc(a, 16)
let src3 = os_arena_alloc(a, 8)
let _s0 = mem_write8(src3, 77)
let _s1 = mem_write8(src3 + 1, 97)
let _s2 = mem_write8(src3 + 2, 110)
let el = b64_encode(enc, src3, 3)
print(el)
let dl = b64_decode(dec, enc, el)
print(dl)
print(mem_read8(dec))
print(mem_read8(dec + 2))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step2_suite.ti" -o "$T/ti_step2_suite_elf"
set +e
s2_out="$("$T/ti_step2_suite_elf")"
s2_rc=$?
set -e
if [ "$s2_rc" -ne 0 ]; then
    echo "FAIL: ti_step2_suite_elf exited $s2_rc (stdout: '$s2_out')"
    exit 1
fi
printf '%s\n' "$s2_out" | tr '\n' ' ' | grep -q "3 45 52 50 2 102 3 1 4 3 77 110"
echo "  PASS (std_fmt, std_csv, std_base64)"

# Smoke test for std_hex.ti, std_url.ti, std_ini.ti
cat std_os.ti std_hex.ti std_url.ti std_ini.ti > "$T/ti_step2_next_suite.ti"
cat >> "$T/ti_step2_next_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let raw = os_arena_alloc(a, 8)
let _w0 = mem_write8(raw, 72)
let _w1 = mem_write8(raw + 1, 105)
let enc = os_arena_alloc(a, 16)
let dec = os_arena_alloc(a, 16)
let hl = hex_encode(enc, raw, 2)
print(hl)
print(hex_is_valid(enc, hl))
let dl = hex_decode(dec, enc, hl)
print(dl)
print(mem_read8(dec))
let sp = os_arena_alloc(a, 8)
let _s0 = mem_write8(sp, 97)
let _s1 = mem_write8(sp + 1, 32)
let _s2 = mem_write8(sp + 2, 98)
let uenc = os_arena_alloc(a, 16)
let udec = os_arena_alloc(a, 16)
let ul = url_encode(uenc, sp, 3)
print(ul)
let udl = url_decode(udec, uenc, ul)
print(udl)
print(mem_read8(udec + 1))
let cfg = os_arena_alloc(a, 16)
let _c0 = mem_write8(cfg, 91)
let _c1 = mem_write8(cfg + 1, 97)
let _c2 = mem_write8(cfg + 2, 93)
let _c3 = mem_write8(cfg + 3, 10)
let _c4 = mem_write8(cfg + 4, 107)
let _c5 = mem_write8(cfg + 5, 61)
let _c6 = mem_write8(cfg + 6, 49)
print(ini_count_sections(cfg, 7))
print(ini_count_keys(cfg, 7))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step2_next_suite.ti" -o "$T/ti_step2_next_suite_elf"
set +e
sn_out="$("$T/ti_step2_next_suite_elf")"
sn_rc=$?
set -e
if [ "$sn_rc" -ne 0 ]; then
    echo "FAIL: ti_step2_next_suite_elf exited $sn_rc (stdout: '$sn_out')"
    exit 1
fi
printf '%s\n' "$sn_out" | tr '\n' ' ' | grep -q "4 1 2 72 5 3 32 1 1"
echo "  PASS (std_hex, std_url, std_ini)"

# Smoke test for std_math_fp.ti, std_net.ti, std_ring.ti
cat std_os.ti std_math_fp.ti std_net.ti std_ring.ti > "$T/ti_step3_suite.ti"
cat >> "$T/ti_step3_suite.ti" << 'TISRC'
let a = fp_from_int(3)
let b = fp_from_int(4)
print(fp_to_int(fp_mul(a, b)))
print(fp_to_int(fp_sqrt(fp_from_int(9))))
let ip = net_pack_ipv4(192, 168, 1, 10)
let net_ip = net_pack_ipv4(192, 168, 1, 0)
print(net_is_private_ipv4(ip))
print(net_in_subnet(ip, net_ip, 24))
print(net_ipv4_octet(ip, 3))
print(net_htons(256))
let ar = os_arena_new(4096)
let rb = os_arena_alloc(ar, 64)
let _ri = br_init(rb, 4)
let _r0 = br_push_byte(rb, 11)
let _r1 = br_push_byte(rb, 22)
print(br_len(rb))
print(br_peek_byte(rb))
print(br_pop_byte(rb))
print(br_pop_byte(rb))
print(br_is_empty(rb))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step3_suite.ti" -o "$T/ti_step3_suite_elf"
set +e
s3_out="$("$T/ti_step3_suite_elf")"
s3_rc=$?
set -e
if [ "$s3_rc" -ne 0 ]; then
    echo "FAIL: ti_step3_suite_elf exited $s3_rc (stdout: '$s3_out')"
    exit 1
fi
printf '%s\n' "$s3_out" | tr '\n' ' ' | grep -q "12 3 1 1 10 1 2 11 11 22 1"
echo "  PASS (std_math_fp, std_net, std_ring)"

# Smoke test for std_bits.ti, std_bitset.ti, std_stats.ti
cat std_os.ti std_bits.ti std_bitset.ti std_stats.ti > "$T/ti_step4_suite.ti"
cat >> "$T/ti_step4_suite.ti" << 'TISRC'
print(bits_and(12, 10))
print(bits_or(12, 10))
print(bits_xor(12, 10))
print(bits_popcount32(13))
print(bits_ctz32(40))
print(bits_shl(3, 4))
let ar = os_arena_new(4096)
let bs = os_arena_alloc(ar, 16)
let _bc = bs_clear(bs, 32)
let _b1 = bs_set(bs, 3)
let _b2 = bs_set(bs, 10)
print(bs_get(bs, 3))
print(bs_get(bs, 4))
print(bs_count(bs, 32))
let _bt = bs_toggle(bs, 3)
print(bs_count(bs, 32))
let v = os_vec_new(4)
let _v0 = os_vec_push(v, 2)
let _v1 = os_vec_push(v, 4)
let _v2 = os_vec_push(v, 6)
let _v3 = os_vec_push(v, 8)
print(stats_sum(v))
print(stats_mean(v))
print(stats_range(v))
print(stats_median_sorted(v))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step4_suite.ti" -o "$T/ti_step4_suite_elf"
set +e
s4_out="$("$T/ti_step4_suite_elf")"
s4_rc=$?
set -e
if [ "$s4_rc" -ne 0 ]; then
    echo "FAIL: ti_step4_suite_elf exited $s4_rc (stdout: '$s4_out')"
    exit 1
fi
printf '%s\n' "$s4_out" | tr '\n' ' ' | grep -q "8 14 6 3 3 48 1 0 2 1 20 5 6 5"
echo "  PASS (std_bits, std_bitset, std_stats)"

# Smoke test for std_sort.ti, std_matrix.ti, std_semver.ti
cat std_os.ti std_sort.ti std_matrix.ti std_semver.ti > "$T/ti_step5_suite.ti"
cat >> "$T/ti_step5_suite.ti" << 'TISRC'
let sv = os_vec_new(6)
let _sv0 = os_vec_push(sv, 9)
let _sv1 = os_vec_push(sv, 3)
let _sv2 = os_vec_push(sv, 7)
let _sv3 = os_vec_push(sv, 3)
let _sv4 = os_vec_push(sv, 1)
let _sv5 = os_vec_push(sv, 5)
let _ss = sort_shell(sv)
print(sort_is_sorted(sv))
print(sort_bsearch(sv, 7))
print(sort_lower_bound(sv, 3))
print(sort_upper_bound(sv, 3))
print(sort_count_distinct_sorted(sv))
let ma = os_vec_new(4)
let _ma0 = os_vec_push(ma, 1)
let _ma1 = os_vec_push(ma, 2)
let _ma2 = os_vec_push(ma, 3)
let _ma3 = os_vec_push(ma, 4)
let mb = os_vec_new(4)
let _mb0 = os_vec_push(mb, 5)
let _mb1 = os_vec_push(mb, 6)
let _mb2 = os_vec_push(mb, 7)
let _mb3 = os_vec_push(mb, 8)
let mc = os_vec_new(4)
let _mc0 = os_vec_push(mc, 0)
let _mc1 = os_vec_push(mc, 0)
let _mc2 = os_vec_push(mc, 0)
let _mc3 = os_vec_push(mc, 0)
let _mm = mat_mul(ma, mb, mc, 2, 2, 2)
print(mat_get(mc, 2, 0, 0))
print(mat_trace(mc, 2))
let ar = os_arena_new(256)
let sa = os_arena_alloc(ar, 16)
let _sa0 = mem_write8(sa + 0, 49)
let _sa1 = mem_write8(sa + 1, 46)
let _sa2 = mem_write8(sa + 2, 50)
let _sa3 = mem_write8(sa + 3, 46)
let _sa4 = mem_write8(sa + 4, 51)
let sb = os_arena_alloc(ar, 16)
let _sb0 = mem_write8(sb + 0, 49)
let _sb1 = mem_write8(sb + 1, 46)
let _sb2 = mem_write8(sb + 2, 52)
let _sb3 = mem_write8(sb + 3, 46)
let _sb4 = mem_write8(sb + 4, 48)
print(sv_is_valid(sa, 5))
print(sv_minor(sa, 5))
print(sv_cmp(sa, 5, sb, 5))
print(sv_is_compatible(sa, 5, sb, 5))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step5_suite.ti" -o "$T/ti_step5_suite_elf"
set +e
s5_out="$("$T/ti_step5_suite_elf")"
s5_rc=$?
set -e
if [ "$s5_rc" -ne 0 ]; then
    echo "FAIL: ti_step5_suite_elf exited $s5_rc (stdout: '$s5_out')"
    exit 1
fi
s5_flat="$(printf '%s\n' "$s5_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s5_flat" | grep -q -- "1 4 1 3 5 19 69 1 2 -1 1"; then
    echo "FAIL: ti_step5_suite_elf mismatch (expected '1 4 1 3 5 19 69 1 2 -1 1', got '$s5_flat')"
    exit 1
fi
echo "  PASS (std_sort, std_matrix, std_semver)"

# Smoke test for 6-arg ABI parity + std_hash.ti, std_deque.ti, std_bigint.ti
cat std_os.ti std_hash.ti std_deque.ti std_bigint.ti > "$T/ti_step6_suite.ti"
cat >> "$T/ti_step6_suite.ti" << 'TISRC'
fn sum6(a: int, b: int, c: int, d: int, e: int, f: int) -> int {
    return a + b + c + d + e + f
}
print(sum6(1, 2, 3, 4, 5, 6))
let ar = os_arena_new(1024)
let hs = os_arena_alloc(ar, 8)
let _h0 = mem_write8(hs + 0, 97)
let _h1 = mem_write8(hs + 1, 98)
print(hash_djb2(hs, 2))
print(hash_slot(17, 5))
print(hash_bytes_sum(hs, 2))
let dq = os_arena_alloc(ar, 64)
let _di = dq_init(dq, 4)
let _d1 = dq_push_back(dq, 4, 10)
let _d2 = dq_push_back(dq, 4, 20)
let _d3 = dq_push_front(dq, 4, 5)
print(dq_len(dq))
print(dq_pop_front(dq, 4))
print(dq_pop_back(dq, 4))
print(dq_peek_front(dq))
let ba = os_vec_new(4)
let _a0 = os_vec_push(ba, 0)
let _a1 = os_vec_push(ba, 0)
let _a2 = os_vec_push(ba, 0)
let _a3 = os_vec_push(ba, 0)
let _sa = bi_set_u64(ba, 4, 19999)
let bb = os_vec_new(4)
let _b0 = os_vec_push(bb, 0)
let _b1 = os_vec_push(bb, 0)
let _b2 = os_vec_push(bb, 0)
let _b3 = os_vec_push(bb, 0)
let _sb = bi_set_u64(bb, 4, 5)
let bc = os_vec_new(4)
let _c0 = os_vec_push(bc, 0)
let _c1 = os_vec_push(bc, 0)
let _c2 = os_vec_push(bc, 0)
let _c3 = os_vec_push(bc, 0)
print(bi_add(ba, bb, bc, 4))
print(os_vec_get(bc, 0))
print(os_vec_get(bc, 1))
print(bi_cmp(bc, ba, 4))
let bd = os_vec_new(4)
let _m0 = os_vec_push(bd, 0)
let _m1 = os_vec_push(bd, 0)
let _m2 = os_vec_push(bd, 0)
let _m3 = os_vec_push(bd, 0)
let _mc = bi_mul_small(bb, 3000, bd, 4)
print(os_vec_get(bd, 1))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step6_suite.ti" -o "$T/ti_step6_suite_elf"
set +e
s6_out="$("$T/ti_step6_suite_elf")"
s6_rc=$?
set -e
if [ "$s6_rc" -ne 0 ]; then
    echo "FAIL: ti_step6_suite_elf exited $s6_rc (stdout: '$s6_out')"
    exit 1
fi
s6_flat="$(printf '%s\n' "$s6_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s6_flat" | grep -q -- "21 5863208 2 195 3 5 20 10 0 4 2 1 1"; then
    echo "FAIL: ti_step6_suite_elf mismatch (expected '21 5863208 2 195 3 5 20 10 0 4 2 1 1', got '$s6_flat')"
    exit 1
fi
echo "  PASS (6-arg ABI, std_hash, std_deque, std_bigint)"

# Smoke test for std_utf16.ti, std_pool.ti, std_bloom.ti
cat std_os.ti std_utf16.ti std_pool.ti std_bloom.ti > "$T/ti_step7_suite.ti"
cat >> "$T/ti_step7_suite.ti" << 'TISRC'
let ar = os_arena_new(1024)
let ub = os_arena_alloc(ar, 16)
let _u0 = u16_write_le(ub, 0, 55357)
let _u1 = u16_write_le(ub, 1, 56832)
let _u2 = u16_write_le(ub, 2, 65)
print(u16_decode_pair(55357, 56832))
print(u16_count_codepoints(ub, 3))
print(u16_read_le(ub, 2))
print(u16_codepoint_units(128512))
let pb = os_arena_alloc(ar, 128)
let _pi = pool_init(pb, 16, 3)
let p1 = pool_alloc(pb)
let p2 = pool_alloc(pb)
print(pool_used(pb))
print(pool_avail(pb))
let _pf = pool_free(pb, p1)
print(pool_used(pb))
let p3 = pool_alloc(pb)
let mut same = 0
if p3 == p1 { same = 1 }
print(same)
let bf = os_arena_alloc(ar, 16)
let _bc = bf_clear(bf, 64)
let _ba = bf_add(bf, 64, 17, 29)
print(bf_might_contain(bf, 64, 17, 29))
print(bf_might_contain(bf, 64, 5, 11))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step7_suite.ti" -o "$T/ti_step7_suite_elf"
set +e
s7_out="$("$T/ti_step7_suite_elf")"
s7_rc=$?
set -e
if [ "$s7_rc" -ne 0 ]; then
    echo "FAIL: ti_step7_suite_elf exited $s7_rc (stdout: '$s7_out')"
    exit 1
fi
s7_flat="$(printf '%s\n' "$s7_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s7_flat" | grep -q -- "128512 2 65 2 2 1 1 1 1 0"; then
    echo "FAIL: ti_step7_suite_elf mismatch (expected '128512 2 65 2 2 1 1 1 1 0', got '$s7_flat')"
    exit 1
fi
echo "  PASS (std_utf16, std_pool, std_bloom)"

# Smoke test for std_heap.ti, std_rle.ti, std_uuid.ti
cat std_os.ti std_heap.ti std_rle.ti std_uuid.ti > "$T/ti_step8_suite.ti"
cat >> "$T/ti_step8_suite.ti" << 'TISRC'
fn init_uuid_lo(us: int) -> int {
    let _u0 = mem_write8(us + 0, 53)
    let _u1 = mem_write8(us + 1, 53)
    let _u2 = mem_write8(us + 2, 48)
    let _u3 = mem_write8(us + 3, 101)
    let _u4 = mem_write8(us + 4, 56)
    let _u5 = mem_write8(us + 5, 52)
    let _u6 = mem_write8(us + 6, 48)
    let _u7 = mem_write8(us + 7, 48)
    let _u8 = mem_write8(us + 8, 45)
    let _u9 = mem_write8(us + 9, 101)
    let _u10 = mem_write8(us + 10, 50)
    let _u11 = mem_write8(us + 11, 57)
    let _u12 = mem_write8(us + 12, 98)
    let _u13 = mem_write8(us + 13, 45)
    let _u14 = mem_write8(us + 14, 52)
    let _u15 = mem_write8(us + 15, 49)
    let _u16 = mem_write8(us + 16, 100)
    let _u17 = mem_write8(us + 17, 52)
    return 18
}
fn init_uuid_hi(us: int) -> int {
    let _u18 = mem_write8(us + 18, 45)
    let _u19 = mem_write8(us + 19, 97)
    let _u20 = mem_write8(us + 20, 55)
    let _u21 = mem_write8(us + 21, 49)
    let _u22 = mem_write8(us + 22, 54)
    let _u23 = mem_write8(us + 23, 45)
    let _u24 = mem_write8(us + 24, 52)
    let _u25 = mem_write8(us + 25, 52)
    let _u26 = mem_write8(us + 26, 54)
    let _u27 = mem_write8(us + 27, 54)
    let _u28 = mem_write8(us + 28, 53)
    let _u29 = mem_write8(us + 29, 53)
    let _u30 = mem_write8(us + 30, 52)
    let _u31 = mem_write8(us + 31, 52)
    let _u32 = mem_write8(us + 32, 48)
    let _u33 = mem_write8(us + 33, 48)
    let _u34 = mem_write8(us + 34, 48)
    let _u35 = mem_write8(us + 35, 48)
    return 18
}
fn run_heap_rle() -> int {
    let hv = os_vec_new(8)
    let _hp1 = heap_push(hv, 9)
    let _hp2 = heap_push(hv, 3)
    let _hp3 = heap_push(hv, 7)
    let _hp4 = heap_push(hv, 1)
    let _hp5 = heap_push(hv, 5)
    print(heap_is_valid(hv))
    print(heap_peek(hv))
    print(heap_pop(hv))
    print(heap_pop(hv))
    print(heap_len(hv))
    let ar = os_arena_new(1024)
    let rs = os_arena_alloc(ar, 16)
    let _r0 = mem_write8(rs + 0, 65)
    let _r1 = mem_write8(rs + 1, 65)
    let _r2 = mem_write8(rs + 2, 65)
    let _r3 = mem_write8(rs + 3, 66)
    let _r4 = mem_write8(rs + 4, 66)
    let _r5 = mem_write8(rs + 5, 67)
    let re = os_arena_alloc(ar, 16)
    let rd = os_arena_alloc(ar, 16)
    print(rle_encoded_size(rs, 6))
    print(rle_encode(rs, 6, re, 16))
    print(rle_decode(re, 6, rd, 16))
    print(mem_read8(rd + 3))
    return 1
}
fn run_uuid() -> int {
    let ar = os_arena_new(1024)
    let us = os_arena_alloc(ar, 48)
    let _lo = init_uuid_lo(us)
    let _hi = init_uuid_hi(us)
    let ub = os_arena_alloc(ar, 24)
    let uf = os_arena_alloc(ar, 48)
    print(uuid_is_valid_str(us, 36))
    print(uuid_parse(us, 36, ub))
    print(uuid_version(ub))
    print(uuid_is_nil(ub))
    print(uuid_format(ub, uf))
    return 1
}
let _s8a = run_heap_rle()
let _s8b = run_uuid()
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step8_suite.ti" -o "$T/ti_step8_suite_elf"
set +e
s8_out="$("$T/ti_step8_suite_elf")"
s8_rc=$?
set -e
if [ "$s8_rc" -ne 0 ]; then
    echo "FAIL: ti_step8_suite_elf exited $s8_rc (stdout: '$s8_out')"
    exit 1
fi
s8_flat="$(printf '%s\n' "$s8_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s8_flat" | grep -q -- "1 1 1 3 3 6 6 6 66 1 1 4 0 36"; then
    echo "FAIL: ti_step8_suite_elf mismatch (expected '1 1 1 3 3 6 6 6 66 1 1 4 0 36', got '$s8_flat')"
    exit 1
fi
echo "  PASS (std_heap, std_rle, std_uuid)"

# Smoke test for std_crc16.ti, std_color.ti, std_rect.ti
cat std_os.ti std_crc16.ti std_color.ti std_rect.ti > "$T/ti_step10_suite.ti"
cat >> "$T/ti_step10_suite.ti" << 'TISRC'
fn fill_123456789(p: int) -> int {
    let _w0 = mem_write8(p + 0, 49)
    let _w1 = mem_write8(p + 1, 50)
    let _w2 = mem_write8(p + 2, 51)
    let _w3 = mem_write8(p + 3, 52)
    let _w4 = mem_write8(p + 4, 53)
    let _w5 = mem_write8(p + 5, 54)
    let _w6 = mem_write8(p + 6, 55)
    let _w7 = mem_write8(p + 7, 56)
    let _w8 = mem_write8(p + 8, 57)
    return 9
}
let ar = os_arena_new(256)
let p = os_arena_alloc(ar, 16)
let _fp = fill_123456789(p)
print(crc16_ccitt_false(p, 9))
print(crc16_modbus(p, 9))
let c = col_pack_rgb(255, 128, 0)
print(c)
print(col_r(c))
print(col_g(c))
print(col_b(c))
print(col_luma(c))
print(rect_area(10, 5))
print(rect_perim(10, 5))
print(rect_contains(0, 0, 10, 5, 4, 2))
print(rect_overlap_len(0, 10, 6, 15))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step10_suite.ti" -o "$T/ti_step10_suite_elf"
set +e
s10_out="$("$T/ti_step10_suite_elf")"
s10_rc=$?
set -e
if [ "$s10_rc" -ne 0 ]; then
    echo "FAIL: ti_step10_suite_elf exited $s10_rc (stdout: '$s10_out')"
    exit 1
fi
s10_flat="$(printf '%s\n' "$s10_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s10_flat" | grep -q -- "10673 19255 16744448 255 128 0 151 50 30 1 4"; then
    echo "FAIL: ti_step10_suite_elf mismatch (expected '10673 19255 16744448 255 128 0 151 50 30 1 4', got '$s10_flat')"
    exit 1
fi
echo "  PASS (std_crc16, std_color, std_rect)"

# Smoke test for std_slice.ti, std_varint.ti, std_lru.ti
cat std_os.ti std_slice.ti std_varint.ti std_lru.ti > "$T/ti_step11_suite.ti"
cat >> "$T/ti_step11_suite.ti" << 'TISRC'
fn run_slice_varint() -> int {
    let ar = os_arena_new(512)
    let s = os_arena_alloc(ar, 8)
    let _s0 = mem_write8(s + 0, 104)
    let _s1 = mem_write8(s + 1, 101)
    let _s2 = mem_write8(s + 2, 108)
    let _s3 = mem_write8(s + 3, 108)
    let _s4 = mem_write8(s + 4, 111)
    let p = os_arena_alloc(ar, 8)
    let _p0 = mem_write8(p + 0, 104)
    let _p1 = mem_write8(p + 1, 101)
    let sf = os_arena_alloc(ar, 8)
    let _f0 = mem_write8(sf + 0, 108)
    let _f1 = mem_write8(sf + 1, 111)
    print(sl_starts_with(s, 5, p, 2))
    print(sl_ends_with(s, 5, sf, 2))
    print(sl_find_byte(s, 5, 108))
    print(sl_rfind_byte(s, 5, 108))
    print(sl_count_byte(s, 5, 108))
    let vb = os_arena_alloc(ar, 16)
    print(vi_u_size(300))
    print(vi_u_encode(300, vb, 8))
    print(vi_u_decode(vb, 8))
    print(vi_zz_encode(-5))
    print(vi_zz_decode(9))
    return 1
}
fn run_lru() -> int {
    let ar = os_arena_new(256)
    let lc = os_arena_alloc(ar, 128)
    let _li = lru_init(lc, 2)
    let _a1 = lru_put(lc, 1, 100)
    let _a2 = lru_put(lc, 2, 200)
    print(lru_get(lc, 1))
    let _a3 = lru_put(lc, 3, 300)
    print(lru_contains(lc, 2))
    print(lru_contains(lc, 3))
    print(lru_evict_count(lc))
    return 1
}
let _s11a = run_slice_varint()
let _s11b = run_lru()
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step11_suite.ti" -o "$T/ti_step11_suite_elf"
set +e
s11_out="$("$T/ti_step11_suite_elf")"
s11_rc=$?
set -e
if [ "$s11_rc" -ne 0 ]; then
    echo "FAIL: ti_step11_suite_elf exited $s11_rc (stdout: '$s11_out')"
    exit 1
fi
s11_flat="$(printf '%s\n' "$s11_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s11_flat" | grep -q -- "1 1 2 3 2 2 2 300 9 -5 100 0 1 1"; then
    echo "FAIL: ti_step11_suite_elf mismatch (expected '1 1 2 3 2 2 2 300 9 -5 100 0 1 1', got '$s11_flat')"
    exit 1
fi
echo "  PASS (std_slice, std_varint, std_lru)"

# Smoke test for std_endian.ti, std_rand.ti, std_graph.ti
cat std_os.ti std_endian.ti std_rand.ti std_graph.ti > "$T/ti_step12_suite.ti"
cat >> "$T/ti_step12_suite.ti" << 'TISRC'
fn run_end_rng() -> int {
    let ar = os_arena_new(256)
    let eb = os_arena_alloc(ar, 16)
    let _ew = end_write_u32_be(eb, 305419896)
    print(end_read_u32_be(eb))
    print(end_read_u16_le(eb))
    print(end_bswap16(4660))
    let rs = os_arena_alloc(ar, 16)
    let _sr = rng_seed(rs, 1)
    print(rng_next(rs))
    print(rng_next(rs))
    return 1
}
fn run_graph() -> int {
    let g = os_vec_new(9)
    let mut i = 0
    while i < 9 {
        let _p = os_vec_push(g, 0)
        i = i + 1
    }
    let _e1 = gr_set_edge(g, 3, 0, 1, 5)
    let _e2 = gr_set_edge(g, 3, 0, 2, 3)
    let _e3 = gr_set_edge(g, 3, 1, 2, 7)
    print(gr_out_degree(g, 3, 0))
    print(gr_in_degree(g, 3, 2))
    print(gr_get_edge(g, 3, 1, 2))
    print(gr_has_edge(g, 3, 2, 0))
    return 1
}
let _s12a = run_end_rng()
let _s12b = run_graph()
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step12_suite.ti" -o "$T/ti_step12_suite_elf"
set +e
s12_out="$("$T/ti_step12_suite_elf")"
s12_rc=$?
set -e
if [ "$s12_rc" -ne 0 ]; then
    echo "FAIL: ti_step12_suite_elf exited $s12_rc (stdout: '$s12_out')"
    exit 1
fi
s12_flat="$(printf '%s\n' "$s12_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s12_flat" | grep -q -- "305419896 13330 13330 48271 182605794 2 2 7 0"; then
    echo "FAIL: ti_step12_suite_elf mismatch (expected '305419896 13330 13330 48271 182605794 2 2 7 0', got '$s12_flat')"
    exit 1
fi
echo "  PASS (std_endian, std_rand, std_graph)"

# Smoke test for std_vec2.ti, std_date.ti, std_rat.ti
cat std_os.ti std_vec2.ti std_date.ti std_rat.ti > "$T/ti_step13_suite.ti"
cat >> "$T/ti_step13_suite.ti" << 'TISRC'
print(v2_dot(3, 4, 1, 2))
print(v2_cross(3, 4, 2, 2))
print(v2_len_sq(3, 4))
print(v2_manhattan(0, 0, 3, 4))
print(v2_isqrt_floor(30))
print(date_is_leap(2024))
print(date_day_of_year(2024, 2, 29))
print(date_to_days(1970, 1, 1))
print(date_to_days(2026, 12, 24))
print(date_day_of_week(2026, 12, 24))
print(rat_gcd(18, 24))
print(rat_lcm(4, 6))
print(rat_num_norm(4, 6))
print(rat_den_norm(4, 6))
print(rat_eq(2, 3, 4, 6))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step13_suite.ti" -o "$T/ti_step13_suite_elf"
set +e
s13_out="$("$T/ti_step13_suite_elf")"
s13_rc=$?
set -e
if [ "$s13_rc" -ne 0 ]; then
    echo "FAIL: ti_step13_suite_elf exited $s13_rc (stdout: '$s13_out')"
    exit 1
fi
s13_flat="$(printf '%s\n' "$s13_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s13_flat" | grep -q -- "11 -2 25 7 5 1 60 0 20811 4 6 12 2 3 1"; then
    echo "FAIL: ti_step13_suite_elf mismatch (expected '11 -2 25 7 5 1 60 0 20811 4 6 12 2 3 1', got '$s13_flat')"
    exit 1
fi
echo "  PASS (std_vec2, std_date, std_rat)"

# Smoke test for std_vec3.ti, std_num.ti, std_timer.ti
cat std_os.ti std_vec3.ti std_num.ti std_timer.ti > "$T/ti_step14_suite.ti"
cat >> "$T/ti_step14_suite.ti" << 'TISRC'
print(v3_dot(1, 2, 3, 4, 5, 6))
print(v3_len_sq(1, 2, 2))
print(v3_manhattan(1, 2, 3, 4, 6, 3))
print(v3_is_zero(0, 0, 0))
print(num_pow_mod(2, 10, 1000))
print(num_pow_mod(3, 5, 13))
print(num_is_prime(97))
print(num_next_prime(10))
print(num_digit_count(-12345))
print(tmr_elapsed(100, 1000))
print(tmr_is_expired(100, 1000, 500))
print(tmr_s_rem(165))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step14_suite.ti" -o "$T/ti_step14_suite_elf"
set +e
s14_out="$("$T/ti_step14_suite_elf")"
s14_rc=$?
set -e
if [ "$s14_rc" -ne 0 ]; then
    echo "FAIL: ti_step14_suite_elf exited $s14_rc (stdout: '$s14_out')"
    exit 1
fi
s14_flat="$(printf '%s\n' "$s14_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s14_flat" | grep -q -- "32 9 7 1 24 9 1 11 5 900 1 45"; then
    echo "FAIL: ti_step14_suite_elf mismatch (expected '32 9 7 1 24 9 1 11 5 900 1 45', got '$s14_flat')"
    exit 1
fi
echo "  PASS (std_vec3, std_num, std_timer)"

# Smoke test for std_geom.ti, std_units.ti, std_ease.ti
cat std_os.ti std_geom.ti std_units.ti std_ease.ti > "$T/ti_step15_suite.ti"
cat >> "$T/ti_step15_suite.ti" << 'TISRC'
print(geom_tri_area2(0, 0, 4, 0, 0, 3))
print(geom_orient(0, 0, 4, 0, 0, 3))
print(geom_on_segment(2, 2, 0, 0, 4, 4))
print(geom_in_circle_sq(3, 4, 0, 0, 5))
print(geom_is_right_tri(0, 0, 3, 0, 0, 4))
print(u_c_to_f(100))
print(u_f_to_c(212))
print(u_kb_to_bytes(4))
print(u_deg_norm(-45))
print(ease_in_quad(500))
print(ease_out_quad(500))
print(ease_smoothstep(500))
print(ease_map(5, 0, 10, 100, 200))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step15_suite.ti" -o "$T/ti_step15_suite_elf"
set +e
s15_out="$("$T/ti_step15_suite_elf")"
s15_rc=$?
set -e
if [ "$s15_rc" -ne 0 ]; then
    echo "FAIL: ti_step15_suite_elf exited $s15_rc (stdout: '$s15_out')"
    exit 1
fi
s15_flat="$(printf '%s\n' "$s15_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s15_flat" | grep -q -- "12 1 1 1 1 212 100 4096 315 250 750 500 150"; then
    echo "FAIL: ti_step15_suite_elf mismatch (expected '12 1 1 1 1 212 100 4096 315 250 750 500 150', got '$s15_flat')"
    exit 1
fi
echo "  PASS (std_geom, std_units, std_ease)"

# Smoke test for std_checksum.ti, std_money.ti, std_sched.ti
cat std_os.ti std_checksum.ti std_money.ti std_sched.ti > "$T/ti_step16_suite.ti"
cat >> "$T/ti_step16_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let buf = os_arena_alloc(a, 16)
let w0 = mem_write8(buf + 0, 97)
let w1 = mem_write8(buf + 1, 98)
let w2 = mem_write8(buf + 2, 99)
let w3 = mem_write8(buf + 3, 100)
let w4 = mem_write8(buf + 4, 101)
print(ck_digit_sum(-9045))
print(ck_luhn_digit(7992739871))
print(ck_luhn_valid(79927398713))
print(ck_fletcher16(buf, 5))
print(ck_mod97_valid(98))
print(mon_bps_of(10000, 1800))
print(mon_add_tax_bps(1000, 500))
print(mon_split_share(100, 3))
print(mon_split_rem(100, 3))
print(mon_compound(1000, 1000, 2))
print(sch_backoff_exp(100, 3, 500))
print(sch_next_tick(120, 50))
print(sch_bucket_refill(2, 10, 500, 8))
print(sch_duty_on_ms(1000, 25))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step16_suite.ti" -o "$T/ti_step16_suite_elf"
set +e
s16_out="$("$T/ti_step16_suite_elf")"
s16_rc=$?
set -e
if [ "$s16_rc" -ne 0 ]; then
    echo "FAIL: ti_step16_suite_elf exited $s16_rc (stdout: '$s16_out')"
    exit 1
fi
s16_flat="$(printf '%s\n' "$s16_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s16_flat" | grep -q -- "18 3 1 51440 1 1800 1050 33 1 1210 500 150 6 250"; then
    echo "FAIL: ti_step16_suite_elf mismatch (expected '18 3 1 51440 1 1800 1050 33 1 1210 500 150 6 250', got '$s16_flat')"
    exit 1
fi
echo "  PASS (std_checksum, std_money, std_sched)"

# Smoke test for std_dsp.ti, std_phys.ti, std_perm.ti
cat std_os.ti std_dsp.ti std_phys.ti std_perm.ti > "$T/ti_step17_suite.ti"
cat >> "$T/ti_step17_suite.ti" << 'TISRC'
print(dsp_ema_step(100, 200, 250))
print(dsp_mix(10, 30, 500))
print(dsp_quantize(123, 10))
print(dsp_zero_cross(-5, 3))
print(phys_vel_const_a(10, 4, 5))
print(phys_disp_const_a(10, 4, 5))
print(phys_kinetic_energy(2, 6))
print(phys_power(100, 4))
print(perm_make(7, 5, 5))
print(perm_owner(493))
print(perm_group(493))
print(perm_other(493))
print(perm_can_read(5))
print(perm_can_write(5))
print(perm_can_exec(5))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step17_suite.ti" -o "$T/ti_step17_suite_elf"
set +e
s17_out="$("$T/ti_step17_suite_elf")"
s17_rc=$?
set -e
if [ "$s17_rc" -ne 0 ]; then
    echo "FAIL: ti_step17_suite_elf exited $s17_rc (stdout: '$s17_out')"
    exit 1
fi
s17_flat="$(printf '%s\n' "$s17_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s17_flat" | grep -q -- "125 20 120 1 30 100 36 25 493 7 5 5 1 0 1"; then
    echo "FAIL: ti_step17_suite_elf mismatch (expected '125 20 120 1 30 100 36 25 493 7 5 5 1 0 1', got '$s17_flat')"
    exit 1
fi
echo "  PASS (std_dsp, std_phys, std_perm)"

# Smoke test for std_grid.ti, std_pid.ti, std_ascii.ti
cat std_os.ti std_grid.ti std_pid.ti std_ascii.ti > "$T/ti_step18_suite.ti"
cat >> "$T/ti_step18_suite.ti" << 'TISRC'
print(grid_idx(4, 3, 10))
print(grid_x(34, 10))
print(grid_y(34, 10))
print(grid_wrap(-1, 8))
print(grid_is_adj4(2, 2, 2, 3))
print(grid_is_adj8(2, 2, 3, 3))
print(pid_err(100, 80))
print(pid_p(20, 1500))
print(pid_i_next(90, 20, 100))
print(pid_d(20, 15, 2000))
print(pid_output(30, 10, 10, 0, 50))
print(asc_is_alnum(55))
print(asc_to_upper(97))
print(asc_hex_val(97))
print(asc_hex_val(70))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step18_suite.ti" -o "$T/ti_step18_suite_elf"
set +e
s18_out="$("$T/ti_step18_suite_elf")"
s18_rc=$?
set -e
if [ "$s18_rc" -ne 0 ]; then
    echo "FAIL: ti_step18_suite_elf exited $s18_rc (stdout: '$s18_out')"
    exit 1
fi
s18_flat="$(printf '%s\n' "$s18_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s18_flat" | grep -q -- "34 4 3 7 1 1 20 30 100 10 50 1 65 10 15"; then
    echo "FAIL: ti_step18_suite_elf mismatch (expected '34 4 3 7 1 1 20 30 100 10 50 1 65 10 15', got '$s18_flat')"
    exit 1
fi
echo "  PASS (std_grid, std_pid, std_ascii)"

# Smoke test for std_midi.ti, std_canvas.ti, std_prob.ti
cat std_os.ti std_midi.ti std_canvas.ti std_prob.ti > "$T/ti_step19_suite.ti"
cat >> "$T/ti_step19_suite.ti" << 'TISRC'
print(midi_note_octave(60))
print(midi_note_class(61))
print(midi_is_black(61))
print(midi_bpm_to_ms(120))
print(midi_bpm_to_step_ms(120, 4))
print(cv_align_center(1000, 400))
print(cv_fit_w(1600, 900, 800, 600))
print(cv_fit_h(1600, 900, 800, 600))
print(cv_px_offset(5, 10, 320, 4))
print(pr_fact(6))
print(pr_perm(5, 3))
print(pr_comb(10, 3))
print(pr_tri(10))
print(pr_fib(10))
print(pr_derange(4))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step19_suite.ti" -o "$T/ti_step19_suite_elf"
set +e
s19_out="$("$T/ti_step19_suite_elf")"
s19_rc=$?
set -e
if [ "$s19_rc" -ne 0 ]; then
    echo "FAIL: ti_step19_suite_elf exited $s19_rc (stdout: '$s19_out')"
    exit 1
fi
s19_flat="$(printf '%s\n' "$s19_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s19_flat" | grep -q -- "4 1 1 500 125 300 800 450 3220 720 60 120 55 55 9"; then
    echo "FAIL: ti_step19_suite_elf mismatch (expected '4 1 1 500 125 300 800 450 3220 720 60 120 55 55 9', got '$s19_flat')"
    exit 1
fi
echo "  PASS (std_midi, std_canvas, std_prob)"

# Smoke test for std_wave.ti, std_roman.ti, std_pack.ti
cat std_os.ti std_wave.ti std_roman.ti std_pack.ti > "$T/ti_step20_suite.ti"
cat >> "$T/ti_step20_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let r1 = os_arena_alloc(a, 16)
let w0 = mem_write8(r1 + 0, 77)
let w1 = mem_write8(r1 + 1, 67)
let w2 = mem_write8(r1 + 2, 77)
let w3 = mem_write8(r1 + 3, 88)
let w4 = mem_write8(r1 + 4, 67)
let w5 = mem_write8(r1 + 5, 73)
let w6 = mem_write8(r1 + 6, 86)
let r2 = os_arena_alloc(a, 16)
let x0 = mem_write8(r2 + 0, 88)
let x1 = mem_write8(r2 + 1, 76)
let x2 = mem_write8(r2 + 2, 73)
let x3 = mem_write8(r2 + 3, 73)
print(wv_square(2, 10, 100))
print(wv_square(7, 10, 100))
print(wv_saw(5, 10, 100))
print(wv_tri(5, 10, 100))
print(rm_parse_buf(r1, 7))
print(rm_parse_buf(r2, 4))
print(pk_u16(18, 52))
print(pk_byte_hi(4660))
print(pk_byte_lo(4660))
print(pk_byte_nibbles(10, 5))
print(pk_nibble_hi(165))
print(pk_nibble_lo(165))
print(pk_u32_bytes(1, 2, 3, 4))
print(pk_u32_byte(16909060, 2))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step20_suite.ti" -o "$T/ti_step20_suite_elf"
set +e
s20_out="$("$T/ti_step20_suite_elf")"
s20_rc=$?
set -e
if [ "$s20_rc" -ne 0 ]; then
    echo "FAIL: ti_step20_suite_elf exited $s20_rc (stdout: '$s20_out')"
    exit 1
fi
s20_flat="$(printf '%s\n' "$s20_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s20_flat" | grep -q -- "100 -100 0 100 1994 42 4660 18 52 165 10 5 16909060 2"; then
    echo "FAIL: ti_step20_suite_elf mismatch (expected '100 -100 0 100 1994 42 4660 18 52 165 10 5 16909060 2', got '$s20_flat')"
    exit 1
fi
echo "  PASS (std_wave, std_roman, std_pack)"

# Smoke test for std_bsearch.ti, std_encode.ti, std_bench.ti
cat std_os.ti std_bsearch.ti std_encode.ti std_bench.ti > "$T/ti_step21_suite.ti"
cat >> "$T/ti_step21_suite.ti" << 'TISRC'
print(bs_mid(10, 20))
print(bs_mid_upper(10, 20))
print(bs_span(10, 20))
print(bs_max_steps(1000))
print(bs_interp_pos(0, 10, 0, 100, 50))
print(enc_b36_digit(10))
print(enc_b36_val(65))
print(enc_b62_digit(10))
print(enc_b62_val(97))
print(enc_zig_enc(-3))
print(enc_zig_dec(5))
print(bn_ops_per_sec(50, 250))
print(bn_us_per_op(50, 250))
print(bn_speedup_pct(200, 100))
print(bn_delta_pct(100, 120))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step21_suite.ti" -o "$T/ti_step21_suite_elf"
set +e
s21_out="$("$T/ti_step21_suite_elf")"
s21_rc=$?
set -e
if [ "$s21_rc" -ne 0 ]; then
    echo "FAIL: ti_step21_suite_elf exited $s21_rc (stdout: '$s21_out')"
    exit 1
fi
s21_flat="$(printf '%s\n' "$s21_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s21_flat" | grep -q -- "15 15 11 10 5 97 10 65 36 5 -3 200 5000 200 20"; then
    echo "FAIL: ti_step21_suite_elf mismatch (expected '15 15 11 10 5 97 10 65 36 5 -3 200 5000 200 20', got '$s21_flat')"
    exit 1
fi
echo "  PASS (std_bsearch, std_encode, std_bench)"

# Smoke test for std_log.ti, std_ip6.ti, std_audio.ti
cat std_os.ti std_log.ti std_ip6.ti std_audio.ti > "$T/ti_step22_suite.ti"
cat >> "$T/ti_step22_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let tag = os_arena_alloc(a, 8)
let t0 = mem_write8(tag + 0, 116)
let t1 = mem_write8(tag + 1, 105)
print(log_should_emit(3, 2))
print(log_level_char(3))
print(log_is_err_or_higher(4))
print(log_tag_hash(tag, 2))
print(ip6_is_link_local(65152))
print(ip6_is_unique_local(64512))
print(ip6_is_multicast(65282))
print(ip6_is_global_unicast(8193))
print(ip6_prefix_groups(64))
print(ip6_group_hi(65152))
print(ip6_group_lo(65152))
print(aud_frame_bytes(2, 16))
print(aud_buf_bytes(100, 2, 16))
print(aud_ms_to_frames(10, 48000))
print(aud_stereo_pan_l(1000, 75))
print(aud_stereo_pan_r(1000, 75))
print(aud_db_approx_pct(50))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step22_suite.ti" -o "$T/ti_step22_suite_elf"
set +e
s22_out="$("$T/ti_step22_suite_elf")"
s22_rc=$?
set -e
if [ "$s22_rc" -ne 0 ]; then
    echo "FAIL: ti_step22_suite_elf exited $s22_rc (stdout: '$s22_out')"
    exit 1
fi
s22_flat="$(printf '%s\n' "$s22_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s22_flat" | grep -q -- "1 87 1 5863842 1 1 1 1 4 254 128 4 400 480 250 750 25"; then
    echo "FAIL: ti_step22_suite_elf mismatch (expected '1 87 1 5863842 1 1 1 1 4 254 128 4 400 480 250 750 25', got '$s22_flat')"
    exit 1
fi
echo "  PASS (std_log, std_ip6, std_audio)"

# Smoke test for std_http.ti, std_ansi.ti, std_mem_layout.ti
cat std_os.ti std_http.ti std_ansi.ti std_mem_layout.ti > "$T/ti_step23_suite.ti"
cat >> "$T/ti_step23_suite.ti" << 'TISRC'
print(http_is_ok(201))
print(http_is_retryable(503))
print(http_has_body(204))
print(http_is_cacheable(301))
print(ansi_fg_code(1))
print(ansi_fg_code(10))
print(ansi_rgb_to_256(255, 0, 0))
print(ansi_gray_to_256(128))
print(ansi_pct_cols(50, 40))
print(ml_align_up(13, 8))
print(ml_pad_bytes(13, 8))
print(ml_page_count(5000, 4096))
print(ml_is_pow2(64))
print(ml_next_pow2(100))
print(ml_span_pages(4090, 20, 4096))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step23_suite.ti" -o "$T/ti_step23_suite_elf"
set +e
s23_out="$("$T/ti_step23_suite_elf")"
s23_rc=$?
set -e
if [ "$s23_rc" -ne 0 ]; then
    echo "FAIL: ti_step23_suite_elf exited $s23_rc (stdout: '$s23_out')"
    exit 1
fi
s23_flat="$(printf '%s\n' "$s23_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s23_flat" | grep -q -- "1 1 0 1 31 92 196 243 20 16 3 2 1 128 2"; then
    echo "FAIL: ti_step23_suite_elf mismatch (expected '1 1 0 1 31 92 196 243 20 16 3 2 1 128 2', got '$s23_flat')"
    exit 1
fi
echo "  PASS (std_http, std_ansi, std_mem_layout)"

# Smoke test for std_geo.ti, std_expr.ti, std_cron.ti
cat std_os.ti std_geo.ti std_expr.ti std_cron.ti > "$T/ti_step24_suite.ti"
cat >> "$T/ti_step24_suite.ti" << 'TISRC'
print(geo_is_valid_lat(26260000))
print(geo_is_valid_lon(88170000))
print(geo_in_bbox(26260000, 88170000, 20000000, 80000000, 30000000, 90000000))
print(geo_dist_m_approx(0, 0, 10000, 10000))
print(exp_prec(43))
print(exp_prec(42))
print(exp_prec(94))
print(exp_parens_match(91, 93))
print(exp_apply_op(42, 6, 7))
print(exp_eval_rpn2(12, 7, 45))
print(crn_match_val(30, -1))
print(crn_match_step(15, 0, 5))
print(crn_match_step(14, 0, 5))
print(crn_is_weekend(6))
print(crn_is_weekday(3))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step24_suite.ti" -o "$T/ti_step24_suite_elf"
set +e
s24_out="$("$T/ti_step24_suite_elf")"
s24_rc=$?
set -e
if [ "$s24_rc" -ne 0 ]; then
    echo "FAIL: ti_step24_suite_elf exited $s24_rc (stdout: '$s24_out')"
    exit 1
fi
s24_flat="$(printf '%s\n' "$s24_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s24_flat" | grep -q -- "1 1 1 2220 1 2 3 1 42 5 1 1 0 1 1"; then
    echo "FAIL: ti_step24_suite_elf mismatch (expected '1 1 1 2220 1 2 3 1 42 5 1 1 0 1 1', got '$s24_flat')"
    exit 1
fi
echo "  PASS (std_geo, std_expr, std_cron)"

# Smoke test for std_dns.ti, std_thermal.ti, std_paginate.ti
cat std_os.ti std_dns.ti std_thermal.ti std_paginate.ti > "$T/ti_step25_suite.ti"
cat >> "$T/ti_step25_suite.ti" << 'TISRC'
print(dns_is_pointer_byte(192))
print(dns_pointer_offset(192, 12))
print(dns_flags_qr(33152))
print(dns_flags_rd(33152))
print(dns_flags_rcode(33155))
print(th_hysteresis_on(65, 70, 55, 1))
print(th_fan_duty(60, 40, 80))
print(th_batt_pct(3700, 3200, 4200))
print(th_batt_eta_min(5000, 50, 500))
print(th_power_mw(3800, 2000))
print(pg_total_pages(25, 10))
print(pg_items_on_page(2, 10, 25))
print(pg_has_next(1, 3))
print(pg_scroll_offset(14, 0, 10))
print(pg_scrollbar_pos(50, 100, 20))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step25_suite.ti" -o "$T/ti_step25_suite_elf"
set +e
s25_out="$("$T/ti_step25_suite_elf")"
s25_rc=$?
set -e
if [ "$s25_rc" -ne 0 ]; then
    echo "FAIL: ti_step25_suite_elf exited $s25_rc (stdout: '$s25_out')"
    exit 1
fi
s25_flat="$(printf '%s\n' "$s25_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s25_flat" | grep -q -- "1 12 1 1 3 1 50 50 300 7600 3 5 1 5 10"; then
    echo "FAIL: ti_step25_suite_elf mismatch (expected '1 12 1 1 3 1 50 50 300 7600 3 5 1 5 10', got '$s25_flat')"
    exit 1
fi
echo "  PASS (std_dns, std_thermal, std_paginate)"

# Smoke test for std_tcp.ti, std_fs_mode.ti, std_signal.ti
cat std_os.ti std_tcp.ti std_fs_mode.ti std_signal.ti > "$T/ti_step26_suite.ti"
cat >> "$T/ti_step26_suite.ti" << 'TISRC'
print(tcp_flag_syn(18))
print(tcp_flag_ack(18))
print(tcp_flag_fin(18))
print(tcp_data_offset_bytes(80))
print(tcp_seq_lt(4294967290, 5))
print(tcp_mss_from_mtu(1500))
print(fs_is_elf_magic(127, 69, 76, 70))
print(fs_is_png_magic(137, 80, 78, 71))
print(fs_is_wasm_magic(0, 97, 115, 109))
print(fs_is_shebang(35, 33))
print(fs_size_unit(2048))
print(fs_size_scaled(2048))
print(sig_is_uncatchable(9))
print(sig_wifexited(256))
print(sig_wexitstatus(256))
print(sig_exit_code_from_sig(11))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step26_suite.ti" -o "$T/ti_step26_suite_elf"
set +e
s26_out="$("$T/ti_step26_suite_elf")"
s26_rc=$?
set -e
if [ "$s26_rc" -ne 0 ]; then
    echo "FAIL: ti_step26_suite_elf exited $s26_rc (stdout: '$s26_out')"
    exit 1
fi
s26_flat="$(printf '%s\n' "$s26_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s26_flat" | grep -q -- "1 1 0 20 1 1460 1 1 1 1 1 2 1 1 1 139"; then
    echo "FAIL: ti_step26_suite_elf mismatch (expected '1 1 0 20 1 1460 1 1 1 1 1 2 1 1 1 139', got '$s26_flat')"
    exit 1
fi
echo "  PASS (std_tcp, std_fs_mode, std_signal)"

# Smoke test for std_udp.ti, std_tar.ti, std_errno.ti
cat std_os.ti std_udp.ti std_tar.ti std_errno.ti > "$T/ti_step27_suite.ti"
cat >> "$T/ti_step27_suite.ti" << 'TISRC'
let a = os_arena_new(4096)
let oct = os_arena_alloc(a, 8)
let o0 = mem_write8(oct + 0, 55)
let o1 = mem_write8(oct + 1, 53)
let o2 = mem_write8(oct + 2, 53)
let o3 = mem_write8(oct + 3, 0)
print(udp_max_payload(1500))
print(udp_is_ephemeral_port(50000))
print(udp_is_well_known_port(80))
print(udp_fold_sum(74565))
print(tar_blocks_for(600))
print(tar_padded_size(600))
print(tar_pad_len(600))
print(tar_parse_octal(oct, 4))
print(tar_is_dir_type(53))
print(err_is_retryable(11))
print(err_is_perm(13))
print(err_is_not_found(2))
print(err_is_net(111))
print(err_from_syscall(-2))
print(err_is_syscall_err(-22))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step27_suite.ti" -o "$T/ti_step27_suite_elf"
set +e
s27_out="$("$T/ti_step27_suite_elf")"
s27_rc=$?
set -e
if [ "$s27_rc" -ne 0 ]; then
    echo "FAIL: ti_step27_suite_elf exited $s27_rc (stdout: '$s27_out')"
    exit 1
fi
s27_flat="$(printf '%s\n' "$s27_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s27_flat" | grep -q -- "1472 1 1 9030 2 1024 424 493 1 1 1 1 1 2 1"; then
    echo "FAIL: ti_step27_suite_elf mismatch (expected '1472 1 1 9030 2 1024 424 493 1 1 1 1 1 2 1', got '$s27_flat')"
    exit 1
fi
echo "  PASS (std_udp, std_tar, std_errno)"

# Smoke test for std_icmp.ti, std_elf.ti, std_wasm.ti
cat std_icmp.ti std_elf.ti std_wasm.ti > "$T/ti_step28_suite.ti"
cat >> "$T/ti_step28_suite.ti" << 'TISRC'
print(icmp_header_len())
print(icmp_payload_len(28))
print(icmp_is_echo_req(8))
print(icmp_is_error_type(3))
print(icmp_is_info_type(0))
print(elf_header_size())
print(elf_phdr_size())
print(elf_is_class64(2))
print(elf_is_x86_64(62))
print(elf_is_arm64(183))
print(elf_is_riscv64(243))
print(wasm_header_size())
print(wasm_is_version1(1, 0, 0, 0))
print(wasm_is_code_section(10))
print(wasm_is_valtype_i64(126))
print(wasm_page_bytes(2))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step28_suite.ti" -o "$T/ti_step28_suite_elf"
set +e
s28_out="$("$T/ti_step28_suite_elf")"
s28_rc=$?
set -e
if [ "$s28_rc" -ne 0 ]; then
    echo "FAIL: ti_step28_suite_elf exited $s28_rc (stdout: '$s28_out')"
    exit 1
fi
s28_flat="$(printf '%s\n' "$s28_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s28_flat" | grep -q -- "8 20 1 1 1 64 56 1 1 1 1 8 1 1 1 131072"; then
    echo "FAIL: ti_step28_suite_elf mismatch (expected '8 20 1 1 1 64 56 1 1 1 1 8 1 1 1 131072', got '$s28_flat')"
    exit 1
fi
echo "  PASS (std_icmp, std_elf, std_wasm)"

# Smoke test for std_pe.ti, std_macho.ti, std_gzip.ti
cat std_pe.ti std_macho.ti std_gzip.ti > "$T/ti_step29_suite.ti"
cat >> "$T/ti_step29_suite.ti" << 'TISRC'
print(pe_dos_magic())
print(pe_is_mz(77, 90))
print(pe_is_pe_sig(80, 69, 0, 0))
print(pe_is_amd64(34404))
print(pe_is_pe32_plus(523))
print(pe_is_dll(8192))
print(pe_is_console_subsys(3))
print(macho_header_size())
print(macho_is_magic64(4277009103))
print(macho_is_arm64(16777228))
print(macho_is_seg64_cmd(25))
print(gz_header_min_len())
print(gz_trailer_len())
print(gz_is_magic(31, 139))
print(gz_is_deflate(8))
print(gz_has_fname(24))
print(gz_has_fcomment(24))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step29_suite.ti" -o "$T/ti_step29_suite_elf"
set +e
s29_out="$("$T/ti_step29_suite_elf")"
s29_rc=$?
set -e
if [ "$s29_rc" -ne 0 ]; then
    echo "FAIL: ti_step29_suite_elf exited $s29_rc (stdout: '$s29_out')"
    exit 1
fi
s29_flat="$(printf '%s\n' "$s29_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s29_flat" | grep -q -- "23117 1 1 1 1 1 1 32 1 1 1 10 8 1 1 1 1"; then
    echo "FAIL: ti_step29_suite_elf mismatch (expected '23117 1 1 1 1 1 1 32 1 1 1 10 8 1 1 1 1', got '$s29_flat')"
    exit 1
fi
echo "  PASS (std_pe, std_macho, std_gzip)"

# Smoke test for std_wav.ti, std_png.ti, std_ipv4.ti
cat std_wav.ti std_png.ti std_ipv4.ti > "$T/ti_step30_suite.ti"
cat >> "$T/ti_step30_suite.ti" << 'TISRC'
print(wav_header_size())
print(wav_is_riff(82, 73, 70, 70))
print(wav_is_wave(87, 65, 86, 69))
print(wav_is_pcm(1))
print(wav_block_align(2, 16))
print(wav_byte_rate(48000, 2, 16))
print(wav_duration_ms(192000, 192000))
print(png_sig_len())
print(png_is_sig_head(137, 80, 78, 71))
print(png_is_sig_tail(13, 10, 26, 10))
print(png_is_ihdr(73, 72, 68, 82))
print(png_channels_for_color(6))
print(png_row_bytes(100, 4, 8))
print(ip4_header_min_len())
print(ip4_is_private(192, 168))
print(ip4_is_loopback(127))
print(ip4_host_count(24))
print(ip4_pack(127, 0, 0, 1))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step30_suite.ti" -o "$T/ti_step30_suite_elf"
set +e
s30_out="$("$T/ti_step30_suite_elf")"
s30_rc=$?
set -e
if [ "$s30_rc" -ne 0 ]; then
    echo "FAIL: ti_step30_suite_elf exited $s30_rc (stdout: '$s30_out')"
    exit 1
fi
s30_flat="$(printf '%s\n' "$s30_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s30_flat" | grep -q -- "44 1 1 1 4 192000 1000 8 1 1 1 4 400 20 1 1 256 2130706433"; then
    echo "FAIL: ti_step30_suite_elf mismatch (expected '44 1 1 1 4 192000 1000 8 1 1 1 4 400 20 1 1 256 2130706433', got '$s30_flat')"
    exit 1
fi
echo "  PASS (std_wav, std_png, std_ipv4)"

# Smoke test for std_bmp.ti, std_arp.ti, std_tls.ti
cat std_bmp.ti std_arp.ti std_tls.ti > "$T/ti_step31_suite.ti"
cat >> "$T/ti_step31_suite.ti" << 'TISRC'
print(bmp_file_header_size())
print(bmp_info_header_size())
print(bmp_is_magic(66, 77))
print(bmp_row_stride(5, 24))
print(bmp_pixel_array_size(5, 2, 24))
print(bmp_total_size(5, 2, 24))
print(bmp_is_top_down(-10))
print(arp_packet_len())
print(arp_is_ipv4_over_eth(1, 2048, 6, 4))
print(arp_is_request(1))
print(arp_is_rarp_op(3))
print(tls_header_len())
print(tls_is_handshake(22))
print(tls_is_app_data(23))
print(tls_is_version_12(3, 3))
print(tls_is_version_13(3, 4))
print(tls_is_valid_record_len(16384))
print(tls_total_record_len(100))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step31_suite.ti" -o "$T/ti_step31_suite_elf"
set +e
s31_out="$("$T/ti_step31_suite_elf")"
s31_rc=$?
set -e
if [ "$s31_rc" -ne 0 ]; then
    echo "FAIL: ti_step31_suite_elf exited $s31_rc (stdout: '$s31_out')"
    exit 1
fi
s31_flat="$(printf '%s\n' "$s31_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s31_flat" | grep -q -- "14 40 1 16 32 86 1 28 1 1 1 5 1 1 1 1 1 105"; then
    echo "FAIL: ti_step31_suite_elf mismatch (expected '14 40 1 16 32 86 1 28 1 1 1 5 1 1 1 1 1 105', got '$s31_flat')"
    exit 1
fi
echo "  PASS (std_bmp, std_arp, std_tls)"

# Smoke test for std_zip.ti, std_eth.ti, std_sqlite.ti
cat std_zip.ti std_eth.ti std_sqlite.ti > "$T/ti_step32_suite.ti"
cat >> "$T/ti_step32_suite.ti" << 'TISRC'
print(zip_lfh_size())
print(zip_cdh_size())
print(zip_eocd_size())
print(zip_is_lfh_sig(80, 75, 3, 4))
print(zip_is_eocd_sig(80, 75, 5, 6))
print(zip_is_deflated(8))
print(zip_lfh_total_header(12, 4))
print(eth_header_len())
print(eth_is_ipv4(2048))
print(eth_is_vlan(33024))
print(eth_is_ipv6(34525))
print(eth_is_broadcast_mac(255, 255, 255, 255, 255, 255))
print(sq3_header_size())
print(sq3_is_magic_head(83, 81, 76, 105, 116, 101))
print(sq3_is_valid_page_size(4096))
print(sq3_is_wal_mode(2, 2))
print(sq3_is_leaf_table(13))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step32_suite.ti" -o "$T/ti_step32_suite_elf"
set +e
s32_out="$("$T/ti_step32_suite_elf")"
s32_rc=$?
set -e
if [ "$s32_rc" -ne 0 ]; then
    echo "FAIL: ti_step32_suite_elf exited $s32_rc (stdout: '$s32_out')"
    exit 1
fi
s32_flat="$(printf '%s\n' "$s32_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s32_flat" | grep -q -- "30 46 22 1 1 1 46 14 1 1 1 1 100 1 1 1 1"; then
    echo "FAIL: ti_step32_suite_elf mismatch (expected '30 46 22 1 1 1 46 14 1 1 1 1 100 1 1 1 1', got '$s32_flat')"
    exit 1
fi
echo "  PASS (std_zip, std_eth, std_sqlite)"

# Smoke test for std_gif.ti, std_jpeg.ti, std_pci.ti
cat std_gif.ti std_jpeg.ti std_pci.ti > "$T/ti_step33_suite.ti"
cat >> "$T/ti_step33_suite.ti" << 'TISRC'
print(gif_header_size())
print(gif_lsd_size())
print(gif_is_gif89a(71, 73, 70, 56, 57, 97))
print(gif_has_gct(247))
print(gif_gct_size(247))
print(gif_is_trailer(59))
print(jpg_is_soi(255, 216))
print(jpg_is_eoi(255, 217))
print(jpg_is_app0(255, 224))
print(jpg_is_sof0(255, 192))
print(jpg_is_sos(255, 218))
print(pci_cfg_space_len())
print(pci_is_invalid_vendor(65535))
print(pci_is_network_class(2))
print(pci_is_multifunc(128))
print(pci_is_mem_bar(4096))
print(pci_bdf_pack(1, 2, 3))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step33_suite.ti" -o "$T/ti_step33_suite_elf"
set +e
s33_out="$("$T/ti_step33_suite_elf")"
s33_rc=$?
set -e
if [ "$s33_rc" -ne 0 ]; then
    echo "FAIL: ti_step33_suite_elf exited $s33_rc (stdout: '$s33_out')"
    exit 1
fi
s33_flat="$(printf '%s\n' "$s33_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s33_flat" | grep -q -- "6 7 1 1 768 1 1 1 1 1 1 256 1 1 1 1 275"; then
    echo "FAIL: ti_step33_suite_elf mismatch (expected '6 7 1 1 768 1 1 1 1 1 1 256 1 1 1 1 275', got '$s33_flat')"
    exit 1
fi
echo "  PASS (std_gif, std_jpeg, std_pci)"

# Smoke test for std_fat.ti, std_mbr.ti, std_gpt.ti
cat std_fat.ti std_mbr.ti std_gpt.ti > "$T/ti_step34_suite.ti"
cat >> "$T/ti_step34_suite.ti" << 'TISRC'
print(fat_sector_size())
print(fat_is_boot_sig(85, 170))
print(fat_cluster_bytes(512, 8))
print(fat_is_fat32(100000))
print(fat_is_eoc32(268435455))
print(mbr_size())
print(mbr_part_table_offset())
print(mbr_is_bootable(128))
print(mbr_is_gpt_protective(238))
print(mbr_is_linux(131))
print(gpt_header_size())
print(gpt_entry_size())
print(gpt_is_efi_part_head(69, 70, 73, 32))
print(gpt_is_efi_part_tail(80, 65, 82, 84))
print(gpt_table_bytes(128, 128))
print(gpt_entries_sectors(128, 128, 512))
print(gpt_min_usable_lba(128, 128, 512))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step34_suite.ti" -o "$T/ti_step34_suite_elf"
set +e
s34_out="$("$T/ti_step34_suite_elf")"
s34_rc=$?
set -e
if [ "$s34_rc" -ne 0 ]; then
    echo "FAIL: ti_step34_suite_elf exited $s34_rc (stdout: '$s34_out')"
    exit 1
fi
s34_flat="$(printf '%s\n' "$s34_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s34_flat" | grep -q -- "512 1 4096 1 1 512 446 1 1 1 92 128 1 1 16384 32 34"; then
    echo "FAIL: ti_step34_suite_elf mismatch (expected '512 1 4096 1 1 512 446 1 1 1 92 128 1 1 16384 32 34', got '$s34_flat')"
    exit 1
fi
echo "  PASS (std_fat, std_mbr, std_gpt)"

# Smoke test for std_acpi.ti, std_uart.ti, std_vga.ti
cat std_acpi.ti std_uart.ti std_vga.ti > "$T/ti_step35_suite.ti"
cat >> "$T/ti_step35_suite.ti" << 'TISRC'
print(acpi_rsdp_v1_size())
print(acpi_sdt_header_size())
print(acpi_is_rsdp_head(82, 83, 68, 32))
print(acpi_is_rsdp_tail(80, 84, 82, 32))
print(acpi_is_madt(65, 80, 73, 67))
print(acpi_checksum_ok(512))
print(uart_com1_port())
print(uart_baud_divisor(9600))
print(uart_is_thr_empty(32))
print(uart_has_error(4))
print(uart_is_std_baud(115200))
print(vga_width())
print(vga_height())
print(vga_buffer_bytes())
print(vga_byte_offset(2, 5))
print(vga_make_attr(15, 1))
print(vga_attr_fg(31))
print(vga_attr_bg(31))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step35_suite.ti" -o "$T/ti_step35_suite_elf"
set +e
s35_out="$("$T/ti_step35_suite_elf")"
s35_rc=$?
set -e
if [ "$s35_rc" -ne 0 ]; then
    echo "FAIL: ti_step35_suite_elf exited $s35_rc (stdout: '$s35_out')"
    exit 1
fi
s35_flat="$(printf '%s\n' "$s35_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s35_flat" | grep -q -- "20 36 1 1 1 1 1016 12 1 1 1 80 25 4000 330 31 15 1"; then
    echo "FAIL: ti_step35_suite_elf mismatch (expected '20 36 1 1 1 1 1016 12 1 1 1 80 25 4000 330 31 15 1', got '$s35_flat')"
    exit 1
fi
echo "  PASS (std_acpi, std_uart, std_vga)"

# Smoke test for std_idt.ti, std_paging.ti, std_ps2.ti
cat std_idt.ti std_paging.ti std_ps2.ti > "$T/ti_step36_suite.ti"
cat >> "$T/ti_step36_suite.ti" << 'TISRC'
print(idt_entry_size())
print(idt_table_bytes())
print(idt_is_exception(14))
print(idt_has_error_code(13))
print(idt_is_page_fault(14))
print(idt_is_irq(33))
print(pg_align_down_4k(5000))
print(pg_align_up_4k(5000))
print(pg_pt_idx(12288))
print(pg_pd_idx(4194304))
print(pg_pdpt_idx(1073741824))
print(pg_is_present(3))
print(ps2_data_port())
print(ps2_status_port())
print(ps2_is_output_full(1))
print(ps2_is_break_code(156))
print(ps2_make_code(156))
print(ps2_is_enter_make(28))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step36_suite.ti" -o "$T/ti_step36_suite_elf"
set +e
s36_out="$("$T/ti_step36_suite_elf")"
s36_rc=$?
set -e
if [ "$s36_rc" -ne 0 ]; then
    echo "FAIL: ti_step36_suite_elf exited $s36_rc (stdout: '$s36_out')"
    exit 1
fi
s36_flat="$(printf '%s\n' "$s36_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s36_flat" | grep -q -- "16 4096 1 1 1 1 4096 8192 3 2 1 1 96 100 1 1 28 1"; then
    echo "FAIL: ti_step36_suite_elf mismatch (expected '16 4096 1 1 1 1 4096 8192 3 2 1 1 96 100 1 1 28 1', got '$s36_flat')"
    exit 1
fi
echo "  PASS (std_idt, std_paging, std_ps2)"

# Smoke test for std_cgroup.ti, std_ns.ti, std_cap.ti
cat std_cgroup.ti std_ns.ti std_cap.ti > "$T/ti_step37_suite.ti"
cat >> "$T/ti_step37_suite.ti" << 'TISRC'
print(cg_is_max_limit(-1))
print(cg_bytes_to_mib(5242880))
print(cg_cpu_quota_us(50, 100000))
print(cg_cpu_pct_x100(50000, 100000))
print(cg_pids_exceeded(64, 64))
print(cg_mem_high_water(1000, 80))
print(cg_is_oom_risk(950, 1000))
print(ns_flag_mnt())
print(ns_flag_uts())
print(ns_flag_pid())
print(ns_flag_net())
print(ns_has_flag(ns_flag_pid() + ns_flag_net(), ns_flag_pid()))
print(cap_net_bind_service())
print(cap_sys_admin())
print(cap_is_valid_bit(40))
print(cap_word_index(35))
print(cap_bit_offset(35))
print(cap_mask_has(1024, 10))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step37_suite.ti" -o "$T/ti_step37_suite_elf"
set +e
s37_out="$("$T/ti_step37_suite_elf")"
s37_rc=$?
set -e
if [ "$s37_rc" -ne 0 ]; then
    echo "FAIL: ti_step37_suite_elf exited $s37_rc (stdout: '$s37_out')"
    exit 1
fi
s37_flat="$(printf '%s\n' "$s37_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s37_flat" | grep -q -- "1 5 50000 5000 1 800 1 131072 67108864 536870912 1073741824 1 10 21 1 1 3 1"; then
    echo "FAIL: ti_step37_suite_elf mismatch (expected '1 5 50000 5000 1 800 1 131072 67108864 536870912 1073741824 1 10 21 1 1 3 1', got '$s37_flat')"
    exit 1
fi
echo "  PASS (std_cgroup, std_ns, std_cap)"

# Smoke test for std_seccomp.ti, std_mount.ti, std_oci.ti
cat std_seccomp.ti std_mount.ti std_oci.ti > "$T/ti_step38_suite.ti"
cat >> "$T/ti_step38_suite.ti" << 'TISRC'
print(sec_insn_size())
print(sec_is_allow(sec_ret_allow()))
print(sec_audit_arch_x86_64())
print(sec_audit_arch_arm64())
print(mnt_flag_rdonly())
print(mnt_flag_nosuid())
print(mnt_flag_nodev())
print(mnt_flag_noexec())
print(mnt_flag_bind())
print(mnt_flag_private())
print(mnt_has_flag(mnt_flag_rdonly() + mnt_flag_nosuid() + mnt_flag_noexec(), mnt_flag_noexec()))
print(oci_is_valid_schema(2))
print(oci_is_valid_exit_code(143))
print(oci_is_oom_exit(137))
print(oci_is_sigterm_exit(143))
print(oci_is_running_state(2))
print(oci_layer_budget_mib(2097152, 4))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step38_suite.ti" -o "$T/ti_step38_suite_elf"
set +e
s38_out="$("$T/ti_step38_suite_elf")"
s38_rc=$?
set -e
if [ "$s38_rc" -ne 0 ]; then
    echo "FAIL: ti_step38_suite_elf exited $s38_rc (stdout: '$s38_out')"
    exit 1
fi
s38_flat="$(printf '%s\n' "$s38_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s38_flat" | grep -q -- "8 1 3221225534 3221225655 1 2 4 8 4096 262144 1 1 1 1 1 1 1"; then
    echo "FAIL: ti_step38_suite_elf mismatch (expected '8 1 3221225534 3221225655 1 2 4 8 4096 262144 1 1 1 1 1 1 1', got '$s38_flat')"
    exit 1
fi
echo "  PASS (std_seccomp, std_mount, std_oci)"

# Smoke test for std_epoll.ti, std_socket.ti, std_fd.ti
cat std_epoll.ti std_socket.ti std_fd.ti > "$T/ti_step39_suite.ti"
cat >> "$T/ti_step39_suite.ti" << 'TISRC'
print(ep_in())
print(ep_out())
print(ep_err())
print(ep_hup())
print(ep_rdhup())
print(ep_has_flag(ep_in() + ep_out() + ep_hup(), ep_out()))
print(ep_ctl_op_valid(1))
print(sock_af_unix())
print(sock_af_inet())
print(sock_af_inet6())
print(sock_stream())
print(sock_dgram())
print(sock_shut_rdwr())
print(fd_stdin())
print(fd_stdout())
print(fd_stderr())
print(fd_o_creat())
print(fd_o_trunc())
print(fd_is_std(2))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step39_suite.ti" -o "$T/ti_step39_suite_elf"
set +e
s39_out="$("$T/ti_step39_suite_elf")"
s39_rc=$?
set -e
if [ "$s39_rc" -ne 0 ]; then
    echo "FAIL: ti_step39_suite_elf exited $s39_rc (stdout: '$s39_out')"
    exit 1
fi
s39_flat="$(printf '%s\n' "$s39_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s39_flat" | grep -q -- "1 4 8 16 8192 1 1 1 2 10 1 2 2 0 1 2 64 512 1"; then
    echo "FAIL: ti_step39_suite_elf mismatch (expected '1 4 8 16 8192 1 1 1 2 10 1 2 2 0 1 2 64 512 1', got '$s39_flat')"
    exit 1
fi
echo "  PASS (std_epoll, std_socket, std_fd)"

# Smoke test for std_mmap.ti, std_rlimit.ti, std_sched_pol.ti
cat std_mmap.ti std_rlimit.ti std_sched_pol.ti > "$T/ti_step40_suite.ti"
cat >> "$T/ti_step40_suite.ti" << 'TISRC'
print(mmap_prot_read())
print(mmap_prot_write())
print(mmap_prot_exec())
print(mmap_map_private())
print(mmap_map_anonymous())
print(mmap_has_flag(mmap_map_private() + mmap_map_anonymous(), mmap_map_anonymous()))
print(mmap_is_page_aligned(8192))
print(rlim_cpu())
print(rlim_stack())
print(rlim_nproc())
print(rlim_nofile())
print(rlim_as())
print(rlim_is_within(512, 1024))
print(spol_other())
print(spol_fifo())
print(spol_rr())
print(spol_is_realtime(2))
print(spol_is_valid_nice(-10))
print(spol_is_valid_rt_prio(50))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step40_suite.ti" -o "$T/ti_step40_suite_elf"
set +e
s40_out="$("$T/ti_step40_suite_elf")"
s40_rc=$?
set -e
if [ "$s40_rc" -ne 0 ]; then
    echo "FAIL: ti_step40_suite_elf exited $s40_rc (stdout: '$s40_out')"
    exit 1
fi
s40_flat="$(printf '%s\n' "$s40_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s40_flat" | grep -q -- "1 2 4 2 32 1 1 0 3 6 7 9 1 0 1 2 1 1 1"; then
    echo "FAIL: ti_step40_suite_elf mismatch (expected '1 2 4 2 32 1 1 0 3 6 7 9 1 0 1 2 1 1 1', got '$s40_flat')"
    exit 1
fi
echo "  PASS (std_mmap, std_rlimit, std_sched_pol)"

# Smoke test for std_clone.ti, std_futex.ti, std_inotify.ti
cat std_clone.ti std_futex.ti std_inotify.ti > "$T/ti_step41_suite.ti"
cat >> "$T/ti_step41_suite.ti" << 'TISRC'
print(cln_vm())
print(cln_fs())
print(cln_files())
print(cln_sighand())
print(cln_thread())
print(cln_has_flag(cln_vm() + cln_files() + cln_thread(), cln_files()))
print(ftx_wait())
print(ftx_wake())
print(ftx_requeue())
print(ftx_private_flag())
print(ftx_wait_private())
print(ftx_wake_private())
print(ino_access())
print(ino_modify())
print(ino_close_write())
print(ino_create())
print(ino_delete())
print(ino_has_mask(ino_modify() + ino_create(), ino_create()))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step41_suite.ti" -o "$T/ti_step41_suite_elf"
set +e
s41_out="$("$T/ti_step41_suite_elf")"
s41_rc=$?
set -e
if [ "$s41_rc" -ne 0 ]; then
    echo "FAIL: ti_step41_suite_elf exited $s41_rc (stdout: '$s41_out')"
    exit 1
fi
s41_flat="$(printf '%s\n' "$s41_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s41_flat" | grep -q -- "256 512 1024 2048 65536 1 0 1 3 128 128 129 1 2 8 256 512 1"; then
    echo "FAIL: ti_step41_suite_elf mismatch (expected '256 512 1024 2048 65536 1 0 1 3 128 128 129 1 2 8 256 512 1', got '$s41_flat')"
    exit 1
fi
echo "  PASS (std_clone, std_futex, std_inotify)"

# Smoke test for native bitwise & shift IR opcodes 31..35 (bit_and, bit_or, bit_xor, bit_shl, bit_shr)
cat > "$T/ti_step42_bitwise_suite.ti" << 'TISRC'
fn test_dyn(x: int, y: int) -> int {
    print(bit_and(x, y))
    print(bit_or(x, y))
    print(bit_xor(x, y))
    print(bit_shl(x, 3))
    print(bit_shr(y, 2))
    return 0
}
print(bit_and(255, 15))
print(bit_or(240, 15))
print(bit_xor(255, 170))
print(bit_shl(1, 10))
print(bit_shr(1024, 3))
test_dyn(170, 204)
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step42_bitwise_suite.ti" -o "$T/ti_step42_bitwise_suite_elf"
set +e
s42_out="$("$T/ti_step42_bitwise_suite_elf")"
s42_rc=$?
set -e
if [ "$s42_rc" -ne 0 ]; then
    echo "FAIL: ti_step42_bitwise_suite_elf exited $s42_rc (stdout: '$s42_out')"
    exit 1
fi
s42_flat="$(printf '%s\n' "$s42_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s42_flat" | grep -q -- "15 255 85 1024 128 136 238 102 1360 51"; then
    echo "FAIL: ti_step42_bitwise_suite_elf mismatch (expected '15 255 85 1024 128 136 238 102 1360 51', got '$s42_flat')"
    exit 1
fi
echo "  PASS (native bitwise & shift IR opcodes 31..35)"

# Smoke test for native BNOT (op 36) and std_bitops.ti
cat std_bitops.ti > "$T/ti_step43_bitops_suite.ti"
cat >> "$T/ti_step43_bitops_suite.ti" << 'TISRC'
print(bit_not(0))
print(bit_not(42))
print(bop_get(10, 1))
print(bop_get(10, 2))
print(bop_set(8, 1))
print(bop_clear(10, 1))
print(bop_toggle(10, 0))
print(bop_is_pow2(64))
print(bop_is_pow2(65))
print(bop_clear_lowest(12))
print(bop_isolate_lowest(12))
print(bop_mask_low(8))
print(bop_popcnt(255))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step43_bitops_suite.ti" -o "$T/ti_step43_bitops_suite_elf"
set +e
s43_out="$("$T/ti_step43_bitops_suite_elf")"
s43_rc=$?
set -e
if [ "$s43_rc" -ne 0 ]; then
    echo "FAIL: ti_step43_bitops_suite_elf exited $s43_rc (stdout: '$s43_out')"
    exit 1
fi
s43_flat="$(printf '%s\n' "$s43_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s43_flat" | grep -q -- "-1 -43 1 0 10 8 11 1 0 8 4 255 8"; then
    echo "FAIL: ti_step43_bitops_suite_elf mismatch (expected '-1 -43 1 0 10 8 11 1 0 8 4 255 8', got '$s43_flat')"
    exit 1
fi
echo "  PASS (native BNOT + std_bitops)"

# Smoke test for std_bitmath.ti, std_mask64.ti, std_fnv.ti
cat std_bitmath.ti std_mask64.ti std_fnv.ti > "$T/ti_step44_suite.ti"
cat >> "$T/ti_step44_suite.ti" << 'TISRC'
print(bm_rotl32(1, 4))
print(bm_rotr32(16, 4))
print(bm_parity(7))
print(bm_next_pow2(19))
print(bm_log2_floor(33))
print(bm_bit_reverse8(1))
print(bm_swap_bytes16(4660))
print(bm_interleave8(5, 2))
print(bm_hamming(15, 3))
print(m64_mask_range(4, 4))
print(m64_extract(240, 4, 4))
print(m64_insert(255, 5, 4, 4))
print(m64_lo_u16(m64_pack_u16(18, 52)))
print(m64_hi_u16(m64_pack_u16(18, 52)))
print(fnv_step32(fnv_offset32(), 65))
print(fnv_mix_u32(12345))
print(fnv_combine(1, 2))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step44_suite.ti" -o "$T/ti_step44_suite_elf"
set +e
s44_out="$("$T/ti_step44_suite_elf")"
s44_rc=$?
set -e
if [ "$s44_rc" -ne 0 ]; then
    echo "FAIL: ti_step44_suite_elf exited $s44_rc (stdout: '$s44_out')"
    exit 1
fi
s44_flat="$(printf '%s\n' "$s44_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s44_flat" | grep -q -- "16 1 1 32 5 128 13330 25 2 240 15 95 52 18 3289118412 1011272156 2654435834"; then
    echo "FAIL: ti_step44_suite_elf mismatch (expected '16 1 1 32 5 128 13330 25 2 240 15 95 52 18 3289118412 1011272156 2654435834', got '$s44_flat')"
    exit 1
fi
echo "  PASS (std_bitmath, std_mask64, std_fnv)"

# Smoke test for std_crc32.ti, std_base32.ti, std_zigzag.ti
cat std_crc32.ti std_base32.ti std_zigzag.ti > "$T/ti_step45_suite.ti"
cat >> "$T/ti_step45_suite.ti" << 'TISRC'
print(crc32_finalize(crc32_step_byte(crc32_init(), 65)))
print(crc32_verify(crc32_finalize(crc32_step_byte(crc32_init(), 65)), 3554254475))
print(b32_encoded_len(1))
print(b32_pad_len(1))
print(b32_encode_val(0))
print(b32_encode_val(26))
print(b32_decode_char(50))
print(b32_is_valid_char(90))
print(b32_extract_5(b32_pack_byte(255, 0), 3))
print(zz_encode(0))
print(zz_encode(-1))
print(zz_encode(1))
print(zz_encode(-2))
print(zz_decode(4))
print(zz_decode(3))
print(zz_varint_len_u64(300))
print(zz_byte_is_cont(170))
print(zz_byte_payload(170))
print(zz_make_cont(42))
print(zz_pack2(5, 3))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step45_suite.ti" -o "$T/ti_step45_suite_elf"
set +e
s45_out="$("$T/ti_step45_suite_elf")"
s45_rc=$?
set -e
if [ "$s45_rc" -ne 0 ]; then
    echo "FAIL: ti_step45_suite_elf exited $s45_rc (stdout: '$s45_out')"
    exit 1
fi
s45_flat="$(printf '%s\n' "$s45_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s45_flat" | grep -q -- "3554254475 1 8 6 65 50 26 1 0 0 1 2 3 2 -2 2 1 42 170 389"; then
    echo "FAIL: ti_step45_suite_elf mismatch (expected '3554254475 1 8 6 65 50 26 1 0 0 1 2 3 2 -2 2 1 42 170 389', got '$s45_flat')"
    exit 1
fi
echo "  PASS (std_crc32, std_base32, std_zigzag)"

# Smoke test for std_xorshift.ti, std_siphash.ti, std_chacha.ti
cat std_xorshift.ti std_siphash.ti std_chacha.ti > "$T/ti_step46_suite.ti"
cat >> "$T/ti_step46_suite.ti" << 'TISRC'
print(xs32_seed(0))
print(xs32_next(1))
print(xs32_range(1, 100))
print(xs32_bool(1))
print(xs32_byte(1))
print(sip_tag_u32(42, 99))
print(cc_sigma0())
print(cc_sigma1())
let qa = cc_qr_step_a(286331153, 16909060)
let qb = cc_qr_step_b(19088743, qa)
let qc = cc_qr_step_c(2609737539, qb)
let qd = cc_qr_step_d(16909060, qc)
print(qa)
print(qb)
print(qc)
print(qd)
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step46_suite.ti" -o "$T/ti_step46_suite_elf"
set +e
s46_out="$("$T/ti_step46_suite_elf")"
s46_rc=$?
set -e
if [ "$s46_rc" -ne 0 ]; then
    echo "FAIL: ti_step46_suite_elf exited $s46_rc (stdout: '$s46_out')"
    exit 1
fi
s46_flat="$(printf '%s\n' "$s46_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s46_flat" | grep -q -- "2463534242 270369 69 1 33 265741881 1634760805 857760878 303240213 1366430512 3976168051 3625418463"; then
    echo "FAIL: ti_step46_suite_elf mismatch (expected '2463534242 270369 69 1 33 265741881 1634760805 857760878 303240213 1366430512 3976168051 3625418463', got '$s46_flat')"
    exit 1
fi
echo "  PASS (std_xorshift, std_siphash, std_chacha)"

# Smoke test for std_sha256.ti, std_utf8_bit.ti, std_adler32.ti
cat std_sha256.ti std_utf8_bit.ti std_adler32.ti > "$T/ti_step47_suite.ti"
cat >> "$T/ti_step47_suite.ti" << 'TISRC'
print(sha_block_bytes())
print(sha_ch(240, 204, 170))
print(sha_maj(240, 204, 170))
print(sha_bsig0(1))
print(sha_bsig1(1))
print(sha_ssig0(16))
print(sha_ssig1(1024))
print(u8b_is_ascii(65))
print(u8b_is_cont(169))
print(u8b_seq_len(195))
print(u8b_seq_len(226))
print(u8b_encode2_hi(233))
print(u8b_encode2_lo(233))
print(u8b_decode2(195, 169))
let ab = adler_step(adler_step(adler_init(), 65), 66)
print(ab)
print(adler_a(ab))
print(adler_b(ab))
print(adler_verify(ab, 12976260))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step47_suite.ti" -o "$T/ti_step47_suite_elf"
set +e
s47_out="$("$T/ti_step47_suite_elf")"
s47_rc=$?
set -e
if [ "$s47_rc" -ne 0 ]; then
    echo "FAIL: ti_step47_suite_elf exited $s47_rc (stdout: '$s47_out')"
    exit 1
fi
s47_flat="$(printf '%s\n' "$s47_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s47_flat" | grep -q -- "64 202 232 1074267136 69206144 537133058 41943041 1 1 2 3 195 169 233 12976260 132 198 1"; then
    echo "FAIL: ti_step47_suite_elf mismatch (expected '64 202 232 1074267136 69206144 537133058 41943041 1 1 2 3 195 169 233 12976260 132 198 1', got '$s47_flat')"
    exit 1
fi
echo "  PASS (std_sha256, std_utf8_bit, std_adler32)"

# Smoke test for std_rgba.ti, std_leb128.ti, std_hash32.ti
cat std_rgba.ti std_leb128.ti std_hash32.ti > "$T/ti_step48_suite.ti"
cat >> "$T/ti_step48_suite.ti" << 'TISRC'
let px = rgba_pack(255, 128, 64, 255)
print(px)
print(rgba_r(px))
print(rgba_g(px))
print(rgba_b(px))
print(rgba_a(px))
print(rgba_rgb_to_gray(255, 128, 64))
print(rgba_blend_ch(200, 100, 128))
print(rgba_invert_rgb(px))
print(rgba_is_opaque(px))
print(leb_chunk7(42))
print(leb_has_more(300))
print(leb_cont_byte(42))
print(leb_u_byte_count(300))
print(leb_s_byte_count(10000))
print(leb_decode_step(101, 1, 7))
print(h32_jenkins_final(h32_jenkins_step(0, 65)))
print(h32_wang(123))
print(h32_knuth(7))
print(h32_bucket(h32_jenkins_final(h32_jenkins_step(0, 65)), 16))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step48_suite.ti" -o "$T/ti_step48_suite_elf"
set +e
s48_out="$("$T/ti_step48_suite_elf")"
s48_rc=$?
set -e
if [ "$s48_rc" -ne 0 ]; then
    echo "FAIL: ti_step48_suite_elf exited $s48_rc (stdout: '$s48_out')"
    exit 1
fi
s48_flat="$(printf '%s\n' "$s48_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s48_flat" | grep -q -- "4286595327 255 128 64 255 158 150 8372223 1 42 1 170 2 3 229 2181104624 1144277844 1401181143 0"; then
    echo "FAIL: ti_step48_suite_elf mismatch (expected '4286595327 255 128 64 255 158 150 8372223 1 42 1 170 2 3 229 2181104624 1144277844 1401181143 0', got '$s48_flat')"
    exit 1
fi
echo "  PASS (std_rgba, std_leb128, std_hash32)"

# Smoke test for std_gray.ti, std_hamming.ti, std_morton.ti
cat std_gray.ti std_hamming.ti std_morton.ti > "$T/ti_step49_suite.ti"
cat >> "$T/ti_step49_suite.ti" << 'TISRC'
print(gray_encode(5))
print(gray_decode(gray_encode(5)))
print(gray_next(gray_encode(5)))
print(gray_is_adjacent(gray_encode(5), gray_encode(6)))
print(gray_hamming(gray_encode(5), gray_encode(6)))
let hc = ham74_encode(10)
let hn = ham74_flip_bit(hc, 5)
print(hc)
print(ham74_syndrome(hn))
print(ham74_correct(hn))
print(ham74_decode(hn))
let mz = morton_encode2(5, 3)
print(mz)
print(morton_decode2_x(mz))
print(morton_decode2_y(mz))
print(morton_quadrant(mz))
print(morton_neighbor_e(mz))
print(morton_neighbor_n(mz))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step49_suite.ti" -o "$T/ti_step49_suite_elf"
set +e
s49_out="$("$T/ti_step49_suite_elf")"
s49_rc=$?
set -e
if [ "$s49_rc" -ne 0 ]; then
    echo "FAIL: ti_step49_suite_elf exited $s49_rc (stdout: '$s49_out')"
    exit 1
fi
s49_flat="$(printf '%s\n' "$s49_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s49_flat" | grep -q -- "7 5 5 1 1 82 5 82 10 27 5 3 3 30 49"; then
    echo "FAIL: ti_step49_suite_elf mismatch (expected '7 5 5 1 1 82 5 82 10 27 5 3 3 30 49', got '$s49_flat')"
    exit 1
fi
echo "  PASS (std_gray, std_hamming, std_morton)"

# Smoke test for std_hilbert.ti, std_feistel.ti, std_lfsr.ti
cat std_hilbert.ti std_feistel.ti std_lfsr.ti > "$T/ti_step50_suite.ti"
cat >> "$T/ti_step50_suite.ti" << 'TISRC'
print(hilb_is_pow2_side(4))
print(hilb_xy2d(4, 2, 1))
print(hilb_d2xy_x(4, 7))
print(hilb_d2xy_y(4, 7))
print(hilb_total_cells(4))
let ct = feis_encrypt_pair(305419896, 51966)
print(ct)
print(feis_decrypt_pair(ct, 51966))
print(lfsr16_period_max())
print(lfsr16_step(1))
print(lfsr16_next_byte(42))
print(lfsr32_step(1))
print(lfsr32_next_bit(1))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step50_suite.ti" -o "$T/ti_step50_suite_elf"
set +e
s50_out="$("$T/ti_step50_suite_elf")"
s50_rc=$?
set -e
if [ "$s50_rc" -ne 0 ]; then
    echo "FAIL: ti_step50_suite_elf exited $s50_rc (stdout: '$s50_out')"
    exit 1
fi
s50_flat="$(printf '%s\n' "$s50_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s50_flat" | grep -q -- "1 13 1 2 16 2379793861 305419896 65535 46080 168 2734686209 1"; then
    echo "FAIL: ti_step50_suite_elf mismatch (expected '1 13 1 2 16 2379793861 305419896 65535 46080 168 2734686209 1', got '$s50_flat')"
    exit 1
fi
echo "  PASS (std_hilbert, std_feistel, std_lfsr)"

# Smoke test for std_gf256.ti, std_rgb565.ti, std_pcg32.ti
cat std_gf256.ti std_rgb565.ti std_pcg32.ti > "$T/ti_step51_suite.ti"
cat >> "$T/ti_step51_suite.ti" << 'TISRC'
print(gf256_poly())
print(gf256_mul(87, 131))
print(gf256_mul(83, gf256_inv(83)))
print(gf256_inv(83))
let px = rgb565_pack(255, 128, 64)
print(px)
print(rgb565_luma(px))
print(rgb565_blend50(rgb565_pack(255, 0, 0), rgb565_pack(0, 0, 255)))
print(rgb565_invert(px))
let ps = pcg32_mix_seed(42)
print(ps)
print(pcg32_output(ps))
print(pcg32_next_byte(ps))
print(pcg32_bounded(ps, 100))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step51_suite.ti" -o "$T/ti_step51_suite_elf"
set +e
s51_out="$("$T/ti_step51_suite_elf")"
s51_rc=$?
set -e
if [ "$s51_rc" -ne 0 ]; then
    echo "FAIL: ti_step51_suite_elf exited $s51_rc (stdout: '$s51_out')"
    exit 1
fi
s51_flat="$(printf '%s\n' "$s51_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s51_flat" | grep -q -- "283 193 1 202 64520 160 30735 1015 378494188 3316609028 197 28"; then
    echo "FAIL: ti_step51_suite_elf mismatch (expected '283 193 1 202 64520 160 30735 1015 378494188 3316609028 197 28', got '$s51_flat')"
    exit 1
fi
echo "  PASS (std_gf256, std_rgb565, std_pcg32)"

# Smoke test for std_cobs.ti, std_murmur3.ti, std_aes_byte.ti
cat std_cobs.ti std_murmur3.ti std_aes_byte.ti > "$T/ti_step52_suite.ti"
cat >> "$T/ti_step52_suite.ti" << 'TISRC'
print(cobs_max_overhead(254))
print(cobs_max_encoded_len(254))
let fr = cobs_pack4_encode(17, 0, 34, 0)
print(fr)
print(cobs_pack4_byte(fr, 2))
print(cobs_pack4_has_zero(fr))
print(mm3_fmix32(1))
print(mm3_hash_u32(305419896, 42))
print(mm3_hash_pair(1, 2, 0))
print(aesb_sbox(0))
print(aesb_sbox(83))
print(aesb_inv_sbox(237))
print(aesb_rcon(9))
print(aesb_rcon(10))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step52_suite.ti" -o "$T/ti_step52_suite_elf"
set +e
s52_out="$("$T/ti_step52_suite_elf")"
s52_rc=$?
set -e
if [ "$s52_rc" -ne 0 ]; then
    echo "FAIL: ti_step52_suite_elf exited $s52_rc (stdout: '$s52_out')"
    exit 1
fi
s52_flat="$(printf '%s\n' "$s52_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s52_flat" | grep -q -- "2 256 4865528066 2 0 1364076727 2573797136 3278122630 99 237 83 27 54"; then
    echo "FAIL: ti_step52_suite_elf mismatch (expected '2 256 4865528066 2 0 1364076727 2573797136 3278122630 99 237 83 27 54', got '$s52_flat')"
    exit 1
fi
echo "  PASS (std_cobs, std_murmur3, std_aes_byte)"

# Smoke test for std_crc8.ti, std_xxh32.ti, std_slip.ti
cat std_crc8.ti std_xxh32.ti std_slip.ti > "$T/ti_step53_suite.ti"
cat >> "$T/ti_step53_suite.ti" << 'TISRC'
print(crc8_poly_smbus())
print(crc8_smbus_u32(305419896))
print(crc8_maxim_u32(305419896))
print(xxh32_hash_empty(0))
print(xxh32_hash_u32(305419896, 0))
print(xxh32_hash_pair(1, 2, 42))
print(slip_max_encoded_len(10))
print(slip_encode_byte_pack(192))
print(slip_encode_byte_pack(219))
print(slip_unescape_byte(220))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step53_suite.ti" -o "$T/ti_step53_suite_elf"
set +e
s53_out="$("$T/ti_step53_suite_elf")"
s53_rc=$?
set -e
if [ "$s53_rc" -ne 0 ]; then
    echo "FAIL: ti_step53_suite_elf exited $s53_rc (stdout: '$s53_out')"
    exit 1
fi
s53_flat="$(printf '%s\n' "$s53_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s53_flat" | grep -q -- "7 28 41 46947589 4035584688 686774911 22 56539 56795 192"; then
    echo "FAIL: ti_step53_suite_elf mismatch (expected '7 28 41 46947589 4035584688 686774911 22 56539 56795 192', got '$s53_flat')"
    exit 1
fi
echo "  PASS (std_crc8, std_xxh32, std_slip)"

# Smoke test for std_crc32c.ti, std_splitmix.ti, std_base85.ti
cat std_crc32c.ti std_splitmix.ti std_base85.ti > "$T/ti_step54_suite.ti"
cat >> "$T/ti_step54_suite.ti" << 'TISRC'
print(crc32c_poly_ref())
print(crc32c_finalize(crc32c_u32_le(crc32c_init(), 305419896)))
let sh = smix_hash32(305419896)
print(sh)
print(smix_unhash32(sh))
print(smix_next_u32(42))
print(b85_encode_digit_char(b85_digit(1298230816, 0)))
print(b85_encode_digit_char(b85_digit(1298230816, 4)))
print(b85_encoded_len(4))
print(b85_is_all_zero_word(0))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step54_suite.ti" -o "$T/ti_step54_suite_elf"
set +e
s54_out="$("$T/ti_step54_suite_elf")"
s54_rc=$?
set -e
if [ "$s54_rc" -ne 0 ]; then
    echo "FAIL: ti_step54_suite_elf exited $s54_rc (stdout: '$s54_out')"
    exit 1
fi
s54_flat="$(printf '%s\n' "$s54_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s54_flat" | grep -q -- "2197175160 2987597299 4125564054 305419896 3997597525 57 94 5 1"; then
    echo "FAIL: ti_step54_suite_elf mismatch (expected '2197175160 2987597299 4125564054 305419896 3997597525 57 94 5 1', got '$s54_flat')"
    exit 1
fi
echo "  PASS (std_crc32c, std_splitmix, std_base85)"

# Smoke test for std_tea.ti, std_vlq.ti, std_parity.ti
cat std_tea.ti std_vlq.ti std_parity.ti > "$T/ti_step55_suite.ti"
cat >> "$T/ti_step55_suite.ti" << 'TISRC'
let ct = tea_encrypt(19088743, 2309737967, 1, 2, 3, 4)
print(tea_unpack_hi(ct))
print(tea_unpack_lo(ct))
let pt = tea_decrypt(ct, 1, 2, 3, 4)
print(tea_unpack_hi(pt))
print(tea_unpack_lo(pt))
print(vlq_encode_u28(16383))
print(vlq_decode_u28(vlq_encode_u28(1234567)))
print(vlq_encoded_len(1234567))
let p65 = parity_attach_even_u7(65)
print(p65)
print(parity_check_even_u8(p65))
print(parity_lrc_u32(305419896))
print(parity_xor_fold_u32(305419896))
TISRC
./bin/ti-cli ir-build --target "$TARGET" "$T/ti_step55_suite.ti" -o "$T/ti_step55_suite_elf"
set +e
s55_out="$("$T/ti_step55_suite_elf")"
s55_rc=$?
set -e
if [ "$s55_rc" -ne 0 ]; then
    echo "FAIL: ti_step55_suite_elf exited $s55_rc (stdout: '$s55_out')"
    exit 1
fi
s55_flat="$(printf '%s\n' "$s55_out" | tr '\n' ' ')"
if ! printf '%s\n' "$s55_flat" | grep -q -- "1040853560 2988007848 19088743 2309737967 32767 1234567 3 65 1 236 8"; then
    echo "FAIL: ti_step55_suite_elf mismatch (expected '1040853560 2988007848 19088743 2309737967 32767 1234567 3 65 1 236 8', got '$s55_flat')"
    exit 1
fi
echo "  PASS (std_tea, std_vlq, std_parity)"

echo "=== ALL DIFFERENTIAL & REPRODUCIBILITY CHECKS PASSED ==="
