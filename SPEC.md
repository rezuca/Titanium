# Titanium Language Specification

Titanium (`.ti`) is a standalone, self-hosted, general-purpose systems programming language designed for zero-dependency bootstrapping, multi-target execution (`.tib` bytecode VM + direct native ELF64 + WebAssembly), compile-time memory safety, and capability-based security.

## 1. Design Guarantees
- **Zero external toolchain required**: Bootstraps from a single C11 seed (`titanium.c`) with zero Python or LLVM dependencies.
- **Stable core**: Existing valid `.ti` programs and 5-field `.tib` bytecode files remain backwards-compatible as new backends and optimizations are added.
- **Single-command toolchain**: `ti-cli` drives `run`, `emit-tib`, `info`, `ir`, `build`, `ir-build [--target x86_64|arm64|riscv64|wasm|macho|pe] [--auto-drop] [--sandbox] [--receipt]`, `cross-all <file.ti> [out_dir] [--receipt]`, `verify-receipt <bin> <receipt>`, `check`, `fmt`, `lsp`, `doc`, `nll`, `pkg`, `cap`, and `test`.
- **Default capability safety**: Ambient effects (`fs`, `net`, `shell`, `env`, `mem`, `io`) are statically auditable and enforceable globally or per-module via `[capabilities.<module>]` in `titanium.toml`.

## 2. Lexical Grammar & Tokens
- **Comments**: Line comments begin with `//` and run to `\n`.
- **Identifiers**: `[A-Za-z_][A-Za-z0-9_]*`.
- **Literals**: Signed/unsigned decimal integers, double-quoted strings with escapes (`\n`, `\r`, `\t`, `\"`, `\\`), booleans (`true`, `false`).
- **String interpolation**: `"{ident}"` inside double-quoted strings desugars to string concatenation; raw JSON objects remain untouched.
- **Operators**: `+`, `-`, `*`, `/`, `%`, `=`, `+=`, `-=`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `and`, `or`, `not`, `..`, `..=`, `->`, `=>`.
- **Short-circuit semantics**: `and` and `or` lower to conditional branch jumps (`JZ`/`JMP`/`LABEL`) in `.tib` IR, so the right-hand operand is never evaluated when the left-hand operand determines the result.

## 3. Types, Enums & Generics
- **Core primitive types**: `int` (64-bit signed), `str`, `bool`.
- **Collections & records**: `Vec`, `SVec`, `Map`, user-defined `struct` and `impl` blocks.
- **Enums & `match`**: `enum Name { A, B(int), C = 10 }` lowers variants to integer tags; `match` checks arms with optional `_` wildcard and emits `warning[NonExhaustiveMatch]` if variants are omitted without a wildcard.
- **Traits & bounds**: `trait Name { fn method() }` declares contracts implemented via `impl Name for Type { ... }`. Duplicate trait declarations, missing trait methods, and unknown `<T: Trait>` bounds fail with `error[TraitError]`.
- **Generics**: Functions declare type parameters with `fn name<T, U>(a: T, b: T) -> T`. Generic parameters unify at every call site and monomorphize (`name__int`); mismatches fail at compile time with `error[TypeError]`.
- **Bare-metal string intrinsics**: `len(s)`, `char_at(s, i)`, and `streq(a, b)` lower inline across VM, x86-64, ARM64, RISC-V 64, and WebAssembly.

## 4. Bindings, Mutability, Ownership & Borrowing
- `const` bindings are immutable. `let` bindings are immutable unless declared `let mut`. Reassigning an immutable binding fails with `error[MutabilityError]`.
- `move x` transfers ownership; `drop(x)` releases `x`. Using a moved value or double-dropping fails with `error[OwnershipError]`.
- `&x` creates a shared borrow; `&mut x` creates an exclusive mutable borrow. Taking `&mut` of a `const`, taking `&mut` while already borrowed, or mutating a borrowed binding fails with `error[BorrowError]`.
- `defer` executes cleanup statements in LIFO order before function return.
- **Non-lexical lifetimes (`ti-nll`)**: Tracks owned allocations (`mmap_alloc`, `os_vec_new`, `os_map_new`, `os_ring_new`, `os_slab_new`, `os_bitset_new`) to exact last-use line; `--emit <out.ti>` inserts cleanup calls automatically (wired into `ti-cli ir-build --auto-drop`).

