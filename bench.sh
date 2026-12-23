#!/usr/bin/env sh
set -e

SAMPLE="diff_sample.ti"
if [ ! -f "$SAMPLE" ]; then
  sh diff_test.sh > /dev/null
fi

echo "=== Titanium Speed & Reliability Benchmark ==="
echo "--- Binary Footprints ---"
ls -lh bin/titanium bin/ti-ir bin/ti-cli bin/ti-elf bin/ti-arm64-elf bin/ti-lsp bin/ti-pkg bin/ti-cap

echo "--- IR Optimizer Effectiveness (comptime + folding) ---"
TMP="${TMPDIR:-/tmp}"
printf 'let x = comptime (6 * 7 + 8)\nlet y = (10 + 20) * 3\nlet z = 100 - 25\nprint(x + y + z)\n' > "$TMP/ti_bench_opt.ti"
echo "[no-opt]"
./bin/ti-ir "$TMP/ti_bench_opt.ti" --no-opt | head -n 1
echo "[opt]"
./bin/ti-ir "$TMP/ti_bench_opt.ti" | head -n 1

echo "--- Execution & Compile Timings ---"
python3 - << 'PY'
import subprocess, time, os
TMP = os.environ.get('TMPDIR', '/tmp')

def timed(label, cmd):
    t0 = time.perf_counter()
    r = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    dt = (time.perf_counter() - t0) * 1000
    assert r.returncode == 0, f"{label} failed ({r.returncode})"
    print(f"  {label:38s} {dt:6.2f} ms")

timed("ti-ir emit .tib", ["./bin/ti-ir", "diff_sample.ti", "--emit-tib", os.path.join(TMP, "ti_bench.tib")])
timed("ti-ir run .tib (VM)", ["./bin/ti-ir", "run", os.path.join(TMP, "ti_bench.tib")])
timed("ti-cli build --target x86_64", ["./bin/ti-cli", "build", "--target", "x86_64", "diff_sample.ti", "-o", os.path.join(TMP, "ti_bench_x64")])
timed("run x86_64 ELF64 binary", [os.path.join(TMP, "ti_bench_x64")])
timed("ti-cli build --target arm64", ["./bin/ti-cli", "build", "--target", "arm64", "diff_sample.ti", "-o", os.path.join(TMP, "ti_bench_arm64")])
timed("ti-cap audit (ti_cli.ti)", ["./bin/ti-cli", "cap", "ti_cli.ti"])
print(f"  x86_64 ELF64 size:                     {os.path.getsize(os.path.join(TMP, 'ti_bench_x64'))} bytes")
print(f"  arm64  ELF64 size:                     {os.path.getsize(os.path.join(TMP, 'ti_bench_arm64'))} bytes")
print(f"  .tib bytecode size:                    {os.path.getsize(os.path.join(TMP, 'ti_bench.tib'))} bytes")
PY
echo "=== BENCHMARK COMPLETE ==="

# Dead-function elimination (opt_dce_funcs) size check with full std_os.ti imported
cat std_os.ti > "${TMPDIR:-/tmp}/ti_bench_dce.ti"
printf 'print(os_abs(0 - 42))\n' >> "${TMPDIR:-/tmp}/ti_bench_dce.ti"
./bin/ti-cli ir-build --target x86_64 "${TMPDIR:-/tmp}/ti_bench_dce.ti" -o "${TMPDIR:-/tmp}/ti_bench_dce_x64" > /dev/null 2>&1 || true
if [ -f "${TMPDIR:-/tmp}/ti_bench_dce_x64" ]; then
    echo "opt_dce_funcs x86-64 ELF64 (1 std_os call): $(wc -c < "${TMPDIR:-/tmp}/ti_bench_dce_x64" | tr -d ' ') bytes"
fi
