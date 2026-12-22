#!/usr/bin/env sh
set -e

echo "=== Titanium Compiler Fuzzer ==="
python3 - << 'PY'
import subprocess, random, sys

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
]

rng = random.Random(42)
tokens = ["let", "const", "mut", "fn", "if", "else", "while", "return", "print",
          "comptime", "move", "drop", "x", "y", "f", "T", "(", ")", "{", "}", "<", ">",
          ":", ",", "+", "-", "*", "/", "%", "=", "==", "!=", "<=", ">=", "&", "&mut",
          "0", "1", "42", '"hi"', '"unterm', "\n", " ", "//c\n"]
for _ in range(80):
    k = rng.randint(1, 18)
    seeds.append(" ".join(rng.choice(tokens) for _ in range(k)))

tools = [
    ("ti-ir", lambda p: ["./bin/ti-ir", p, "--run"]),
    ("ti-cap", lambda p: ["./bin/ti-cap", p]),
    ("ti-elf", lambda p: ["./bin/ti-elf", p, "-o", "/tmp/ti_fuzz_x64"]),
    ("ti-arm64-elf", lambda p: ["./bin/ti-arm64-elf", p, "-o", "/tmp/ti_fuzz_arm"]),
]

crashes = []
tested = 0
for idx, src in enumerate(seeds):
    p = "/tmp/ti_fuzz_in.ti"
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
