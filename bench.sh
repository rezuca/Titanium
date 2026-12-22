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
printf 'let x = comptime (6 * 7 + 8)\nlet y = (10 + 20) * 3\nlet z = 100 - 25\nprint(x + y + z)\n' > /tmp/ti_bench_opt.ti
echo "[no-opt]"
./bin/ti-ir /tmp/ti_bench_opt.ti --no-opt | head -n 1
echo "[opt]"
./bin/ti-ir /tmp/ti_bench_opt.ti | head -n 1

echo "--- Execution & Compile Timings ---"
python3 - << 'PY'
import subprocess, time, os

def timed(label, cmd):
    t0 = time.perf_counter()
    r = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    dt = (time.perf_counter() - t0) * 1000
    assert r.returncode == 0, f"{label} failed ({r.returncode})"
    print(f"  {label:38s} {dt:6.2f} ms")

timed("ti-ir emit .tib", ["./bin/ti-ir", "diff_sample.ti", "--emit-tib", "/tmp/ti_bench.tib"])
timed("ti-ir run .tib (VM)", ["./bin/ti-ir", "run", "/tmp/ti_bench.tib"])
timed("ti-cli build --target x86_64", ["./bin/ti-cli", "build", "--target", "x86_64", "diff_sample.ti", "-o", "/tmp/ti_bench_x64"])
timed("run x86_64 ELF64 binary", ["/tmp/ti_bench_x64"])
timed("ti-cli build --target arm64", ["./bin/ti-cli", "build", "--target", "arm64", "diff_sample.ti", "-o", "/tmp/ti_bench_arm64"])
timed("ti-cap audit (ti_cli.ti)", ["./bin/ti-cli", "cap", "ti_cli.ti"])
print(f"  x86_64 ELF64 size:                     {os.path.getsize('/tmp/ti_bench_x64')} bytes")
print(f"  arm64  ELF64 size:                     {os.path.getsize('/tmp/ti_bench_arm64')} bytes")
print(f"  .tib bytecode size:                    {os.path.getsize('/tmp/ti_bench.tib')} bytes")
PY
echo "=== BENCHMARK COMPLETE ==="
