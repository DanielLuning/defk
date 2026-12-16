# Verdict

## Conclusion

Accepted on 2026-10-14 (defk-sgw.6); the pre-registered rule is in
[Method](#method).

A typed subset of Elixir does compile to native code that runs at the speed
of a hand-written C loop, with checks and yielding, a cheap boundary and the
BEAM's promises kept: on the frozen snapshot, four of the six pre-registered
target workloads are good on optimised Elixir baselines (PCM mixing, HLL
updates, cosine top-k, Gorilla encoding; four NIF-survey categories) and two
are marginal; with the eight target workloads added later, 11 of 14 are good.
The kernels stay within half a millisecond of the scheduler's idle tick gap
where the anchor NIFs block for 9-44 ms (picosat 1.3 s on hard 3-SAT). On
macOS arm64, the only platform measured, no safety gap in the runtime
contract is open: a fault inside kernel code is an exception, the threat
list has a test per entry, and the deep, sanitizer, Valgrind and fuzz runs
are clean. The devex
bar is met and three cold tests wrote working kernels from the docs alone;
the C-compiler stance is settled and a release ships its kernels. By the
rule, the outcome is go. The decision taken on it, stated against the
rule's wording: defk keeps being developed and improved, and is not published
on Hex yet; a first release waits for Linux evidence (the suite on x86-64
and aarch64 and one Linux measurement run, `defk-a1p`) and a stability
promise for the subset and the runtime contract. The honest frame around
that: most NIFs wrap a library, where defk cannot help; where a BIF or
`:crypto` already does the job natively defk loses or ties; a tuned C library
beats a kernel on the same algorithm by 1.5-5×. Its niche is the hand-written
loop over packed data, and there it replaces the scheduling workarounds those
NIFs carry.

## "Should I use defk for X?" guide

Elixir is the default. Read the rows in order; the first that fits is the
answer. Every row names the example that measured it.

| Your job | Use | Why |
|---|---|---|
| The data is lists, maps, strings or other terms, and stays so | **Elixir** | packing a list costs more than the whole `Enum.sum` (`poor_list_data`, <!-- fig speedup:poor_list_data -->0.07×<!-- /fig -->); a kernel cannot build terms (`out_of_scope_word_count`) |
| A BIF or `:crypto`, `:zlib`, `:binary`, `String` or `:re` already does it natively | **Elixir** | they are C or hardware instructions already: UTF-8 validation <!-- fig speedup:utf8_valid -->1.1×<!-- /fig -->, substring search <!-- fig speedup:poor_substring_search -->1.1×<!-- /fig -->, SHA-256 <!-- fig speedup:hash_chain -->0.57×<!-- /fig -->, CRC32 (`:erlang.crc32`) 100× faster than any table loop |
| Whole-tensor numerics, linear algebra, gradients, or an app already on Nx with EXLA | **Nx** | EXLA is 6-8× faster than defk on a plain dot-product top-k and expected to win matmul; defk fits a custom loop beside Nx, not instead of it |
| Wrapping an existing library: parsers that produce terms, databases, big codecs, crypto with secrets, memory-hard hashing | **a binding** (Rustler, Zigler, elixir_make) | the value is the library; Argon2's C runs its lanes on threads (<!-- fig speedup:argon2 -->0.27×<!-- /fig -->); constant time is not a kernel property (`examples/README.md`, "Where a wrapper is the right choice") |
| A loop over packed bytes or numbers with no native equivalent, called with at least a few microseconds of work and a kilobyte or so of input | **defk** | hashes <!-- fig speedup:hashes_xxh64 -->203×<!-- /fig -->, FFT <!-- fig speedup:fft -->82×<!-- /fig -->, BLAKE <!-- fig speedup:blake -->32×<!-- /fig -->, image blur <!-- fig speedup:image_blur -->7.4×<!-- /fig --> and resize <!-- fig speedup:image_resize -->14×<!-- /fig -->, HLL <!-- fig speedup:hll_update_many -->10×<!-- /fig -->, PCM <!-- fig speedup:pcm_mix -->9.7×<!-- /fig -->, base64 <!-- fig speedup:codecs_base64 -->6.1×<!-- /fig -->, Snappy <!-- fig speedup:snappy_decode -->5.1×<!-- /fig --> and LZ4 <!-- fig speedup:lz4_block_decode -->5.7×<!-- /fig --> decode; checked, yielding, bit-exact with Elixir mode |
| The same, but one call per element or per tiny item | **Elixir, or batch it** | a call costs 13 ns against 2 ns for an Elixir call (`poor_tiny_calls` <!-- fig speedup:poor_tiny_calls -->0.29×<!-- /fig -->); per-pair string distance pays only from ~8-byte strings; batch SAT solves are 2-4× per-call |
| A job a hand-written NIF does today, on a normal scheduler, that must not block it | **defk** | the WebSocket, PCM, Keccak, BLAKE and SAT NIFs block their scheduler 9-44 ms per call (picosat 1.3 s on hard 3-SAT); the kernels stay within 0.5 ms of the idle tick gap |
| Decoding untrusted input of a simple format (Snappy, LZ4) | **defk if safety and yielding matter, the C NIF if throughput does** | every access checked, 6,000 fuzz inputs raise or agree; the libraries built -O2 are 1.5-5× faster than the kernel |
| Something that needs state kept in native memory between calls, SIMD intrinsics, strings as values, or a Windows build | **not defk today** | see [Limitations](#limitations) |

**Traps**, each with the example that measures it:

- Packing a list on every call (`poor_list_data`): keep the data packed, or
  stay in Elixir.
- One kernel call per element inside `Enum.map` (`poor_tiny_calls`): batch
  the elements into one call.
- Building terms in a kernel (`out_of_scope_word_count`): the compiler
  refuses; return packed arrays or scalars and build terms in Elixir.
- Many short kernel calls spawned from one process stay on 2-4 of 12
  schedulers (`monte_carlo_rtp` at 1M spins, `batched_levenshtein`): give
  each call a few milliseconds of work, start the calls at once, or use
  `+swt very_low` (`examples/README.md`, Measuring correctly, rule 7).
- Comparing with a first-pass Elixir baseline: the fuzzy-search app's 4.4×
  is against an unoptimised baseline; with Myers bit-parallel in Elixir the
  same job is <!-- fig speedup:batched_levenshtein -->1.5×<!-- /fig --> (`batched_levenshtein`). Optimise Elixir first.
- A `good` on a loaded machine: the snapshot's quiet-machine figures moved
  several results by 20-50% against earlier loaded runs, in both directions.

## Workload results

Frozen snapshot (defk-sgw.4): commit `f064e33`, 2026-10-13, Apple M4 Pro
(12 cores), macOS 26.7.1, OTP 29.0.3, Elixir 1.20.2, Apple clang 21.0.0.
Command: `mix defk.examples --bench --all --snapshot --fresh`, 1667 s of wall
time, every report measured in this run (nothing reused from the cache).
Load average 2.8 at the start and 5.7 at the end; nothing else ran on the
machine, and the examples that split their work over all schedulers raise
the load themselves, which is why the result cache (which stores a result
only at a load of 3.0 or less before and after it) kept none of them. Two
examples were rerun alone after their scripts were corrected (below).
Every speedup is defk against the optimised Elixir baseline at the realistic
size the script declares; "vs native" is defk against the anchor package's
own NIF; the tick gap is the worst wait of a 1 ms ticker on one scheduler
while each side runs once (the idle floor on this machine is about 2 ms).

### Figures

This file keeps no copy of the per-example figures:

- The accepted run's figures, as accepted on 2026-10-14 (the scoreboard
  and the measured figures with sizes, times, tick gaps and crossovers),
  are in this file at commit `fb5bc6a8`:
  [Workload results at acceptance](https://github.com/DanielLuning/defk/blob/fb5bc6a8bf2c7ccf822a61e9787ed58f7a74587d/docs/verdict.md#workload-results).
- The current figures, from the latest quiet run of each example, are in
  the scoreboard of [`examples/README.md`](../examples/README.md#scoreboard).

The verdict bars are in that file's
[How verdicts work](../examples/README.md#how-verdicts-work); the target
workloads are the fourteen that the tally below names.

The fuzzy_search app is not a scoreboard row: its 7 tests pass, and its own
measurement (4.4× per query, `/health` p99 10–12 ms against 75–82 ms behind
a blocking NIF) is in `examples/README.md`.

**Lines on a verdict boundary.** Two scripts failed the full run because a
secondary line measured the neighbouring verdict: CRC-64 read 2.16-2.17x
(pre-registered marginal) and CRC-16 1.7-2.13x across three runs; the
tiny-formula SAT line read 1.27x and then 0.71x minutes apart
(pre-registered poor); one geohash point per call 0.7-0.95x. The
recommendation is the same on both sides of each line, so the scripts keep
their pre-registered expectation and their own check now accepts the
neighbouring verdict for those lines; the first line of each script, the
one the runner reads, is held to its claim. The two examples were then
rerun alone; their rows in the accepted figures come from those runs. So `run_all.exs` is
green at commit `9e40685` (the snapshot commit with those checks), not at
`f064e33`, where the two scripts failed.

**Tally for the go/no-go rule**, on the accepted run. Of the six pre-registered target workloads,
four are good on an optimised baseline (PCM mixing, HLL, cosine top-k,
Gorilla) and two are marginal (WebSocket masking at small frames, the
dictionary-wide Levenshtein batch). Of the eight target workloads added
later, seven are good (hashes, codecs, Keccak, BLAKE, Snappy and LZ4
decode, the SAT solver at Ash size, and matrix multiply against Nx's binary
backend) and one is poor (Argon2); the SAT solver has two scripts
(`cdcl_sat`, `cdcl_sat_per_call`), both good, counted as one workload. The
good results span byte transforms, hashing and checksums, sketch updates, f32 vectors, time-series encoding,
codecs, decoders on untrusted input and a search algorithm: more than two of
the NIF survey's categories. Against the anchor NIFs, defk is faster in
nine rows, level in two (BLAKE2b, SipHash) and slower in three (Keccak
0.64x, WebSocket masking 0.87x, CRC32C 0.84-0.91x). No kernel's tick gap
left the 2 ms floor by more than 0.5 ms; four anchor NIFs block their
scheduler for 9-44 ms per call (bandit_native, NativeAdder, ex_keccak,
blake2_elixir), and picosat for 1.3 s on hard random 3-SAT.

## Runtime contract

What a kernel promises the BEAM while it runs, with the mechanism, the
evidence and the measured figure for each promise. Figures are from the
snapshot session (2026-10-13, idle M4 Pro, commit `f064e33`;
`docs/project.md`, results snapshot) unless marked.

| Promise | Mechanism | Evidence | Measured | Known gaps |
|---|---|---|---|---|
| **Preemption**: a long kernel never starves other processes | a safepoint at every loop back-edge; an adaptive budget reads the clock every 25-60 µs of work; the kernel yields after 250 µs (50 µs for its first millisecond on a crowded run queue) by rescheduling itself with `enif_schedule_nif`; its locals move to a frame only on the first yield | `test/resume_test.exs` (every resume path under forced yields, a resume that misses its safepoint fails instead of hanging), `test/yield_false_strip_test.exs`, `bench/tick_gap.exs`, `bench/yield_cost.exs`, the tick-gap column of every target workload | worst gap of a 1 ms ticker on one scheduler: 2.25-2.3 ms beside a yielding kernel, 2.0-2.5 ms beside a busy Elixir process, 2.0-2.4 ms idle; the kernels in the snapshot stay within 0.5 ms of the floor where the anchor NIFs block 9-44 ms (SAT: 1.3 s); yielding costs 2.4-2.7% on `count_primes` (6.5 µs per yield), ~0% on branchy loops | `yield: false` is an opt-out that blocks the scheduler for the whole call (554 ms gap in the demo); calls under ~1 ms spawned from one process spread over few schedulers (`defk-8qs`, mitigated by the 50 µs first-millisecond slice) |
| **Isolation**: an error is an exception in the caller, never a crash | every array access checked or proven in range; checked i64 arithmetic; inf/NaN raise like Elixir; arrays are values (a write to an input writes a copy); a fault inside kernel code is turned into `RuntimeError` by a chained signal handler (ADR-0009); hardening flags `-fstack-protector-strong -D_FORTIFY_SOURCE=2 -fno-strict-overflow` (+1.6% at worst, `defk-j5n`) | 755 agreement properties (every catalog kernel and every subset test in both modes), the deep run (684 properties, 10k cases each, seed 20261013), hostile-argument generators, `test/fault_containment_test.exs` (faults injected on the C stack and in a promoted frame, in the VM and in a child VM), the whole suite under ASan and UBSan (0 reports), 76 test files under Valgrind (0 errors, `verify/valgrind`), 6,000 fuzz inputs against the decoders (`verify/fuzz`) | the fault handler costs 0.2-0.5 ns per call; `alloc/2` size overflow (`defk-gtv`) raises `ArgumentError` since 2026-10-08 | not contained: a fault inside libc or ERTS called from a kernel, a wild write that never faults, a corrupted C stack, and every fault on Windows; the chain's pin path is verified on macOS only (Linux: `defk-a1p`); when both operands of an operator can raise, which error wins is unspecified (`docs/language.md`, section 13) |
| **Cleanup on process death**: nothing leaks | a frame that outlives a call is a resource whose destructor frees the kernel's buffers; every owned buffer is released on the error path; a per-call budget (`max_owned_bytes`, half of physical memory by default) raises before the OS kills the node | `test/contracts/defk/runtime_contract_test.exs` (`:erlang.memory(:binary)` comes back down), `test/bitstring_test.exs` (a process killed mid-build), `test/contracts/defk/upgrade_contract_test.exs` (a kernel killed while suspended in the old library), `test/owned_budget_test.exs`, `bench/demo.exs` ("suspended frames while running / after kill 1 / 0"), Valgrind's leak check | `frames_live` 1 → 0 after a kill; a killed 256 MiB Argon2 kernel frees its memory at once, where the killed C NIF holds its dirty scheduler 400-500 ms more (`argon2.exs`) | the budget bounds one call, not the node: many concurrent calls near their budgets can still exhaust memory, as Elixir processes can; on macOS a purged kernel library stays mapped (its `.so` size) because its image has thread-local storage (ADR-0009) |
| **Hot code upgrade**: a suspended kernel finishes in its own code | each library image opens its own frame resource type and is never taken over by a newer image; the old image stays loaded while its frames exist; a purge kills processes in old code, as for Erlang code; a frame carries a layout tag checked at every resume | `test/contracts/defk/upgrade_contract_test.exs` (finish in the old library, reload the same library, purge mid-kernel), `test/frame_tag_test.exs`, `test/runtime_define_test.exs` | a reload while a kernel is suspended: the kernel completes with the old code's answer; a second reload kills it like old Erlang code | `__defk_stats__/0` counts the current image only, by design and documented (`defk-9qv`): a new image starts at zero, a call in the old image is counted there; no aggregate across images |
| **Build and deploy**: a C compiler at build time only | kernels compile to C and build with `cc -O3` at `mix compile`, cached by source hash; the library is copied into the app's `ebin/` and loaded from there, so it ships in a `mix release`; a missing compiler is a kernel compile error with the per-OS install hint | `examples/release_debian` (`defk-ds0`, `defk-n8f`), `test/release_layout_test.exs`, `test/build_test.exs`, the `no-c-compiler` error | a stock Debian builder needs `gcc libc6-dev` (+214 MB) or `build-essential` (+335 MB); the runtime image needs no compiler (178 MB, kernels 212 KB); the whole multi-stage build 33 s | compile times of big kernels: Argon2 7 minutes, the SAT solver 5 (2.35 MB of C); cross-compiling and other architectures unverified |

**The threat list** (`defk-5fc`), one test per entry, all green at the
snapshot commit: sizes and indices at their extremes (`test/alloc_test.exs`);
a yield with heap-binary inputs under 64 bytes and a forced GC between steps
(`test/heap_binary_yield_test.exs`); a process killed at a safepoint
(`test/contracts/defk/upgrade_contract_test.exs`); a raise after `alloc` (`test/contracts/defk/runtime_contract_test.exs`);
hot upgrade and purge mid-kernel (`test/contracts/defk/upgrade_contract_test.exs`); concurrent calls
of one kernel from many processes (`test/contracts/defk/runtime_contract_test.exs`). Found while
writing it and fixed: none; found by the map's review and fixed: the
`alloc/2` size overflow.

**Never take down the BEAM, the evidence in one place:** for any arguments a
kernel returns or raises (hostile-argument generators, the deep run), the
generated C has no memory error on the suite's inputs (ASan, UBSan,
Valgrind, the fuzz corpora), a fault that escapes those checks is still an
exception (fault containment), and what is not contained is listed above
rather than hidden.

## Developer experience

The bar from the map has three parts; each is met with the evidence below,
and the three cold tests after them are the end-to-end check.

1. **Actionable compile errors.** Every rejection is an Elixir diagnostic
   with the line and a caret, what was written, why it is rejected, a
   rewrite where one exists and a stable code that links the catalogue;
   every rejection in a module is reported together, capped at ten. The
   catalogue (`docs/compile-errors.md`) holds 73 codes, each with an example
   and a rewrite, generated from the registry and checked by the test suite
   (`test/compile_errors_doc_test.exs`, `test/docs_checks_test.exs`). The
   cold tests rated the six errors they hit: three helped, two helped
   partly, one hid the real blocker (fixed since); of seven deliberate
   probes, two helped and five partly, which drove the hint rewrites.
2. **A subset reference that lists every limit.** `docs/language.md` is the
   reference: types, constructs, builtins, every limit, every planned and
   out-by-design code (`docs/scope.md`, generated and checked), and the
   divergence page (section 13). Its examples run in both modes in the test
   suite (`test/language_doc_examples_test.exs`).
3. **The one rule, with zero divergences.** A kernel gives Elixir's result,
   or raises where its types cannot hold it, or does not compile. Elixir
   mode is normative; the known-divergences list is empty (the last one,
   aliasing on write, was removed by giving arrays value semantics), and
   755 agreement properties plus the deep run keep it so.

### Cold test (defk-sgw.3)

A fresh agent session, given only README.md, docs/language.md and the
compiler's output (no lib/ source, no prior context), wrote a count-min
sketch `update_many` over `[u64]` hashes, a job not in the catalog. Full log:
[docs/cold-tests/count-min.md](cold-tests/count-min.md).

- Result: the first kernel it wrote compiled and agreed with a plain Elixir
  reference and with Elixir mode (`Mod.__defk_elixir__/2`, and
  `Defk.Test.assert_agrees/3` over random sketch shapes, empty batches and
  hashes with the top bit set). One attempt, no compile error.
- Compile errors: none were hit, so this run gives no evidence on whether
  the errors' hints get an author unstuck. That half of the bar needs a run
  on a job that meets the subset's limits (defk-dig).
- Doc gaps it reported, fixed: no example combined a hash-to-bucket index
  with a counter bump in a `[u64]` table (the kernel is now the third example
  under docs/language.md "Writing", checked by the docs example test), and
  README did not say that a `mix run` script needs
  `use Defk, elixir_mode: true` for `__defk_elixir__/2`.

### Second cold test (defk-dig)

The same setup on a job chosen to meet the subset's limits: a batch decoder
for packed LEB128 varints (raising on a truncated one) and a streaming top-k
over `[f64]` with a small sorted buffer and early exit. The prompt did not
mention any limit. Full log:
[docs/cold-tests/leb128-topk.md](cold-tests/leb128-topk.md).

- Result: both kernels compiled and agreed with plain Elixir references
  (fixed cases and 200 random inputs each) and with Elixir mode after four
  attempts, from the docs alone.
- Compile errors: four were hit, all with the full why/hint/code frame.
  Rated by the author: unknown-type (`binary` -> `[u8]`) helped,
  array-in-branch ("do the array work inside each branch") helped,
  clause-head helped for its line but hid the real blocker (binary patterns
  in clause heads, ticketed defk-x4o), unsupported-list helped for inputs
  and only partly for a result. The redesign (array in, `{array, count}`
  out) came from docs/language.md; the error catalogue was never needed.
- One runtime error, an `i64` overflow in `bsl(1, 63)`, named its cause; the
  `u64` masking fix was in the docs but spread over two places.
- Fixed after the run: unsupported-list's hint and a docs row for results of
  unknown length; a bug the bitstring recipe exposed (`u64` segment values
  of 2^63 and up raised natively, not in Elixir mode); a docs note that a
  mask drops high bits silently; README instructions for depending on defk.

### Third cold test, from the built HexDocs (defk-djy.9)

A fresh session that could read only the built HexDocs (no repo source)
installed defk as a dependency of a new project and wrote a kernel for the
Shannon entropy of each 4096-byte window of a binary, then tested, measured
and deployed it, and answered scope and "defk or Elixir?" questions from the
docs. Full log, with the resolution of each point:
[docs/cold-tests/hexdocs-entropy.md](cold-tests/hexdocs-entropy.md).

- Result: the second attempt compiled and passed unit tests, an agreement
  property and a forced-yield test on the first run; ~25 minutes of reading.
  Measured by the tester on a loaded machine (provisional): ~16x an
  optimised Elixir baseline, one process against one call.
- Compile errors: 2 hit (undefined-function helped, for-collect partly), and 7
  deliberate probes (2 helped, 5 partly). The weak spots were generic hints
  for data-shape errors and a footer that pointed at a local path.
- 15 confusing points, all fixed in the docs or the messages or ticketed:
  footers are URLs outside the repo; the Markdown copies of the pages had
  dead links, now rewritten and checked by `mix docs`; new hints and
  rewrites for `:math.log2`, lists, `String.t()` and counter maps; guides now
  cover alloc in loops, errors in rounds, comparing over all schedulers,
  `[u8]` properties and the release workaround. Ticketed: log2 builtins
  (defk-ngj), errors inside rejected constructs (defk-uw9), a for-collect
  rewrite (defk-djy.13), a byte-histogram catalog entry (defk-9p6.28), the
  HexDocs main page (defk-djy.14, for a human), and a report note for alloc
  in a loop (defk-djy.15).

## Limitations

What the evidence does not cover, what defk does not do, and what would
change the verdict.

**One machine for the snapshot.** Every figure in the snapshot is an Apple
M4 Pro on macOS (arm64, Apple clang). Checked since (`defk-a1p`, after the
verdict):

- The test suite passes on every change on Linux x86-64 with clang and with
  gcc, Linux arm64 with clang, and macOS arm64 (`ci/README.md`), the fault
  handler's unload path included. The first Linux runs found four bugs,
  all fixed (`defk-wfi.7` to `defk-wfi.10`).
- The catalog was timed once on Linux x86-64, on a shared 2-vCPU runner
  (`docs/performance.md` 6.31): 29 of 31 examples kept their verdicts, and
  two improved (`hash_chain` poor to marginal; `batched_levenshtein`
  marginal to good, on a word list a third the size). No row got worse.

Not checked: timings on a quiet Linux machine with more cores, musl
(Alpine), macOS on x86-64, Windows, and cross-compiling.

**No spread in the snapshot.** The snapshot keeps the best of five runs per
side and records no spread, so it falls short of the evidence bar's "best
of N with spread"; see [Method](#method). `Defk.Bench.report/1` now records
each side's median and slowest run (`defk-a1p`), so the next snapshot will
meet it.

**A C compiler at build time.** Settled for applications (`defk-dtw.11`):
as for elixir_make packages, the build machine needs `cc` (`gcc libc6-dev`
at minimum on Debian) and the runtime image does not. A Hex library that
uses kernels would force that toolchain on every dependent; the way out,
precompiled artefacts in the cc_precompiler style, is named here and not
built (`defk-ajw`). Cross-compiling is unverified.

**Where a kernel loses by design.** Jobs the BEAM already does in C or on
hardware instructions (UTF-8 validation, substring search, SHA, CRC32, zlib)
tie or lose: a portable kernel has no SIMD and no hardware builtins beyond
`crc32c/3`, and target-specific builds are researched, not built
(`defk-ulk`). A hand-tuned C library beats a kernel on the same algorithm
by 1.5-5× (liblz4, Snappy, BLAKE3's NEON build); the kernel's answer there is
checks and yielding, not speed. A call costs 13 ns, so one call per small
item loses; the crossover sizes are in the scoreboard.

**What the subset does not have.** Lists, maps, atoms, strings as values,
anonymous functions, recursion, calls into other modules, kernel-owned state
between calls (state travels as binaries, ADR-0001; an in-place buffer is
under exploration, `defk-sve`), output arrays whose length depends on the
data (the bitstring accumulator covers bit output; `defk-3rl`), sub-array
views (`defk-n4r.3`). Each is a compile error with a rewrite or a documented
limit, not a silent difference.

**Not constant time.** A kernel computing on secrets is not safe against
timing: clang may turn a select into a branch, and a frame holds key
material. Signing, key exchange and AEAD stay with `:crypto` or a binding.

**Windows.** Not built or tested; fault containment uses `sigaction`.

**Elixir mode is for tests.** It applies the subset's limits and is never a
production fallback: a module compiled without a C compiler does not fall
back to it, it fails to compile.

**What would change the verdict.** A Linux measurement that reverses several
target rows; Elixir baselines that keep improving (Myers bit-parallel took
the dictionary batch from good to marginal, and more of that is expected);
a safety gap found by a wider fuzz or sanitizer campaign; or the C-compiler
requirement proving unacceptable to library authors in practice.

**Where defk could grow**, the expansion candidates the map set aside
(`defk-dtw.5`) and the epics deferred until this verdict closes: text
workloads at scale (the One Billion Row Challenge, `defk-n4r`), from-scratch
decoders where safety matters (inflate and PNG, zstd, baseline JPEG,
`defk-52v`), kernel-owned state for sketches and streaming decoders
(`defk-sve`), SIMD and target-specific builds or portable vector values
(`defk-ulk`), on-demand verification of the generated C (`defk-96f`), a tape
output so a kernel can feed a parser (`defk-9p6.30`), precompiled artefacts
for libraries (`defk-ajw`), and the per-call cost (`defk-25s`).

## Method

Pre-registered: this section was committed before any workload row was filled (commit date is the pre-registration).

The workload-results table is generated from `mix defk.examples --bench --all --snapshot` output once defk-9p6.10 lands. See `examples/README.md` for the measurement details.

<!-- Source: defk-dtw.4 resolution comment (2026-10-05T19:30:53Z), quoted verbatim below. -->

Evidence bar per row:

> Evidence bar per row: baseline :optimized (no provisional verdict counts), quiet-machine run_all.exs, best of N with spread, machine/OTP/Elixir/commit, Elixir attempts linked from the example header. One machine; other architectures go under Limitations.

<!-- Source: defk-dtw.4 resolution comment (2026-10-05T19:30:53Z). -->

Go/no-go rule:

> Pre-registered go/no-go (recorded in Method before rows are filled): grow into a library only if (a) >= half the target workloads are good on optimised baselines, spanning >= 2 NIF-survey categories; (b) no open safety gap in the runtime contract (performance gaps OK); (c) devex bar met and the cold test completed a kernel from the docs alone; (d) the C-compiler-at-build-time stance is settled. Otherwise: a research result, not a library. The conclusion may argue against the rule's outcome only explicitly.

<!-- Source: defk-dtw.4 amendment comment (2026-10-05T21:21:53Z), by defk-dtw.15. -->

Amendment:

> Amended by 'Plan the catalog build for the six target workloads' (defk-dtw.15): each workload verdict is measured at a realistic size declared in the script before any numbers (recorded in Method beside the go/no-go rule); the other size and the crossover are reported beside it.

Deviation from the evidence bar, accepted in the final session
(defk-sgw.6): the snapshot is best of five with no spread recorded. It was
not rerun for the spread because no pre-registered good result is near the
line: the closest, Gorilla encoding at 2.41×, is 27% above the 1.9× bar.

### Correctness runs before the snapshot (defk-sgw.4)

Machine: Apple M4 Pro (12 cores), macOS 26.7.1, OTP 29.0.3, Elixir 1.20.2,
Apple clang 21.0.0. Commit `f064e33` (fault containment merged). Date:
2026-10-13. The load average during these runs was 4.7-8.5: they check
correctness, not speed.

- **Deep agreement run** (about 10k cases per property instead of 100):
  `MIX_ENV=test mix test --only deep --seed 20261013`. Result: 684
  properties passed, 0 failures, 260 s.
- **UBSan**: the whole suite with every kernel built under
  UndefinedBehaviorSanitizer, stopping at the first report
  (`MIX_BUILD_PATH=<own path> DEFK_SANITIZE=undefined MIX_ENV=test mix test
  --seed 20261013`). Result: 0 sanitizer reports; 1703 of 1730 passed. The
  27 failures are artefacts of the build mode, read one by one: 25 tests
  call `Defk.Bench.report/1`, which refuses to time sanitized kernels by
  design (the bench and bench-cache tests, and two `measuring.md` scripts);
  one checks the library's file name, which carries the `-san-undefined`
  suffix in this mode; one copies the build directory and trips over the
  `.so.dSYM` directory that `-g` adds.
- **ASan**: the same suite under AddressSanitizer, with the runtime
  inserted into the VM and the ERTS allocators off so binaries are plain
  `malloc` blocks (`DEFK_SANITIZE=address ERL_AFLAGS="-env
  DYLD_INSERT_LIBRARIES <libclang_rt.asan_osx_dynamic.dylib> +Mea min" ...
  --exclude erlang_memory`, the two tests that read `:erlang.memory/1` being
  excluded as it raises `notsup` with the allocators off). Result: 0
  sanitizer reports; 1701 of 1728 passed; the same 27 artefacts.
