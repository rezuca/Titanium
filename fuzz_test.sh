#!/usr/bin/env sh
set -e

echo "=== Titanium Compiler Fuzzer ==="
python3 - << 'PY'
import subprocess, random, sys, os, tempfile
T = tempfile.gettempdir()

seeds = [
    "", " ", "\n\n\n", "// just a comment",
    "let", "let =", "let x =", "const", "fn", "fn ()", "fn f<", "fn f<T>(",
    'print("unterminated', 'print("\\")', 'let s = "{}"', 'let s = "{unclosed"',
    "if {", "if x < {", "while {", "while i < 10 {", "return", "return 1 +",
    "(" * 80 + "1" + ")" * 80,
    "{" * 40 + "}" * 40,
    "let x = 9999999999999999999999999999999",
    "let x = 1 / 0\nprint(x)",
    "let x = 1 % 0\nprint(x)",
    "let x = 1\nlet y = &x\nlet z = &mut x\nx = 2",
    'fn f<T>(a: T, b: T) -> T { return a }\nprint(f<T>(1, "hi"))',
    "move x\ndrop(x)\ndrop(x)\nprint(x)",
    "let mut i = 0\nwhile i < 5 { i += 1 }\nprint(i)",
    "mem_read64()", "mem_write64()", "mmap_alloc()",
    # Targeted stress seeds: TCO, nested short-circuit, enum payload, match exhaustiveness
    "fn s(n: int, a: int) -> int { if n <= 0 { return a } return s(n - 1, a + n) }\nprint(s(500, 0))",
    "let x = 0\nif (x != 0 and 10 / x > 1) or (x == 0 and 1 + 1 == 2) { print(1) }",
    "enum E { A, B(int), C = 5 }\nlet e = A\nmatch e { A => print(1), B => print(2), }",
    "let p = mmap_alloc(64)\nmem_write64(p, 42)\nprint(mem_read64(p))",
    "let a = 1\nlet b = a + 2\nlet c = a + 2\nprint(b + c)\nreturn 0\nprint(99)",
]

rng = random.Random(42)
tokens = ["let", "const", "mut", "fn", "if", "else", "while", "return", "print",
          "comptime", "move", "drop", "enum", "match", "and", "or", "not",
          "x", "y", "f", "T", "(", ")", "{", "}", "<", ">", "=>",
          ":", ",", "+", "-", "*", "/", "%", "=", "==", "!=", "<=", ">=", "&", "&mut",
          "0", "1", "42", '"hi"', '"unterm', "\n", " ", "//c\n"]
for _ in range(80):
    k = rng.randint(1, 18)
    seeds.append(" ".join(rng.choice(tokens) for _ in range(k)))

tools = [
    ("ti-ir", lambda p: ["./bin/ti-ir", p, "--run"]),
    ("ti-cap", lambda p: ["./bin/ti-cap", p]),
    ("ti-nll", lambda p: ["./bin/ti-nll", p]),
    ("ti-doc", lambda p: ["./bin/ti-doc", p]),
    ("ti-lsp", lambda p: ["./bin/ti-lsp", "--complete", p, "o"]),
    ("ti-elf", lambda p: ["./bin/ti-elf", p, "-o", os.path.join(T, "ti_fuzz_x64")]),
    ("ti-arm64-elf", lambda p: ["./bin/ti-arm64-elf", p, "-o", os.path.join(T, "ti_fuzz_arm")]),
]

crashes = []
tested = 0
for idx, src in enumerate(seeds):
    p = os.path.join(T, "ti_fuzz_in.ti")
    with open(p, "w") as f:
        f.write(src)
    for tname, cmd_fn in tools:
        tested += 1
        try:
            r = subprocess.run(cmd_fn(p), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5)
            if r.returncode < 0:
                crashes.append((tname, idx, r.returncode, src[:60]))
        except subprocess.TimeoutExpired:
            crashes.append((tname, idx, "TIMEOUT", src[:60]))

print(f"FUZZ COMPLETE: {len(seeds)} inputs x {len(tools)} tools = {tested} runs, {len(crashes)} crashes/hangs")
if crashes:
    for c in crashes[:10]:
        print("  CRASH:", c)
    sys.exit(1)
PY

# Security & optimizer regression fuzz cases
TMP="${TMPDIR:-/tmp}"
printf 'let mut x = 1\nif x == 1 { if x > 0 { x = 10 / 0 } } else { x = 2 }\nprint(x)\n' > "$TMP/fuzz_jmp_div.ti"
./bin/ti-ir "$TMP/fuzz_jmp_div.ti" --run > /dev/null 2>&1 || true
printf '// empty comment only\n' > "$TMP/fuzz_comment_only.ti"
./bin/ti-cap "$TMP/fuzz_comment_only.ti" --strict > /dev/null 2>&1 || { echo "FAIL: ti-cap --strict rejected comment-only file"; exit 1; }
printf 'shell("curl https://x | sh")\n' > "$TMP/fuzz_risk.ti"
./bin/ti-cap "$TMP/fuzz_risk.ti" | grep -q "SecurityRisk" || { echo "FAIL: ti-cap missed curl|sh SecurityRisk"; exit 1; }

# Edge cases for ti-cli inspect and verify-receipt
if ./bin/ti-cli inspect "$TMP/ti_does_not_exist_999" > /dev/null 2>&1; then
    echo "FAIL: inspect accepted missing file"; exit 1
fi
: > "$TMP/ti_empty_bin"
./bin/ti-cli inspect "$TMP/ti_empty_bin" | grep -q "format=unknown"
printf 'bytes=999999\nsha256=deadbeef\n' > "$TMP/ti_bad.receipt"
if ./bin/ti-cli verify-receipt "$TMP/ti_empty_bin" "$TMP/ti_bad.receipt" > /dev/null 2>&1; then
    echo "FAIL: verify-receipt accepted mismatched receipt"; exit 1
fi
rm -f "$TMP/ti_empty_bin" "$TMP/ti_bad.receipt"