## 5. Compile-Time Evaluation & Effects
- `comptime <expr>` marks expressions for compile-time constant folding in the AST/IR pipeline.
- Ambient effects are classified into six capability domains:
  - `fs`: `fs_read`, `fs_write`, `fs_remove`, `fs_list_dir`, `fs_exists`
  - `net`: `http_get`, `http_post`
  - `shell`: `shell`
  - `env`: `env_get`
  - `mem`: `mmap_alloc`, `munmap`, `mem_read64`, `mem_write64`, `mem_read8`, `mem_write8`
  - `io`: `os_read`, `os_write`
- `ti-cap` rejects unpermitted calls with `error[CapabilityError]` when enforcing `--strict` (zero ambient effects), `--allow`, or `[capabilities]` / `[capabilities.<module>]`, and warns (`warning[SecurityRisk]`) on dangerous `shell` or sensitive-path `fs_write` patterns.

## 6. Intermediate Representation (`.tib`) & Backends
- **Pipeline**: Lex -> SoA Typed AST -> Type Inference / Ownership / Borrow / Generic Unification / Exhaustiveness Check -> Constant Folding -> 3AC IR -> Optimizer -> Target Backend.
- **Optimizer passes (`ti_ir.ti`)**: Constant folding, algebraic identities, unreachable/dead-code elimination (`opt_dce`), local basic-block CSE with `LOAD` forwarding (`opt_cse`), direct self-tail-call optimization (`opt_tco`), pure leaf inlining (`opt_inline_leaf`), loop-invariant constant hoisting (`opt_licm`), unused label pruning (`opt_prune_labels`), peephole jump elimination & jump-to-jump threading (`opt_peephole_jumps`), dead-function elimination (`opt_dce_funcs`), and self-comparison identity folding.
- **Source-line sidecar (`.tiline`)**: Emitted alongside `.tib` (`SRC|<path>` + non-comment statement `L|<line>` rows) so DWARF v4 `.debug_line` maps directly to real `.ti` lines without altering the 5-field `.tib` format.
- **Targets**:
  1. **IR VM (`.tib`)**: Portable register-windowed bytecode (64 registers/frame, recursive & tail-call optimized).
  2. **C11 Native (`titanium`)**: Self-hosted ahead-of-time C11 backend (stage-1/stage-2 fixed point).
  3. **Unified IR -> x86-64 ELF64 (`ti-ir-x64`)**: Zero-linker, W^X split `PT_LOAD`, linear-scan regalloc, DWARF v4 `.debug_line`, `.symtab`/`.strtab`.
  4. **Unified IR -> ARM64 ELF64 (`ti-ir-arm64`)**: Zero-linker AArch64 (`EM_AARCH64=183`), W^X split `PT_LOAD`, linear-scan regalloc, DWARF v4 `.debug_line`, `.symtab`/`.strtab`.
  5. **Unified IR -> RISC-V 64 ELF64 (`ti-ir-riscv64`)**: Zero-linker RV64 (`EM_RISCV=243`), W^X split `PT_LOAD`, linear-scan regalloc, DWARF v4 `.debug_line`, `.symtab`/`.strtab`.
  6. **Unified IR -> WebAssembly (`ti-ir-wasm`)**: Standalone WASM MVP (`.wasm`) module emitter.
  7. **Direct ELF64 emitters (`ti-elf`, `ti-arm64-elf`)**: Direct minimal runtime emitters for x86-64 and ARM64.
  8. **Cross-OS emitters (`ti-ir-macho`, `ti-ir-pe`)**: Zero-linker 2-pass Mach-O 64 (macOS ARM64 with BSD `SYS_write` strings/signed ints, `FUNC`/`CALL`/`RET`, `MOD` zero guard, and `AND`/`ORR`/`NOT`) and PE32+ (Windows x86-64 `.text` + `.idata` importing `kernel32.dll` `ExitProcess`/`GetStdHandle`/`WriteFile`, signed `print_int`, `FUNC`/`CALL`/`RET`, and `AND`/`ORR`/`NOT`) emitters.

## 7. Stability Contract
- Any compiler change must pass:
  1. Stage-1 to Stage-2 self-hosted bootstrap (`sh build.sh`).
  2. Engine bytecode suite (`run_engine_tests.ti`) and native language suite (`run_tests.ti`).
  3. Differential verification, bit-for-bit reproducibility (x86-64, ARM64, RISC-V 64, `.wasm`), and toolchain smoke checks (`diff_test.sh`).

## Toolchain Verification & Branch Folding
- `ti-cli verify-manifest <manifest.receipt>` verifies all 6 targets emitted by `cross-all --receipt`.
- `ti-cli inspect <bin>` detects binary format (`ELF64`, `WASM`, `Mach-O-64`, `PE32+`), byte size, and SHA-256.
- `ti-cli check-all <dir>` runs static checks across every `.ti` file in a directory.
- `opt_fold_branches` folds constant `JZ` branches into `JMP` or drops them before jump threading and label pruning.
- `std_os.ti` provides 239 freestanding helpers (checksums, byte codecs, math, bit ops, memory, strings, vectors, arenas, Option/Result).

## Freestanding Standard Library Modules
- `std_utf8.ti`: UTF-8 validation, codepoint counting, decoding, boundary stepping, ASCII case folding.
- `std_json.ti`: JSON whitespace, string/number scanning, boolean/null matching, bracket/brace pairing.
- `std_toml.ti`: TOML comment/section/key-value scanning, boolean and integer parsing.
- `std_crypto.ti`: FNV-1a 32, SDBM, CRC-32 IEEE, Adler-32, constant-time compare/select, XOR buffer, wipe.
- `std_path.ti`: POSIX path manipulation (abs check, trim, basename/dirname/ext, segment count, join).
- `std_time.ti`: Gregorian calendar math (leap years, validation, Howard Hinnant days-from-civil, weekday, Unix seconds).
- `std_regex.ti`: glob pattern matcher (`*`, `?`, `[abc]`, `[a-z]`, negation) and literal search/count.
- `std_fmt.ti`: buffer-based integer, hex, binary, and repeat formatters.
- `std_csv.ti`: RFC-4180 CSV row/field scanner and counter (quoted fields supported).
- `std_base64.ti`: RFC 4648 Base64 encoder and decoder.
- `std_hex.ti`: hex encoder, decoder, nibble conversion, and validator.
- `std_url.ti`: percent-encoding/decoding and scheme/query/fragment scanners.
- `std_ini.ti`: INI config section/key/comment scanners and counters.
- `std_math_fp.ti`: Q16.16 fixed-point arithmetic and integer Newton `fp_sqrt`.
- `std_net.ti`: IPv4 packing, private/loopback checks, CIDR subnet matching, `htons`/`ntohs`, and IPv4 parsing.
- `std_ring.ti`: zero-alloc fixed-capacity byte ring buffer FIFO.
- `std_bits.ti`: pure-arithmetic 32-bit bitwise ops (`and`, `or`, `xor`, `not`, shifts, rotates, popcount, clz, ctz).
- `std_bitset.ti`: byte-backed bitset over caller buffer (`bs_set`, `bs_unset`, `bs_get`, `bs_toggle`, `bs_count`).
- `std_stats.ti`: descriptive integer statistics over `os_vec` (sum, mean, min/max, range, variance, stddev, median, dot).
- `std_sort.ti`: Shell, Comb, and Insertion sort, reverse, binary search, lower/upper bounds, and distinct count over `os_vec`.
- `std_matrix.ti`: row-major integer matrix ops over `os_vec` (identity, trace, sum, add, sub, scale, transpose, mul).
- `std_semver.ti`: SemVer parser, validator, prerelease check, comparator, and compatibility check.
- `std_hash.ti`: non-cryptographic hashes (`djb2`, `sdbm`, `fnv1a32`, `bytes_sum`, `int_mix`, `hash_slot`).
- `std_deque.ti`: zero-alloc fixed-capacity circular integer deque over caller memory.
- `std_bigint.ti`: unsigned multi-limb base-10000 arithmetic over `os_vec` (`add`, `sub`, `mul_small`, `cmp`).
- `std_utf16.ti`: UTF-16LE read/write, surrogate checks, pair decoding, and codepoint counting.
- `std_pool.ti`: O(1) fixed-block free-list slab allocator over caller memory.
- `std_bloom.ti`: self-contained byte-backed double-hashed Bloom filter.
- `std_heap.ti`: binary min-heap priority queue over `os_vec` (`push`, `pop`, `peek`, `build`, `is_valid`).
- `std_rle.ti`: run-length encoding byte compression/decompression codec over caller buffers.
- `std_uuid.ti`: RFC 4122 UUID validation, hex parse/format, version, nil check, and byte equality.
- `std_crc16.ti`: CRC-16/CCITT-FALSE, CRC-16/Modbus, and RFC 1071 Internet checksum.
- `std_color.ti`: 24-bit RGB packing, channel extract, luma, grayscale, invert, blend, and scale.
- `std_rect.ti`: 2D integer AABB rectangle area, perimeter, contains, clamp, and 1D overlap helpers.
- `std_slice.ti`: byte-slice eq, cmp, prefix/suffix, find/rfind, count, and copy helpers.
- `std_varint.ti`: LEB128 unsigned varint and ZigZag signed varint codec.
- `std_lru.ti`: zero-alloc fixed-capacity integer LRU cache over caller memory.
- `std_endian.ti`: little-endian & big-endian `u16`/`u32` read/write and byte-swap helpers.
- `std_rand.ti`: deterministic Park-Miller MINSTD PRNG over caller state cell.
- `std_graph.ti`: adjacency-matrix graph helpers (`set_edge`, `get_edge`, `has_edge`, in/out degree) over `os_vec`.
- `std_vec2.ti`: 2D integer vector dot, cross, squared length/distance, Manhattan, Chebyshev, and Newton `isqrt`.
- `std_date.ti`: Gregorian leap year, month length, validation, day-of-year, Unix epoch days, and weekday.
- `std_rat.ti`: exact integer GCD, LCM, rational normalization, comparison, and equality.
- `std_vec3.ti`: 3D integer vector dot, cross components, squared length/distance, and Manhattan distance.
- `std_num.ti`: modular exponentiation, `6k+/-1` primality test, `next_prime`, and integer utilities.
- `std_timer.ti`: monotonic timer deltas, expiry checks, and duration unit conversions.
- `std_geom.ti`: 2D integer triangle area, orientation, segment containment, circle inclusion, and right-triangle checks.
- `std_units.ti`: integer temperature, length, mass, binary data size, and degree normalization conversions.
- `std_ease.ti`: `0..1000`-scaled integer easing curves, smoothstep, lerp, inverse-lerp, and range mapping.
- `std_checksum.ti`: Fletcher-16/32, sum8, Luhn check digit/validation, digit sum, and mod-97 checks.
- `std_money.ti`: exact integer cent/basis-point percentage, tax, discount, split, and compounding math.
- `std_sched.ti`: exponential/linear backoff, interval ticks, token-bucket refill/take, and duty-cycle helpers.
- `std_dsp.ti`: integer EMA, mix, gain, soft-clip, quantize, deadzone, and zero-crossing DSP helpers.
- `std_phys.ti`: integer kinematics, force/energy/work/power, and Ohm's law helpers.
- `std_perm.ti`: arithmetic POSIX permission mode (`rwx`, owner/group/other, setuid) helpers.
- `std_grid.ti`: 2D row-major grid indexing, bounds/wrap/clamp, 4/8-neighbor checks, and cardinal step vectors.
- `std_pid.ti`: milli-scaled integer PID error, P/I/D terms with anti-windup, clamped output, and deadband check.
- `std_ascii.ti`: ASCII character classification (`digit`, `alpha`, `alnum`, `space`, `xdigit`, `print`), case fold, and hex value parsing.
- `std_midi.ti`: MIDI note class/octave, black-key check, transpose, velocity-to-percent, and BPM step durations.
- `std_canvas.ti`: integer viewport alignment, aspect-ratio fit (`fit_w`/`fit_h`), scaling, and pixel stride offsets.
- `std_prob.ti`: exact integer factorial, permutations, combinations, triangular/Fibonacci numbers, derangements, and odds.
- `std_wave.ti`: integer square, pulse/PWM, sawtooth, and triangle waveform generators with phase wrap and mix.
- `std_roman.ti`: Roman numeral symbol value, subtractive-pair rules, and buffer parser.
- `std_pack.ti`: arithmetic nibble, byte, `u16`, and `u32` pack/unpack helpers.
- `std_bsearch.ti`: overflow-safe binary/upper midpoint, range length, max steps, and interpolation search probe index.
- `std_encode.ti`: Base36, Base62 digit/value conversion, encoded lengths, and ZigZag signed/unsigned codec.
- `std_bench.ti`: integer ops/sec, us/ns per op, KB/s throughput, speedup percent, and delta percent helpers.
- `std_log.ti`: structured log levels (`TRACE`..`FATAL`), emission filtering, rate-limit allow, and tag hashing.
- `std_ip6.ti`: IPv6 hextet classification (link-local, unique-local, multicast, global unicast), prefix groups, and RFC 5952 zero-run helper.
- `std_audio.ti`: integer PCM frame/buffer sizing, ms/frame conversion, stereo panning, mono fold, and s16 clip.
- `std_http.ti`: HTTP status code classes (`1xx`..`5xx`), retryable/body/cacheable predicates.
- `std_ansi.ti`: ANSI foreground/background SGR codes, RGB/gray to 256-color mapping, and progress-bar column math.
- `std_mem_layout.ti`: alignment up/down, padding bytes, power-of-2 checks, and page count/span arithmetic.
- `std_geo.ti`: microdegree (`1e6`) lat/lon validation, wrap/clamp, bounding box, and approximate L1 distance in meters.
- `std_expr.ti`: operator precedence, associativity, bracket matching, and safe integer RPN evaluation.
- `std_cron.ti`: cron field validation (`min`/`hour`/`dom`/`month`/`dow`), wildcard/step/range matching, and weekday/weekend checks.
- `std_dns.ti`: DNS label/name validation, compression-pointer offset, and header flags (`QR`, `OPCODE`, `TC`, `RD`, `RCODE`).
- `std_thermal.ti`: Schmitt-trigger thermal hysteresis, linear fan curve, battery percent/ETA, charge ETA, and mW power helpers.
- `std_paginate.ti`: pagination page count/slice bounds, prev/next checks, TUI viewport scroll offset, and scrollbar position.
- `std_tcp.ti`: TCP header flags (`FIN`/`SYN`/`RST`/`PSH`/`ACK`/`URG`), data offset, RFC 1982 seq wrap comparison, window scale, and MSS.
- `std_fs_mode.ti`: magic-byte sniffers (`ELF`, `PNG`, `ZIP`, `PDF`, `WASM`, shebang), size units, and block count.
- `std_signal.ti`: POSIX signal validation, fatal/uncatchable checks, and `waitpid` status decoding (`WIFEXITED`, `WEXITSTATUS`, `WIFSIGNALED`, `WTERMSIG`).
- `std_udp.ti`: UDP header/payload sizing, MTU payload, port class predicates, and 16-bit checksum carry fold.
- `std_tar.ti`: POSIX ustar TAR 512-byte block/padding math, octal parsing, zero-block check, and entry type predicates.
- `std_errno.ti`: Linux/POSIX `errno` classification (retryable, perm, not-found, io, invalid, net) and `-errno` syscall return decoding.
- `std_icmp.ti`: ICMP message type classification (echo request/reply, dest unreachable, redirect, time exceeded, error/info) and header/payload length helpers.
- `std_elf.ti`: ELF64 header/program-header size constants, class/endianness/type predicates, and architecture ID checks (x86-64, ARM64, RISC-V 64).
- `std_wasm.ti`: WebAssembly binary header/version checks, section ID classifiers (export, code, valid range), valtype predicates (`i32`/`i64`/`f32`/`f64`), and linear memory page sizing.
- `std_pe.ti`: PE32+ (Windows x86-64/ARM64) header magic/signature checks, machine predicates, PE32+ optional header, DLL flag, and GUI/console subsystem helpers.
- `std_macho.ti`: Mach-O 64 header size, magic/cigam checks, x86-64/ARM64 CPU type predicates, execute/dylib file types, and segment/symtab load-command IDs.
- `std_gzip.ti`: gzip header/trailer sizes, magic/DEFLATE checks, and arithmetic flag predicates (`FTEXT`, `FHCRC`, `FEXTRA`, `FNAME`, `FCOMMENT`).
- `std_wav.ti`: RIFF/WAV header constants, `RIFF`/`WAVE`/`fmt `/`data` chunk checks, PCM flag, block align, byte rate, and duration helpers.
- `std_png.ti`: PNG 8-byte signature checks, `IHDR`/`IDAT`/`IEND` chunk classifiers, valid bit-depth/color-type channel mapping, and scanline sizing.
- `std_ipv4.ti`: IPv4 header size, version/loopback/RFC1918 private/link-local/multicast classifiers, CIDR prefix validation, host count, and octet packing.
- `std_bmp.ti`: BMP/DIB header constants, `BM` magic check, 4-byte aligned row stride, pixel-array/total sizing, and top-down height flag.
- `std_arp.ti`: ARP/RARP packet length, Ethernet/IPv4 hardware/protocol checks, request/reply/RARP opcodes, and address-length predicates.
- `std_tls.ti`: TLS record-layer header length, content-type classifiers (`change_cipher`, `alert`, `handshake`, `app_data`), version checks (`1.2`/`1.3`), and record sizing.
- `std_zip.ti`: PKZIP local-file/central-directory/EOCD record sizes, signature predicates, stored/DEFLATE method checks, and header sizing.
- `std_eth.ti`: Ethernet II header/minimum frame constants, EtherType predicates (IPv4, ARP, 802.1Q VLAN, IPv6), and multicast/broadcast MAC checks.
- `std_sqlite.ti`: SQLite3 100-byte header magic check, valid page sizes, WAL/UTF-8 flags, and B-tree interior/leaf page-type classifiers.
- `std_gif.ti`: GIF87a/GIF89a header checks, global color table flag/size decoding, extension/image separator, and trailer marker predicates.
- `std_jpeg.ti`: JPEG segment marker classifiers (`SOI`, `EOI`, `APP0`, `APP1`, `DQT`, `SOF0`, `SOF2`, `DHT`, `SOS`).
- `std_pci.ti`: PCI configuration-space constants, invalid vendor check, storage/network/display/bridge class predicates, multifunction/BAR flags, and BDF packing.
- `std_fat.ti`: FAT12/FAT16/FAT32 BPB sector/boot-signature checks, sectors-per-cluster validation, cluster sizing, and EOC/free-cluster predicates.
- `std_mbr.ti`: MBR size/offset constants, boot signature check, bootable flag, and GPT-protective/EFI-system/Linux/extended partition-type classifiers.
- `std_gpt.ti`: GPT header/entry constants, `EFI PART` signature checks, partition-table byte/sector sizing, and minimum usable LBA calculation.
- `std_acpi.ti`: ACPI RSDP/SDT header sizes, `RSD PTR`/`APIC`/`FACP`/`MCFG`/`HPET` signature checks, and mod-256 checksum verification.
- `std_uart.ti`: 16550 UART COM1/COM2 ports, baud-rate divisor math, standard baud validation, and LSR status/error predicates.
- `std_vga.ti`: VGA 80×25 text-mode buffer dimensions, cell/byte offset calculation, attribute packing/unpacking, and blink bit check.
- `std_idt.ti`: x86-64 IDT entry/table sizing, CPU exception/IRQ vector classification, error-code check, double-fault/GPF/page-fault predicates.
- `std_paging.ti`: x86-64 4-level paging (`PML4`/`PDPT`/`PD`/`PT`) index extraction, 4K page alignment helpers, and PTE present flag check.
- `std_ps2.ti`: PS/2 controller ports (`0x60`/`0x64`), output/input buffer status flags, and Set-1 make/break scancode helpers.
- `std_cgroup.ti`: Linux cgroup v2 CPU quota/period math, KiB/MiB memory conversion, high-watermark, PID limit, and OOM-risk checks.
- `std_ns.ti`: Linux `clone(2)` namespace flags (`time`, `mnt`, `cgroup`, `uts`, `ipc`, `user`, `pid`, `net`) and arithmetic membership helper.
- `std_cap.ti`: Linux capability bit indices (`CHOWN`, `NET_BIND_SERVICE`, `NET_ADMIN`, `SYS_CHROOT`, `SYS_ADMIN`) and 32-bit word/mask helpers.
- `std_seccomp.ti`: Linux seccomp-BPF action return codes, instruction size, x86-64/ARM64 audit-arch constants, and allow predicate.
- `std_mount.ti`: Linux `mount(2)` `MS_*` flag constants (`RDONLY`, `NOSUID`, `NODEV`, `NOEXEC`, `REMOUNT`, `BIND`, `REC`, `PRIVATE`) and membership helper.
- `std_oci.ti`: OCI schema/exit-code validation, OOM/SIGKILL/SIGTERM checks, container lifecycle state predicates, and layer MiB budget check.
- `std_epoll.ti`: Linux `epoll` event flags (`IN`, `OUT`, `ERR`, `HUP`, `RDHUP`, `ONESHOT`, `ET`), membership helper, and `ctl` op validator.
- `std_socket.ti`: POSIX/Linux socket address families (`AF_UNIX`, `AF_INET`, `AF_INET6`), types (`STREAM`, `DGRAM`, `RAW`), and shutdown constants.
- `std_fd.ti`: POSIX standard file descriptors (`0`/`1`/`2`), `open(2)` flags (`RDONLY`, `WRONLY`, `RDWR`, `CREAT`, `TRUNC`), and stdio predicate.
- `std_mmap.ti`: Linux `mmap(2)` protection/mapping flags (`PROT_*`, `MAP_*`), flag membership check, and 4K page-alignment predicate.
- `std_rlimit.ti`: Linux `getrlimit`/`setrlimit` resource IDs (`CPU`, `FSIZE`, `DATA`, `STACK`, `CORE`, `NPROC`, `NOFILE`, `AS`) and limit check.
- `std_sched_pol.ti`: Linux scheduling policies (`OTHER`, `FIFO`, `RR`, `BATCH`, `IDLE`, `DEADLINE`), realtime predicate, and nice/RT-priority validators.
- `std_clone.ti`: Linux `clone(2)` process/thread creation flags (`VM`, `FS`, `FILES`, `SIGHAND`, `VFORK`, `THREAD`, `SETTID`/`CLEARTID`) and membership check.
- `std_futex.ti`: Linux `futex(2)` operation codes (`WAIT`, `WAKE`, `REQUEUE`, `CMP_REQUEUE`, `WAKE_OP`) and `FUTEX_PRIVATE_FLAG` helpers.
- `std_inotify.ti`: Linux `inotify(7)` watch event masks (`ACCESS`, `MODIFY`, `ATTRIB`, `CLOSE_WRITE`, `OPEN`, `MOVED_FROM`, `CREATE`, `DELETE`) and membership check.
- Native bitwise & shift IR opcodes (`31=BAND`, `32=BOR`, `33=BXOR`, `34=SHL`, `35=SHR`) via `bit_and`, `bit_or`, `bit_xor`, `bit_shl`, `bit_shr` across IR VM, constant folding, DCE, liveness, and all 6 native backends (x86-64, ARM64, RISC-V 64, Wasm, Mach-O 64, PE32+).
- Native unary `bit_not(x)` (`36=BNOT`) across IR VM, constant folding, DCE, liveness, and all 6 native backends.
- `std_bitops.ti`: Hardware-accelerated bitwise helpers (`get`, `set`, `clear`, `toggle`, `is_pow2`, `clear_lowest`, `isolate_lowest`, `mask_low`, `popcnt`) built on IR opcodes `31`–`36`.
- `std_bitmath.ti`: Hardware-accelerated 32-bit rotates, parity, next-pow2, floor-log2, 8-bit reverse, 16-bit byte-swap, Morton interleave, and Hamming distance.
- `std_mask64.ti`: Hardware-accelerated bitfield range masks, extract/insert, and `u16`/`u32` lane packing/unpacking.
- `std_fnv.ti`: Hardware-accelerated FNV-1a 32-bit step, Murmur3-style 32/64-bit integer mixers, avalanche, and hash combine.
- `std_crc32.ti`: Hardware-accelerated IEEE 802.3 CRC-32 (`0xEDB88320`) byte/u32 LE/BE stepping, finalize, and verify helpers.
- `std_base32.ti`: Hardware-accelerated RFC 4648 Base32 alphabet encode/decode, padding/length math, and 5-bit packing helpers.
- `std_zigzag.ti`: Hardware-accelerated ZigZag signed integer coding and LEB128 7-bit continuation/packing helpers.
- `std_xorshift.ti`: Hardware-accelerated Xorshift32 PRNG (`seed`, `next`, `range`, `bool`, `byte`, `u16`, `mix2`).
- `std_siphash.ti`: Hardware-accelerated 32-bit keyed ARX SipHash-style mixing and tagging helpers.
- `std_chacha.ti`: Hardware-accelerated ChaCha20 32-bit ARX quarter-round steps and sigma constants.
- `std_sha256.ti`: Hardware-accelerated SHA-256 32-bit bitwise helpers (`ch`, `maj`, `bsig0`/`bsig1`, `ssig0`/`ssig1`, `rotr32`).
- `std_utf8_bit.ti`: Hardware-accelerated UTF-8 byte classification, sequence length, continuation payload, and 2/3-byte encoding/decoding.
- `std_adler32.ti`: Hardware-accelerated zlib Adler-32 rolling checksum step, state accessors, finalize, and verify helpers.
- `std_rgba.ti`: Hardware-accelerated 32-bit RGBA pixel packing/unpacking, grayscale luma, alpha blend, RGB invert, and opacity check.
- `std_leb128.ti`: Hardware-accelerated unsigned/signed LEB128 byte-count, continuation framing, and decode-step helpers.
- `std_hash32.ti`: Hardware-accelerated Jenkins one-at-a-time, Thomas Wang, Knuth, and SplitMix 32-bit integer hashes.
- `std_gray.ti`: Hardware-accelerated binary reflected Gray code encode/decode, next/prev, adjacency, diff-bit, and Hamming helpers.
- `std_hamming.ti`: Hardware-accelerated Hamming(7,4) single-bit ECC encoder, syndrome, error-flip, corrector, and decoder.
- `std_morton.ti`: Hardware-accelerated 2D Morton (Z-order) spatial curve encoding, decoding, quadrant, and neighbor helpers.
- `std_hilbert.ti`: Hardware-accelerated 2D Hilbert space-filling curve (`xy2d`, `d2xy`, distance estimate, grid helpers).
- `std_feistel.ti`: Hardware-accelerated invertible 4-round 32-bit balanced Feistel block permutation (encrypt/decrypt/key schedule).
- `std_lfsr.ti`: Hardware-accelerated 16-bit and 32-bit Galois LFSR stream generators.
- `std_gf256.ti`: Hardware-accelerated GF(2^8) Galois Field arithmetic (AES irreducible polynomial 0x11B).
- `std_rgb565.ti`: Hardware-accelerated 16-bit RGB565 pixel packing, channel extraction, luma, blend, and invert helpers.
- `std_pcg32.ti`: Hardware-accelerated 32-bit PCG-style XSH-RR pseudorandom generator helpers.
- `std_cobs.ti`: Hardware-accelerated Consistent Overhead Byte Stuffing (COBS) sizing and 4-byte packed-frame helpers.
- `std_murmur3.ti`: Exact 32-bit MurmurHash3 integer hashing using signed-64-safe 16-bit split multiplication.
- `std_aes_byte.ti`: Tableless hardware-bitwise AES byte primitives (S-Box, inverse S-Box, Rcon, xtime).
- `std_crc8.ti`: Hardware-accelerated CRC-8 (SMBus `0x07`) and Dallas/Maxim 1-Wire (reflected `0x8C`) checksums.
- `std_xxh32.ti`: Exact 32-bit xxHash (XXH32) using signed-64-safe 16-bit split multiplication.
- `std_slip.ti`: RFC 1055 SLIP byte framing and escape/unescape helpers.
- `std_crc32c.ti`: Hardware-accelerated CRC-32C (Castagnoli, reflected `0x82F63B78`) checksums.
- `std_splitmix.ti`: Bijective 32-bit SplitMix integer mixer and exact modular inverse.
- `std_base85.ti`: Ascii85 / Base85 framing, digit extraction, and ASCII validation helpers.
- `std_tea.ti`: Hardware-bitwise 32-round Tiny Encryption Algorithm (TEA) 128-bit key block cipher.
- `std_vlq.ti`: Big-endian MIDI/ASN.1 Variable-Length Quantity (VLQ) encoding and decoding helpers.
- `std_parity.ti`: Hardware-bitwise even/odd parity, LRC, and XOR-fold checksum helpers.
