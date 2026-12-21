# Performance on the BEAM: what is fast, what isn't, and how to fix it

A living guide to what we have measured about speed on the BEAM, in plain
Elixir and in defk kernels. It is written for defk's maintainers first and
users second: read it before you measure something, so you don't re-measure
what we already know or repeat a mistake we already made.

Elixir is the default (see [Purpose](../README.md#purpose-help-elixir-not-compete-with-it)).
Most of this guide is about making Elixir fast. A defk kernel is the answer
only where a well-optimised Elixir solution still falls clearly short.

## How to read an entry

Each entry has:

- **the claim**, in one sentence (the heading and the first line);
- **numbers** and the **conditions** they hold under;
- a small **sketch** of the fast and the slow spelling, taken from the source;
- the **source** (example file, ticket, commit) so you can re-check it;
- where the catalog stores a row of the same quantity (same size, same two
  sides), a **current** line with the stored figures, which `mix defk.docs`
  fills from `examples/scoreboard.json`. A stored sweep point is not
  repeated: the line points to `examples/scoreboard.json`;
- a **status**:
  - *measured*: a recorded run with no load noted. Most of these are single
    runs or a few runs on a developer machine, not a quiet-machine snapshot;
  - *provisional*: the source says the machine was loaded (other agents'
    builds and benchmarks running). Re-check against the quiet-machine
    snapshot (`defk-sgw.4`) when it lands;
  - *superseded*: replaced by a later result, which the entry names.

Unless an entry says otherwise, the machine is an M-series Mac (12
schedulers, performance and efficiency cores), OTP 29 and Elixir 1.20, and
the kernels are built by Apple clang. Times are best of N runs from
`Defk.Bench` or the example's own timer. Numbers are tied to these versions:
when OTP or Elixir changes, re-check the entries you rely on.

The typed figures in an entry are that entry's own run, under its
conditions, and they stay as they were measured: the entry's reasoning
rests on them. When they differ from the current line, the current line is
the catalog's figure; the typed one is the record of the run.

Commits are the last commit that touched the source file when this guide was
written. Example headers are the primary record; this guide points at them
and does not replace them. Nothing here was re-measured for the guide.

### Keeping it alive

When a workload, example or ticket teaches you something about speed, add or
update the entries here, **including what didn't help**. Give the numbers,
the conditions and the source; mark loaded runs provisional; never write a
number you did not measure or cannot cite. When a result is replaced, keep
the old entry, mark it superseded and say by what.

## Contents

1. [Measuring honestly](#1-measuring-honestly)
2. [Fast Elixir on binaries and numbers](#2-fast-elixir-on-binaries-and-numbers)
3. [BIFs and OTP libraries that are already native](#3-bifs-and-otp-libraries-that-are-already-native)
4. [Parallelism and schedulers](#4-parallelism-and-schedulers)
5. [The NIF boundary](#5-the-nif-boundary)
6. [Making a defk kernel fast](#6-making-a-defk-kernel-fast)
7. [When a hand-written or wrapper NIF is still the answer](#7-when-a-hand-written-or-wrapper-nif-is-still-the-answer)
8. [Myths we disproved and open questions](#8-myths-we-disproved-and-open-questions)

---

## 1. Measuring honestly

The rules are in [examples/README.md, "Measuring correctly"](https://github.com/DanielLuning/defk/blob/main/examples/README.md#measuring-correctly).
These entries are the evidence behind them.

### 1.1 Measure the Elixir alternatives; don't assume which is fastest

Spellings that look equivalent are not: `Enum.sum/1` is not just
`:lists.sum/1`, and `Enum.reduce/3` with a float accumulator is the slowest.

- **Numbers:** sum of 1M floats: `Enum.sum/1` 4.6 ms, `:lists.sum/1` 4.9 ms,
  tail recursion 5.0 ms, `Enum.reduce/3` from `0.0` 7.2 ms. Clamp of 1M
  floats: `Enum.map` with `min/max` 8.2 ms, body recursion 13.2 ms, a `for`
  comprehension 14.6 ms, guard clauses 14.7 ms.
- **Conditions:** 1M floats; load not recorded.
- **Source:** [`poor_list_data.exs`](https://github.com/DanielLuning/defk/blob/main/examples/poor_list_data.exs), [`poor_tiny_calls.exs`](https://github.com/DanielLuning/defk/blob/main/examples/poor_tiny_calls.exs) (commit 9116a42).
- **Status:** measured.

<!-- defk-example run: totals = [1.5, 2.5, 4.0]; readings = [-20.0, 5.0, 95.0] | defs: defp clamp_by_guards(x) when x < -10.0, do: -10.0; defp clamp_by_guards(x) when x > 90.0, do: 90.0; defp clamp_by_guards(x), do: x -->
```elixir
# fast
Enum.sum(totals)
Enum.map(readings, &min(max(&1, -10.0), 90.0))
# slow
Enum.reduce(totals, 0.0, &(&1 + &2))
for x <- readings, do: clamp_by_guards(x)
```

### 1.2 Keep shared inputs where a real app keeps them, not on the benchmark process's heap

A large input on the timing process's heap is copied by every major GC, and
that cost lands on whichever side triggers the GC.

- **Numbers:** `geo_nearest`: 500k tuples on the heap let GC triple the
  Elixir time, inflating defk's lead from 13x to 44x. `gorilla_encode`: a
  1M-point list on the heap doubled defk's time (~28-44 ms against 12.6-14.6
  ms from `:persistent_term`). `pcm_mix`: 1 s chunks measured 10 ms instead
  of 4 ms with the chunks on the heap.
- **Conditions:** geo_nearest load not recorded; gorilla_encode and pcm_mix under load.
- **Source:** [examples/README.md](https://github.com/DanielLuning/defk/blob/main/examples/README.md#measuring-correctly) rule 4, [`geo_nearest.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geo_nearest.exs) (baf7d5f), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs) (a28db62), [`pcm_mix.exs`](https://github.com/DanielLuning/defk/blob/main/examples/pcm_mix.exs) (6b894ed).
- **Status:** measured (geo_nearest); provisional (gorilla_encode, pcm_mix).

<!-- defk-example run: records = [1, 2]; points = [3, 4] | defs: defp build_index(points), do: points -->
```elixir
# fast: built once, read by every request
:persistent_term.put(:geo_idx, records)
idx = :persistent_term.get(:geo_idx)
# slow: the index is a variable on the benchmark process's heap
idx = build_index(points)
```

Also keep only the last result of a repeated job (`Enum.reduce(blocks, nil, fn s, _ -> f.(s) end)`): a held list of results makes every GC walk it (`gorilla_encode.exs`).

### 1.3 A forced full GC leaves the caller's input list in the young heap

`Defk.Bench` used to run `:erlang.garbage_collect()` before each timed run. A
full sweep copies the live data into the new young heap (`old_heap_size` 0
afterwards), so a big input list sat there and a minor GC inside the timed
run copied it into the old heap. Low-allocating sides (a kernel) paid it only
sometimes. Fix: `Defk.Bench`'s pre-run step (`settle/0`) follows the full sweep with a minor GC
(`:erlang.garbage_collect(self(), type: :minor)`), which promotes the live
data, so the timing starts with the inputs in the old heap, for every side.
A second full sweep does not do it (verified: `old_heap_size` stays 0), and
the "second GC" in the ticket has to be a minor one.

- **Numbers:** 100k-element u64 list (~394k words). Before the fix
  `hll_update_many` defk side 0.44-0.46 ms in the report (best of 5) but
  1.08-1.11 ms in the sweep (best of 3, 3 of 3 runs): 3.2-3.3x instead of
  7.6-7.9x. After: 0.36-0.39 ms report, 0.36-0.40 ms sweep: 8.7-9.8x in
  both, the Elixir side unchanged (3.5 ms). Promotion, from
  `process_info(self(), :garbage_collection_info)` in a fresh process with a
  list built inside it: after full sweep alone `old_heap_size` 0; after full
  sweep + minor GC `old_heap_size` equals `:erts_debug.flat_size(list)` (3940,
  393754 and 3937504 words for 1k, 100k and 1M elements), unchanged by the
  later minor GCs of the timed run (`min_heap_size` 233 and 1M, default
  `fullsweep_after` all alike). Counter-case: `fullsweep_after: 0` makes every
  GC a full sweep, so nothing is ever promoted; the bench process does not
  set it. Two full sweeps in a row: old heap still 0, no promotion.
- **Conditions:** M-series Mac, 12 schedulers, OTP 29, load average ~8 (other
  agents' suites and benchmarks running), so provisional. Before and after
  alternated in the same session, three runs each.
- **Test:** `test/bench_test.exs` counts words, not time: after `settle/0` the
  old heap holds the list and minor GCs in a churning fun leave it unchanged;
  after a full sweep alone the same churn copies it.
- **Scope:** the heap state is now the one of long-lived inputs. A list built
  just before the call is young, and a caller that builds its input per call
  pays the copy on both sides; the examples that run their own
  `:erlang.garbage_collect()` loops (not through `Defk.Bench`) are unchanged.
- **Current:** the stored row at 100k: Elixir <!-- fig elixir_ms:hll_update_many -->3.25 ms<!-- /fig -->, defk
  <!-- fig defk_ms:hll_update_many -->0.316 ms<!-- /fig -->, <!-- fig speedup:hll_update_many -->10×<!-- /fig -->.
- **Source:** `defk-9p6.27`, `defk-9p6.15` comment 2026-10-10, [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs), `lib/defk/bench.ex`.
- **Status:** provisional (loaded machine); the mechanism is verified by heap counters, not by wall time.

### 1.4 Give a process that holds a chunk's lists a heap big enough for them

Without it the Elixir side regrows its heap after every forced GC.

- **Numbers:** `pcm_mix` Elixir 3.4 ms instead of 2.7 ms at 10 ms chunks,
  4-10 ms instead of 2.5 ms at 1 s chunks; the Membrane plugin 40-70 ms
  without it, ~20 ms with it.
- **Conditions:** under load; `min_heap_size` 32 MB, applied to every side.
- **Current:** the stored Elixir sides, with the heap: <!-- fig elixir_ms:pcm_mix -->2.65 ms<!-- /fig --> at 10 ms
  chunks, <!-- fig elixir_ms:pcm_mix_1s -->2.62 ms<!-- /fig --> at 1 s chunks.
- **Source:** [`pcm_mix.exs`](https://github.com/DanielLuning/defk/blob/main/examples/pcm_mix.exs) (6b894ed), `defk-9p6.14` comment 2026-10-10.
- **Status:** provisional.

```elixir
Process.flag(:min_heap_size, 4_000_000)   # words, ~32 MB
```

### 1.5 Compare like with like: parallel against parallel, one process against one call

One process of Elixir against one kernel call overstates defk when the
Elixir job can use every scheduler.

- **Numbers:** `image_blur`: one process against one call 26-29x (Elixir
  141-160 ms, defk 5.4-5.8 ms); both sides in 12 row bands 3.8-4.2x (Elixir
  9.1-9.9 ms, defk 2.3-2.5 ms). `rolling_stats`: one call ~34x (65 vs 1.9 ms);
  12 chunks each 5.0-7.8x (Elixir 10.8-11.7 ms, defk 1.5-2.3 ms).
  `geo_nearest`: 14x over one Elixir process, 3.2-3.9x over Elixir on all
  schedulers.
- **Conditions:** image_blur and rolling_stats under load.
- **Current:** the stored rows, both sides in parallel: `image_blur` <!-- fig speedup:image_blur -->7.4×<!-- /fig -->
  (Elixir <!-- fig elixir_ms:image_blur -->9.62 ms<!-- /fig -->, defk <!-- fig defk_ms:image_blur -->1.30 ms<!-- /fig -->); `rolling_stats` Elixir
  in 12 chunks <!-- fig elixir_ms:rolling_stats -->10.3 ms<!-- /fig -->, defk in one call <!-- fig defk_ms:rolling_stats -->1.09 ms<!-- /fig -->,
  <!-- fig speedup:rolling_stats -->9.4×<!-- /fig -->; `geo_nearest` over Elixir on all schedulers <!-- fig speedup:geo_nearest -->3.2×<!-- /fig -->.
- **Source:** [`image_blur.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_blur.exs) (4355011), [`rolling_stats.exs`](https://github.com/DanielLuning/defk/blob/main/examples/rolling_stats.exs) (7bfbe4c), [`geo_nearest.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geo_nearest.exs) (baf7d5f), `defk-9p6.6`, `defk-9p6.7`, `defk-9p6.8`.
- **Status:** provisional (image_blur, rolling_stats); measured (geo_nearest).

### 1.6 Give both sides the same algorithm; a better Elixir algorithm can flip the verdict

- **Numbers:** `batched_levenshtein` was pre-registered as good. With Myers
  bit-parallel on both sides and Elixir chunked over all schedulers it is
  0.86-0.99x (Elixir 3.9-4.2 ms, defk 4.3-4.6 ms at 234k words): poor.
  `fuzzy_search`: the early cut-off gained 1.9x in Elixir (112 -> 60 ms per
  query) but 1.5x in the kernel (20.4-20.8 -> 13.6-13.8 ms), so the gap went
  from 5.4x to 4.4x (quiet re-measure, `defk-klw`; 4.2x under load). Then
  Myers bit-parallel with a length bound and a score bound on both sides
  (`defk-l2g`): Elixir 60 -> 10.9-11.1 ms (5.5x), defk 13.7 -> 4.6-4.7 ms
  (3.0x), so the gap went from 4.4x to 2.3-2.4x; still good, by a smaller
  margin. Under load 2.4-2.6x the req/s of Elixir; the blocking build's
  `/health` p99 fell from 75-82 to 18-20 ms, as each query blocks ~4 ms
  instead of ~13. `geo_nearest`'s coarse-grid prefilter: Elixir 0.14 ms,
  defk 0.017 ms (8x), against 3.2-3.9x for the full scan.
- **Conditions:** batched_levenshtein under load; fuzzy_search's "before" numbers under load (load average 5-90), its cut-off numbers on a quiet machine (2026-10-13), its Myers numbers under load (load average 4-7, 2026-10-15).
- **Current:** the stored rows: `batched_levenshtein` at 234k words <!-- fig speedup:batched_levenshtein -->1.5×<!-- /fig -->
  (Elixir <!-- fig elixir_ms:batched_levenshtein -->4.21 ms<!-- /fig -->, defk <!-- fig defk_ms:batched_levenshtein -->2.73 ms<!-- /fig -->);
  `geo_nearest`, the full scan, <!-- fig speedup:geo_nearest -->3.2×<!-- /fig -->.
- **Source:** [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs) (27b5a8c), `defk-9p6.11`; [`fuzzy_search/README.md`](https://github.com/DanielLuning/defk/blob/main/examples/fuzzy_search/README.md) (4b8d17d), `defk-8i4`, `defk-klw`, `defk-l2g`; [examples/README.md](https://github.com/DanielLuning/defk/blob/main/examples/README.md) geo_nearest row.
- **Status:** provisional (batched_levenshtein, fuzzy_search Myers); measured (fuzzy_search DP cut-off, geo_nearest grid).

### 1.7 Load makes numbers provisional, and some differences are noise

- **Numbers:** under load a 1 ms ticker on one scheduler never reads below
  ~2 ms, for every side (cosine_topk, hll_update_many, gorilla_encode). Code
  layout alone moves a kernel about ±3% (count_primes yielding 177 vs 180-182
  ms, with `count_primes_via_call` moving the other way; measured on a quiet
  machine in 1.10). Verdicts near a
  line flip run to run: `poor_substring_search` 1.03-1.11x read 1.0x on the
  scoreboard; `codecs` hex 2.02-2.04x read marginal on a slow run (3.6x
  since `defk-upc`, 6.2, so no longer near the line);
  `gorilla_encode` 1.96-2.38x was marginal in 1 run of 8.
- **Conditions:** loaded runs (load average 5-90 across sessions).
- **Current:** the stored `codecs_hex` row at 1 MB: <!-- fig speedup:codecs_hex -->4.4×<!-- /fig -->.
- **Source:** `defk-wnu` (1.10), `defk-9p6.24` (closed: `Defk.Bench` verdicts have a 5% tie band below each threshold), `defk-9p6.13`/`.15`/`.16` comments.
- **Status:** provisional.

What to do: interleave the variants in one VM, alternate which goes first,
take best of 5 per round over several rounds, and report the run medians and
the range ([`bench/float_checks.exs`](https://github.com/DanielLuning/defk/blob/main/bench/float_checks.exs) is the
pattern). Don't assert wall-clock times in unit tests (`defk-m4b`), and run
examples one at a time (`mix defk.examples --bench` does). A difference of
up to 4% between two builds of an integer kernel can be code layout alone
(1.10): claim it only when it is larger than the kernel's layout range from
`bench/layout_noise.exs`, or when it holds across several layouts.

### 1.8 Measure responsiveness with a ticker on one scheduler, and read the floor

`Defk.Bench.TickGap` (`responsiveness: true` in `Defk.Bench.report/1`) runs
a 1 ms ticker on one scheduler while each side runs once and reports the max
and p99 gap. A result at the ticker's floor says "not worse", not "yields":
`ws_masking`'s kernel shows 0.44 ms because the whole 16 MiB call fits inside
one tick. One run of a short job gives only 15-45 ticks, so p99 equals max
(`gorilla_encode`).

- **Source:** `lib/defk/bench/tick_gap.ex`, [`bench/tick_gap.exs`](https://github.com/DanielLuning/defk/blob/main/bench/tick_gap.exs), [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs) (2ae646a), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs).
- **Status:** measured (method).

### 1.9 Tests: `assert x, message` builds the message every time; a kill timed by polling loses to a 1 ms copy

ExUnit's `assert/2` is a function, so its message is built on every call,
passed or not. In a property's inner loop that is most of the run.

- **Numbers:** the linear-facts soundness properties (300 cases, ~830
  inputs each) built a `Macro.to_string/1` message per input: the overflow
  property took 3.4-3.8 s over four seeds, of which compiling the 300
  kernels was 0.2 s. With the message built only on failure
  (`if not ok, do: flunk(...)`), 0.39 s; on 2 schedulers (`+S 2:2`, an
  estimate of the 2-vCPU CI runner) 3.5 s became 0.37 s, and the bounds
  property 1.3 s became 0.23 s. The CI runner had hit ExUnit's 60 s timeout
  with the old spelling (full suite, `max_cases: 8` on 2 vCPU).
- **The kill:** a forced-yield copy of 64 MiB in 1 MiB strips takes ~1 ms
  once the allocator is warm (24 ms the first time), so a test that polls
  every millisecond for the frame and then kills found the call still
  running in 1 of 50 tries. Having the call send a message as it starts and
  suspending it at once stops it at its first or second yield (8,000 of
  8,000 tries, the latest at yield 11 of 64, on 12 and on 2 schedulers at
  load up to ~30).
  `:erlang.suspend_process/1` returns once the suspension has taken effect,
  which a running process does at its next yield. Stepping a process with
  resume-then-suspend does not work: a suspend that arrives before the
  process is scheduled in takes effect before it runs any code, so under
  load it made no progress for 30 s.
- **Conditions:** M-series Mac, 12 schedulers unless noted, Elixir 1.20.2,
  OTP 29; load 2-12 for the property timings, 16 busy loops added for the
  kill runs, so provisional.
- **Source:** `defk-1ub`, [`test/linear_facts_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/linear_facts_test.exs), [`test/strip_copies_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/strip_copies_test.exs).
- **Status:** provisional.

### 1.10 Code layout alone moves an integer kernel up to 4%; float loops move less

The same kernel, built 8 times with only its addresses moved (an unused
function of 0 to 48 bytes put before it), runs at different speeds. The
first build, measured under two more labels, is the control: its three
medians differ by sampling noise only.

- **Numbers:** 15 interleaved rounds, best of 3 per round, medians of the
  round-bests; the layout range is the slowest build's median over the
  fastest's, minus 1:

  | kernel | time | layout range (8 builds) | same-build range (3 labels) |
  |---|---|---|---|
  | `count_primes(300_000)` | 31.5-32.6 ms | 3.6% | 0.8% |
  | `count_primes_via_call(300_000)` | 31.7-32.7 ms | 2.9% | 0.2% |
  | `count_primes_early(1_000_000)` | 34.6-35.9 ms | 3.6% | 2.1% |
  | `sum`, 1M `[f64]` | 479-488 us | 1.9% | 0.8% |
  | `dot`, 2 x 1M `[f64]` | 495-501 us | 1.2% | 1.2% |

  The integer loops move more than their control; pad 40 made
  `count_primes` about 3% faster than pad 0 in 10 of the 11 rounds outside
  a slow stretch. The float loops' range is near their control's. Rounds 8-11 were
  8-10% slower for every build at once (the machine, not the layout); the
  interleaving puts that on all builds alike, so the medians hold.
- **What did not help:** nothing tried yet. `-falign-loops=64` and
  `-falign-functions=64` are accepted by Apple clang 21 on arm64 and emit
  64-byte alignment; whether they shrink the range, and what they cost, is
  `defk-w8r.4`.
- **Conditions:** M-series Mac, one process, other processes 0.65-0.67
  cores (quiet), one run, 2026-10-26.
- **Source:** [`bench/layout_noise.exs`](https://github.com/DanielLuning/defk/blob/main/bench/layout_noise.exs), `defk-wnu`.
- **Status:** measured, one run.

---

## 2. Fast Elixir on binaries and numbers

### 2.1 Append to a binary accumulator instead of building a list and packing it

`<<acc::binary, x::float-64-native>>` is optimised in place by the runtime,
and it avoids boxing every float result and the cons cells. Building a list
and packing it afterwards is the slowest option.

- **Numbers:** rolling mean/stddev of 1M samples, one process: two float
  lists (cons, reverse) ~100-110 ms; the same then packed with iodata
  ~335-370 ms (3x worse); two binary accumulators ~62-68 ms; plus 4 windows
  per step ~53-60 ms. (The first pass measured 308 ms inside `Defk.Bench`, GC
  and load dependent.)
- **Conditions:** 1M samples, window 60, best of 7, under load.
- **Source:** [`rolling_stats.exs`](https://github.com/DanielLuning/defk/blob/main/examples/rolling_stats.exs) (7bfbe4c), `defk-9p6.6`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, a function head with its arguments elided -->
```elixir
# fast: sliding sums over two cursors into one binary, results appended
walk(<<v::float-64-native, rest::binary>>, <<old::float-64-native, trail::binary>>, w, s, q, means, stds)
#   ... s = s + v - old; means = <<means::binary, m::float-64-native>>
# slow: a list of floats, reversed, then packed
for x <- :lists.reverse(acc), into: <<>>, do: <<x::float-64-native>>
```

### 2.2 Handle several items per recursion step

One bigger match and several appends per step beat one item per step.

- **Numbers:** packing 100k u64s into a binary: append 4 at a time 0.28 ms,
  1 at a time 1.1 ms, comprehension `into: <<>>` 2.4 ms, `Enum.map` +
  iodata 2.3 ms. `gorilla_encode`: one point per append is ~3x slower to pack
  than four. `rolling_stats`: 4 windows per step ~53-60 ms against ~62-68 ms.
- **Conditions:** under load.
- **Source:** [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs) (070a179), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs) (a28db62), [`rolling_stats.exs`](https://github.com/DanielLuning/defk/blob/main/examples/rolling_stats.exs).
- **Status:** provisional.

<!-- defk-example skip: a fragment, one clause of pack/2 beside the comprehensions it replaces -->
```elixir
# fast
defp pack([a, b, c, d | t], acc),
  do: pack(t, <<acc::binary, a::unsigned-64-native, b::unsigned-64-native,
                c::unsigned-64-native, d::unsigned-64-native>>)
# slow
for h <- hashes, into: <<>>, do: <<h::unsigned-64-native>>
hashes |> Enum.map(&<<&1::unsigned-little-64>>) |> IO.iodata_to_binary()
```

### 2.3 Walk binaries with patterns; avoid `:binary.at/2` random access

- **Numbers:** `image_blur` 1080p: a first pass reading 9 neighbours with
  `:binary.at/2` per pixel ~780-830 ms; a sliding three-row binary walk ~140
  ms in one process. Grayscale by binary comprehension 8 ms, by list
  accumulation + `list_to_binary` 23-59 ms. `image_ops` resize: `:binary.at`
  on the whole frame 42-43 ms, `binary_part` source rows + iodata rows
  17.6-18.4 ms; YUV420: `:binary.at` chroma 103-107 ms, row pairs walked with
  binary patterns 55-70 ms.
- **Conditions:** image_blur under load; image_ops load not recorded.
- **Source:** [`image_blur.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_blur.exs) (4355011), [`image_ops.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_ops.exs) (7f0904d).
- **Status:** provisional (image_blur); measured (image_ops).

<!-- defk-example run: rgb = <<1, 2, 3, 4, 5, 6>>; px = :binary.copy(<<7>>, 64); y0 = 1; stride = 8; gray = :binary.copy(<<9>>, 64); yy = 1; xx = 1; w = 8 -->
```elixir
# fast
for <<r, g, b <- rgb>>, into: <<>>, do: <<div(77 * r + 150 * g + 29 * b, 256)>>
row0 = binary_part(px, y0 * stride, stride)   # then :binary.at(row0, a)
# slow
for dy <- -1..1, dx <- -1..1, reduce: 0, do: (acc -> acc + :binary.at(gray, yy * w + xx))
```

What didn't help in `image_blur`: a separable blur in 16-bit rows (~124-180
ms against ~111 ms for the walk), and iodata or byte-list output (113 vs 111
ms).

### 2.4 Keep integers below 2^59: split 64-bit work into 32-bit halves

Integers above about 2^59 are bignums on the BEAM, allocated on the heap, and
every 64-bit multiply makes a 128-bit value before the mask. Two 32-bit
halves keep every value a small integer.

- **Numbers:** Keccak-256 per 32-byte message: 25 lanes as 64-bit integers
  ~50-62 us, lanes as two 32-bit halves ~2.6-2.9 us (about 20x). CRC-64: one
  integer goes bignum and is 10x slower than two halves. Gorilla encode
  (1,000 x 100 points): 64-bit float patterns as bignums 15.1-15.6 ms, 32-bit
  halves with 256-entry zero-count tuples 4.8-4.9 ms. Pure-Elixir 64-bit
  hashes (xxHash64, Murmur3, SipHash) run at 0.01-0.12 GB/s.
- **Conditions:** keccak, geohash_crc, hashes load not recorded; gorilla under load.
- **Source:** [`keccak.exs`](https://github.com/DanielLuning/defk/blob/main/examples/keccak.exs) (f81c2cd), [`geohash_crc.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geohash_crc.exs) (ad7b46b), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs) (a28db62), [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs) (0bc56d4).
- **Status:** measured; gorilla provisional.

<!-- defk-example run: crc64_halves("abc", 0, 0); crc64_whole("abc", 0) | defs: @t64_hi List.to_tuple(List.duplicate(0, 256)); @t64_lo List.to_tuple(List.duplicate(0, 256)); @t64_whole List.to_tuple(List.duplicate(0, 256)); defp crc64_halves(<<>>, hi, lo), do: {hi, lo}; defp crc64_whole(<<>>, crc), do: crc -->
```elixir
# fast: CRC-64 state in two small halves
defp crc64_halves(<<b, rest::binary>>, hi, lo) do
  idx = band(bxor(lo, b), 255)
  crc64_halves(rest, bxor(hi >>> 8, elem(@t64_hi, idx)),
               bxor(bor(lo >>> 8, band(hi, 0xFF) <<< 24), elem(@t64_lo, idx)))
end
# slow: one integer, a bignum above 2^59
defp crc64_whole(<<b, rest::binary>>, crc),
  do: crc64_whole(rest, bxor(elem(@t64_whole, band(bxor(crc, b), 255)), crc >>> 8))
```

When 32-bit values suffice the JIT is fast: CRC32C by slicing-by-8 runs at
1.6 GB/s in Elixir, and a kernel with the same tables is only 1.39-1.65x
ahead (`hashes.exs`). The `crc32c/3` builtin changes that (6.21).

### 2.5 Bit syntax does not beat `bsr`/`band` for splitting a bignum

- **Numbers:** HLL fold at 100k hashes: `<<b::size(^p), w::size(^bits)>> = <<h::64>>` 4.0 ms against `bsr`/`band` 3.3 ms (parity at 10k).
- **Conditions:** under load.
- **Source:** [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs) (variant E4), `defk-9p6.15`.
- **Status:** provisional.

### 2.6 The JIT's 32-bit append loop beats 64-bit words

Widening a byte loop to 64-bit words makes it slower: the bigger append and
the word-wide integers cost more than the halved iteration count.

- **Numbers:** WebSocket masking, ns per frame at 125 B / 1 KiB / 1 MiB:
  Bandit's 32-bit loop 184 / 991 / 926,375; 64-bit words appended 335 / 1,888
  / 1,920,625; binary comprehension over 64-bit words 373 / 1,775 /
  1,844,625; 64-bit words as a list, joined 449 / 3,042 / 3,767,000. XOR as
  one big integer (`:binary.decode_unsigned`): 299 ns at 125 B, 58,422 ns at
  64 KiB, and a 1 MiB frame did not finish in two minutes.
- **Conditions:** best of 7 interleaved rounds, under load (load average ~15).
- **Source:** [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs) (2ae646a), `defk-9p6.12`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, one clause of b32/3 beside the comprehension it replaces -->
```elixir
# fast (about 1 GB/s)
defp b32(<<h::32, r::binary>>, m, acc), do: b32(r, m, <<acc::binary, bxor(h, m)::32>>)
# slow
for <<w::64 <- head>>, into: <<>>, do: <<bxor(w, m64)::64>>
```

See 3.6 for the one Elixir spelling that beats the 32-bit loop.

### 2.7 Choose the algorithm that fits small integers: Myers bit-parallel Levenshtein

For one short query (up to 62 bytes, so the bit vectors stay small
integers) against many words, Myers/Hyyrö bit-parallel distance in plain
Elixir is about 10x the row DP.

- **Numbers:** 234k words: per-pair DP 179 ms; DP with the query row built
  once 157-158 ms; Myers over binary words 28.1 ms; Myers over charlists 18.9
  ms; plus a branch-free score step 16.3 ms; candidates in one
  `:persistent_term` tuple 16.0 ms; in 12 chunks 3.6-4.2 ms. A binary
  comprehension walk was 56.9 ms. In `fuzzy_search` (top-k with a cut-off)
  Myers over charlists was 18.6-19.0 ms per query against 60-62 ms for the
  DP with cut-off; adding the length pre-filter made it slower, 22.4-23.0
  ms, because `length/1` walks the word; adding the score cut-off too, 12.7-13.6
  ms; the same over binary words, 11.9-12.2 ms; plus the branch-free score
  step, 11.5-11.6 ms (shipped). In the defk kernel the branch-free step and
  `wrap64/1` on the checked addition measured the same as the plain form.
- **Conditions:** under load (fuzzy_search: load average 4-14, 2026-10-15).
- **Source:** [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs) (27b5a8c), `defk-9p6.11`; [`fuzzy_search/README.md`](https://github.com/DanielLuning/defk/blob/main/examples/fuzzy_search/README.md), `bench/elixir_variants.exs` variants 7 and 11-14, `defk-l2g`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, the loop body is elided (...) -->
```elixir
# fast: walk a charlist; branch-free score
defp mc([c | rest], peq, mask, hi, pv, mv, score) do
  eq = elem(peq, c)
  xh = bxor((eq &&& pv) + pv, pv) ||| eq
  # ... ph, mh ...
  score = score + (ph >>> (m - 1) &&& 1) - (mh >>> (m - 1) &&& 1)
# slow: binary walk, or a cond for the score
defp mb(<<c, rest::binary>>, ...)
cond do (ph &&& hi) != 0 -> score + 1; (mh &&& hi) != 0 -> score - 1; true -> score end
```

Charlists are cheaper to walk than `<<c, rest::binary>>` here (18.9 vs 28.1
ms for Myers; no difference for the DP, 157 vs 158 ms). That holds for a full
walk. When a cut-off stops most words early and a length bound needs each
word's length first, binary words win: `byte_size/1` is free, where
`length/1` walks the charlist (`fuzzy_search`: 11.9-12.2 vs 12.7-13.6 ms).

### 2.8 Row DP layouts: tail-recursive list rows win

- **Numbers:** `fuzzy_search`, ms per query: list rows by tail recursion
  60-62; `Enum.reduce_while` over the word 66-69; words as binaries 66-67;
  `:lists.min/1` for the row minimum 69-70; rows as tuples 79-82; rows as
  `:array` 287-288; rows as u16 binaries built by appending 322-330.
  `per_pair_distance`: body recursion without the reverse measured the same
  as tail recursion (44.6 ms for 50k pairs of 12 bytes).
- **Conditions:** noisy machine (load average 5-90), two runs within ~10%.
- **Source:** [`fuzzy_search/README.md`](https://github.com/DanielLuning/defk/blob/main/examples/fuzzy_search/README.md) (4b8d17d), [`per_pair_distance.exs`](https://github.com/DanielLuning/defk/blob/main/examples/per_pair_distance.exs) (83c1a12).
- **Status:** provisional.

<!-- defk-example skip: a fragment, the loop body is elided (...) -->
```elixir
# fast
defp cells([bc | bt], [diag, up | prest], left, c, acc) do
  # ... v = min(...)
  cells(bt, [up | prest], v, c, [v | acc])
end            # then :lists.reverse(acc) once per row
# slow: :array.set/3 per cell, or <<row::binary, v::16>> per cell
```

### 2.9 Floats from binaries: match eight at a time, keep f32, bound the top-k

- **Numbers:** cosine top-10 over 100k x 384 f32 rows, one process: one
  float per match 756-913 ms; eight per match with eight accumulators
  366-372 ms (2.4x); widened to f64 582-646 ms; every score kept and sorted
  790-818 ms. Float lists are 1.3x faster per element at 10k rows but take 8x
  the memory: at 100k they are 1.2 GB, over `:persistent_term`'s 1 GB literal
  area, and in shard processes they took 73 ms against 50-57 ms for the
  chunked binary.
- **Conditions:** under load (load average ~6-7 on 12 cores).
- **Source:** [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs) (9235cd4), `defk-9p6.13`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, the unrolled arguments are elided (...) -->
```elixir
# fast
dot8(<<x0::float-32-native, x1::float-32-native, ..., x7::float-32-native, rest::binary>>,
     [q0, q1, ..., q7 | qs], a0, a1, ..., a7)   # a0 + x0 * q0, ...
# slow
dot1(<<x::float-32-native, rest::binary>>, [q | qs], a), do: dot1(rest, qs, a + x * q)
```

### 2.10 Interleave per-point fields in one binary, and skip expensive math with an exact early exit

- **Numbers:** 10 nearest of 500k points, one process: list of tuples ~24 ms;
  three packed f64 column binaries walked in lockstep ~31 ms (slower than
  tuples); one interleaved 24-byte-record binary ~22 ms; plus an exact early
  exit that skips the second `:math.sin` ~14 ms. Bounded top-k as a tuple or
  `:gb_trees` ~30 ms. A trig-free formula with wider records ~17.6 ms ("wider
  records cost more than the sin saved").
- **Conditions:** best of 5; load not recorded.
- **Source:** [`geo_nearest.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geo_nearest.exs) (baf7d5f), `defk-9p6.7`.
- **Status:** measured.

<!-- defk-example skip: a fragment, the arguments and the body are elided (...) -->
```elixir
# fast
walk(<<lat::float-64-native, lon::float-64-native, coslat::float-64-native, rest::binary>>, ...)
#   if s2 < worst, do: (sdlon = :math.sin((lon - qlon) / 2); ...)
# slow: three column binaries matched in lockstep
```

### 2.11 Per-row term creation is the cost of aggregation, not the scan

- **Numbers:** One Billion Row Challenge layout, ms at 10M / 100M rows on 12
  schedulers: static name-to-slot map + `:atomics` 145 / 1663; ETS 206 /
  2293; a map rebuilt per row 309 / 3620; `:binary.split` per line 367 /
  4683 (5.0 GB peak); float temperatures 1631 / 16086. One `:binary.match`
  per row instead of a byte-by-byte name scan: 2391 vs 1663 ms at 100M.
  Research (2M rows, one core): a byte scan 505 MB/s, `:binary.split` on
  lines 621 MB/s, split + parse + `Map.update` 45 MB/s (a 13x gap).
- **Conditions:** page cache, best of 3 (parallel); one_brc load not
  recorded in `elixir.exs`; research numbers are single runs on a noisy machine.
- **Source:** [`one_brc/elixir.exs`](https://github.com/DanielLuning/defk/blob/main/examples/one_brc/elixir.exs) (0323114), `defk-n4r.1`; [`docs/research/string-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/string-workloads.md) (d78d854).
- **Status:** measured (one_brc); provisional (research).

<!-- defk-example run: acc = %{}; name = "x"; t = 5; temp_sub_binary = "1.5" -->
```elixir
# fast: parse the temperature as an integer x10 by pattern, one :atomics slot per statistic
# slow
Map.update(acc, name, {t, t, t, 1}, fn {mn, mx, s, c} -> {min(mn, t), max(mx, t), s + t, c + 1} end)
:erlang.binary_to_float(temp_sub_binary)
```

### 2.12 Dense counters: `:atomics` plus one rebuild for big batches, sorted keys for small ones

For counting bytes (a 256-bin histogram, per window or over a whole binary) see 2.16, "Counting bytes".

- **Numbers:** fold hashes into a 16k-register HyperLogLog, ms at 100 / 1k /
  10k / 100k: anchor (bit-by-bit rank) 0.044 / 0.17 / 3.1 / 17-24; top-down
  rank 0.036 / 0.10 / 2.5 / 10.3; sorted integer keys + splice 0.019 / 0.058
  / 1.6 / 9.2; `:atomics` + one rebuild 0.48 / 0.21 / 0.50 / 3.3; `:array`
  0.83 / 0.21 / 1.4 / 5.4; tuple `put_elem` 2.3 / 1.7 / 8.5 / not run;
  bit-syntax register update per hash 0.026 / 0.86 / 1.8 / 8.6.
- **Conditions:** best of 7, under load.
- **Source:** [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs) (070a179), `defk-9p6.15`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, the per-hash code is only described in comments -->
```elixir
# fast (from ~5k hashes)
a = :atomics.new(m, signed: false)
# per hash: if r > :atomics.get(a, i), do: :atomics.put(a, i, r)   ... then rebuild the binary once
# fast rank: count from the top bit down (~2 compares, not ~50 shifts)
defp td(w, t, r) when w >= t, do: r
defp td(w, t, r), do: td(w, t >>> 1, r + 1)
# slow
t = put_elem(t, i - 1, r)
```

### 2.13 More Elixir spellings that won or lost

Each is from one example; numbers as in the source.

| Job | Fast | Slow | Source, status |
|---|---|---|---|
| Floyd-Steinberg error rows | rolling error lists 124-149 ms | `Map.update` rows 1650 ms | [`image_ops.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_ops.exs), measured |
| Matrix multiply 64 / 256 | lists, transposed right matrix, tail-recursive dot 3.7 / 333 ms | i-k-j on lists 4.3 / 483 ms; binary-pattern dot 5.4 / 948 ms | [`matmul.exs`](https://github.com/DanielLuning/defk/blob/main/examples/matmul.exs) (e305956), measured |
| FFT n = 4096 / 2^20 | recursive lists 2.8 / 4420 ms; per-stage tuple rebuild 3.5 / 2032-2326 ms | in-place `:array` 6.0 / 21637 ms | [`fft.exs`](https://github.com/DanielLuning/defk/blob/main/examples/fft.exs) (7f0904d), measured |
| 64-tap FIR over 96k samples | shift-and-add over lists 74-101 ms | `elem/2` per output on tuples 90-204 ms | [`fft.exs`](https://github.com/DanielLuning/defk/blob/main/examples/fft.exs), measured |
| Slot spin (per spin) | precomputed per-stop windows 111 ns | `rem/2` per line 139 ns; tables in `:array` 325 ns | [`monte_carlo_rtp.exs`](https://github.com/DanielLuning/defk/blob/main/examples/monte_carlo_rtp.exs) (ff2fcd6), measured |
| SipHash state | four variables | a record updated field by field (1.1x at 4 MB, 1.1-2x on the batch) | [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs), measured |
| xxHash64 | little-endian matches, one mask per step, inlined helpers (1.4x over the package) | big-endian read + byte swap through a new binary per word | [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs), measured |
| base58 | divide the bignum by 58^9 per step: encode 3.8x over b58, 7x over erl_base58 | one digit per bignum division | [`codecs.exs`](https://github.com/DanielLuning/defk/blob/main/examples/codecs.exs) (e81ee3f), measured |
| PCM mix, 4 streams, per 1 s of audio | fused scan from binaries, output appended 2.6-2.7 ms | plugin 19-20 ms; `Enum.zip_with` + `Enum.sum` 7.0 ms | [`pcm_mix.exs`](https://github.com/DanielLuning/defk/blob/main/examples/pcm_mix.exs), provisional |
| Gorilla bit streams (1,000 x 100 / 1M points) | appended bitstrings 4.8-4.9 / 41.6-43.4 ms | iolist + `list_to_bitstring` 16.9-19.3 / ~930 ms; pre-packing the list 5.3-5.6 / 118-122 ms | [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs), provisional |
| Sort 1M packed i64 | decode + `:lists.sort` (sort 230+ ms, decode 40 ms) | (`Enum.sort` on a list is `:lists.sort`) | [`sort_u64_keys.exs`](https://github.com/DanielLuning/defk/blob/main/examples/sort_u64_keys.exs) (ad7b46b), measured |

In `gorilla_encode` a word buffer and two passes were within 5% of the
appended-bitstring baseline: no gain.

**Current:** the stored Elixir sides of the fast cells at their reports'
sizes: `image_dither` <!-- fig elixir_ms:image_dither -->121 ms<!-- /fig -->, `matmul` at 256 <!-- fig elixir_ms:matmul -->290 ms<!-- /fig -->,
`fft` at 4096 <!-- fig elixir_ms:fft -->4.10 ms<!-- /fig -->, `pcm_mix` <!-- fig elixir_ms:pcm_mix -->2.65 ms<!-- /fig -->, `gorilla_encode`
<!-- fig elixir_ms:gorilla_encode -->5.93 ms<!-- /fig --> and at 1M points <!-- fig elixir_ms:gorilla_encode_1m -->54.9 ms<!-- /fig -->.

### 2.14 BLAKE2b in Elixir: halves give 10x; BLAKE3's 32-bit words need no trick

The 2.4 rule again, on a 64-bit hash with 12 unrolled rounds: two 32-bit
halves per word, with the carry of each add taken by hand, beat 64-bit
words by 10x. BLAKE3 is all 32-bit, so a plain unrolled Elixir version is
already in small integers, and the kernel's lead is 3x smaller.

- **Numbers:** BLAKE2b-512 of 64 KB: Hex `blake2` 1.0.4 (lists,
  `Tuple.insert_at`) 31-67 ms; 64-bit words, unrolled 14.4-14.6 ms; 32-bit
  halves, unrolled 1.37-1.43 ms (46 MB/s). BLAKE3 of 64 KB: Hex `b3` 0.2.1
  0.60-0.63 ms; one pass without structs, CV stack as a list 0.56-0.58 ms
  (5-10%, the only gain over b3). Kernel over the best Elixir: BLAKE2b
  31.8-32.7x at 64 KB (21-22x at 1 KB, 32.5-33.3x at 64 MB), BLAKE3
  10.6-10.9x (8-9x at 1 KB, 10.1x at 64 MB).
- **Conditions:** best of 5-9 interleaved rounds, under load (load averages 13-135).
- **Current:** the stored rows at 64 KB: BLAKE2b Elixir <!-- fig elixir_ms:blake -->1.22 ms<!-- /fig -->,
  <!-- fig speedup:blake -->32×<!-- /fig -->; BLAKE3 Elixir <!-- fig elixir_ms:blake3 -->0.487 ms<!-- /fig -->, <!-- fig speedup:blake3 -->9.9×<!-- /fig -->. The 1 KB and
  64 MB sizes are stored sweeps, in `examples/scoreboard.json`.
- **Source:** [`blake.exs`](https://github.com/DanielLuning/defk/blob/main/examples/blake.exs), `defk-52v.2`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, one step of the BLAKE2b G function on 32-bit halves -->
```elixir
# fast: a 64-bit add on halves, then rotr 24 across the halves
t = al + bl + xl
ah = band(ah + bh + xh + bsr(t, 32), 0xFFFFFFFF)
al = band(t, 0xFFFFFFFF)
bh = band(bsr(th, 24) + bsl(tl, 8), 0xFFFFFFFF)   # th, tl: b ^ c
# slow: one word, a bignum above 2^59
a = band(a + b + x, 0xFFFFFFFFFFFFFFFF)
```

### 2.15 LZ-style decoders in Elixir: copy each match with `binary_part/3`, and match the input

An LZ4 or Snappy decoder appends to one output binary, and a match copies
earlier output. Copying a match as one `binary_part/3` of the output (or
`:binary.copy/2` of the offset-long pattern when the match overlaps itself)
is 3-4x faster than copying it byte by byte with `:binary.at/2`; reading the
input by matching the rest of the binary beats indexing it with
`binary_part/3` and `:binary.at/2`. iodata output is not an option: a match
reads output up to 64 KB back. A block stored as one literal (incompressible
data) is a sub-binary of the input in Elixir, with no copy at all.

- **Numbers:** 64 KB JSON-like block, Snappy / LZ4: byte-by-byte match
  copies 650-820 us / 0.7-1.4 ms; `binary_part` copies 175-240 us /
  230-450 us; positional input 310-325 us / 295-320 us; the kernels 63-72 us
  / 70-77 us. Incompressible 64 KB: Elixir 0.6-1 us, kernel 15 us (it copies
  every byte); 4 MB: 0.08-0.7 ms against 0.95 ms. The `binary_part` times
  were bimodal (230 or 450 us for the same LZ4 call in one run, a GC before
  every sample). With the range-copy builtins (`defk-52v.16`, see 6.23)
  the kernels are 39-46 us / 42-49 us (Elixir 175-235 us / 240-420 us in the
  same runs, load 150-195), and the incompressible block is one memmove:
  1.2-1.6 us at 64 KB, 85-93 us at 4 MB, level with Elixir's sub-binary.
- **Conditions:** best of interleaved rounds, three runs, load averages 24-85
  (the copy-builtin numbers: load 150-195).
- **Source:** [`lz4_snappy_decode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/lz4_snappy_decode.exs), `defk-52v.3`, `defk-52v.16`.
- **Status:** provisional.

<!-- defk-example skip: a fragment, the match copy of the Elixir decoders without its offset checks -->
```elixir
# fast: one copy per match, the overlap as a repeated pattern
if off >= l do
  <<out::binary, binary_part(out, size - off, l)::binary>>
else
  pat = binary_part(out, size - off, off)
  <<out::binary, :binary.copy(pat, div(l, off))::binary, binary_part(pat, 0, rem(l, off))::binary>>
end
# slow: a byte at a time
bytes(<<out::binary, :binary.at(out, from)>>, from + 1, l - 1)
```

### 2.16 Counting bytes: 16-bit pairs into `:atomics`, eight per step; a kernel is still 6-12x faster

A byte histogram (256 counts) or a histogram per window (entropy) is an
indexed increment per byte, and Elixir's cheapest one is a BIF call:
`:atomics.add/3`. Fewer calls is what helps: count 16-bit pairs into a
65,536-slot `:atomics` (one call per two bytes) and fold the pairs into the
256 bins once. The fold costs ~0.35 ms, so below ~512 KB count single bytes,
eight per binary-pattern step. `:atomics` beats `:counters`, and anything
that copies (a map, a tuple) or scans per value (`:binary.matches/2` 256
times) loses. For windows, read and reset each bin with one
`:atomics.exchange(a, i, 0)`. Split over the schedulers with a table per
chunk and sum them; a shared `:counters` with `write_concurrency` is slower.
No OTP BIF counts bytes.

- **Numbers:** histogram of 16 MB, one process, ms: pairs into `:atomics`
  43.0-43.9 (390 MB/s); `:atomics` 8 bytes per step 75-77, 1 byte 91-92;
  `:counters` 8 bytes per step 101-103 (163 MB/s), 1 byte 112-115,
  comprehension 116-123; at 1 MB (x16 for 16 MB) `Enum.frequencies` of
  `bin_to_list` 136-169, `Map.update` 202-209, a 256-tuple with `setelement`
  62-80, `:binary.matches/2` per value 24.7-26.4. In 12 chunks: pairs
  8.7-9.9, `:atomics` 8-byte 12.1-13.3, `:counters` 8-byte 15.9-17.7, one
  shared `:counters` 23-26. Pairs against bytes, one process: 4 KB 0.38 /
  0.023, 64 KB 0.95-0.98 / 0.30, 512 KB 2.24-2.34 / 2.31, 1 MB 3.6-3.8 /
  4.7. Entropy of 4,096 windows of 4 KiB: `:counters` get + put 121-123,
  `:atomics` exchange 90-91, plus a tuple of per-count terms (no log per
  bin) 83.5-84.3; in 12 chunks 13.4-14.4. The kernel: 3.6-3.8 ms one call
  (4.6 GB/s), 1.40-1.71 ms in 12 chunks (5.5-6.6x parallel vs parallel,
  11.4-12.7x one process vs one call, 19-28x at 4-64 KB); entropy 4.7-5.2
  ms one call, 1.83-2.0 ms in 12 chunks (6.7-10.2x, 17.0-17.9x).
- **Conditions:** 16 MB, half random bytes and half text; best of 5 in two
  interleaved rounds (variants), best of 9 (`Defk.Bench`, seven runs);
  under load (load average 12-31 on 12 cores).
- **Current:** the stored rows, 16 MB in 12 chunks each side: `byte_histogram`
  Elixir <!-- fig elixir_ms:byte_histogram -->7.82 ms<!-- /fig -->, defk <!-- fig defk_ms:byte_histogram -->0.932 ms<!-- /fig -->, <!-- fig speedup:byte_histogram -->8.4×<!-- /fig -->;
  `windowed_entropy` Elixir <!-- fig elixir_ms:windowed_entropy -->12.4 ms<!-- /fig -->, defk <!-- fig defk_ms:windowed_entropy -->1.12 ms<!-- /fig -->,
  <!-- fig speedup:windowed_entropy -->11×<!-- /fig -->. One process against one call is a stored sweep, in
  `examples/scoreboard.json`.
- **Source:** [`byte_histogram.exs`](https://github.com/DanielLuning/defk/blob/main/examples/byte_histogram.exs), `defk-9p6.28`; the cold test that asked for it, `docs/cold-tests/hexdocs-entropy.md` (`defk-djy.9`).
- **Status:** provisional.

<!-- defk-example run: bin = :binary.copy(<<1, 2, 3>>, 6) -->
```elixir
# fast (from ~512 KB): 16-bit pairs, one :atomics.add per two bytes (unrolled 8 per step in the source)
a = :atomics.new(65_536, signed: false)
for <<pair::16 <- bin>>, do: :atomics.add(a, pair + 1, 1)
# then fold slot i into bins (i >>> 8) + 1 and (i &&& 255) + 1 once
# fast below ~512 KB: bytes, 8 per step
c = :atomics.new(256, signed: false)
for <<b <- bin>>, do: :atomics.add(c, b + 1, 1)
# slow
bin |> :binary.bin_to_list() |> Enum.frequencies()
for <<b <- bin>>, reduce: %{}, do: (m -> Map.update(m, b, 1, &(&1 + 1)))
```

### 2.17 A CDCL solver in Elixir: one `:atomics` array in the C layout, 5.7-5.8x behind the same solver as a kernel

For a search with mutable tables (watch lists, trail, heap, clause arena)
the fastest Elixir we found is the C algorithm on one `:atomics` array with
the tables at offsets, the offsets passed as arguments in the hot
recursion. A read in a tight loop costs about 6.4 ns for `:atomics`, 5.7 ns
for a map and 4.7 ns for the process dictionary (a tuple read is 1.8 ns,
but a tuple write copies it and a map update allocates). The same algorithm
on both sides gives identical results (status, model, conflict count), so
the speedup is the kernel's alone: 5.7-5.8x on random 3-SAT at n = 200
(1,167-1,198 vs 201-207 ms for three instances), 5.6x on the UNSAT one
(946-955 vs 170-171 ms). On small formulas the solver's setup dominates: a 27-variable
Ash formula costs the Elixir CDCL 30-52 us, where the research's 20-line DPLL
sketch (lists, unit propagation, shortest-clause branching) is 20-54 us; above
45 variables the CDCL wins (115 against 400-560 us at 105 variables).
simple_sat, Crux's pure-Elixir fallback, is 0.25-1,100 ms per call there.
Blocking literals in the watches and local minimisation of learned clauses
helped both sides (seed 3: 31,773 to 24,241 conflicts).

- **Conditions:** load 3.5-7.7, four runs; OTP 29, Elixir 1.20.2.
- **Current:** the stored `cdcl_sat_s4` row (n = 200, three seeds): Elixir
  <!-- fig elixir_ms:cdcl_sat_s4 -->1485 ms<!-- /fig -->, defk <!-- fig defk_ms:cdcl_sat_s4 -->215 ms<!-- /fig -->, <!-- fig speedup:cdcl_sat_s4 -->6.9×<!-- /fig -->.
- **Source:** [`cdcl_sat.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat.exs) (`SatEx.Cdcl`, header), `defk-52v.15`.
- **Status:** provisional.

<!-- defk-example skip: an excerpt of the solver, not a runnable block -->
```elixir
# fast: one :atomics array, offsets read once and passed down
defp g(st, i), do: :atomics.get(st, i + 1)
nxt = g(st, ownext + node)
if g(st, olval + g(st, owblock + node)) == 1, do: walk(st, fl, node, nxt, o)
# slow: clauses as lists rewritten per assignment (DPLL), or a tuple per table
```

### 2.18 Numeric CSV and JSON into packed f64s: match bytes and append to one binary; a fused kernel is still 2.7-4x faster

To load numbers into packed f64s, the fastest Elixir we found parses the
digits itself with binary matching (a mantissa and a power of ten, one
division per field, the bits of `String.to_float/1` below 2^53) and
appends each f64 to one binary. Building on the library's terms costs more.

- **Numbers:** CSV, 26 MB (400k rows x 8 columns): NimbleCSV +
  `String.to_float` 788-845 ms; `:binary.split` + `binary_to_float`
  385-403 ms; `:binary.match` for each delimiter + `binary_to_float` 324 ms;
  binary matching with an iolist of 8-byte binaries 199-265 ms, appending
  to one binary 138.8-143.7 ms. NimbleCSV's own iolist was about 2x faster
  than appending there. The kernel (two passes) 50.5-53.0 ms: 2.68-2.78x.
  JSON, 2.2 MB (153,600 floats): Jason + pack 26.2-27.5 ms, OTP's
  `:json` + pack 16.4-16.8 ms, binary matching 13.7-17.1 ms (best of 15:
  9.0-12.4 ms, as GC lands or not); the kernel 2.08-2.34 ms: 3.90-5.87x.
- **Two passes are cheap:** counting the rows (newlines) or values (commas)
  first and parsing into one alloc costs 6% (CSV) and 11% (JSON) of the
  kernel's time, so the loader needs no growable output. The count loop
  vectorises only with `wrap64(acc + 1)`: with the overflow check it took
  12.9 ms instead of 2.8.
- **Kernel shape:** one byte-at-a-time state machine beat a loop over the
  fields with an `Enum.reduce_while` per field's digits by 15%.
- **Conditions:** M-series Mac, eight runs; the last passed the quiet test.
- **Current:** the stored rows: CSV Elixir <!-- fig elixir_ms:numeric_loader_csv -->142 ms<!-- /fig -->, defk
  <!-- fig defk_ms:numeric_loader_csv -->51.8 ms<!-- /fig -->, <!-- fig speedup:numeric_loader_csv -->2.7×<!-- /fig -->; JSON Elixir
  <!-- fig elixir_ms:numeric_loader_json -->9.16 ms<!-- /fig -->, defk <!-- fig defk_ms:numeric_loader_json -->2.27 ms<!-- /fig -->, <!-- fig speedup:numeric_loader_json -->4.0×<!-- /fig -->.
- **Source:** [`numeric_loader.exs`](https://github.com/DanielLuning/defk/blob/main/examples/numeric_loader.exs), `defk-9p6.21`.
- **Status:** measured (the last run); the variant lines provisional.

### 2.19 Pattern search: anchor on a literal byte with `:binary.matches/2`, then verify the bytes around it

Most patterns that look like regex work contain a literal byte: a date has
`-`, a float has `.`, a snake-case identifier has `_`. `:binary.matches/2`
finds that anchor in C, and an Elixir clause checks the few bytes around
each hit. For date, float and snake-case patterns over 100k JSON documents
this beat both `:re` and a defk bit-parallel NFA kernel by 1.5 to 2 times.
The kernel wins only where no literal anchor exists (6.43).

- **Numbers:** 12 chunks, three patterns: anchor and verify 7.2-9.6 ms;
  the defk NFA kernel 14.2-14.9 ms; `:re` 19-26 ms.
- **What did not help:** `:re` with a backtracking spelling. `([a-z]+)+x`
  took 8 times as long as `[a-z]+x` for the same matches. Write the simple
  form first.
- **Conditions:** M-series Mac, one run each, quiet machine.
- **Source:** `defk-w8r.2` holds the numbers. The research note
  (`docs/research/handwired.md`) and its bench scripts were deleted with
  their unmerged branch on 2026-10-20 and are not restored, so there is no
  file to re-run.
- **Status:** measured, one run; cannot be re-checked from source.

<!-- defk-example skip: a fragment, date?/1 (ten bytes, digits and dashes) is elided -->
```elixir
# "YYYY-MM-DD": the anchor is "-"; the digits around it are checked in Elixir
dash = :binary.compile_pattern("-")          # once, e.g. in :persistent_term

for {pos, 1} <- :binary.matches(doc, dash),
    pos >= 4 and pos + 6 <= byte_size(doc),
    date?(binary_part(doc, pos - 4, 10)),    # <<y, y, y, y, ?-, m, m, ?-, d, d>>
    do: pos - 4
```

### 2.20 Literal search over many documents: `:binary.matches/3` with a scope matches a kernel

For a literal needle over 100k JSON documents packed into one blob, a
`:binary.matches/3` call per chunk with a `scope` of that chunk matched a
defk shift-and kernel. Elixir is the answer for literals; see also 3.1.

- **Numbers:** 12 chunks: `:binary.matches/3` 6.8-8.6 ms; the shift-and
  kernel 9.2-9.5 ms.
- **Conditions:** M-series Mac, one run each, quiet machine.
- **Source:** `defk-w8r.2` (the research note was deleted; see 2.19).
- **Status:** measured, one run; cannot be re-checked from source.

<!-- defk-example skip: a fragment, the blob, the compiled pattern and the chunk bounds are elided -->
```elixir
# one packed blob, one scope per chunk; the matches are offsets into the blob
:binary.matches(blob, compiled, scope: {chunk_start, chunk_len})
```

---

## 3. BIFs and OTP libraries that are already native

Check these before writing a kernel. They are C inside ERTS or OpenSSL, and
they are reduction-counted, so they already keep the scheduler responsive.

### 3.1 `:binary.match/2` is Boyer-Moore in C; a Horspool kernel only ties

- **Numbers:** 16 MB haystack: both sides about 2.2-2.4 ms (about 7 GB/s),
  kernel 1.03-1.11x ahead with a 64-byte needle, 1.16x with a 16-byte
  needle. Research: `:binary.match` on a miss 10.3 GB/s; `:binary.matches`
  880 MB/s for one pattern, 527 MB/s for five.
- **Conditions:** best of 5 (report runs 15); load not recorded. Research
  numbers single runs, noisy machine.
- **Current:** the stored row: Elixir <!-- fig elixir_ms:poor_substring_search -->4.97 ms<!-- /fig -->, defk
  <!-- fig defk_ms:poor_substring_search -->4.35 ms<!-- /fig -->, <!-- fig speedup:poor_substring_search -->1.1×<!-- /fig -->.
- **Source:** [`poor_substring_search.exs`](https://github.com/DanielLuning/defk/blob/main/examples/poor_substring_search.exs) (a00f961), `defk-9p6.23`; [`string-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/string-workloads.md).
- **Status:** measured; research provisional.
- **Also:** `:binary.matches/3` with a `scope` over one packed blob matched
  a defk shift-and kernel over 100k JSON documents (2.20).

<!-- defk-example run: needle = "ab"; hay = "xxabxx"; needles = ["ab", "xx"] -->
```elixir
compiled = :binary.compile_pattern(needle)   # once, e.g. in :persistent_term
:binary.match(hay, compiled)                 # {pos, len}, no copy
:binary.matches(hay, :binary.compile_pattern(needles))   # many needles
```

### 3.2 `:erlang.crc32/1` runs at memory speed

- **Numbers:** 0.03 ms per MB (35 GB/s), 100x a table-driven CRC-16/CRC-64
  kernel and the `crc` NIF; 0.10-0.11 ms for 4 MB (~40 GB/s) in `hashes`.
  `:erlang.phash2/1` 2.4-2.6 GB/s (not portable across OTP versions). It is
  zlib's polynomial: it does not replace CRC32C or CRC-64.
  `:erlang.adler32/1` is native too: 52-53 us per MB, 3-8x a kernel that
  reduces mod 65521 once per 5552-byte block (266-400 us), at 64 B, 4 KB
  and 1 MB; that kernel was 5-7x the same blocked loop in Elixir (1,824
  us). Provisional: a cold-test agent's `:dev` runs, one or two each, load
  unknown ([usage-rules cold test](cold-tests/usage-rules.md), `defk-djy.18`).
  Offsets of every newline in 1 MB, in the same runs:
  `:binary.matches(bin, "\n")` 407 us as a list; a kernel's bitstring of
  offsets 281 us (1.2-1.45x, under the 2x bar), 470 us once decoded to a list.
- **Conditions:** load not recorded.
- **Source:** [`geohash_crc.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geohash_crc.exs) (ad7b46b), [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs) (0bc56d4), `defk-9p6.2`, `defk-52v.4`.
- **Status:** measured.

### 3.3 UTF-8 validation: `:unicode.characters_to_binary/1` is faster than `String.valid?/1`

- **Numbers:** 16 MB mixed text: `String.valid?` 62 ms (0.27 GB/s),
  `:unicode.characters_to_binary` 32 ms (0.52 GB/s), a scalar DFA kernel
  29.6 ms (1.05-1.09x). Research on a 15.9 MB mostly ASCII/Latin input:
  463 MB/s against 2,057 MB/s.
- **Conditions:** best of 5, load not recorded; research a single run, noisy machine.
- **Current:** the stored row at 16 MB: Elixir <!-- fig elixir_ms:utf8_valid -->27.7 ms<!-- /fig -->, defk
  <!-- fig defk_ms:utf8_valid -->26.3 ms<!-- /fig -->, <!-- fig speedup:utf8_valid -->1.1×<!-- /fig -->.
- **Source:** [`utf8_valid.exs`](https://github.com/DanielLuning/defk/blob/main/examples/utf8_valid.exs) (eddafd8), `defk-9p6.22`; [`string-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/string-workloads.md).
- **Status:** measured; research provisional.

<!-- defk-example run: bin = "hello" -->
```elixir
is_binary(:unicode.characters_to_binary(bin))   # fast on large inputs
String.valid?(bin)                              # fine for a WebSocket frame (what Bandit uses)
```

For GB/s validation wrap simdutf8; a scalar kernel cannot beat the BIF by much.

### 3.4 Hex and base64: use the BIFs; `Base.encode16` is the slow one

- **Numbers:** research, 16 MiB random: `:binary.encode_hex` 1,091 MB/s,
  `Base.encode16` 475 MB/s, `Base.encode64` 764 MB/s, `Base.decode64!` 551
  MB/s. `codecs`: `:binary.encode_hex/decode_hex` beat `Base` both ways; a hex
  encode kernel was only 1.5x the BIF, and is 2.6-2.7x since `defk-upc`
  (decode 4.3-4.7x; 2026-10-20, provisional); `Base` encodes base64 faster than `:base64`, and `:base64` decodes
  about 4% faster.
- **Source:** [`string-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/string-workloads.md), [`codecs.exs`](https://github.com/DanielLuning/defk/blob/main/examples/codecs.exs) (e81ee3f), `defk-9p6.19`, `defk-upc` comment 2026-10-10.
- **Status:** research provisional; codecs measured.

### 3.5 `:crypto` is OpenSSL on the CPU's SHA instructions

- **Numbers:** chained `:crypto.hash(:sha256, h)` 98-113 ns per step
  (`Enum.reduce`) or 98-136 (tail recursion), within noise of each other;
  `hash_init` once with `hash_update` + `hash_final` per step 348-390 ns (each
  update copies the context). HMAC-SHA256 per round: `:crypto.mac` 1.03-1.09
  us; `mac_init/update/final` the same; two reused hash contexts 0.90-0.99
  us; RFC 2104 by hand with two `:crypto.hash` calls 0.47-0.70 us. A
  portable-C SHA-256 kernel loses the chain (0.57-0.58x); a from-scratch
  SHA3-256 kernel is 0.71x of `:crypto.hash(:sha3_256, m)`.
- **Conditions:** hash_chain under load (load 13-36); keccak load not recorded.
- **Current:** the stored rows: `hash_chain` <!-- fig speedup:hash_chain -->0.57×<!-- /fig -->, `keccak_sha3_256`
  <!-- fig speedup:keccak_sha3_256 -->0.81×<!-- /fig -->.
- **Source:** [`hash_chain.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hash_chain.exs) (df9258e), `defk-9p6.18`; [`keccak.exs`](https://github.com/DanielLuning/defk/blob/main/examples/keccak.exs) (f81c2cd), `defk-52v.1`.
- **Status:** provisional (hash_chain); measured (keccak).

<!-- defk-example run: op = :binary.copy(<<1>>, 64); ip = :binary.copy(<<2>>, 64); key = :binary.copy(<<3>>, 32); client = "c1"; nonce = 7 -->
```elixir
# fast: HMAC by hand with precomputed pads
:crypto.hash(:sha256, [op | :crypto.hash(:sha256, [ip, client, ?:, Integer.to_string(nonce)])])
# slow: per-call key setup
:crypto.mac(:hmac, :sha256, key, [client, ?:, Integer.to_string(nonce)])
```

### 3.6 `:crypto.exor/2` XORs two binaries in C; build the key by doubling

The only Elixir that beats Bandit's 32-bit masking loop, from about 600 B.

- **Numbers:** ns per frame at 125 B / 1 KiB / 8 KiB / 1 MiB: key by
  doubling 318 / 720 / 4,195 / 532,125; key by `:binary.copy/2` 374 / 1,664
  / 12,063 / 1,530,000; Bandit's loop 184 / 991 / 6,906 / 926,375. So the
  baseline is a hybrid: the loop below 512 B, `exor` from there (1.4x at 1
  KiB, 1.7x from 8 KiB).
- **Conditions:** best of 7 interleaved rounds, under load.
- **Source:** [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs) (2ae646a).
- **Status:** provisional.

<!-- defk-example run: exor2("abc", 7) -->
```elixir
def exor2(p, m), do: :crypto.exor(p, key(<<m::32>>, byte_size(p)))
defp key(k, n) when byte_size(k) >= n, do: binary_part(k, 0, n)
defp key(k, n), do: key(<<k::binary, k::binary>>, n)
```

### 3.7 `:rand` is pure Erlang, not a BIF

- **Numbers:** `:rand.uniform_s/1` 160 ns per draw, `:rand.normal_s/1` 175 ns
  (single run, including `Enum.reduce`). Inlining exsss in Elixir saves only
  the plug-in dispatch, about 2-8% (within noise between runs). A kernel that
  reproduces exsss bit for bit ran the slot simulation at 34 ns per spin
  against 109 ns.
- **Source:** `defk-9p6.17`, [`monte_carlo_rtp.exs`](https://github.com/DanielLuning/defk/blob/main/examples/monte_carlo_rtp.exs) (ff2fcd6).
- **Status:** measured (single run for the per-draw numbers).

### 3.8 Nx needs a compiled backend; `BinaryBackend` is Elixir

- **Numbers:** `Nx.dot` on `BinaryBackend` 2790 ms at 256x256 (plain Elixir
  lists 333 ms; defk 13.4 ms). `Nx.fft` on `BinaryBackend` 9719 ms at 2^20
  (best Elixir 2032-2326 ms). Cosine top-k at 100k: `BinaryBackend` 14.3-15 s;
  Nx + EXLA 0.13.1 1.0-1.22 ms, 6-8x faster than defk's 7.2-9.6 ms.
  Matmul with Nx + EXLA 0.13.1 (CPU client), `Nx.dot` jitted, end to end
  from packed f64 binaries (copies into XLA buffers and the result copy
  inside the timing): 64x64 0.77 ms (defk 0.21 ms, defk 3.7x faster),
  256x256 2.1-2.2 ms (defk 13.1-15.5 ms, EXLA 6x), 512 2.9 ms (defk 106 ms,
  37x), 1024 7.7 ms (defk 833 ms, 108x; ~280 GFLOP/s against defk's ~2.6).
  With both operands resident on `EXLA.Backend`: 0.09 ms at 64 and 0.28 ms
  at 256 (50x defk). XLA's per-shape compile on the first call: 26-40 ms at
  64x64 including the client start, ~5 ms at 256x256; not in any timed run.
  Lesson: EXLA's dispatch and buffer copies are ~0.7 ms, so a product under
  ~100x100 from binaries is the one size where defk's loop is faster; above
  it the multithreaded GEMM wins by the size.
- **Conditions:** matmul (Elixir, defk) and fft load not recorded; matmul
  EXLA rows 2026-10-15 under load (load average ~3.3 on 12 cores, one
  unrelated BEAM at 100% of a core); cosine under load.
- **Current:** the stored rows: `matmul` at 256 Elixir <!-- fig elixir_ms:matmul -->290 ms<!-- /fig -->, defk
  <!-- fig defk_ms:matmul -->9.45 ms<!-- /fig -->, defk at <!-- fig native:matmul -->0.21×<!-- /fig --> of EXLA; `cosine_topk` defk <!-- fig defk_ms:cosine_topk -->3.90 ms<!-- /fig -->.
- **Source:** [`matmul.exs`](https://github.com/DanielLuning/defk/blob/main/examples/matmul.exs), [`fft.exs`](https://github.com/DanielLuning/defk/blob/main/examples/fft.exs), [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs), `defk-9p6.3`, `defk-9p6.13`, `defk-7tk`, [`nx-boundary.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/nx-boundary.md).
- **Status:** measured (matmul Elixir and defk, fft); provisional (matmul EXLA rows, cosine).

### 3.9 `:crypto` has BLAKE2b; a from-scratch kernel only ties it

`:crypto.hash(:blake2b, m)` (BLAKE2b-512) and `:blake2s` are in OTP's
`:crypto` when OpenSSL has them (`:crypto.supports(:hashs)`). It is the
Elixir answer for BLAKE2b; BLAKE3 is not in OpenSSL.

- **Numbers:** BLAKE2b-512, 64 KB: `:crypto` 0.050-0.064 ms, kernel
  0.042-0.049 ms, blake2_elixir (reference C) 0.043-0.046 ms. 64 MB:
  `:crypto` 50.1-56.2 ms, kernel 43.2-48.3 ms. The kernel is 1.16-1.19x
  (marginal; 1.0x at 1 KB).
- **Conditions:** under load (load averages 13-135).
- **Current:** the stored row at 64 KB: `:crypto` <!-- fig elixir_ms:blake_crypto -->0.044 ms<!-- /fig -->, defk
  <!-- fig defk_ms:blake_crypto -->0.038 ms<!-- /fig -->, <!-- fig speedup:blake_crypto -->1.2×<!-- /fig -->. The 1 KB and 64 MB sizes are stored
  sweeps, in `examples/scoreboard.json`.
- **Source:** [`blake.exs`](https://github.com/DanielLuning/defk/blob/main/examples/blake.exs), `defk-52v.2`.
- **Status:** provisional.

### 3.10 Nx with EXLA on an early-exit loop: ~40 us a call, a compile per shape, and plain Elixir is faster up to ~1M elements

EXLA's strength is whole-tensor work (3.8, `cosine_topk`). On a sequential
loop that stops early it loses to a kernel at every size, and to plain
Elixir below about a million elements.

- **Numbers** (the first index where a running i64 sum passes a budget,
  passed at 25%; per call): 16 elements Elixir 0.14 us, kernel 0.05, EXLA
  `while` 40-48 (compiled with `Nx.Defn.compile/3`, tensors resident); 64k
  Elixir 15.7-17.0 us, kernel 4.4-4.6, EXLA 62-63; 16M Elixir 4.3-4.5 ms,
  kernel 1.47-1.48, EXLA 4.3-4.4. The tensor form (`cumulative_sum` +
  `argmax`, no early exit) is 1.5 ns an element and slower than Elixir at
  every size; building the tensor from a binary adds up to 2x at 16M.
- **Concurrency** (4096 elements): one process EXLA 24.5k calls/s, 48
  processes 46.8k (the host device's lock); the kernel 3.2M and 22.3M.
- **Variable length:** 300 calls of 298 lengths: the jit compiles each new
  shape, ~6.4 ms (1.9 s in all; 20 ms once compiled). Padding to 8
  power-of-two buckets: 0.25 s cold, 36 ms warm. Elixir 0.8-1.0 ms, the
  kernel 0.4 ms.
- **Conditions:** M-series Mac, OTP 29, Elixir 1.20.2, Nx and EXLA 0.13.1
  CPU; two runs, one beside a `mix ci`.
- **Current:** the stored row at 64k: Elixir <!-- fig elixir_ms:threshold_cross -->0.015 ms<!-- /fig -->, defk
  <!-- fig defk_ms:threshold_cross -->0.006 ms<!-- /fig -->.
- **Source:** [`threshold_cross.exs`](https://github.com/DanielLuning/defk/blob/main/examples/threshold_cross.exs), `defk-9p6.29`; [`nx-boundary.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/nx-boundary.md).
- **Status:** provisional.

---

## 4. Parallelism and schedulers

### 4.1 Short kernel calls under `Task.async_stream` stay on 2-3 of 12 schedulers

- **Numbers:** 48 tasks of ~0.65 ms, wall ms / schedulers used:
  `Task.async_stream` (ordered or not) kernel 15-18 / 3, Elixir 4.6-6.8 / 12;
  plain `spawn` of all 48 kernel 7.1 / 11; `Task.async` + `Task.await_many`
  kernel 6.7 / 11; 10 ms calls kernel 59-65 / 12 (long calls spread).
  `batched_levenshtein`: 12 kernel calls of ~0.5 ms ran on 2 of 12
  schedulers; `cosine_topk`: 12 kernel chunks were only 2.8x one call;
  `monte_carlo_rtp` at 1M spins: 48 kernel tasks of ~0.7 ms on 2-3
  schedulers, verdict ~1x, while at 10M (~5 ms chunks) they spread.
- **Conditions:** under load (load average 5-7 on 12 cores), OTP 29.0.3.
- **Since `defk-04y`:** these are the numbers with 250 us slices (`use Defk,
  adaptive_slice: false`). By default a kernel on a crowded run queue now
  takes 50 us slices for its first millisecond, which recovers most of the
  spread (4.9).
- **Source:** `defk-8qs` comments 2026-10-10, `defk-6lr`, [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs), [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs), [`monte_carlo_rtp.exs`](https://github.com/DanielLuning/defk/blob/main/examples/monte_carlo_rtp.exs).
- **Status:** provisional.

<!-- defk-example run: chunks = [1, 2, 3] | defs: defmodule Kernels do def work(chunk), do: chunk end -->
```elixir
# spreads: start every chunk at once
chunks |> Enum.map(&Task.async(fn -> Kernels.work(&1) end)) |> Task.await_many(:infinity)
# stays on 2-3 schedulers with sub-ms kernel chunks
Task.async_stream(chunks, &Kernels.work/1, max_concurrency: 12)
```

### 4.2 Why: idle schedulers are woken by reductions, and a kernel charges few

ERTS wakes a helper scheduler when a crowded run queue has run enough
reductions. A kernel charges one timeslice (4000 reductions) per 250 us
slice; Elixir uses that many in about 5 us.

- **Numbers:** a 0.69 ms kernel call is 9.6k reductions and 2 context
  switches; 0.72 ms of Elixir is 597k reductions and ~150 context switches
  (~50x more reductions per ms).
- **Source:** `defk-8qs` comment 2026-10-10T12:28:18Z, `defk-6lr` (reads `erl_process.c` `wakeup_other_check`).
- **Status:** provisional.

### 4.3 Fixes for short parallel kernel calls, and what didn't help

1. Fewer, bigger chunks: ~5 ms or more per call spreads.
2. Start every chunk at once (`Task.async` + `Task.await_many`, or `spawn`).
3. `+swt very_low` (`elixir --erl "+swt very_low"`). Report the verdict on a default VM and give the flag's number beside it.

- **Numbers (default -> `+swt very_low`, ms / schedulers):** synthetic 48
  tasks kernel 15-18 / 3 -> 5.3-6.1 / 11-12 (`low` 6.9-7.8 / 9, `very_high`
  29-30 / 2); `batched_levenshtein` 12 chunks 5.1-5.6 / 2 -> 2.3-2.5 / 11-12,
  Elixir chunks unchanged (5.4 -> 4.9-5.8); `monte_carlo_rtp` 1M, 48 chunks
  16.7 / 4 -> 7.7 / 11; `image_blur` 12 bands 2.3-2.5 -> 1.7 ms. `spawn_opt`
  with `{:scheduler, n}` (works on OTP 29, undocumented) 7.2 ms / 12.
- **Didn't help:** `+sbwt none` or `very_long`, `+sws legacy` (no change);
  `:erlang.yield()` before the call (still 2 schedulers); `Process.sleep(1)`
  before it (4); `bump_reductions(4000)` + yield before the call (15-18 ->
  12-13 ms, 3 -> 4 schedulers). Shortening the kernel slice to 50 us spreads
  (12 schedulers, 5.8-7.4 ms) but costs 11-18% on one scheduler, so it was
  not adopted for every call; a short first slice only on a crowded run
  queue was, and is the default (4.9).
- **Conditions:** under load.
- **Source:** `defk-8qs`, `defk-6lr` (closed by `defk-04y`, 4.9), [examples/README.md](https://github.com/DanielLuning/defk/blob/main/examples/README.md#measuring-correctly) rule 7, [`image_blur.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_blur.exs).
- **Status:** provisional.

### 4.4 Elixir: one chunk per scheduler, and more chunks don't help

- **Numbers:** cosine scan at 100k, ms: one process 366-368; 2 chunks
  188-192; 4 chunks 99-106; 12 chunks 50-57; 24 chunks 50-54.
  `rolling_stats`: 12 chunks ~9.6 ms, 4 chunks ~16-20 ms (one process ~53-60).
  `image_blur`: 12 bands 9.1-11.5 ms against ~140 ms in one process. 1BRC:
  12-13x from 12 schedulers (`par_atomics` against `seq_atomics`).
- **Conditions:** cosine, rolling_stats, image_blur under load; one_brc load not recorded.
- **Current:** the stored Elixir sides, in one chunk per scheduler:
  `cosine_topk` <!-- fig elixir_ms:cosine_topk -->49.8 ms<!-- /fig -->, `rolling_stats` <!-- fig elixir_ms:rolling_stats -->10.3 ms<!-- /fig -->,
  `image_blur` <!-- fig elixir_ms:image_blur -->9.62 ms<!-- /fig -->.
- **Source:** [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs), [`rolling_stats.exs`](https://github.com/DanielLuning/defk/blob/main/examples/rolling_stats.exs), [`image_blur.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_blur.exs), [`one_brc/elixir.exs`](https://github.com/DanielLuning/defk/blob/main/examples/one_brc/elixir.exs).
- **Status:** provisional; one_brc measured.

<!-- defk-example run: bin = :binary.copy(<<0>>, 64); chunks = [{0, 2}, {1, 2}]; w = 1 | defs: defp run(bin, _w), do: byte_size(bin) -->
```elixir
Task.async_stream(chunks, fn {start, k} -> run(binary_part(bin, start * 8, (k + w - 1) * 8), w) end,
  max_concurrency: System.schedulers_online(), timeout: :infinity)
```

### 4.5 Fanning out a short job can lose: sending lists to tasks copies them

- **Numbers:** HLL fold of 100k hashes: one process 3.3 ms; the same split
  over one task per scheduler 4.4 ms (and slower at every size). Batched
  Levenshtein: below ~10k words one process beats 12 chunks.
- **Conditions:** under load.
- **Current:** the stored `hll_update_many` Elixir side, one process: <!-- fig elixir_ms:hll_update_many -->3.25 ms<!-- /fig -->.
- **Source:** [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs) (variant E8), [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs).
- **Status:** provisional.

### 4.6 Chunk sizes for a large file: tens of MB per `:file.pread`

- **Numbers:** 1BRC 100M rows, `par_atomics`, best of 3: 4 MB chunks 2116 ms,
  8 MB 1884, 16 MB 2120, 32 MB 1818, 64 MB 1807; the default (at most 32 MB,
  at least 4 chunks per scheduler) is 28 MB there.
- **Source:** [`one_brc/elixir.exs`](https://github.com/DanielLuning/defk/blob/main/examples/one_brc/elixir.exs) (0323114).
- **Status:** measured.

### 4.7 Scaling flattens past the performance cores

- **Numbers:** 10M spins in 48 chunks, schedulers 1 / 2 / 4 / 8 / 12:
  Elixir 1854 / 786 / 351 / 166 / 139 ms; defk 347 / 177 / 93 / 52 / 48 ms;
  defk's lead 5.3x / 4.5x / 3.8x / 3.2x / 2.9x. Elixir on a one-scheduler VM
  is slower per spin than one process on a 12-scheduler VM (185 vs 109 ns),
  not investigated.
- **Current:** the 12-scheduler sizes are the stored sweep, in
  `examples/scoreboard.json`; the other scheduler counts are not stored.
- **Source:** [`monte_carlo_rtp.exs`](https://github.com/DanielLuning/defk/blob/main/examples/monte_carlo_rtp.exs) (ff2fcd6).
- **Status:** measured.

### 4.8 A fast kernel call may not need chunking at all

- **Numbers:** `geo_nearest`: one kernel call ~1.0-1.3 ms; K chunked kernel
  calls (K = 2..24) 0.9-1.3 ms, no gain. `rolling_stats`: defk in 12 chunks
  1.5-2.3 ms against ~1.9 ms for one call.
- **Current:** the stored one-call defk sides: `geo_nearest` <!-- fig defk_ms:geo_nearest -->1.06 ms<!-- /fig -->,
  `rolling_stats` <!-- fig defk_ms:rolling_stats -->1.09 ms<!-- /fig -->.
- **Source:** [`geo_nearest.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geo_nearest.exs), [`rolling_stats.exs`](https://github.com/DanielLuning/defk/blob/main/examples/rolling_stats.exs).
- **Status:** measured (geo_nearest); provisional (rolling_stats).

### 4.9 A short first slice on a crowded run queue spreads short kernel calls (default since `defk-04y`)

A yielding kernel's function reads `:erlang.statistics(:total_run_queue_lengths)`
and passes it to its NIF. When processes are waiting, the call yields every
50 us instead of every 250 us for its first millisecond, so it charges
reductions five times faster there and ERTS wakes idle schedulers (4.2). A lone
call keeps 250 us. `use Defk, adaptive_slice: false` turns it off.

- **Cost of the check per call** (ns, idle / 11 schedulers busy):
  `statistics(:total_run_queue_lengths)` 7.8 / 9.3;
  `statistics(:run_queue_lengths)` plus `:lists.nth` of `system_info(:scheduler_id)`
  (the caller's own queue) 60 / 81; `statistics(:run_queue)` 43 / 1954 (it
  locks every queue); `system_info(:scheduler_id)` alone 3. A tiny yielding
  call (`count_primes(10)`) goes from 40-43 to 49-58 ns with the total check
  and to 102-132 ns with the own-queue check (before the cheaper slice clock
  of 5.13, which took ~20 ns off every yielding call). The NIF API has no run-queue
  length, so the check is a BIF call in Elixir. 9 ns is 0.0014% of a 0.65 ms call.
- **Lone calls** (`count_primes`, median of 15 interleaved rounds, vs the
  250 us slice): 0.65 ms call -0.6 to +0.1% on 12 schedulers, -0.2 to -0.1%
  on one; 2M (~0.5 s) +0.1 to +0.2%: noise. A 50 us slice for the whole call
  (`fixed50`) costs +8.1% (0.65 ms) and +7.1% (2M) on one scheduler and
  +0.4% / +7.1% on 12.
- **Spread** (wall ms / schedulers used, median of 9 rounds, two sessions;
  250 us -> adaptive (total check) -> own-queue check -> `fixed50` ->
  250 us under `+swt very_low`; Elixir of equal length on a default VM):
  - 48 x 0.65 ms, `Task.async_stream`: 13.6-13.7 / 3 -> 5.6-5.7 / 10-11 ->
    5.8-5.9 / 10 -> 5.6-5.7 / 10-11 -> 4.4 / 10-12; Elixir 4.6 / 11.
  - 48 x 0.65 ms, `Task.async` + `Task.await_many`: 4.6-5.0 / 11 -> 4.3-4.5
    / 12 (all treatments 4.3-4.9).
  - 12 x 0.55 ms, `Task.async_stream`: 4.2 / 2 -> 2.1 / 7 -> 2.4 / 5 ->
    2.1-2.2 / 6 -> 1.2-1.3 / 10-11; Elixir 1.3 / 11.
  - 48 x 5 ms (already spread): 35.5-35.7 / 11-12 -> 31.4-31.6 / 12 ->
    31.8-32.3 / 12 -> 31.9-33.0 / 11-12 -> 30.9-31.4 / 11.
- **Examples** (12 or 48 chunks under `Task.async_stream`, median of 15, two
  sessions; 250 us -> adaptive -> own-queue -> `fixed50` -> `+swt very_low`):
  `batched_levenshtein` 234k words, 12 chunks 3.8-3.9 / 2 -> 1.9 / 5-6 ->
  2.2 / 4-5 -> 1.9-2.0 / 5 -> 1.0-1.1 / 9-10; `monte_carlo_rtp` 1M, 48
  chunks 12.7 / 3 -> 5.5 / 10 -> 5.7-5.9 / 9 -> 5.5 / 10 -> 4.6 / 8-9;
  `cosine_topk` 100k, 12 chunks 7.7-7.8 / 5 -> 3.9-4.1 / 9-10 -> 4.5 / 9
  -> 4.1 / 9-10 -> 3.7 / 8-9. One call: 5.6 ms, 30 ms and 20 ms. The adaptive
  slice recovers 70-93% of what `+swt very_low` gains (synthetic and
  examples); under `+swt very_low` the treatments do not differ.
- **Tick gap** (1 ms ticker, one scheduler, 2M `count_primes`): lone, p99
  2.25 ms for every treatment; with three more kernel calls queued, p99
  3.2 ms for 250 us and adaptive alike (the slice is short only for the
  first ms), 2.05 ms for `fixed50`; over 15 runs of the final code, worst
  gap per run median 3.30 ms (max 3.99) at 250 us and 3.34 ms (max 3.83)
  adaptive. A slice is never longer than 250 us, so the gap never grows.
- **Didn't help:** switching to 50 us inside the kernel after a resume that
  waited more than 20 us (no Elixir check): 48 x 0.65 ms 12.7 / 3 against
  13.6 / 3, `batched_levenshtein` 3.0 / 2 against 3.9 / 2. The first 250 us slice already charges
  4000 reductions, and the queue's wakeup counter needs more of them sooner.
  The own-queue check spreads slightly less than the total check and costs
  7x more; `statistics(:run_queue)` costs ~2 us when schedulers are busy.
- **Still better:** `+swt very_low` (4.3) beats the adaptive slice by
  another 1.1-1.8x on these fan-outs. Fewer, bigger chunks or `Task.async` +
  `Task.await_many` remain the first fix.
- **Conditions:** load average 2.2-2.9 at the start of each block (rising
  to 4-5 during some), OTP 29.0.3, 12 schedulers; treatments interleaved in
  one VM. The `fixed50` and in-kernel-gap columns used the experimental API
  of commit c552fb1.
- **Source:** `defk-04y`, `defk-6lr`, [`bench/run_queue_check_cost.exs`](https://github.com/DanielLuning/defk/blob/main/bench/run_queue_check_cost.exs), [`bench/adaptive_slice.exs`](https://github.com/DanielLuning/defk/blob/main/bench/adaptive_slice.exs), [`bench/adaptive_slice_examples.exs`](https://github.com/DanielLuning/defk/blob/main/bench/adaptive_slice_examples.exs), `defk_slice_init` in [`priv/defk_runtime.h`](https://github.com/DanielLuning/defk/blob/main/priv/defk_runtime.h).
- **Status:** measured (moderate load noted).

<!-- defk-example skip: generated code, shown for what a yielding kernel's function does -->
```elixir
# what `defk spin(n :: i64) :: i64` (a yielding kernel) defines
def spin(n), do: __defk_native_spin__(n, :erlang.statistics(:total_run_queue_lengths))
```

---

## 5. The NIF boundary

### 5.1 A call costs tens to a hundred-odd nanoseconds; never call per element

- **Numbers:** results-snapshot micro-benchmark: kernel call 12 ns against 1.6 ns for
  an Elixir call. `poor_tiny_calls`: "each NIF call adds ~10 ns", about the
  whole per-element cost of the Elixir version, so a kernel call per element
  inside `Enum.map` is 0.29x (1M readings: Elixir 13.3 ms, defk 45.5 ms,
  45 ns an element). `ws_masking`: at 125 B the call is the
  cost, ~0.12-0.13 us for a kernel and about the same for a NIF.
  `hashes`: a kernel call costs ~35 ns more than siphash's NIF call (one call
  per key 0.085 ms for 1k keys, the batch 0.048-0.055 ms). These figures
  disagree (see 8.2, open questions).
- **Conditions:** results snapshot "noisy, single runs"; ws_masking under load;
  `poor_tiny_calls` quiet, its stored scoreboard row (2026-10-21, `03771114`).
- **Current:** the stored rows: `poor_tiny_calls` <!-- fig speedup:poor_tiny_calls -->0.29×<!-- /fig --> (Elixir
  <!-- fig elixir_ms:poor_tiny_calls -->13.3 ms<!-- /fig -->, defk <!-- fig defk_ms:poor_tiny_calls -->45.5 ms<!-- /fig -->); the `hashes` SipHash
  batch, defk <!-- fig defk_ms:hashes_siphash24 -->0.074 ms<!-- /fig -->.
- **Source:** [results snapshot](https://github.com/DanielLuning/defk/blob/main/docs/project.md#results-snapshot), [`poor_tiny_calls.exs`](https://github.com/DanielLuning/defk/blob/main/examples/poor_tiny_calls.exs), [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs), [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs).
- **Status:** measured; ws_masking provisional. The per-call figure is
  superseded by 5.13: 11-13 ns for a kernel without a loop, 37 ns for a
  yielding one before the cheaper slice clock and 21 ns after; the rule
  (never call per element) stands. The first version of this entry gave
  `poor_tiny_calls` as 0.38-0.43x, from a run with no stamp; the stored
  0.29x replaces it.

<!-- defk-example run: packed = <<1.0::float-64-native>>; readings = [1.0, 2.0] | defs: defmodule Clamp.Kernels do def clamp_all(packed), do: packed; def clamp(x, lo, hi), do: x |> max(lo) |> min(hi) end -->
```elixir
# fast: one call per batch
Clamp.Kernels.clamp_all(packed)
# slow: one call per element
Enum.map(readings, &Clamp.Kernels.clamp(&1, -10.0, 90.0))
```

### 5.2 A call that allocates paid ~50 ns for its owned-buffer table; the first slots now live in the frame

- **Numbers:** per call, best of 15 over 100k calls. Returning `length(p)`
  as an `i64`: 15 ns. The same as a one-byte bitstring: 125 ns before, 60-70
  ns after. `alloc(u8, 1)` returned as `[u8]`: 105 ns before, 58-62 ns
  after. So the extra cost was not the bitstring but the owned-buffer
  machinery every allocating call pays, and ~50 ns of it was the
  `enif_realloc` and `enif_free` of the table that lists a call's owned
  binaries. The table's first four slots are now in the kernel's frame, and
  the heap table is allocated only by a call's fifth buffer. What remains of
  a one-buffer call (~45 ns over a scalar call): the `enif_alloc_binary` and
  its release or transfer, plus 12 ns for a bitstring result's tuple and
  the wrapper's sub-binary match (an empty bitstring result: 27 ns).
  Appends are cheap: 57 one-byte appends 190-210 ns per call, 450 appends
  650-710 ns (~1.4 ns each, growth included).
  Not adopted: starting the accumulator at 256 bytes instead of 64. 57
  appends 174-182 ns (-10%), but 450 appends 708-745 ns (no gain) and the
  one-byte result +3-5 ns; within noise either way.
  `gorilla_encode` (1,000 calls of 100-point blocks): defk 2.206 ms to
  2.06 ms (2.05x to 2.23x), the 100-point sweep row 19.2 ms to 16.5 ms.
- **Conditions:** load 4-5 on 12 cores, before/after runs interleaved by
  rebuilding; provisional.
- **Source:** `defk-cao`, [`bench/bits_call_cost.exs`](https://github.com/DanielLuning/defk/blob/main/bench/bits_call_cost.exs), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs).
- **Status:** measured, provisional (loaded machine).

### 5.3 Packing a list often costs more than the kernel

If the data arrives as a list, packing it is part of the defk cost, and it
is often most of it.

- **Numbers:** `poor_list_data`: pack + kernel sum is 0.07x of
  `Enum.sum` (1M floats: 72.6 ms against 5.3 ms, about 14x slower).
  `hll_update_many` at 100k: kernel 0.07 ms of
  0.36 ms, the rest is the pack. `gorilla_encode` at 1M points: about half of
  defk's time is the pack (~6 ns per point). `geohash` encode of 100k
  points: packing two lists costs another 5.5 ms on a 1.9-2.0 ms kernel; the
  decode's list output adds 2.4 ms.
- **Conditions:** `poor_list_data` quiet, its stored scoreboard row
  (2026-10-19, `8fa900b7`); hll and gorilla under load; others load not
  recorded.
- **Current:** the stored rows: `poor_list_data` <!-- fig speedup:poor_list_data -->0.07×<!-- /fig --> (Elixir
  <!-- fig elixir_ms:poor_list_data -->5.27 ms<!-- /fig -->, defk <!-- fig defk_ms:poor_list_data -->72.6 ms<!-- /fig -->); `hll_update_many`'s whole
  call <!-- fig defk_ms:hll_update_many -->0.316 ms<!-- /fig -->.
- **Source:** [`poor_list_data.exs`](https://github.com/DanielLuning/defk/blob/main/examples/poor_list_data.exs), [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs), [`geohash_crc.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geohash_crc.exs).
- **Status:** measured; hll and gorilla provisional. The first version of
  this entry gave `poor_list_data` as 0.35-0.37x (about 3x slower), from a
  run with no stamp; the stored 0.07x replaces it. The script did not
  change between the two, and the cause of the difference is not measured.

<!-- defk-example run: totals = [1.0, 2.0] | defs: defmodule Sum.Kernels do def sum(packed), do: byte_size(packed) end -->
```elixir
# loses for one pass over a list
packed = for x <- totals, into: <<>>, do: <<x::float-64-native>>
Sum.Kernels.sum(packed)
# wins: data already packed (a binary from a file, a socket, :persistent_term), or packed once and reused
```

If you must pack, see 2.2.

### 5.4 Batch break-even: the work per call must outweigh the call

- **Numbers:**
  - `per_pair_distance`: one kernel call per string pair is 3.2-3.4x at
    8-16 bytes (a quadratic DP outweighs the call), 1.1-1.2x at 4 bytes.
    Batching from a *list of pairs* was slower than per-pair calls (18 vs 13
    ms for 50k pairs: the packing costs more); from an already-packed blob
    it was 4.2-4.6x at 4 bytes.
  - `geohash` one point per call 0.77-0.85x (10k calls).
  - `codecs` base58: one 32-byte key per call 1.04 us against Elixir 0.94
    us; 100 keys 2.5x; 10k keys 2.59-2.68x. On 2026-10-20 (provisional):
    one key 0.91-1.06 us against 0.86-1.43 us, 100 keys 3.9-4.0x, 10k
    keys 3.35-3.55x; one key per call is still about level.
  - `hash_chain` HMAC: 1 nonce 0.5x, 100 nonces 0.86-0.91x, 10k 1.1-1.2x, 1M
    1.33-1.47x.
  - `utf8_valid`: at 1 KB the kernel's fixed cost (tables built per call)
    loses, 0.56-0.68x at 64 KB.
- **Conditions:** hash_chain under load; others load not recorded.
- **Current:** the stored `geohash_encode_single` row (10k calls)
  <!-- fig speedup:geohash_encode_single -->1.6×<!-- /fig -->; the base58, HMAC and `utf8_valid` sizes are
  stored sweeps, in `examples/scoreboard.json`.
- **Source:** [`per_pair_distance.exs`](https://github.com/DanielLuning/defk/blob/main/examples/per_pair_distance.exs), [`geohash_crc.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geohash_crc.exs), [`codecs.exs`](https://github.com/DanielLuning/defk/blob/main/examples/codecs.exs), [`hash_chain.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hash_chain.exs), [`utf8_valid.exs`](https://github.com/DanielLuning/defk/blob/main/examples/utf8_valid.exs).
- **Status:** measured; hash_chain provisional. The geohash break-even size is contradictory (see 8.2, open questions).

### 5.5 Keep results packed; decode to a list only when the caller needs one

- **Numbers:** sort 1M i64 keys: packed in and out 4.3-5.3x (kernel 63-76
  ms against 300-380 ms); decoded to a list 2.3-2.7x (the decode is 40 ms).
  `batched_levenshtein`: converting the 234k distances to a list costs
  ~1.0 ms of 6.7 ms.
- **Current:** the stored rows of 1M keys: packed in and out <!-- fig speedup:sort_packed -->6.0×<!-- /fig -->
  (Elixir <!-- fig elixir_ms:sort_packed -->355 ms<!-- /fig -->, defk <!-- fig defk_ms:sort_packed -->59.5 ms<!-- /fig -->); decoded to a list
  <!-- fig speedup:sort_to_list -->3.8×<!-- /fig -->.
- **Source:** [`sort_u64_keys.exs`](https://github.com/DanielLuning/defk/blob/main/examples/sort_u64_keys.exs) (ad7b46b), [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs).
- **Status:** measured; batched_levenshtein provisional.

<!-- defk-example run: packed = <<3::signed-64-native, 1::signed-64-native>>; q = "a"; blob = "b"; offs = <<>>; n = 1 | defs: defmodule Keys.Kernels do def sort_i64(packed), do: packed end; defmodule K do def lev_myers(_q, _blob, _offs, _start, _n), do: <<1, 2>> end -->
```elixir
packed |> Keys.Kernels.sort_i64()                     # stays packed
:binary.bin_to_list(K.lev_myers(q, blob, offs, 0, n)) # [u8] result, list only if needed
```

### 5.6 What crosses the boundary for free, and what doesn't

Array inputs are views over the caller's binary (zero copy); a sub-binary at
an unaligned offset is copied once. Outputs are `enif_alloc_binary` buffers
handed over without a copy. Returning many terms is the expensive direction:
an external report has a 6 us Elixir function becoming 60-160 us as a NIF
because of term encoding. The kernel's error path uses `sigsetjmp(jb, 0)`:
plain `setjmp` saves the signal mask on macOS, a syscall that cost 160 ns
per call.

- **Source:** [design decisions](https://github.com/DanielLuning/defk/blob/main/docs/project.md#design-decisions-the-benchmarks-validated), [`beam-nifs.md`](https://github.com/DanielLuning/defk/blob/main/docs/beam-nifs.md), [`nif-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/nif-workloads.md) (external number).
- **Status:** measured (the 160 ns); external (the term-encoding numbers).

### 5.7 A large `alloc` used to block the scheduler; it is now zeroed in strips

- **Numbers:** one 85 MB `alloc` held the scheduler ~5 ms (`codecs`: a
  kernel that only allocs 85 MB gives a 5.0 ms tick gap, and the kernel
  encoding 64 MB, which yields in its loop, still showed 4.6-4.8 ms). After zeroing in 1 MiB strips with a safepoint after each: one
  cold 85 MB alloc 3.88 ms -> 2.00-2.55 ms; 20 warm allocs 6.70-6.92 ms ->
  1.94-2.28 ms. 64 KiB strips were ~30% slower than one memset (461 vs 350
  us); 1 MiB strips showed no difference. Skipping the zeroing when every
  element is provably written: `scale` of 1M f64 170 -> 131 us (-23%),
  `encode16` 1 MB 338 -> 297 us (-12%), base64 unchanged.
  Two more shapes skip it since `defk-i5r`: a `for ..., reduce:` writing a
  captured array (`monte_carlo_rtp`'s draws and uniforms: the whole example
  373 -> 361 ms, medians 395 -> 376, within the spread) and nested range
  loops writing a row-major index (`image_resize`'s 3 allocs: 1.39 -> 1.40
  ms, no change: its output is 300 KB and the resampling dominates). Not
  kept: rewriting `encode64` from a loop over the full quads plus a tail
  into one loop over every quad with the last one's values conditional,
  so the proof accepts it: it skipped the memset but ran 0.253 -> 0.39 ms
  (+54%), the per-quad branches cost far more than the zeroing. A tail
  shape stays zeroed: proving the tail writes exactly the rest needs
  `div`/`rem` arithmetic.
- **Conditions:** under load (load average 4-5; the `defk-i5r` runs at 8-12).
- **Source:** `defk-ktw` comment 2026-10-10, `defk-i5r`, [`codecs.exs`](https://github.com/DanielLuning/defk/blob/main/examples/codecs.exs), [`image_ops.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_ops.exs), [`monte_carlo_rtp.exs`](https://github.com/DanielLuning/defk/blob/main/examples/monte_carlo_rtp.exs). The other whole-buffer copies run in strips since `defk-oed` (5.12).
- **Status:** provisional; the `codecs` 4.6-4.8 ms numbers are superseded by `defk-ktw`.

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
# not zeroed: the first statement mentioning x writes every element
x = alloc(f64, 2 * n)
for i <- 0..(n - 1)//1 do
  x[2 * i] = a[i]
  x[2 * i + 1] = b[i]
end
```

### 5.8 A returned state costs a full copy per call: noise at 16 KiB, the whole call from 1 MiB

Value semantics (ADR-0001) means a kernel that updates state copies it once
per call: one `enif_alloc_binary` and one `memcpy`. That is the same cost as
Elixir's `:binary.copy/1` of that size, plus ~0.1 us.

- **Numbers** (us per call, the state chained through the kernel; share =
  copy / call):
  - **Copy cost:** 0.35-0.39 us at 16 KiB, 14-15 us at 1 MiB, 260-300 us
    at 16 MiB and 2.2-2.5 ms at 128 MiB. That is 55-75 GB/s from 1 MiB up.
  - **HLL, 16 KiB, p = 14:** the copy is 75-83% of the call at 100 hashes,
    30-33% at 1k and 4-5% at 10k. Even at 100 the call is 0.47 us, against
    0.019 ms for the best Elixir.
  - **Bloom filter, 1 MiB, k = 7:** the copy is ~100% at 1 and at 100
    inserts, and 20-25% at 10k.
  - **Bloom filter, 16 MiB:** ~100% at 1 and at 100 inserts, and 87-89% at
    10k. Copying 16 MiB evicts the state from the caches, so the writes
    after it run 4x slower than the same probes on a warm buffer (70-79 us).
  - **Streaming window, 128 MiB, one byte touched:** 100%, and the copy has
    no safepoint; it runs in strips since `defk-oed` (5.12).
  - **An Elixir `:atomics` Bloom filter** is updated in place. One insert
    takes 0.08 us, against 15 us (1 MiB) and 260-280 us (16 MiB) for the
    kernel. 100 inserts take 8-9 us, against the kernel's 15 us and
    250-310 us. At 10k inserts the kernel wins: 12-15x at 1 MiB and
    1.6-2.2x at 16 MiB.
- **Conditions:** best of 7, interleaved, two runs, load average 28-37. The
  shares are ratios of numbers taken back to back and held within a few
  points across five runs.
- **Source:** [`state-copy-cost.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/state-copy-cost.md), [`bench/state_copy_cost.exs`](https://github.com/DanielLuning/defk/blob/main/bench/state_copy_cost.exs), `defk-sve.1`.
- **Status:** provisional.

<!-- defk-example run: import Bitwise; bytes = 1024; b = 77; bits = <<0>>; hashes = <<>> | defs: defmodule Bloom.Kernels do def add(bits, _hashes, _k), do: bits end -->
```elixir
# fast for a filter of 1 MiB or more and small batches: :atomics, set in place
a = :atomics.new(div(bytes, 8), signed: false)
w = (b >>> 6) + 1
:atomics.put(a, w, :atomics.get(a, w) ||| 1 <<< (b &&& 63))
# slow there: a kernel that returns the new bits copies every byte per call
bits = Bloom.Kernels.add(bits, hashes, 7)
```

### 5.9 A big state chained through a kernel: one GC per call keeps binary memory at one or two states

- **Numbers:**
  - **One process**, a 16 MiB state chained through a kernel: it collects
    once per call. Binary memory peaks at 32 MiB (once 48 MiB) above the
    base and is freed when the process exits. It reaches 3.7-3.8k calls/s
    (62-64 GB/s), so 10k calls/s of 16 MiB (168 GB/s) is out of reach.
    Twelve processes together reach 5.0-6.4k calls/s (85-107 GB/s), with
    128-320 MiB of binaries live at the peak.
  - **A 1 MiB state** keeps up 10k calls/s with 1 MiB live, and reaches
    64.7k calls/s flat out.
  - **A process that also holds 256 MiB of other live binaries** collects
    only every 4-5 calls. The dead outputs pile up in between, and each copy
    lands in cold memory: 1 MiB 14-15 -> 24-27 us, 16 MiB 260-289 ->
    460-587 us (1.6-2.2x). 16 KiB is unaffected. Measured in the benchmark
    script's own process, the 1 MiB copy was 46-60 us.
- **Conditions:** 3 s per row, `:erlang.memory(:binary)` sampled every
  5 ms, under load (load average 28-37).
- **Source:** [`state-copy-cost.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/state-copy-cost.md#gc-and-binary-memory), [`bench/state_copy_cost.exs`](https://github.com/DanielLuning/defk/blob/main/bench/state_copy_cost.exs), `defk-sve.1`.
- **Status:** provisional.

The same rule holds for any benchmark of a kernel that returns a large
binary: time it in a fresh process, not in a process that holds the other
inputs.

### 5.10 Many small solves: run the caller's loop inside the kernel (12x), not one call per solve (2.3-5.3x)

Crux's `satisfying_scenarios` (Ash authorization) makes 1 + V solver calls
per scenario: a solve, one implication query per literal of the cube, a
blocking clause, repeat. At an Ash-shaped formula with 12 policies (109
variables, 280 clauses, 89 scenarios) the whole loop in one kernel call
(`solve_all`) takes 17.5-18.7 ms against 217-224 ms for the best Elixir (the same
loop in Elixir on the Elixir CDCL; Crux on it is 248-264 ms): 11.8-12.4x, and
4.05-4.09x faster than Crux on picosat_elixir's NIF (71-73 ms). Called once per solve,
as `Crux.Implementation` does, the same kernel is 2.3-5.3x at 26-28 variables
and 2.48-2.58x at 104-109 (packing the clause list and unpacking the model are
part of each call), 1.63-1.76x faster than picosat. The batch input is the
formula and Crux's negation-encoding query in one CSR array; the blocking
clauses are the output.

- **Conditions:** load 3.5-7.7, four runs; Crux 0.1.4, picosat_elixir 0.2.3.
- **Source:** [`cdcl_sat.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat.exs), `defk-52v.15`; the per-call guidance is 5.11 (`defk-9p6.25`).
- **Status:** provisional.

### 5.11 A per-call SAT kernel: poor under ~12 variables, good from ~26, and batching still gains 2-4x

The pre-registered guess for `defk-9p6.25` was that a kernel called once per
solve, as a drop-in for simple_sat or picosat_elixir, would be marginal or
poor because the call and the packing cost as much as an Ash-sized solve
(the research's 31 us for packing). Measured, that held only for tiny
formulas. Inside Crux's `satisfying_scenarios` with the kernel as the solver
(`SatEx.solve/1`), against Crux on the faster of the DPLL sketch and the
Elixir CDCL: 0.6-0.9x at 5-11 variables (the DPLL solves 5 variables in
1.2 us, the kernel's pack + call + unpack is 1.8 us; a 1-clause formula
0.5 us), 1.1-1.6x at 16, 2.4-2.8x at 26-28 (the Ash-sized case, 2.5-2.8x on
two formulas, 20 enumerations each), 3.8-5.1x at 37-50, 4.3-5.0x at 109-166.
The crossover to the 2x bar is between 16 and 26 variables. Against the NIF
the kernel per call is 1.3-1.75x faster on one solve at 5-26 variables,
2.5-3.9x at 50-166 (Crux + picosat 1.1-1.8x slower than Crux + the kernel
above 11 variables), and 1.4x at n = 100-200 random 3-SAT on the seeds timed
(picosat is stronger on others: 5.10, 7.9). The floor of a call is not the
boundary (a kernel call on packed arguments is 0.4-0.7 us) but the Elixir
side: building each query's clause list and packing it (0.05 us for one
clause, 0.75 us at 10). The same enumeration in one kernel call is faster
again: 1.9-3.8x over the kernel per call from 16 to 166 variables (1.4-3.4 us
per solve against 2.5-9.4 at 5-37 variables; 11.7-19.8 against 29-45 at
109-166), and 0.7-0.8x on a formula that needs only one solve (7-9 us of
encoding and a larger state). So: per call is a fine drop-in from about 20
variables up and no trap; below ~12 variables stay in Elixir; where one
question makes several solves, batch it.

- **Conditions:** load 3-7, three runs on an Apple M4 Pro; Crux 0.1.4, picosat_elixir 0.2.3; formulas are Ash-shaped, P = 1 to 20 policies (5 to 166 variables), best of 3-5 interleaved rounds.
- **Source:** [`cdcl_sat_per_call.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat_per_call.exs) (tables 1-3 in its output), [`cdcl_sat.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat.exs), `defk-9p6.25`.
- **Status:** provisional.

### 5.12 Whole-buffer copies outside loops held the scheduler; they now run in strips, and a big bitstring result is handed over

- **Numbers:** worst 1 ms-ticker gap on one scheduler (`bench/tick_gap.exs`
  style; the floor on this loaded machine was 2.0-2.4 ms, see 1.8). A
  value-semantics copy of the input before a write: 64 MB 1.2-9.7 ms, 256 MB
  3.9-94 ms (the 94 ms run was the first, cold pages) -> 1.4-2.5 ms and
  2.3-4.4 ms with 5 and 14 yields. A misaligned `[i64]` input of 256 MB,
  copied at entry: 4.0-4.1 ms -> 1.9-2.2 ms. A bitstring accumulator built
  to 256 MB and returned: 80-89 ms -> 47-72 ms; not returned (`bit_size`
  only): 38-71 ms, so the copy-out at return was up to ~50 ms and is gone
  (the buffer is handed over, shrunk to its bytes, above 1 MiB), and what
  remains is `enif_realloc_binary` doubling the buffer, 64 MB -> 128 MB ->
  256 MB, each a copy at once: 64 MB 11-17 ms, 8 MB 2.3-2.5 ms. The memset
  of the grown region is now a strip (1 MiB) at a time, as the appends
  reach a zeroed mark kept in the buffer's header (the mark's load in the
  append costs nothing measurable: 450 appends 920-1,000 ns either way);
  dropping the memset altogether, with an append that masks the word it
  writes, cost ~1 ns per append (450 appends to 1,330 ns), since appends
  are a dependent chain through the same word, so it was not kept. Bounding the realloc needs a
  chunked accumulator; no workload in the catalog builds a bitstring that
  large in one call. A kernel without a loop copies a misaligned input at
  once: the prologue's safepoint would make every array-taking kernel pay
  the yielding machinery (`length(p)`: 15 -> 42 ns per call).
- **Conditions:** load 4-11 on 12 cores, 3 runs each; provisional.
- **Source:** `defk-oed`, [`bench/tick_gap.exs`](https://github.com/DanielLuning/defk/blob/main/bench/tick_gap.exs), `test/strip_copies_test.exs`.
- **Status:** measured, provisional (loaded machine).

### 5.13 Where a call's nanoseconds go: the BEAM's NIF call first, then the clock read of a yielding kernel

A kernel call stage by stage, measured on the generated C itself:
`bench/call_cost.exs` takes the bench module's C, removes one piece per
variant (the `sigsetjmp`, the fault-containment stores, the entry clock
read, the slice init) and loads each variant as its own library. Each
number is the median of 9 interleaved rounds of 1M calls, minus the empty
loop. The non-yielding figure settles 8.2's per-call question: 11-13 ns, of
which the BEAM's own NIF call and the term decoding are 6.

- **The floor** (ns): an Elixir remote call 0.2 (inside the loop's noise); a
  bare NIF that returns its argument 3.7; a plain NIF that decodes two i64
  and encodes one 6.2; the same with a `sigsetjmp(jb, 0)` 7.7.
- **A non-yielding kernel** (`add/2`, no loop, so the NIF is the function):
  11.5. The `sigsetjmp` is 2.5 of it (9.0 without), the fault-containment
  store pair 1.2 (10.3 without), and the frame's field stores, the slice
  init, the two `noinline` calls and `defk_finish` about 1.6 (8.2 with
  neither). Three f64 in and one out (`clamp/3`, `poor_tiny_calls`' kernel)
  13.0; one `[i64]` argument 11.7.
- **A yielding kernel with one loop trip** (`loop1/1`), before the change:
  its NIF alone 33.4; without the entry clock read 11.8, so
  `enif_monotonic_time` cost 21.6 per call; the slice init (the hint's
  decode) 0; the kernel's function (the hint BIF
  `statistics(:total_run_queue_lengths)` and one more call) 3.9 on top,
  37.3 in all; the BIF alone 7.8. The same loop with `yield: false` 10.4.
- **Clock reads** on top of the bare NIF: `enif_monotonic_time(ERL_NIF_USEC)`
  26.7; `clock_gettime(CLOCK_MONOTONIC)` 15.6; `mach_absolute_time` 4.5.
- **The change:** the slice clock is `defk_now_us` in the runtime header.
  On Apple platforms it reads `mach_absolute_time`, converted with the
  timebase read once per library at load; elsewhere it is still
  `enif_monotonic_time` (Linux is not measured; its clock is a vDSO
  `clock_gettime`). After (two runs, the second on the final header): the
  yielding NIF alone 12.4-12.6 (the clock read 1.2-1.5 over the variant
  without it), through its function 21.2-21.6; `add/2` 10.7-11.0,
  unchanged within noise. A tiny yielding call went from 37 to 21 ns. What
  remains over a non-yielding call is the hint BIF and its function, about
  9 ns, which cannot be skipped without knowing the call is short.
- **Not changed, and why:** the `sigsetjmp` is where an argument error and
  a contained fault land; the store pair is fault containment (6.29); the
  hint is what spreads short calls (4.9); a kernel with no loop already has
  no hint and no clock. The function does nothing but the BIF, so there is
  nothing to thin in it.
- **The small-input crossovers, re-measured and stored** (`mix defk.examples
  --bench --snapshot`, quiet, the stored rows of 2026-10-19 -> this run):
  `ws_masking`, 10,000 frames of 125 B: defk 1.231 -> 1.129 ms (123 -> 113
  ns a frame), the ratio 1.46x -> 1.47x only because the Elixir side also
  measured faster this session (1.79 -> 1.66 ms); over bandit_native 1.2x ->
  1.21x; the crossover stays 1024 B. `geohash_crc` one point per call: defk
  1.953 -> 1.657 ms, 1.29x -> 1.58x (pre-registered poor, measured
  marginal, accepted by the script's boundary rule: pack two floats and
  call, for a 50-bit loop). `poor_tiny_calls` 53 -> 45 ns a call, 0.28x ->
  0.29x: its kernel has no loop, so no clock, and nothing on its path
  changed; that is the session-to-session spread. `utf8_valid` 1.04x ->
  1.06x: 16 MB of work per call. An earlier run of the same four, before the
  commit, gave ws_masking 1.77x and geohash 1.62x: the ratios move with the
  Elixir side's run, the defk times less.
- **Found on the way:** an ERTS clock read is not free of side effects.
  `erts_get_monotonic_time` stores the time in the scheduler's data and
  resets its reduction counter, and the scheduler bumps its timer wheel from
  that stored time. Forced yields (`__defk_force_yields__/1`, the test mode)
  charge no reductions, so with the cheap clock nothing advanced the
  scheduler's time during a forced-yield kernel, and a test process that
  slept 1 ms on the same scheduler woke only when the kernel ended
  (`bitstring_test`, "a process killed mid-build"). The forced path now
  reads the ERTS clock once per forced yield, as the old slice clock did at
  every re-entry; a normal yield charges reductions through
  `enif_consume_timeslice`, so the scheduler reads its own clock there.
- **Conditions:** M-series Mac, 12 schedulers, OTP 29, Elixir 1.20.2, Apple
  clang, on battery; other processes at 0.1-0.8 cores (the ps quiet test)
  before each block; before and after are two runs of the same script.
- **Current:** the stored rows: `ws_masking` at 125 B <!-- fig speedup:ws_masking -->1.5×<!-- /fig --> (Elixir
  <!-- fig elixir_ms:ws_masking -->1.66 ms<!-- /fig -->, defk <!-- fig defk_ms:ws_masking -->1.13 ms<!-- /fig -->), over bandit_native
  <!-- fig native:ws_masking -->1.2×<!-- /fig -->, crossover <!-- fig crossover:ws_masking -->1024 B<!-- /fig -->; `geohash_encode_single` defk
  <!-- fig defk_ms:geohash_encode_single -->1.66 ms<!-- /fig -->, <!-- fig speedup:geohash_encode_single -->1.6×<!-- /fig -->; `poor_tiny_calls`
  <!-- fig speedup:poor_tiny_calls -->0.29×<!-- /fig -->; `utf8_valid` <!-- fig speedup:utf8_valid -->1.1×<!-- /fig -->.
- **Source:** `defk-25s`, [`bench/call_cost.exs`](https://github.com/DanielLuning/defk/blob/main/bench/call_cost.exs), [`bench/call_cost_nif.c`](https://github.com/DanielLuning/defk/blob/main/bench/call_cost_nif.c); `defk_now_us` in [`priv/defk_runtime.h`](https://github.com/DanielLuning/defk/blob/main/priv/defk_runtime.h).
- **Status:** measured.

### 5.14 Elixir mode is never the fast side of a kernel: 7-110x the kernel at 1-16 B, and a 220-250 ns floor per call

defk compiles each kernel to Elixir as well as C (Elixir mode, the test
oracle), so could a call switch to that Elixir below the crossover size,
where the kernel's call cost still outweighs its work? Measured once, to
close the question: no. Elixir mode's per-call floor is 10x a kernel call,
and its loops are slower than the optimised Elixir an example compares the
kernel against. The rule stands: Elixir mode is never a fallback in
production and never a baseline (`Defk.ElixirMode`, CONTEXT.md); these
numbers are an exploration, not a baseline.

- **Numbers** (ns per call, median of 7 interleaved rounds of 20,000 calls,
  two runs; kernel / Elixir mode / optimised Elixir, then Elixir mode over
  each):

  | kernel | size | kernel | Elixir mode | Elixir (opt.) | mode/kernel | mode/Elixir |
  |---|---|---|---|---|---|---|
  | `xxh64` (read-only) | 1 B | 36 | 603 | 178 | 17x | 3.4x |
  | | 16 B | 36 | 875 | 350 | 24x | 2.5x |
  | | 256 B | 48 | 5,363 | 2,882 | 112x | 1.9x |
  | | 1 KiB | 80 | 18,100 | 9,437 | 227x | 1.9x |
  | `siphash24` (read-only) | 1 B | 40 | 3,002 | 1,717 | 76x | 1.7x |
  | | 16 B | 42 | 4,745 | 2,913 | 112x | 1.6x |
  | | 256 B | 110 | 32,800 | 20,500 | 298x | 1.6x |
  | | 1 KiB | 345 | 125,700 | 77,700 | 364x | 1.6x |
  | `ws_mask` (alloc + writes) | 1 B | 83 | 566 | 82 | 6.8x | 6.9x |
  | | 16 B | 87 | 3,070 | 65 | 36x | 47x |
  | | 256 B | 123 | 36,600 | 268 | 299x | 137x |
  | | 1 KiB | 233 | 145,500 | 707 | 624x | 206x |
  | `add` (no loop) | | 17 | 248 | 3 | 15x | 79x |
  | `clamp` (no loop) | | 19 | 222 | 5 | 12x | 48x |

  The second run repeats every cell within a few percent (`xxh64` 1 B: 35 /
  623 / 190; `siphash24` 1 KiB: 353 / 125,900 / 76,000; `ws_mask` 1 KiB:
  231 / 150,000 / 716; `add` 17 / 254 / 3). The sizes 8 and 64 B lie
  between their neighbours in both runs.
- **Where the time goes.** The floor is the entry: `__defk_elixir__/2`
  checks every argument's type (`Ops.args!`), reads the native library's
  owned-buffer budget through the `__defk_stats__` NIF, and runs the body
  under a process-dictionary budget (`Ops.owned_call`); each integer
  operation then goes through a range-checked helper (`Ops.add`). A loop
  over a read-only array costs 1.6-3.4x the optimised Elixir: each element
  read is a helper call with a bounds check, where the Elixir baseline
  matches eight bytes at a time. A write is `Ops.put_u8(out, j, v)`: a new
  binary per write, so a loop of n writes copies n bytes n times, and
  `ws_mask` at 1 KiB is 206x the Elixir loop and 624x the kernel.
- **The switch does not exist.** The ticket's test for a decision ticket
  was Elixir mode within ~2x of the optimised Elixir at small sizes, which
  the two read-only hashes meet from 64 B up (1.6-1.9x). But a size-based
  switch would replace the kernel call, and the kernel is 7-17x faster than
  Elixir mode at 1 B, 12-15x on a kernel with no loop at all, where the call
  is the whole cost (5.13): there is no size at which the generated Elixir
  is the fast side. No decision ticket is filed. What beats a kernel below
  the crossover is the hand-written Elixir of the example, as before.
- **Conditions:** M-series Mac, 12 schedulers, OTP 29, Elixir 1.20.2, on
  battery; other processes at 0.3-0.9 cores before each block (one block of the
  first run at 1.3, repeated at 0.9) (the ps
  quiet test).
- **Source:** `defk-vcx.2`, [`bench/elixir_mode.exs`](https://github.com/DanielLuning/defk/blob/main/bench/elixir_mode.exs) (the kernels and
  baselines of `hashes.exs` and `ws_masking.exs`, and `bench/call_cost.exs`'
  no-loop kernels); the rule: `defk-dtw.6`.
- **Status:** measured.

---

## 6. Making a defk kernel fast

Start with the fast-path report: `Defk.Report.print(Mod)`, or
`use Defk, report: :full` for clang's vectorisation verdict per loop. It
names each kept bounds check and the fact that would drop it. See
[`fast-path-report.md`](https://github.com/DanielLuning/defk/blob/main/docs/fast-path-report.md).

### 6.1 At its best a kernel loop runs at plain-C speed

- **Numbers:** ns per element over 5M f64: `sum` Elixir 8.5 (list) / 16.7
  (binary comprehension), defk 0.58, C 0.64; `dot` Elixir 12.2 (list), defk
  0.50, C 0.50. `count_primes(1M)`: Elixir 1400 ms, defk 180, C 186.
- **Conditions:** "noisy, single runs".
- **Source:** [results snapshot](https://github.com/DanielLuning/defk/blob/main/docs/project.md#results-snapshot), `bench/native.c`.
- **Status:** measured. Later runs give `dot` ~0.56 and `sum` 0.50-0.53 ns/elem (`defk-jlk`).

### 6.2 Write loops whose indices the compiler can prove in range

- **Numbers:** cosine top-k one call, 100k x 384: literal `@dim 384` 20 ms,
  `dim = length(q)` 25 ms (every access kept its check). Range facts for `2 * i`
  (`defk-upc`): 1 MB hex encode 0.601 -> 0.333 ms, decode 0.644 -> 0.503 ms.
  The same facts for `3 * g` and `4 * g` made base64 `encode64` on 1 MB
  489 -> 251-260 us (best of 41, three rounds, bisected over the merges of
  `main` from 7365e4a5 to 25954894: the first fast commit is the `defk-upc`
  merge 1ba18380, 2026-10-10). The whole codecs base64 round trip went from
  1.04 ms (2.9-3.0x) in the example's first header to 0.47-0.50 ms
  (6.1-6.7x) on 2026-10-20 (`defk-9p6.36`, provisional: other processes
  used 0.6-2.3 cores).
  `pcm_mix`: a variable block offset keeps two bounds checks in the sum loop,
  which then runs scalar and takes ~70% of the kernel (0.2-0.29 of 0.3-0.37
  ms); the check-free clamp loop beside it vectorises at width 8. Since
  linear facts (`defk-qdz`, 6.33), `all[hl + i]` in that loop is proven
  (`len(all) == hl + m`); `bufs[j * m + i]` stays, as `j * m` is a product
  of two variables (a later step), but the same loop written with
  `base = max(j * m, 0)` and `i <- 0..(min(m, length(bufs) - base) - 1)//1`
  is check-free (not measured yet).
- **Conditions:** under load.
- **Current:** the stored `codecs_base64` row, the 1 MB round trip: defk
  <!-- fig defk_ms:codecs_base64 -->0.465 ms<!-- /fig -->, <!-- fig speedup:codecs_base64 -->6.1×<!-- /fig -->.
- **Source:** [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs), `defk-n7k`; `defk-upc` comment 2026-10-10; [`pcm_mix.exs`](https://github.com/DanielLuning/defk/blob/main/examples/pcm_mix.exs), `defk-siy`; `defk-qdz` (`test/linear_facts_test.exs`).
- **Status:** provisional. Since facts from conditions (`defk-b38`, 6.34),
  `defk-9za`'s rolling difference and `defk-siy`'s second loop
  (`acc[i - m]` after `if m < 0, do: raise(...)`) are check-free
  (`test/condition_facts_test.exs`). Since products of two variables
  (`defk-pvt`, 6.37), `defk-n7k`'s `m[r * dim + j]` and `pcm_mix`'s
  `bufs[j * m + i]` are check-free too: the cosine top-k with a runtime
  `dim` went from 27-28 to 25-26 ms (the literal stays faster, 20-21 ms),
  and `pcm_mix`'s kernel lost 15-30%.

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
# proven: no bounds checks
n = min(length(a), length(b))
for i <- 0..(n - 1)//1, reduce: 0.0, do: (acc -> acc + a[i] * b[i])
table[band(h, 255)]                 # into a 256-element alloc or attribute
@dim 384                            # literal stride: m[r * @dim + j]
n = div(length(m), dim)             # a runtime stride: m[r * dim + j] for
for r <- 0..(n - 1)//1, j <- 0..(dim - 1)//1  # rows of dim, and r * dim unchecked
out = alloc(i16, n)                 # len(out) == n: out[i] for i <- 0..(n - 1)//1
base = max(j * m, 0)                # a block offset: bufs[base + i], and base + i
for i <- 0..(min(length(sums), length(bufs) - base) - 1)//1  # with no overflow check
for i <- (n - 1)..0//-1             # counting down: out[n - 1 - i], a[i]
x = max(x, 0)                       # an offset argument: a[x + i]
for i <- 0..(length(a) - x - 1)//1
# kept
a[i + 1]                            # nothing proves i + 1 < length(a)
m[(y * w + x) * ch + c]             # a product of three variables
acc[i - m]                          # i <- m..: nothing proves m >= 0 (add a raising guard)
```

### 6.3 Flat loops run in strips with one safepoint each

A per-iteration safepoint check stops clang vectorising a loop. A flat inner
loop (no nested loop) runs as a plain loop under `DEFK_STRIP` (2048) trips,
and in strips of 2048 with one safepoint each above that.

- **Numbers:** `dot` yielding 0.78-0.81 ns/elem with a per-iteration
  safepoint counter (C 0.48-0.50, `yield: false` without checks 0.50-0.51),
  0.50 after strips (= C); `fuzzy_search` yielding vs `yield: false`
  1.20x originally, 1.10-1.12x after bounds-check elimination, 1.08-1.09x
  after strips. `DEFK_STRIP` 512 split `prime?`'s 1000-trip loop into two
  strips, +5-6% against `yield: false`; at 2048 the ratio is back to ~1.00.
- **Source:** `defk-88q`, `defk-5s3` comments 2026-10-05 (commit a6bca78), `defk-jaj` comment 2026-10-05, [design decisions](https://github.com/DanielLuning/defk/blob/main/docs/project.md#design-decisions-the-benchmarks-validated).
- **Status:** measured; the 1.08-1.09x is superseded by 6.4.

### 6.4 Resume through loop headers; yielding is then nearly free

Re-entering a resumed loop in the middle made the control flow irreducible
for LLVM. Resuming through each loop's header fixed it.

- **Numbers:** yielding vs `yield: false` 1.11x -> 0.99-1.02x;
  `fuzzy_search` 20 ms vs 20 ms. A shared spill-and-return block was worse
  (1.04-1.05x). Yielding every 250 us instead of 1 ms (~78 yields per query
  instead of 18) cost nothing measurable and brought `/health` median from 3
  ms to 1.1 ms. Each yield costs ~6-9 us of scheduler work, mostly the I/O
  poll (macOS): 2-3% on `count_primes`, which yields ~3,300 times a second.
- **Quiet re-measure (`defk-klw`, 2026-10-13):** the pre-cut-off kernel on
  today's compiler is still 0.97-0.98x (yielding faster). With the cut-off
  (`defk-8i4`) the kernel is +3.5-4.5% (12.25-12.75 vs 11.7-12.0 ms, ~55
  yields per query), and +3.6-4.7% when built with `DEFK_SLICE_US=10000000`
  (0.2-0.4 yields per query). So the yields are free; the cost is per-row
  bookkeeping in the `Enum.reduce_while` over rows: a safepoint every row
  (it holds the DP loop, so it cannot run in strips), a resume check and the
  strip copy of the DP loop, which the cut-off's short rows no longer hide
  (see `defk-w8l`). Under load defk gives 0.94-0.98x the blocking build's
  req/s. The 27-28 vs ~21 ms seen at load average 30+ was load noise.
- **With Myers (`defk-l2g`, 2026-10-15, provisional):** the kernel's word
  loop holds a short inner loop over the word's bytes, so the report shows
  "a safepoint every iteration" on the word loop. Each word is now a few ns
  of work, and yielding costs +19% (4.91-4.99 vs 4.11-4.20 ms, ~17 yields
  per query); `DEFK_SLICE_US=10000000` kept the gap. Under load defk gives
  ~0.79x the blocking build's req/s. Quiet it was +30%; one countdown
  instead of two counters took it to +16% (6.46).
- **Conditions:** `defk-nua`/`defk-j3h` load not recorded; `defk-klw` quiet (load average 3-6, no builds); `defk-l2g` load average 4-7; Linux not measured.
- **Source:** `defk-nua` comment 2026-10-05, `defk-j3h` comment 2026-10-05, `defk-klw`, `defk-l2g`, [`fuzzy_search/README.md`](https://github.com/DanielLuning/defk/blob/main/examples/fuzzy_search/README.md), [results snapshot](https://github.com/DanielLuning/defk/blob/main/docs/project.md).
- **Status:** measured; the Myers figures provisional.

### 6.5 Float checks: flag the strip, replay on failure

Raising on inf/NaN like Elixir costs a branch per operation, and a branch
per element stops vectorisation. A flat strip now ORs "inf or NaN" into a
flag with no branch, tests it once at the strip's end, and replays the strip
with raising checks if it is set.

- **Numbers:** 1M elements, checks on vs compiled out. Per-operation checks:
  `dot` 30%, cosine 82%, `mean_std` 48%, `scale` (`out[i] = a[i] * k`) 150%.
  One check per expression: `dot` +24%, cosine +17%, `mean_std` +23%, `scale`
  +87-91%. Flagged strips (`defk-6tt`): `dot` 0.0-0.2%, cosine -0.3-0.2%,
  `scale` 0.5-3.6% (clang vectorises it 16 elements per iteration), `mean_std`
  unchanged at 29-33% (it has bounds and overflow checks too). Mixed flagged
  strips (`defk-hki`): `mean_std` +7.1-8.5% (main in the same session
  37-39%), checks on 1937-1956 us against main's 2621-2637 us.
- **Didn't help:** testing the flag before each other check (41%); branchless
  flags alone on a loop that does not vectorise (6-15% slower than predicted
  branches). What paid was leaving out checks whose inf/NaN always reaches a
  later checked expression, `sqrt(max(x, 0.0))` needing no check, and `sqrt`
  as one instruction.
- **Cost:** a flat loop's body is emitted three times instead of twice (the
  4 benchmark kernels: 12.9 KB to 14.9 KB of code).
- **Conditions:** 3 runs of 11 interleaved rounds, best of 5 per round;
  shared machine; `defk-hki` under load (load average 5-7.5).
- **Source:** [language.md, 12. Limits](language.md#12-limits), [`bench/float_checks.exs`](https://github.com/DanielLuning/defk/blob/main/bench/float_checks.exs) (3737d1a), `defk-6tt`, `defk-hki` comment 2026-10-10 (897e9c4, 042c2f4).
- **Status:** per-expression numbers superseded by `defk-6tt` and `defk-hki`; `defk-hki` provisional.

### 6.6 What still blocks vectorisation

- **In-order float reductions.** Kernels build with `-ffp-contract=off` and
  no reassociation, so `acc + a[i] * b[i]` stays in Elixir's order: clang
  vectorises the loads and multiplies but not the adds across lanes. The flag
  itself costs nothing measurable (`dot` ~0.56, `sum` 0.50-0.53, `mean_var`
  3.8-4.3 ns/elem either way). Write independent partial sums when the order
  is yours to choose: `cosine_topk`'s eight partial sums run as 2 x f64 NEON
  lanes. (`defk-jlk`, `defk-t11.5`, [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs); measured.)
- **In-place accumulate.** `out[r] = out[r] + x[i] * c` keeps per-operation
  float checks, because a strip that writes memory cannot be replayed: a
  dimension-major cosine scan ran ~26 ms against 20 ms for the row-major dot
  with eight partial sums. A strip that saves the slice it writes (the
  elements from the write's index at its first trip to its last, 16 KB per
  2048-element strip on the C stack) and puts it back before the replay was
  built and measured (`defk-agp`): the loops then run flagged and clang
  vectorises them (width 4, interleave 4), but the copy is 8 bytes per
  element of extra traffic, so only a compute-bound body wins. Best of 15
  on main against the slice build, load 5-6: `axpy` (f32 in, f64 out, two
  float ops) 4096 elements x976 1.99 -> 2.47 ms, 65536 x61 2.80 -> 2.99,
  1M x4 1.44 -> 1.58, 4M 1.49 -> 1.63; `out[i] = out[i] * s + a[i]` (f64)
  2.72 -> 3.24, 3.37 -> 3.63, 1.60 -> 1.85, 1.74 -> 1.93; in-place passes
  `out[i] = out[i] * s + 1.0` 4096 x976 1.04 -> 0.95 (-9%), 65536 1.07 ->
  1.25, 1M 1.19 -> 1.38; `out[i] = out[i] + b[i] * b[i]` 2.25 -> 3.13
  (+39%: still not vectorised, "cannot identify array bounds" with two
  f64 arrays); a cubic update `x * s + x * x * (1.0 - x) * 0.25 + 0.125`
  (six ops) 2.53 -> 1.61 (-36%), 2.43 -> 1.91 (-21%), 2.63 -> 1.97 (-25%).
  Not adopted: no unconditional win. `matmul`'s i-k-j loop and the
  dimension-major cosine scan could not use it anyway: `out[i * p + j]`
  and `m[base + r]` keep their bounds checks (`defk-pvt`), so the writes
  are checked puts, not proven stores. A follow-up could adopt the slice
  only for bodies with four or more flagged float operations per element,
  or on an explicit per-loop opt-in. (`defk-agp` comment 2026-10-17;
  measured, provisional.)
- **Exact mixed comparisons.** `defk_cmp_i64_f64(x, t)` (an exact i64-vs-f64
  compare) is scalar in a loop where `(double)x < t` would vectorise; no
  catalog kernel needs it. (`defk-t11.2` comment 2026-10-08, 6f8a075; measured.)
- **Early-exit loops with writes** ("Cannot vectorize early exit loop with
  writes to memory" in the report). (`defk-agp`.)

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
# vectorises: eight partial sums
{a0, a1, a2, a3, a4, a5, a6, a7} = for j <- 0..(div(@dim, 8) - 1)//1, reduce: {0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0} do ... end
s = a0 + a1 + (a2 + a3) + (a4 + a5 + (a6 + a7))
# does not: in-place accumulate
out[r] = out[r] + m[i] * s
```

### 6.7 Pure arithmetic arms become selects; arms with division should stay branches

A raising check inside one `if` arm stopped clang turning the `if` into a
select, and clang then threaded the branch into the inner loop.

- **Numbers:** `count_primes(1M)` ~317 ms against C ~188 ms before; 180 ms
  against C 186 ms after (`cond` 309 -> 181 ms). A select whose arm contains
  `rem` cost 48 ns per spin against 41.5 for a plain `rem`, so arms with
  division are no longer speculated. A branch-free run count was slower (45
  ns per spin) than a `cond` that stops at the first mismatch (27 ns).
- **Conditions:** `defk-id9` under load.
- **Source:** `defk-jp3`, `defk-7q5` comments 2026-10-05, `defk-id9` comment 2026-10-10, [`monte_carlo_rtp.exs`](https://github.com/DanielLuning/defk/blob/main/examples/monte_carlo_rtp.exs).
- **Status:** measured; `defk-id9` provisional.

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
if prime?(i), do: count + 1, else: count     # pure arithmetic arms: a select
i = if pow2, do: band(v, n - 1), else: rem(v, n)   # an arm with division: keep the branch
```

### 6.8 Register pressure: safepoints spill only live locals

Before `defk-zep` every safepoint spilled every kernel local, so round
temporaries in Keccak became loop-carried values, and statement order
changed speed by 1.5x.

- **Numbers:** Keccak on 16 MB, four orderings: before 27.1 / 29.3 / 37.6 /
  41.9 ms (26-51 stack stores per round), after 20.7 / 21.0 / 21.0 / 21.0 ms
  (9-11 stores per round); `yield: false` 18.2-18.6 ms with 0 spills. Side
  effects: `xxh64` 4 MB 0.36-0.40 -> 0.175-0.182 ms (about 2x); siphash 1k
  keys 0.054-0.057 -> 0.043-0.044 ms. The remaining ~10% against `yield:
  false` was read as yield bookkeeping held in registers; 6.46 measured it:
  the counters are none of it, the safepoint's saves and the resume
  dispatch are, and quiet the gap is 1.3x.
- **Conditions:** under load (spill counts do not depend on load).
- **Source:** `defk-zep` comment 2026-10-10 (f81c2cd, merge 522e7f2), [`keccak.exs`](https://github.com/DanielLuning/defk/blob/main/examples/keccak.exs).
- **Status:** provisional (timings); the older "28 ms" and "0.55x of ex_keccak" figures are superseded.

### 6.9 The algorithm still matters inside a kernel

- **Numbers:** geohash encode, bisecting kernel 14-31 ms, quantise and
  bit-spread 1.9-2.0 ms. `image_blur`: 9 reads per pixel 15.3 ms in one call,
  separable horizontal then vertical sums 5.4-5.8 ms. `batched_levenshtein`:
  DP kernel 31.3 ms, Myers kernel 6.7 ms. `matmul`: i-k-j order vectorises;
  64x64 tiling is no faster (0.27 vs 0.20 ms at 64, 13.9 vs 13.4 at 256, 983
  vs 827 ms at 1024). Sorting with no recursion: an in-place heapsort kernel
  still beats decode + `:lists.sort` 4.3-5.3x.
- **Source:** [`geohash_crc.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geohash_crc.exs), [`image_blur.exs`](https://github.com/DanielLuning/defk/blob/main/examples/image_blur.exs), [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs), [`matmul.exs`](https://github.com/DanielLuning/defk/blob/main/examples/matmul.exs), [`sort_u64_keys.exs`](https://github.com/DanielLuning/defk/blob/main/examples/sort_u64_keys.exs).
- **Status:** measured; image_blur and batched_levenshtein provisional.

### 6.10 Byte loops: process four bytes per iteration with no per-byte index arithmetic

- **Numbers:** WebSocket masking kernel 32-36 GB/s from 64 KiB up (memory
  bandwidth), 27 us per 1 MiB frame (38 GB/s).
- **Conditions:** under load.
- **Source:** [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs) (2ae646a).
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
for i <- 0..(div(n, 4) - 1)//1 do
  j = 4 * i
  out[j] = bxor(payload[j], k0)
  out[j + 1] = bxor(payload[j + 1], k1)
  out[j + 2] = bxor(payload[j + 2], k2)
  out[j + 3] = bxor(payload[j + 3], k3)
end
# the 0..3 trailing bytes take their key byte by position
```

### 6.11 Hashes: masked arithmetic, literal shift counts, unrolled rounds

Masked arithmetic (`band(expr, 2^k - 1)`) computes with wrapping machine
arithmetic and no overflow checks. A rotate written as
`bor(wrap64(bsl(x, n)), band(bsr(x, 64 - n), 2^n - 1))` with a literal `n`
compiles to one `ror`. A shift by a variable count is a checked operation.

- **Numbers:** SHA-256 kernel: a first version with a `rotr32(x, n)` helper
  taking `n` and unmasked `t1` 236 ns per step; rounds as loops 190-211 ns;
  unrolled with literal rotates 173-186 ns.
- **Conditions:** under load (load 13-36).
- **Source:** [`hash_chain.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hash_chain.exs), [`keccak.exs`](https://github.com/DanielLuning/defk/blob/main/examples/keccak.exs), [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs); builtin rotates are `defk-52v.6`.
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
band(bsr(x, 7) + bsl(x, 25), 0xFFFFFFFF)   # literal n: wrapped, no checks
rotr32(x, n)                                # n as a parameter: a checked bsl
```

### 6.12 Tables: module attributes, read with a masked index

A binary module attribute is a static `[u8]` in the library: no allocation
and no copy per call, and `@b64[band(x, 63)]` needs no bounds check.

- **Numbers:** building tables inside the kernel cost ~2 us per call
  (`geohash_crc`, written before attributes existed). Emitting each binary
  attribute once per module instead of at every inlined use site shrank the
  generated C for `hashes.exs` from 2,115,100 to 326,375 bytes.
- **Source:** [`codecs.exs`](https://github.com/DanielLuning/defk/blob/main/examples/codecs.exs), [`geohash_crc.exs`](https://github.com/DanielLuning/defk/blob/main/examples/geohash_crc.exs), `defk-ivt`, `defk-qx3` comment 2026-10-10.
- **Status:** measured; the per-call table build in `geohash_crc` and `utf8_valid` is superseded by `defk-ivt`.

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
@b64 "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
out[o] = @b64[band(bsr(x, 18), 63)]
```

### 6.13 Build flags cost little

- **Numbers:** `-fstack-protector-strong`, `-D_FORTIFY_SOURCE=2` and
  `-fno-strict-overflow` together +0.33-1.64% (sum, dot, count_primes,
  count_primes_early). `-fno-builtin` (needed so `cos` and `sin` are not
  fused into a `sincos` that differs from `:math.sin` in the last bit): sum
  -0.71%, dot -0.16%, count_primes +0.15%, count_primes_early +0.88-2.30%.
- **Conditions:** Apple clang 17; interleaved rounds; the `-fno-builtin` run noisy.
- **Source:** `defk-j5n` comment 2026-10-08, `defk-6g6` comment 2026-10-09.
- **Status:** measured.

### 6.14 32-bit rotates: write `rotr(x, n, 32)`; unroll rounds with literal word names

Since `defk-52v.2` the runtime rotates a 32-bit field as a `uint32_t`, so
`rotr(x, n, 32)` with a literal `n` compiles to one `ror w`. The masked
spelling `band(bsr(x, n) + bsl(x, 32 - n), 0xFFFFFFFF)` is checked-free but
clang gives it a shift and a bit-field insert on a 64-bit register. For
64-bit words `rotr/2` is already one `ror`.

- **Numbers:** BLAKE3 of 64 KB: masked spelling 79-80 us; `rotr(x, n, 32)`
  before the runtime change 95-98 us; after it 54-55 us, level with the
  portable C (52 us at 64 KB, 54.9-55.1 ms at 64 MB, against the kernel's
  54.9-59.7 ms). BLAKE2b: rounds unrolled with the message words as 16
  locals 43 us at 64 KB; a round loop reading SIGMA from a binary attribute
  into an `[i64]` of words 48-49 us (12% slower).
- **Conditions:** under load; Apple clang; portable C built from the blake3
  crate 1.3.3's `c/` directory with `-O3 -DBLAKE3_USE_NEON=0`.
- **Source:** [`blake.exs`](https://github.com/DanielLuning/defk/blob/main/examples/blake.exs) (header), `defk-52v.2`.
- **Status:** provisional. The other 32-bit hashes (`hash_chain.exs` SHA-256 uses the masked spelling) were not re-measured.

<!-- defk-example skip: kernel-subset code (rotr/3 builtin), two spellings of one kernel line -->
```elixir
d = rotr(bxor(d, a), 16, 32)                               # one ror
d = band(bsr(t, 16) + bsl(t, 16), 0xFFFFFFFF)              # lsl + bfxil
```

### 6.15 Byte copies: eight bytes per `u64_le`, and the helper-in-a-branch trap (fixed in `defk-33b`)

**Superseded** for copies by 6.23: `copy` and `copy_back` replace the word-store helpers below. The
helper-in-a-branch part still describes `defk-33b`.

A kernel can only store one element at a time, so a byte-copy loop (an LZ
decoder's literals and matches) pays a bounds check and an overflow check
per byte; clang does not merge eight checked byte stores into one 64-bit
store. Loading a word with `u64_le` and storing its eight bytes, with a
7-byte overshoot when the buffers have slack, is the best spelling today;
a word store or copy builtin (`defk-52v.16`) would remove the per-byte
checks. Separately, a helper kernel that writes and returns the output had
to be called at the top of the loop body: called in one branch of an `if`
whose other branch reads the array, it copied the whole buffer on every
iteration and kept every copy until the kernel returned (`defk-33b`).
**Fixed in `defk-33b`:** the copy analysis no longer counts a read in
another branch of an `if`, `cond` or `case` as a read after the call, so the
helper in a branch writes in place, like the hoisted call; since `defk-tif`
also when the branch's condition reads the array (6.24). The numbers below
for the helper in a branch are from before the fix; the decoders keep the
hoisted calls, which still cost nothing.

- **Numbers:** 4 MB of text, LZ4 / Snappy: byte loops 5.3 / 9.6-10.1 ms,
  byte loops over the destination index 5.7-6.2 / 9.0-9.6 ms, words 4.7-4.8
  / 8.0 ms; `yield: false` saved 10-20% (it blocks the scheduler, so it is not used). Per LZ4 sequence about 13 ns against
  optimised liblz4's 2 ns. The helper in a branch: 47-53 ms instead of 0.1
  ms at 64 KB, and the BEAM was SIGKILLed (out of memory) at 4 MB; a 1-byte
  reproduction is quadratic (40k iterations 202 ms against 7 us hoisted).
  After the fix (`defk-33b`) the 1-byte reproduction has no copy and is
  linear: 40k iterations 1-2 us, 4M 0.1-0.3 ms (before, on the same
  machine: 1k 87 us, 10k 10 ms, 40k 135 ms; load average 25).
- **Conditions:** under load (load averages 13-85).
- **Source:** [`lz4_snappy_decode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/lz4_snappy_decode.exs) (header), `defk-52v.3`, `defk-33b`, `defk-52v.16`.
- **Status:** provisional; superseded for copies by 6.23.

<!-- defk-example skip: kernel-subset code (u64_le, array writes, helper kernels), not plain Elixir -->
```elixir
# fast: both helpers on every element, one length 0
out = copy_lit(out, op, src, s, lit)
out = copy_back(out, op + lit, off, ln - lit)
# slow before defk-33b, now as fast: the helper in one branch, the array
# read in the other
if last, do: {:halt, {out, op}}, else: (out = copy_back(out, op, off, ml); {:cont, {out, op + ml}})
```

### 6.16 Target flags: on arm64 the CPU features buy nothing, the tuning does

A kernel built for the host CPU (`-mcpu=native`, Apple M4) or for armv8.2-a
is no faster than today's build, which Apple clang already targets at
`apple-m1`. The same 24 of the catalogue's 200 loops vectorise, at the same
widths, at every arm64 level. NEON is the baseline; SVE is not available on
Apple silicon. What changed speed is the *tuning*: a generic build
(`-mcpu=generic`, what a portable Linux/aarch64 build gets) won or lost on
some kernels, and `-mtune=generic` alone reproduced it while
`-march=armv8-a` (fewer features, same tuning) did not.

- **Numbers:** these are speedups over the default build, as medians of 7-9
  interleaved rounds in two runs.
  - native and armv8.2-a: within ±3% on all 42 timed kernels where the runs
    agree (`matmul`, Horspool, `mix_s16` and the image kernels are noisier
    between rounds than between levels).
  - generic, slower: `sort_i64` 0.78 / 0.78 (0.94 in a third run), cosine
    0.93, `keccak256` 0.93, `convolve` 0.93-0.95, `dot` 0.95, HLL 0.94-0.95,
    `decode64` 0.95.
  - generic, faster: the SHA-256 chain 1.18-1.19 (171 -> 145 ns per step).
  - `-mtune=generic` alone: `sort_i64` 0.94, SHA-256 1.17, `keccak256` 0.92.
  - `-march=armv8-a` alone: 1.00-1.03 on the same kernels.
- **Conditions:** Apple M4 Pro, Apple clang 21, kernels timed alone at the
  examples' shapes (`bench/simd/cases.exs`). Load averages were 13-154 at
  the start of the runs. The levels were built through a `CC` wrapper per
  level.
- **Source:** [`docs/research/simd.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/simd.md), [`bench/simd/time.exs`](https://github.com/DanielLuning/defk/blob/main/bench/simd/time.exs), `defk-ulk.1`.
- **Status:** provisional (loaded machine). Linux/aarch64 hardware and
  upstream clang were not measured.

```bash
# time every catalogue kernel at each target level of this machine, interleaved
mix run bench/simd/time.exs 9
SIMD_LEVELS="default:,tune:-mtune=generic" mix run bench/simd/time.exs 7
```

### 6.17 On x86-64, no level vectorises an in-order float reduction (remarks only)

These are clang's loop-vectorize remarks for x86-64 targets, compiled on the
Mac. Nothing was timed.

- `sum`, `dot` and cosine stay scalar at SSE2, v2, v3 and v4 ("cannot prove
  it is safe to reorder floating-point operations"). On arm64 they vectorise
  as ordered reductions.
- Write partial sums (6.6) where the order is yours to choose: `topk`'s
  eight partial sums vectorise on both.
- v3 doubles the width of the loops that do vectorise (4 x f64, 32 bytes).
  It also vectorises `ws_mask`'s main 4-byte loop, which SSE2 and v2 leave
  scalar.
- v4 keeps 256-bit vectors.
- No level emits an FMA under `-ffp-contract=off`. With
  `-ffp-contract=on`, v3 emits 11-87 per float module.

- **Source:** [`docs/research/simd.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/simd.md), `bench/simd/remarks.exs`, `bench/simd/fma_check.sh`, `defk-ulk.1`.
- **Status:** static, not timed. The timing run on x86-64 hardware is
  described in the research note.

### 6.18 Counting into a table: four interleaved tables, and window bounds as `max`/`min`

`h[b] = h[b] + 1` on consecutive equal bytes waits on its own previous
store. Counting bytes `i`, `i + 1`, `i + 2`, `i + 3` into four 256-entry
tables and summing them at the end breaks that chain. For a loop over one
window of a buffer, write the bounds as `lo = max(k * w, 0)` and
`hi = min(lo + w, length(data))` so the reads are proven in range.

- **Numbers:** 16 MB histogram, one call: one table 5.8-6.0 ms, four
  tables 3.6-3.7 ms (1.6x). Entropy of 4 KiB windows: one table and a
  `log2` per bin 7.6 ms, four tables 5.8-5.9, four tables and a table of
  per-count terms 4.7-4.8; with the window range written
  `(k * w)..(k * w + w - 1)` every byte read kept its bounds check (four
  tables 8.5 ms, with the term table 7.0).
- **Conditions:** under load (load average 12-23).
- **Source:** [`byte_histogram.exs`](https://github.com/DanielLuning/defk/blob/main/examples/byte_histogram.exs) (header), `defk-9p6.28`.
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code (alloc, array writes), not plain Elixir; the kernels are checked in the example -->
```elixir
# fast: four tables, proven window bounds
lo = max(k * w, 0)
hi = min(lo + w, length(data))
for i <- lo..(hi - 4)//4 do
  a = data[i]; b = data[i + 1]; c = data[i + 2]; d = data[i + 3]
  h[a] = h[a] + 1; h[256 + b] = h[256 + b] + 1; h[512 + c] = h[512 + c] + 1; h[768 + d] = h[768 + d] + 1
end
# slow: one table, and a range the compiler cannot prove inside data
for i <- (k * w)..(k * w + w - 1)//1, do: (b = data[i]; h[b] = h[b] + 1)
```

### 6.19 A kernel shaped like the reference C runs level with it: Argon2id at 0.88-1.05x of ref.c

Argon2's compression G is BLAKE2b's round with multiplications, over 1 KiB
blocks of a large `[i64]`. Written as the reference's `fill_block` (XOR the
two input blocks into a 128-word scratch, 8 row and 8 column rounds of P on
it, XOR it back), with GB's `a + b + 2 * lo32(a) * lo32(b)` as one
`wrap64` expression and the indexing's 32x32-bit products as `mulhi`, the
kernel ties phc-winner-argon2's portable `ref.c` one lane against one lane.

- **Numbers:** best of 5 interleaved, argon2id, one lane: t=1, 1 MiB
  0.33-0.37 ms against argon2_elixir's 0.30-0.33 ms (0.88-0.95x: H' and the zeroing of
  the alloc'd array, which the C skips, are a larger share here; not profiled); t=2, 16 MiB
  10.1-13.3 vs 9.7-13.5 ms (0.91-1.05x); t=3, 64 MiB 75-93 vs 71-88 ms
  (0.92-0.98x), about 2.5 GB/s of blocks computed. The scratch's indices
  (`r[base + s * c + d]` with literal c, d) need no bounds check; the three
  per word on the big array stay (their block offsets come from data).
  Masking the scratch's indices with `band(..., 127)` changed nothing.
- **Conditions:** under load (load averages 14-38); argon2_elixir 4.1.3
  builds `ref.c` (no SSE) with `cc -O3`.
- **Current:** the stored `argon2_one_lane` row (t=2, 16 MiB, one lane)
  <!-- fig speedup:argon2_one_lane -->0.94×<!-- /fig -->; the other one-lane sizes are the stored `argon2`
  sweep, in `examples/scoreboard.json`.
- **Source:** [`argon2.exs`](https://github.com/DanielLuning/defk/blob/main/examples/argon2.exs) (header), `defk-52v.9`.
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code (wrap64 and mulhi builtins), lines of one kernel -->
```elixir
a = wrap64(a + b + 2 * band(a, 0xFFFFFFFF) * band(b, 0xFFFFFFFF))  # GB's add, masked
x = mulhi(wrap64(bsl(j1, 32)), j1)                                 # j1 * j1 >>> 32, j1 < 2^32
```

### 6.20 Give each helper kernel one call site: inlining multiplies code per site

Every kernel call is inlined, so a helper called from two
sites of a helper called from three sites is compiled six times. In
argon2.exs, BLAKE2b's compression called at 2 sites per BLAKE2b, BLAKE2b at
3 sites per H', and H' at 2 sites per entry kernel gave 26.6 MB of C that
clang -O3 had not compiled after 10 minutes. One call site per helper (copy
each BLAKE2b block into a padded 128-byte buffer and compress it in one
loop; H' as one loop over V_1 .. V_(r+1)) gave 3.6 MB of C and a 1.1 MB
`.so` in about 2.5 minutes, with no measurable run-time cost (H' hashes at
most 1 KiB at a time). Each entry kernel is its own copy: the second entry
(`argon2id` calling `argon2`) is half of the C. An entry kernel past
80,000 lines of C now gets a compile warning naming the chain (6.27).

- **Conditions:** under load; Apple clang 21.
- **Source:** [`argon2.exs`](https://github.com/DanielLuning/defk/blob/main/examples/argon2.exs) (header), `defk-52v.9`, `defk-6ag`.
- **Status:** provisional (compile times under load).

<!-- defk-example skip: kernel-subset code, the shape of a helper loop with one call site -->
```elixir
# one compression call site: the last, partial block takes the same path
for b <- 0..(nb - 1)//1, reduce: {h0, h1, h2, h3, h4, h5, h6, h7} do
  {h0, h1, h2, h3, h4, h5, h6, h7} -> b2b_compress(h0, h1, h2, h3, h4, h5, h6, h7, padded_block(b), ...)
end
```

### 6.21 CRC32C: the `crc32c/3` builtin, in three streams, is level with crc32cer

`crc32c(crc, x, 64)` runs the CPU's CRC32C instruction where it has one and
a slicing-by-8 table step elsewhere, chosen once per kernel library at run
time (see [Hardware builtins](language.md#hardware-builtins)). One
instruction waits for the previous one, so a single chain is
latency-bound; three independent streams over thirds of each 6 KB block,
joined by advancing the register over 2 KB of zeros (a linear map: four
table lookups), keep three in flight. That is what Google's crc32c, inside
crc32cer, does on arm64.

- **Numbers** (4 MB message, best of 5, three runs of `hashes.exs`):
  - kernel, instruction, three streams: 0.147-0.165 ms (25-28 GB/s);
  - crc32cer 1.1.4: 0.134-0.140 ms, so the kernel is 0.84-0.91x of it;
  - kernel, table fallback (`DEFK_PORTABLE_BUILTINS=1`), three streams:
    0.68-0.70 ms (6 GB/s);
  - the previous kernel, slicing-by-8 without the builtin: 1.83-1.88 ms;
  - Elixir slicing-by-8 (the optimised baseline): 2.59-2.65 ms, so 17-18x
    for the kernel, verdict `good` (it was `marginal`, 1.39-1.65x);
  - one chain, one word per step: instruction 0.39 ms (10.8 GB/s, also in
    plain C), table 1.89 ms;
  - 1k 32-byte keys: Elixir 0.031-0.033 ms, the kernel batch 0.033-0.036
    ms with the packing (0.89-0.94x): short keys stay with Elixir or
    crc32cer.
- **What did not help, or cost:** the instruction as a C intrinsic returns
  a 32-bit value, and widening it to the kernel's `i64` put a `mov w, w` on
  the chain: 0.536 ms instead of 0.39 for one chain. The runtime keeps the
  register 64-bit (the instruction clears the top half), which removed it.
  Three streams in Elixir (the same slicing-by-8 step on three 2 KB
  sub-binaries, joined with the shift table) are 2.2x slower than one
  chain, 5.6-6.4 vs 2.57-2.59 ms: the JIT's cost is the operations, not
  the chain, so the Elixir baseline stays one chain.
- **Conditions:** Apple M4 Pro, Apple clang 21, OTP 29, load averages 25-40
  (other agents running); the rows of one run are timed one after the
  other.
- **Current:** the stored `hashes_crc32c` row at 4 MB: Elixir <!-- fig elixir_ms:hashes_crc32c -->3.00 ms<!-- /fig -->,
  defk <!-- fig defk_ms:hashes_crc32c -->0.147 ms<!-- /fig -->, <!-- fig speedup:hashes_crc32c -->20×<!-- /fig -->, defk at <!-- fig native:hashes_crc32c -->0.82×<!-- /fig -->
  of crc32cer. The 1k 32-byte keys are a stored sweep, in `examples/scoreboard.json`.
- **Source:** [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs), `defk-ulk.4`.
  - arm64 Linux, Debian with GCC 14 in a podman VM on the same M4 (the
    `getauxval` check picks the instruction; `crc32c_test.exs` passes
    there): three streams 0.194-0.195 ms, table 0.721-0.722 ms; one chain
    0.402 ms, table 1.78 ms.
- **Status:** provisional (loaded machine). arm64 macOS timed; arm64 Linux
  only in a VM on the same CPU; x86-64 compiled (Apple clang, zig cc for
  x86_64-linux-gnu) and checked, not timed (the SSE4.2 path of the
  runtime code ran under Rosetta 2 and agreed, which is not an x86
  timing).

<!-- defk-example skip: kernel-subset code (alloc, indexing, the kernel builtins), not plain Elixir; the kernels are checked where they are examples -->
```elixir
# three streams of @s bytes, then shift(shift(c0) ^ c1) ^ c2
for j <- i..(i + @s - 8)//8, reduce: {crc, 0, 0} do
  {c0, c1, c2} ->
    {crc32c(c0, w(b, j), 64), crc32c(c1, w(b, j + @s), 64), crc32c(c2, w(b, j + 2 * @s), 64)}
end
```

### 6.22 Choosing a hardware instruction at run time costs nothing measurable

A portable build cannot assume a CPU feature, so `crc32c/3` checks once per
kernel library (cached; every later call reads the cached state and
branches) and falls back to a table. The instruction is inline assembly, so
it is inlined even where the build target lacks the feature; GCC will not
inline a `target("+crc")` function into code built without it.

- **Numbers** (4 MB, one word per step, best of 15, three rounds):
  - in a kernel: 0.389-0.393 ms with the check, 0.390-0.393 ms with the
    instruction called directly;
  - in plain C (Apple clang): 389 us both ways, with or without an opaque
    call per iteration standing in for a safepoint;
  - the intrinsic in a `target("+crc")` function under GCC 16 built for
    plain armv8-a: 648 us (a call per word); the inline assembly 400 us;
  - a Linux arm64 build (zig cc, musl, in the podman VM on the M4):
    397-400 us dispatched, 391-398 us direct; the table 1.76-1.78 ms;
  - a kernel built by Debian's GCC 14 for its default armv8-a (no `crc`
    feature at build time, so the check is real): 0.402 ms, level with
    the plain-C direct loop.
- **Conditions:** as 6.21.
- **Source:** `defk-ulk.4` comment, scratch benchmark of the runtime code.
- **Status:** provisional (loaded machine); x86-64 not timed.

### 6.23 Range copies: `copy` and `copy_back`, one check per copy, not per byte

A decoder's copies are now builtins: `out = copy(out, at, src, from, n)`
for a literal (memmove semantics) and `out = copy_back(out, at, off, n)` for
an LZ match (`out[at + j] = out[at + j - off]` in order, so an offset below
the length repeats). Each checks its whole range once and then copies with
a few loads and stores (up to 32 bytes), `memmove`, or 8-byte words from at
least 8 bytes back for an overlapping match (a pattern fill of under 8 bytes
first when the offset is under 8). In the LZ4 and Snappy decoders that
removes every per-byte bounds and overflow check: the LZ4 kernel's
disassembly went from 36 byte stores (`strb`) and 74 overflow branches
(`b.vs`) to 0 and 19, and the fast-path report shows one note per copy,
"one range check for the whole copy". Branch on the element kind and call
the one copy it needs: calling both on every element with one length 0 (the
old `defk-33b` workaround) is slower for Snappy.

- **Numbers:** 64 KB JSON-like block, Snappy / LZ4, the old byte-store
  kernels and the new ones in the same interleaved rounds: 64-65 / 74-75 us
  before, 38.6-39.8 / 42.2-43.8 us after (1.6-1.7x); 4 MB: 4.54-4.55 /
  4.24-4.29 ms before, 3.17-3.18 / 2.69-2.72 ms after. Text 64 KB: 126-133
  / 132-134 us before, 84-88 / 86-88 us after. Both copies on every element
  instead of a branch: Snappy 64 us (no gain), LZ4 44-46 us (the same).
  Against optimised builds of the reference libraries in the same rounds:
  snappyer -O2 27-29 us / 1.6 ms, liblz4 -O3 9.1-9.6 us / 0.91 ms,
  nimble_lz4 35-57 us / 1.23-1.33 ms. Long copies are at memmove speed: the
  repetitive 4 MB block 175-180 us against liblz4 -O3 at 190 us, the
  incompressible one 85-93 us against 0.95 ms before.
- **Conditions:** load averages 140-195 (other agents' builds and
  benchmarks), best of 15-25 interleaved rounds, three runs; Apple M4 Pro.
- **Source:** [`lz4_snappy_decode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/lz4_snappy_decode.exs) (header), `defk-52v.16`; the same-round comparison was a scratch script with the old kernels beside the new.
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code (copy builtins in a reduce_while fn), not plain Elixir -->
```elixir
# fast: one range copy per element, in the arm that needs it
if t == 0 do
  out = copy(out, op, src, s, ln)
  if s + ln >= n, do: {:halt, {out, s + ln, op + ln}}, else: {:cont, {out, s + ln, op + ln}}
else
  out = copy_back(out, op, off, ln)
  if s >= n, do: {:halt, {out, s, op + ln}}, else: {:cont, {out, s, op + ln}}
end
# slow: u64_le loads and eight checked byte stores per word, in helper kernels
out[o] = band(w, 255)
out[o + 1] = band(bsr(w, 8), 255)
```

What is left is per element: about 8 ns per LZ4 sequence (from 13; liblz4
takes 2). The reduce_while step has a safepoint, positions are checked i64
arithmetic, and the format's checks are branches, where liblz4 copies 16
bytes unconditionally into slack the next sequence overwrites. A word store
(`put_u64_le`, option (a) of `defk-52v.16`) was not added: the copies were
the per-byte cost, and a word store would still be a check per word.

### 6.24 A solver with many tables: one state array with named offsets, and every helper called on every step

Under the rule that a helper returns every array it writes (`defk-n4r.4`),
a CDCL solver keeps all of its tables in one `[i64]`, with the offsets in a
header whose slots are module attributes (`st[st[@o_lval] + l]`), so each
helper is `st = helper(st, ...)`. Two copy traps cost the whole state per
step: a helper called in one branch of an `Enum.reduce_while` fn whose
condition reads the accumulator (`if st[...] ..., do: {:halt, st}, else:
(st = helper(st); {:cont, st})`) copied it on every iteration (the first
kernel took 1.9 s instead of 1 ms at n = 100), and so did a nested loop
whose initial accumulator is the array when the loop sat in such a branch.
**Fixed in `defk-tif`:** the condition, `case` subject and clause heads that
chose a branch ran before it, so they no longer count as reads after the
call (the ticket first blamed the other branch's `{:halt, st}` tail, which
was never counted). A nested loop whose range also read the array
(`0..st[@h_n]`) copied it too, until `defk-8tw`: a loop's range and initial
value are evaluated before its first iteration, so they no longer count as
reads in the loop (a bound read into a local first is no longer needed). The example keeps its workaround: restart, propagate, analyze,
backjump, learn and decide are called on every step with an active flag
(empty ranges and guarded writes when inactive), and only the tail
branches. `Mod.__defk_c_source__/0` shows the copies as
`defk_copy_i64`. Code size: every defk is also an entry point that inlines
its callees, so the 14-kernel module is 2.35 MB of C and a 683 KB `.so`,
about 3 minutes of clang at load 4 (6.20).

- **Conditions:** Apple clang 21; load 4-5 for the compile time.
- **Source:** [`cdcl_sat.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat.exs) (header, `SatEx.Kernels.search/2`), `defk-tif`, `defk-8tw`, `defk-52v.15`.
- **Status:** measured (copies, from the generated C); provisional (times).

<!-- defk-example skip: kernel-subset code, the shape of the solver's step -->
```elixir
# no copies: every helper on every step, the branch only picks the tail
Enum.reduce_while(1..budget//1, st, fn _, st ->
  st = restart(st)
  st = propagate(st)
  learning = ...
  st = analyze(st, learning)
  st = decide(st, running and not conflict)
  if st[@h_status] != 3, do: {:halt, st}, else: {:cont, st}
end)
# copies st every step: if conflict, do: (st = analyze(st); {:cont, st}), else: {:halt, st}
```

### 6.25 The owned-buffer budget costs nothing measurable; an iteration with an `alloc` or a copy costs ~50 ns

Every `alloc/2` and every value-semantics copy is an owned binary that lives
until the kernel returns; since `defk-4b2` each one also checks a per-call
byte total against `max_owned_bytes` (one compare and one add per allocation,
never per element), so a loop that keeps a buffer per iteration raises
"out of memory" instead of growing until the OS kills the node.

- **Numbers** (200k iterations, a 32-byte `alloc(i64, 4)` or a 32-byte copy
  per iteration, mean of the best 5 of 30 calls, three rounds, twice each):
  `main` 53.6-54.9 ns per `alloc` iteration and 49.9-53.6 ns per copy
  iteration; with the budget 50.7-54.5 ns and 49.8-54.0 ns. The difference
  is inside the run-to-run spread. The ~50 ns iteration (an owned binary,
  a slot in the call's table, the write) is the cost to remove: hoist a
  scratch array out of the loop (getting-started, "Things that trip people
  up").
- **Conditions:** M-series Mac, Apple clang; other work on the machine, so
  provisional.
- **Source:** `defk-4b2`, a scratch benchmark of `alloc_loop`/`copy_loop` as
  in [`test/owned_budget_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/owned_budget_test.exs), `defk_owned_check` in [`priv/defk_runtime.h`](https://github.com/DanielLuning/defk/blob/main/priv/defk_runtime.h).
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code (alloc, indexing), not plain Elixir -->
```elixir
# fast: one scratch array, cleared each pass
h = alloc(i64, 256)
for w <- 0..(n - 1)//1 do
  for c <- 0..255//1, do: h[c] = 0
  ...
end
# slow, and bounded only by max_owned_bytes: a new array every pass
for w <- 0..(n - 1)//1 do
  h = alloc(i64, 256)
  ...
end
```

### 6.26 An array from a branch, and a returned input, cost nothing measurable

Since `defk-gqk` an `if`, `cond` or `case` may give an array and a kernel may
return an input array unwritten. Neither copies: the branch's temporary
holds the arm's view, an input view in it is re-bound after each resume (a
few compares per local at a resume, a store per input at a yield), and an
unwritten input is returned as the caller's own term (two compares at the
return). Only a write to the branch's array copies, as a write to an input
always did.

- **Numbers** (best 3 of 5 rounds, per call): `x = if c, do: a, else: b`
  then a sum over `x` against the old workaround `if c, do: total(a), else:
  total(b)`: 75.4 against 76.0 ns at 64 elements, 2.15 against 2.17 us at
  4096, 498.0 against 498.4 us at 10^6. Returning an unwritten 4096-element
  input: 24.7 ns, against 24.1 ns for a kernel returning `length(a)`. Under
  forced yields (a yield at every safepoint, 194-1785 per call), walking an
  input through a branch's local against walking the parameter: 0.35 against
  0.37 ms (7-element heap binary), 0.22 against 0.23 ms (4096-element refc
  binary). Every difference is inside the run-to-run spread.
- **Conditions:** M-series Mac, Apple clang, `MIX_ENV=dev`; other agents'
  work on the machine, so provisional.
- **Source:** `defk-gqk`, a scratch benchmark of the kernels in
  [`test/array_branch_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/array_branch_test.exs);
  `resume_block/3` and `view_term/3` in `lib/defk/compiler.ex`.
- **Status:** provisional.

### 6.27 Inlining warns past 80,000 lines of C per entry kernel

Since `defk-6ag` an entry kernel (one called from Elixir) whose generated C
passes 80,000 lines gets a compile warning at its head. It names the size,
the kernels it inlines most (copies times the AST nodes of their own body)
with the call chain that gives the most copies, and suggests one call site
per helper (6.20). It is a warning, not an error. The measure is lines of C
per entry kernel, counted after lowering and before the C compiler runs.

- **Numbers** (171 entry kernels in `test/support` and `examples`; lines of C
  of each entry's frame, function and NIF; AST nodes with every call inlined
  once per call site):

  | Entry kernel | Lines of C | MB | AST nodes |
  |---|---:|---:|---:|
  | argon2's first draft, reconstructed: `argon2id/6` | 295,722 | 16.0 | 89,757 |
  | a diamond 7 levels deep (`test/inline_size_test.exs`): `d0/1` | ~120,600 | 6.2 | |
  | **the threshold** | **80,000** | | |
  | `argon2id/6`, `argon2/9` (`argon2.exs`) | 29,288, 28,825 | 1.4 | 27,187 |
  | `solve_all/10` (`cdcl_sat.exs`) | 19,775 | 1.0 | 7,428 |
  | `hmac_sha256_rounds/4` (`hash_chain.exs`) | 17,965 | 1.4 | 38,845 |
  | `blake3_keyed/2` (`blake.exs`) | 17,512 | 0.9 | 23,041 |
  | `blake2b/2` (`blake.exs`) | 13,330 | 0.7 | 17,293 |
  | `solve/5` (`cdcl_sat.exs`) | 13,044 | 0.6 | 6,781 |
  | `sha3_256/1` (`keccak.exs`) | 10,767 | 0.5 | 3,340 |
  | `decode58/2` (`codecs.exs`), the largest of the rest | 1,081 | 0.04 | 537 |
  | `mean_var/1`, the largest in `test/support` | 277 | 0.01 | 61 |

  The median entry is 327 lines, the 90th percentile 3,986. The largest
  (argon2) is 2.7x below the threshold; argon2's first draft as recorded
  (224k lines per entry, 6.20) is 2.8x above it, the reconstruction (6.20's
  call sites: compression at 2 sites per BLAKE2b, BLAKE2b at 3 per H', H' at
  2 per entry) 3.7x. No kernel in the suite or the examples warns.
- **Why lines of C, not AST nodes:** nodes per line differ 7-fold between
  kernels (`sha3_256` 0.3, `hmac_sha256_rounds` 2.2: one unrolled kernel with
  nothing repeated has the most nodes), so a node threshold separates
  `hmac_sha256_rounds` (38,845) from the draft (89,757) by 2.3x, lines by 10x.
  The C grows faster than the copies: a diamond of kernels that each call
  the next twice, with a loop at the bottom, gives 1,571 / 4,168 / 12,877 /
  44,562 / 165,207 / 635,804 lines (whole module) at 3 to 8 levels, about
  3.7x per doubling, because each safepoint saves and restores the frame
  variables live there, and those grow with the copies too. A node count
  misses that; the lines do not.
- **Compile-time cost:** counting the lines of argon2's 3.6 MB of C takes
  1.3-1.9 ms, against 240-340 ms to lower it and ~2.5 min of clang; three
  interleaved compiles of argon2, blake, cdcl_sat, keccak and hash_chain with
  and without the check differ by less than their run-to-run spread. The
  call graph and the message are built only when a kernel warns. Lowering
  grows with the C as well: 3.7 s for the argon2 draft, 2 s for the 8-level
  diamond (34 MB), so the warning comes seconds, not minutes, in.
- **Conditions:** M-series Mac, Elixir 1.20.2, OTP 29; other work on the
  machine (load 6-8) for the timings, so provisional. Lines are counted from
  the generated C, without running the C compiler.
- **Source:** `defk-6ag`, [`lib/defk/inline_size.ex`](https://github.com/DanielLuning/defk/blob/main/lib/defk/inline_size.ex), [`test/inline_size_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/inline_size_test.exs), [`argon2.exs`](https://github.com/DanielLuning/defk/blob/main/examples/argon2.exs) (the draft reconstructed from its header and 6.20).
- **Status:** sizes measured; timings provisional.

### 6.28 Building a new kernel library: skip the `cc` shim on macOS; the first load is the serial cost

A kernel module whose library is not in the build cache costs a C compile
and a first `dlopen` of a file macOS has not seen. With `CC` unset, `cc` is
an `xcrun` shim that looks up the toolchain and the SDK on every call; since
`defk-h30`, the build (`lib/defk/build.ex`) resolves the clang it runs and the SDK path once per
VM and calls clang with `-isysroot` (an explicit `CC` runs as given).

- **Numbers:**
  - one kernel compile, 12 serial: `cc` 1.43 s, the resolved clang 0.30 s
    (about 95 ms of each ~120 ms compile is the shim);
  - a cold `mix test` (empty `_build/test/defk`, 1719 tests), two
    interleaved pairs: `CC=cc` (the shim, the old path) 77.4 s and 77.5 s,
    resolved 50.7 s and 50.3 s;
  - a warm `mix test`: ~20 s either way, as no kernel is compiled.
- **The serial cost that remains:** the first `dlopen` of a new library takes
  100-260 ms here (macOS checks a binary it has not seen), against ~20 ms for
  a library already opened once. The code server loads modules, and runs
  their `on_load`, one at a time, so these first loads queue: a cold run
  stays below one busy core (66% CPU before, 99% after, on 12 cores).
- **What didn't help, or isn't needed:** the libraries of the shim and the
  resolved clang differ byte for byte, but two runs of the same `cc` differ
  as much (the link UUID and the code signature); the machine code is
  identical, so the cache key still names `cc` and its version and no cached
  library is rebuilt.
- **Test-suite consequence:** a test that compiles a kernel module at run
  time names it by its source, never `System.unique_integer` (`defk-dwa`):
  a new name is a new library every run, a compile and a first load each.
- **Conditions:** M4 Pro, Apple clang 21, Xcode 27, OTP 29, Elixir 1.20.2;
  load averages 4-12 during the cold runs, so provisional.
- **Source:** `defk-h30`, `defk-dwa`, [`lib/defk/build.ex`](https://github.com/DanielLuning/defk/blob/main/lib/defk/build.ex) (`compiler/0`, `resolve_cc/2`), [`test/build_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/build_test.exs).
- **Status:** provisional.

### 6.29 Fault containment costs one thread-local lookup per call; two lookups cost 2.5 ns

The fault handler (ADR-0009) needs to know which call runs on the faulting
thread, so the generated guard function stores the call's context in a
thread-local before the body and clears it after. On macOS arm64 a
`__thread` variable in a dylib is a call to `tlv_get_addr` per access, not
a register-relative load: the first version, with two accesses, cost 2.5 ns
per call; taking the address once (`defk_ctx **slot = &defk_cur_ctx`) and
storing through it twice brought it within noise.

- **Numbers** (ns per call, one process, 10M calls, five rounds, interleaved
  `main` / branch / branch, load 3.9-4.0 on 12 cores):
  - `inc/1` (a scalar kernel, no loop): `main` 12.5-12.7; two lookups
    14.5-15.5; one lookup 12.7-13.2;
  - `spin(10)` (one short loop): `main` 43.6-44.1; two lookups 42.6-44.5;
    one lookup 42.1-44.8;
  - an Elixir function call beside them: 2.5-2.8.
- **Nothing per iteration:** the handler is installed once per library at
  load; the range check and the chain run only when a signal arrives.
- **Conditions:** M4 Pro, Apple clang, OTP 29, Elixir 1.20.2, shared host.
- **Source:** `defk-7dm` (the measurement script is in the ticket's comment),
  [`test/fault_containment_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/fault_containment_test.exs).
- **Status:** provisional.

### 6.30 Evaluating operands in Elixir's order costs nothing measurable

When two operands of one operation can both raise, the compiler binds the
left one to a local first, so the leftmost error is raised as in Elixir (C
leaves the order of call arguments open, and gcc on x86-64 evaluated them
right to left). The catalog's kernels gained up to 25 such locals each
(`hashes`: 25, `image_blur`: 16), most between two i64 overflow checks; the
C compiler keeps them in registers, and some are saved at safepoints.

- **Numbers** (ms, two interleaved runs each, `main` / branch):
  `image_blur` 1.537, 1.452 / 1.383, 1.498; `hashes` (four kernels)
  0.176-0.184, 0.529-0.531, 0.059, 0.148-0.149 / 0.176-0.178,
  0.529-0.531, 0.059, 0.148.
- **Conditions:** M-series Mac, Apple clang, OTP 29, Elixir 1.20.2, load
  ~8 (another BEAM at one full core).
- **Source:** `defk-wfi.8`,
  [`test/evaluation_order_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/evaluation_order_test.exs).
- **Status:** provisional.

### 6.31 Linux x86-64: the catalog keeps its verdicts but two, on a 2-vCPU runner

The whole catalog, timed once on Linux x86-64 (`mix defk.examples --bench
--all --snapshot --fresh`, through `ci/measure.sh`). 29 of 31 examples gave
the verdict they claim. Two gave a better one than on macOS (every macOS figure in this entry is the accepted run's, linked under Numbers):

- `hash_chain` (10M SHA-256 steps): 0.98x, **marginal** (macOS 0.55x,
  poor). Per step, `:crypto` takes 118 ns here and 95 ns on the Mac; the
  kernel's portable SHA-256 takes 121 ns here and 174 ns on the Mac.
- `batched_levenshtein`: 3.76x, **good** (macOS 1.73x, marginal). The
  runner's word list (Debian `wamerican`) has 73,445 words, the Mac's
  234,454, and the runner has 2 cores where the Mac's chunked Elixir side
  uses 12. Not the same job: no verdict change follows from it.

- **Numbers** (speedup over Elixir on Linux). The macOS figures this run was
  compared with are the accepted run's, in
  [`docs/verdict.md` at commit `fb5bc6a8`](https://github.com/DanielLuning/defk/blob/fb5bc6a8bf2c7ccf822a61e9787ed58f7a74587d/docs/verdict.md#workload-results);
  the current macOS figures are in the scoreboard of `examples/README.md`.

  | Example | Linux | Example | Linux |
  |---|---|---|---|
  | hashes (xxHash64) | 200.0x | per_pair_distance | 4.85x |
  | fft | 64.8x | geo_nearest | 4.36x |
  | cdcl_sat | 33.2x | monte_carlo_rtp | 4.50x |
  | matmul | 31.9x | cdcl_sat_per_call | 2.63x |
  | blake (BLAKE2b) | 23.6x | gorilla_encode | 2.12x |
  | cosine_topk | 17.4x | utf8_valid | 1.34x |
  | image_resize | 17.1x | ws_masking | 1.27x |
  | byte_histogram | 13.2x | poor_substring_search | 1.18x |
  | hll_update_many | 12.4x | argon2 | 0.76x |
  | rolling_stats | 11.2x | poor_tiny_calls | 0.37x |
  | image_blur | 10.8x | poor_list_data | 0.12x |
  | geohash (encode) | 8.62x | hash_chain | 0.98x |
  | sort_u64_keys (packed) | 6.47x | batched_levenshtein | 3.76x |
  | codecs (base64) | 6.29x | | |
  | keccak | 5.96x | | |
  | pcm_mix | 5.65x | | |
  | lz4_snappy_decode (Snappy) | 5.40x | | |

- **Against the native packages:** `cosine_topk` is 0.62x of vettore here
  and 3.13x on the Mac: the kernel's in-order float sum does not vectorise
  on x86-64 (6.17), and the package's own build does. `blake` is 0.95x of
  blake2_elixir (1.02x), `keccak` 0.59x of ex_keccak (0.64x), `hll` 7.04x
  of ex_data_sketch (7.33x).
- **Speedups are not the Mac's.** The runner has 2 cores and the Mac 12, so
  every example that splits its work into chunks runs both sides on fewer
  schedulers. In the rows that grew most, the Elixir side lost more than the
  kernel: `cdcl_sat` Elixir 3.5x slower than on the Mac, the kernel 1.3x;
  `byte_histogram` 7.3x and 4.3x; `matmul` Elixir 1.55x slower, the kernel
  1.1x faster. `argon2` rose from 0.25x to 0.76x because its comparison
  side, argon2_elixir's C, runs its four lanes on threads, and 2 cores run
  fewer of them at once (18 ms on the Mac, 74 ms here).
- **Conditions:** GitHub Actions `ubuntu-24.04` runner (a shared VM), AMD
  EPYC 9V45, 2 vCPUs, Debian trixie container
  (`hexpm/elixir:1.20.2-erlang-29.0.3-debian-trixie-20260713`), Debian
  clang 19.1.7, OTP 29.0.3, Elixir 1.20.2, commit `4d7f6ba`,
  2026-10-14. Load 1.77 before, 1.46 after (on 2 cores): not a quiet
  machine. Best of 5 per side, with the spread in the run's log; one run.
- **Source:** `defk-a1p`, the workflow `.github/workflows/measure.yml`
  (run 38608036908; its log is an artifact for 90 days), `ci/measure.sh`.
- **Status:** provisional (a shared VM with 2 cores, one run).

### 6.32 The symbolic-bounds prover costs ~2% of the compiler's time; its budgets have wide room

- **Numbers:** `Defk.Compiler.compile` over every test kernel and example
  (109 modules, clang not included), three rounds interleaved with main:
  main 2,157 / 2,193 / 2,216 ms, the prover 2,226 / 2,256 / 2,243 ms
  (+2.4% on the means). The prover answered 41,016 queries: 26,959 in no
  step, the rest in 1-5 steps, none past 5 of its budget of 64. The most
  relative bounds on one value was 4 (3 values), 289 values had 2. So the
  step budget stays at 64 and needs no bounds cap yet; both are there for
  the sources the later steps add.
- **Conditions:** load 2.7 on 12 cores; provisional. A probe that wrote a
  line per query made the compile look 2.3x slower: measure with the
  probe off.
- **Source:** `defk-u1u`; the generated C of all 101 files is
  byte-identical to main's.
- **Status:** measured, provisional.

### 6.33 Linear facts drop 16% of the catalog's bounds checks for ~5% more compiler time

- **Numbers:** over the 101 test and example files of 6.32, the bounds
  checks in the generated C went from 4,072 to 3,414 call sites (-16%;
  -37% without `SatEx.Kernels`, whose 2,300 checks index one state array
  through values read from it), the overflow checks from 6,419 to 6,250,
  the range-limit tests from 729 to 722; 34 files changed, none gained a
  check. Examples: `AllocUnzeroedTest` 563 -> 198, `HashChain` 59 -> 19,
  `Geo` 92 -> 52, `FuzzySearch` 66 -> 30, `Cosine` 39 -> 19. Compiler time
  (`Defk.Compiler.compile` over 109 modules, clang not included), three
  rounds interleaved with `defk-u1u`: 2,251 / 2,290 / 2,378 ms against
  2,332 / 2,512 / 2,392 ms (+4.6% on the means); without `SatEx.Kernels`
  +1.6%, `SatEx.Kernels` alone about +18%. The prover answered 29,777
  queries: the 7,701 proven ones in at most 5 steps (5,273 in none), the
  failed ones in at most 39, none at the budget of 64; a value keeps at
  most 4 relative bounds of each kind (the cap is now in force).
- **What it took:** the first version cost +25%. Most of it went to
  repeated work, not to the search: a kept check proven again for the
  report (one proof now names the missing half), a regex per rank and per
  exact form, `form_add/2` rebuilding maps for a constant, an atom looked
  up by scanning the env (now an index by C variable, `env.atoms`), and
  every checked operation asking the prover even with constant bounds only.
- **Conditions:** load 3.4-9.9 on 12 cores (other agents); provisional.
- **Source:** `defk-qdz`; soundness: `test/linear_facts_test.exs`
  (generated linear shapes, every dropped check against the arithmetic),
  and the whole suite under AddressSanitizer with no report.
- **Status:** measured, provisional.

### 6.34 Facts from conditions drop 1% of bounds and 2% of overflow checks for ~5% more compiler time

- **Numbers:** over the 102 test and example files of `mix dump_c`
  (the new test file left out), the bounds checks in the generated C went
  from 3,415 to 3,375 call sites, the overflow checks from 6,059 to 5,958,
  the range-limit tests from 723 to 719; no file gained a check. Most
  come from guards the code already had: `Codecs.Kernels` 60 -> 52,
  `Defk.BinaryLiteralsTest.K` 8 -> 2, `AllocUnzeroedTest` 198 -> 192,
  `HashChain` 19 -> 15. The acceptance kernels (a rolling difference at a
  window `w` after `if w < 1, do: raise(...)`, `acc[i - m]` for
  `i <- m..` after `if m < 0, do: raise(...)`) are check-free, and
  without the guard the report names `w >= 0` and `m >= 0`.
  `decode16`, rewritten with raising guards instead of `alloc(u8, -1)`,
  keeps the same checks (5 bounds checks dropped, none kept) and loses its
  two dummy allocs. Compiler time (`Defk.Compiler.compile` over the same
  modules, clang not included), three rounds interleaved with main
  (`defk-qdz`): 2,382 / 2,393 / 2,362 ms against 2,503 / 2,506 / 2,482 ms
  (+5.0% on the means); without `SatEx.Kernels` +4.5%. With steps 1-2
  (+2.4%, +4.6%) the chain is at about +12.4% of the compiler before
  step 1, under the +15% ceiling of ADR-0007.
- **What it took:** the first version cost +6.3%, most of it the
  report's hint: a kept check searched again for the fact it would follow
  from (`SatEx.Kernels`, 1,793 kept checks, +13%). Three cuts: the hint
  search's budget is 16 steps, not 64; an index with no relative bound and
  no exact form over variables is not searched (it can only give a
  restated goal); and a residual in the accessed array's length alone
  (`a[11]`: "length(a) >= 12") is no hint, which also removed 1,500 such
  restatements from `SatEx.Kernels`' report. A plain variable index now
  also tries its own atom in the prover (a narrowed length may name it):
  switching that off alone changed `SatEx.Kernels` by less than the noise
  between two identical runs (about 30 ms of 450).
- **Not measured:** run time. The dropped checks are in guarded branches
  and short loops of the catalog, not in the hot loops of 6.2.
- **Conditions:** load 2.4-3.9 on 12 cores; provisional.
- **Source:** `defk-b38`; soundness: `test/condition_facts_test.exs`
  (generated guards, conditions and linear indices; every dropped bounds
  and overflow check checked where the condition holds, at the loop's ends
  and the roots of every linear function in it), and the whole suite under
  AddressSanitizer.
- **Status:** measured, provisional.

### 6.35 A raising guard costs nothing; the `alloc(u8, -1)` guard costs an alloc per pass in a loop

Before kernels had `raise`, a check took
`_ = alloc(u8, if(c, do: 0, else: -1))`: a negative length raises
`ArgumentError`. A raising guard (`if c, do: raise(ArgumentError, ...)`)
says the same thing without the dummy alloc.

- **Numbers:** in `examples/codecs.exs`, `decode64` (two guards, outside
  its loop) and the base58 `decode58` (one guard per string, inside its
  per-string loop) were rewritten. The report shows the same bounds checks
  dropped and kept before and after (`decode64` 18 and 6, `decode58` 6 and
  9) and the same loop notes; the C has the same overflow, get and put
  calls, and three `defk_alloc_u8` calls fewer. `decode58` also loses its
  per-iteration owned buffer. Best of 15, interleaved, five rounds, run
  twice with the order swapped: `decode64` on 1 MB 239-264 us before and
  after (within 3%); `decode58` on 10k 32-byte keys 1.64-1.71 ms before,
  1.29-1.34 ms after (0.78-0.80x), about 35 ns per string: the zeroed
  alloc and owned-buffer slot of 6.25, once per pass.
- **What it means:** the guard in a loop was the cost, not the check.
  A raise inside the strip-mined loop did not change how it is lowered
  (same strips, same per-iteration safepoints). `decode16` was rewritten
  in 6.34 with the same result for its checks.
- **Conditions:** M-series Mac, load 2.0-3.3 on 12 cores; provisional.
- **Source:** `defk-9p6.34`; agreement: the codecs example's bad-input
  check (all `ArgumentError`, as `Base.decode64!` and the Elixir base58)
  and its Elixir-mode check.
- **Status:** measured, provisional.

### 6.36 An `alloc(u8, -1)` guard outside any loop still costs ~80 ns per call; a raising guard costs nothing

6.35 found the dummy alloc's cost inside a loop. In `examples/hash_chain.exs`
the HMAC kernel `hmac_sha256_rounds` checked for a negative nonce once per
call, before its rounds, with `_ = alloc(u8, if(first < 0 and n > 0, do: -1,
else: 0))`; it now says `if first < 0 and n > 0, do: raise(ArgumentError,
"negative nonce")`.

- **Numbers:** the report shows the same bounds checks dropped and kept
  before and after (93 and 20) and the same loop and alloc notes; the only
  changed note is the guard's own `if` (a statement branch now, an
  if-convertible value before). The C differs only in the guard: no `v_if`
  frame slot and no `defk_alloc_u8(ctx, v_if)` call; the checked arithmetic
  and the bounds checks are the same. Per call, best of 15 over 20k calls,
  interleaved, five rounds, run twice with the order swapped: 0 nonces
  1.37-1.48 us before, 1.31-1.38 us after (0.92-0.98x); 1 nonce 1.82-1.89 us
  before, 1.78-1.82 us after (0.95-0.99x); 10 nonces 0.98-0.99x; 100
  nonces 1.00-1.05x (noise). About 60-110 ns per call.
- **What it means:** outside a loop the dummy alloc is still a zero-length
  owned binary per call. Here it was the call's ninth alloc (the inlined
  `sha256` makes four), one past the eight owned slots the table holds
  before it grows, so it also cost a table regrow per call; that is likely
  why it costs more than the ~35 ns of 6.35. It shows only when a call does
  little work; at the realistic size (1M nonces) it is nothing. A raising
  guard compiles to a branch and a call that is never taken.
- **Conditions:** M-series Mac, load 3.6-4.6 on 12 cores (another job's
  timing runs); provisional.
- **Source:** `defk-9p6.35`; agreement: the example's negative-nonce check
  (`ArgumentError` "negative nonce" from the kernel and from Elixir mode,
  where both said "alloc/2: negative length -1" before; no digests for
  n <= 0) and its HMAC rounds against `:crypto.mac` and Elixir mode.
- **Status:** measured, provisional.

### 6.37 Products of two variables drop 4% of the bounds checks for ~2% more compiler time

- **Numbers:** over the 106 files of `mix dump_c` (the new test file left
  out), the bounds-checked accesses in the generated C went from 3,392 to
  3,256 call sites, the overflow checks from 6,011 to 5,957, the
  range-limit tests from 725 to 722; no file gained a check. By module:
  `AllocUnzeroedTest` 176 -> 98, `ImageOps.Kernels` 32 -> 24 (and 26
  overflow checks), `Blur.Kernels` 28 -> 24, `PCM.Kernels` 8 -> 4 (the
  sum loop; the 4 left are in the rescale loop, a scalar accumulator's
  range), `Matmul.Kernels` 4 -> 0, `GeoCrc` 4 -> 0; `Codecs.Kernels` and
  `CaseInTest` lose one overflow check each (a `div` by a divisor known
  positive in an `if` arm; a case guard's raising replay narrowing by a
  checked operand). The acceptance kernels (`defk-n7k`'s score loop with
  `n = div(length(m), dim)` and with a raising guard
  `length(m) == n * dim`, and `pcm_mix`'s sum loop) have no bounds check,
  and `r * dim` no overflow check.
- **Run time:** cosine top-k, 100k x 384, eight partial sums, one call,
  best and median of 15, three rounds each: with `dim = length(q)` 27.1-27.4
  / 28.0 ms before, 25.1-26.2 / 25.7-27.0 ms after; the literal `@dim 384`
  20.0-20.8 / 20.7-21.4 ms on both. The checks are gone but the literal is
  still ~25% faster; the fast-path reports of the two kernels match
  (same strips, same vectorisation verdicts), so the rest is presumably the
  constant trip count (not profiled). `pcm_mix.exs`, two runs each,
  interleaved: 10 ms chunks defk 0.350 / 0.362 -> 0.307 / 0.292 ms (Elixir
  2.75 ms: 7.6-7.9x -> 9.2-9.5x); 1 s chunks 0.259 / 0.307 -> 0.213 /
  0.212 ms (8.5-10.3x -> 12.2-12.4x); N = 16 at 10 ms 0.99 / 1.13 -> 0.77 /
  0.88 ms. The sum loop still runs scalar: its i64 adds keep their overflow
  checks (clang: "call instruction cannot be vectorized"). The verdicts
  (good) do not change.
- **Compiler time** (`Defk.Compiler.compile`, clang not included, three
  rounds interleaved with main at `d06f3051`): 2,600 / 2,588 / 2,593 ms
  against 2,634 / 2,722 / 2,558 ms, +1.7% on the means; without
  `SatEx.Kernels` +0.9%. The first version cost +2.7% (+1.8% without
  `SatEx.Kernels`): every prover step looked up an atom's facts twice in
  the report's hint search and ranked one-term forms. With steps 1-3
  (+2.4%, +4.6%, +5.0%) the chain is at about +14% of the compiler before
  step 1, under the +15% ceiling of ADR-0007, with about 1% left.
- **What it took:** a product is a monomial of two atoms; the `div` rule
  with a variable divisor (`div(x, d) * d <= x` for `x >= 0`, and
  `0 <= q <= x` when `d >= 0`); a product bounded by a bound of its newer
  factor times the older one when that one's sign is known; conditions on
  products. Outside every loop a condition now narrows from checked
  operands too (no flagged strip runs there), which is what lets the guard
  `length(m) == n * dim` state the shape.
- **Conditions:** M-series Mac, load 2.7-4.6 on 12 cores (compiler time),
  2.8-4.9 (run times); provisional.
- **Current:** the stored `pcm_mix` rows: 10 ms chunks defk <!-- fig defk_ms:pcm_mix -->0.274 ms<!-- /fig -->,
  <!-- fig speedup:pcm_mix -->9.7×<!-- /fig -->; 1 s chunks defk <!-- fig defk_ms:pcm_mix_1s -->0.200 ms<!-- /fig -->, <!-- fig speedup:pcm_mix_1s -->13×<!-- /fig -->.
- **Source:** `defk-pvt`, `defk-n7k`; soundness:
  `test/product_facts_test.exs` (generated row-stride, negative-stride and
  quotient kernels; every dropped bounds and overflow check checked at the
  first iteration where an operation or the index could change side), and
  the whole suite under AddressSanitizer.
- **Status:** measured, provisional.

### 6.38 Compiler time: measure a second compile in a fresh process; the chain and the refactors cost ~29% together

- **The method before** (6.32-6.37) timed `Defk.Compiler.compile` once per
  module under `mix dump_c`. That run is `compile --force`, so `lib` and
  `test/support` compile in parallel, and the first kernel module
  (`Examples.Kernels`) waited about 1 s for the compiler's own modules: of
  a 2.5 s round, about 1.0 s was that wait (the module needs 13 ms warm).
  A second compile in the same process was no better: `SatEx.Kernels`
  then took either ~240 or ~510 ms on the same code (what the first
  compile left on the heap), and a whole round moved by ~25% between two
  runs on the laptop.
- **The method now:** `DEFK_COMPILE_TIME=<file>` makes every module compile
  once for its result and once more in a fresh process, which is measured:
  microseconds and the process's reductions. `dev/compile_time.exs`
  compares interleaved rounds of two checkouts on the modules both have.
  Five compiles of `SatEx.Kernels`: 355-369 ms, 50.64-50.68 M reductions
  (±2% and ±0.05%). Reductions are the figure to compare for a change to
  the compiler's own work; time is the one a user feels.
- **Numbers** (99 modules both checkouts have, two rounds each,
  interleaved, medians): before step 1 (`23e27970`) 105.8 M reductions /
  801 ms; after step 4 (`a371dcab`) 127.8 M / 909 ms; main (`b90ed0ff`)
  137.1 M / 1,032 ms. The symbolic-bounds chain: +20.8% reductions, +13.4%
  time (without `SatEx.Kernels` +6.8%, +3.9%). The readability refactors
  after it (`x3a`, `rt2`): +7.3% reductions, +13.5% time (+6.7%, +3.3%).
  Together +29.5% reductions, +28.8% time (+14.0%, +7.3%). `SatEx.Kernels`
  alone went from ~150 to ~340 ms.
- **What it means:** the chain's own +14% (6.37) holds for time but not for
  work, and the compiler is about twice as far past its state before step
  1 as the +15% ceiling of ADR-0007 allows, half of it from refactors no
  budget covered. Where the time is (one warm round, 2026-10-20): the copy
  analysis's per-statement walks ~16% (`Copies.nested/3` 9.7%), the
  prover ~3.5%, the report's hint search 2.4%, the strip classifier 2.4%;
  the rest is spread over the lowering.
- **Conditions:** M-series Mac on battery, no quiet check; `cc` not run
  (`DEFK_NO_CC=1`; the baseline with the `DEFK_NO_CC` change applied, a
  tooling change). A few examples and test kernels changed between the
  checkouts (`hash_chain.exs` gained a raising guard), so the 99 modules are
  not all identical; `SatEx.Kernels` (`cdcl_sat.exs`) is.
- **Source:** `defk-o08.2`; `dev/compile_time.exs`; the harness in
  `Defk.__before_compile__` (`timed_compile/2`).
- **Status:** measured, provisional.

### 6.39 The copy analysis asked each arm's reads in one pass: -9% of the compiler's work

- **Numbers:** `Copies.nested/3` asked, for every block nested in a
  statement, `arm?/2`, `taken/2` and `reads_outside/2`: five walks of the
  whole statement, one of them quadratic (`taken/2` called `holds_arm?/2`,
  a walk of the arms, on every node). `arm_reads/2` does it in three
  linear walks, rebuilding only the path to the arm. Over the 108 modules
  of `mix dump_c`, two rounds each, interleaved with main plus the harness:
  138.6 -> 125.8 M reductions (-9.2%; without `SatEx.Kernels` -5.0%),
  1,101 -> 996 ms (-9.6%; -2.9%); `SatEx.Kernels` -8.4 M reductions,
  -86 ms. Against the compiler before step 1 (6.38's baseline, by
  reductions, which repeat between runs): +17.6% (+8.4% without
  `SatEx.Kernels`), from +29.5%.
- **Same C:** `mix dump_c` byte-identical for all 108 modules. The old
  functions stay as the spec: a property test compares `arm_reads/2` with
  them on every subterm of generated statements (if, cond, case, matches,
  blocks, few names so that a node appears twice).
- **Conditions:** M-series Mac on battery, no quiet check; `cc` not run.
- **Source:** `defk-o08.3`; `test/copies_test.exs`.
- **Status:** measured, provisional.

### 6.40 Each statement's reads walked once: another -9% of the compiler's work

- **Numbers:** entering a statement computed its reads three times: in
  `Copies.live_after/1` (`stmt_reads/1`), in the compiler's `hoist/3` and
  in `Copies.enter_stmt/4` (`reads/1`, the same set: `read_counts/1` skips a
  match's left side as `stmt_reads/1` does). `Copies.block_liveness/1` keeps
  each statement's reads beside its live set, and `enter/3` hands them on.
  Over the 108 modules of `mix dump_c`, two rounds each, interleaved with
  main: 125.9 -> 115.0 M reductions (-8.6%, the same without
  `SatEx.Kernels`), 987 -> 934 ms (-5.4%); `HashChain.Kernels` and its
  Elixir-mode twin -2.2 M reductions each, `SatEx.Kernels` -3.6 M. Against
  the compiler before step 1 (6.38's baseline, by reductions): +7.4%
  (-1.0% without `SatEx.Kernels`), from +17.6%: under ADR-0007's ceiling.
- **Same C:** `mix dump_c` byte-identical for all 108 modules; a property
  test checks `reads/1 == stmt_reads/1` and that `block_liveness/1` agrees
  with `live_after/1` on generated blocks.
- **Not done:** a statement nested d blocks deep is still walked once per
  enclosing statement (its reads are part of theirs); building a
  statement's reads from its blocks' would need the walk to follow the
  lowering's order.
- **Conditions:** M-series Mac on battery, no quiet check; `cc` not run.
- **Source:** `defk-o08.4`; `test/copies_test.exs`.
- **Status:** measured, provisional.

### 6.41 The report's hint search runs only under `report: :full`: -3.6% of the compiler's work

- **Numbers:** the search for "it would follow from ..." (`Facts.residual/5`
  for every kept bounds check) took about 2.4% of the compiler's time, 6% on
  `SatEx.Kernels`. It now runs only in a module with `use Defk, report:
  :full` (maintainer's call, 2026-10-20). Over the 108 modules of `mix
  dump_c`, two rounds each, interleaved with 6.40's state: 114.9 -> 110.8 M
  reductions (-3.6%; -1.2% without `SatEx.Kernels`, which alone saves
  3.2 M), 932 -> 922 ms (-1.1%, within drift). Same C (but for the path-hashed
  loop markers of the two test modules that took `report: :full`); every
  report the same less its hints, and two notes of `HashChain.Kernels` that
  differed only by their hints now kept once (a note made twice is kept
  once). Against the compiler before step 1 (6.38's baseline, by
  reductions): +3.5% (-2.2% without `SatEx.Kernels`).
- **Tried first, not adopted** (both keep every report the same, checked
  with `mix dump_c`'s `.report` files, two rounds interleaved against
  main):
  - A text made only when the note survives (a closure, rendered in
    `report/0`, so a lowering that is undone and redone drops its notes
    unrendered): -1.5% of the work (reductions), all on `SatEx.Kernels`
    (-1.85 M; no other module redoes a lowering), but +9.0% time (+4.3%
    without `SatEx.Kernels`, both rounds): every kept note's closure holds
    the env and the facts scope of its moment until the compile ends, and
    the collector copies them. Not adopted.
  - A smaller `@hint_budget`: 8 drops the hints of two notes (a kernel of
    `{:load, 9}`) for -0.5% of the work, 4 drops hints in four modules for
    -0.9%. Not adopted: 16 stays.
- **Conditions:** M-series Mac on battery, no quiet check; `cc` not run.
- **Source:** `defk-o08.5`; `test/condition_facts_test.exs` (a kernel with and
  without `report: :full`).
- **Status:** measured, provisional.

### 6.42 A raising guard on the window drops every bounds check in rolling_stats' loop

- **Change:** `mean_std` in `rolling_stats.exs` raises `ArgumentError` for a
  window outside `1..length(x)`, one guard `if w < 1 or w > n` before the
  loop. Past it `1 <= w <= n` (an `or` that is false narrows both sides),
  which proves `x[i - w]` under `i >= w`, and `out[i - w + 1]` and
  `out[m + i - w + 1]` with `m = n - w + 1 >= 1` and `length(out) == 2 * m`.
- **The C** (fast-path report under `report: :full`): bounds checks kept
  3 -> 0; the loop's flagged strip carried float, overflow and bounds checks
  and now carries float checks only (the index arithmetic's overflow checks
  went with the bounds facts). clang still does not vectorise the loop: its
  remark lost "cannot identify array bounds" but keeps the sliding sums,
  a recurrence ("value that could not be identified as reduction is used
  outside the loop"), so no speed-up is expected from vector code. Not
  timed: the stored row is stale until the maintainer asks for a new
  measurement (docs/agents/runs.md).
- **Behaviour:** a window of 0, a negative one or one longer than the input
  raises `ArgumentError` at the call instead of failing later in the loop;
  the example's check (one valid window) passes.
- **Source:** `defk-o08.6`, [`rolling_stats.exs`](https://github.com/DanielLuning/defk/blob/main/examples/rolling_stats.exs); the
  compiler side is `defk-9za` / `defk-b38` (6.34).
- **Status:** C and report checked; not timed.

### 6.43 A bit-parallel NFA kernel costs about 3.2 ns per byte whatever the pattern

A regex-class matcher written as a kernel (a bit-parallel NFA over byte
classes) ran at about 3.2 ns per byte for every pattern tried: the generated
C makes 18 checked helper calls per byte, and several of them operate on
values that are provably 0 or 1 (`band`/`bsr` results, `hit * (1 - ext)`).
The kernel wins only where the
pattern has no literal anchor byte; with an anchor, `:binary.matches/2` and
an Elixir check are 1.5 to 2 times faster (2.19). Which of those checks
`Defk.Facts` could prove away is `defk-w8r.3`.

- **Numbers:** 100k JSON documents in 12 chunks: the kernel 14.2-14.9 ms
  for date, float and snake-case patterns; anchor and verify in Elixir
  7.2-9.6 ms; `:re` 19-26 ms.
- **Conditions:** M-series Mac, one run each, quiet machine.
- **Source:** `defk-w8r.2` (the research note was deleted; see 2.19).
- **Status:** measured, one run; cannot be re-checked from source.

### 6.44 Exact float32: an `[f32]` scratch write per operation is free, and 60x faster than rounding in Elixir

defk computes in f64 and has f32 only as an array element. An f64 operation
followed by one `[f32]` write gives the float32 result bit for bit: 0
differences in 15,000,030 results for `+`, `-`, `*`, `/` and `sqrt` against a
hardware float reference built with `-ffp-contract=off`, subnormals and ties
included. A sparse layer that rounds after every operation ran at 0.91x the
f64 time, so the write costs nothing. The same rounding in Elixir, through
`<<v::float-32>>`, was 60x slower.

- **What did not help:** the rounding trick `(x + 8388609) - 8388609` is the
  identity in f64 (749,972 of 1M inputs differed from f32); it is exact only
  with a scratch write and read after the add.
- **Numbers:** sparse layer, one gather per term: 0.378 us per item with a
  rounding after every operation, 0.417 us in f64. The hand-written C float
  loop took 0.069 us: the 5.5x gap is the runtime checks in the hot loop
  (`defk-w8r.3`). The pattern stays a recipe, not a builtin (`defk-vcx.5`,
  owner 2026-10-26: no catalog workload needs one); docs/language.md,
  "Exact float32 arithmetic", documents it.
- **Conditions:** M-series Mac, one thread, one run each, quiet machine.
- **Source:** `defk-w8r.2` and `defk-vcx.5` hold the numbers; the research
  note was deleted (see 2.19).
- **Status:** measured, one run; cannot be re-checked from source.

<!-- defk-example skip: a fragment, two statements of a kernel body; the kernel around them is elided -->
```elixir
# s is a one-element [f32] scratch array
s[0] = a * b        # the write rounds to float32 (raises if the value does not fit)
p = s[0]            # read back the rounded value as f64
```

### 6.45 Gather loops: a guard now bounds the parameter declared later, which drops the offset's overflow check; the rest of the checks are about contents

A sparse layer gathers an input per term: `out[r] = sum of w[r * k + t] *
x[base + idx[r * k + t]]` over an `[f32]` weight array, `[i32]` indices
and an `[f32]` input (`bench/gather_layer.exs`, `layer/5`; the guarded
twin states `k > 0`, `length(idx) == length(w)` and `0 <= base <=
length(x)` as a raising guard). The handwired study (`defk-w8r.2`, 6.43 and 6.44; its
prototype is deleted, and its numbers are the reference point only) had its layer at 0.378
us per item against 0.069 us for the hand-written C float loop, and listed
the checks in each term. Read again on today's compiler, most of that list
was already gone, one proof was missing for a reason of ranking, and what
stays is about array contents.

- **The checks in the hot loop, per term** (the fast-path report, `use
  Defk, report: :full`; the guarded kernel unless said otherwise):

  | check | before | after | why |
  |---|---|---|---|
  | `r * k`, `r * k + t`: overflow | dropped | dropped | the loop bounds and the product rule (6.37) |
  | `w[r * k + t]`: bounds | dropped | dropped | `n = div(length(w), k)` (6.37) |
  | `idx[r * k + t]`: bounds | dropped with the guard (kept without: "it would follow from k * n <= length(idx)") | the same | `length(idx) == length(w)` |
  | `base + idx[...]`: overflow | **kept**, with or without the guard | **dropped** with the guard | the guard's `base <= length(x)` now bounds `base`; an `[i32]` element is within 32 bits |
  | `x[base + idx[...]]`: bounds | kept | kept | depends on `idx`'s contents; ADR-0007 states no facts about contents |
  | `w[...]`, `x[...]`: finite read (`defk_in_f64`) | kept | kept | an input `[f32]` may hold inf or NaN bits |
  | `w * x`, `acc + ...`: non-finite result | kept | kept | float values have no facts |
  | `out[r] = acc`: f32 range (`defk_to_f32`), once per row | kept | kept | the same |
  | `n - 1`, `k - 1`: overflow (loop headers, once) | dropped with the guard | the same | `k > 0`, `n = div(...)` |

  The NFA study's one fact, a product of two `band(_, 1)` values: `hit *
  (1 - ext)` had no overflow check before this change either (`band`'s
  facts give 0..1, the product rule multiplies the ranges); the
  accumulator's add keeps its check (facts across iterations are out of
  ADR-0007's scope). The inner loop runs flagged in both kernels: every
  kept check sets a flag tested once per strip (6.5), so each costs an
  operation and an or, not a branch, and clang reports the loop as not
  vectorised for its in-order float reduction, not for a check.
- **What blocked the one proof.** Facts are stated on the newest atom of a
  condition, and parameters ranked by their C names (`p_base` before
  `p_x`), so `base <= length(x)` was stored as a lower bound on `length(x)`
  and said nothing about `base`. Parameters now rank in declaration order
  (the design's "parameters first, by position"), carried in the facts
  scope, so the guard bounds `base` and `base + idx[j]` is within
  `length(x) + 2^31`. The rule to know: a condition between two arguments
  bounds the one declared later, so declare an offset after the array it
  is compared with (docs/language.md, raising guards).
- **The gate** (`mix dump_c` on both sides, 113 modules): one module's C
  changed, `Defk.ProductFactsTest.K`, which lost one range-limit test on a
  loop bound (`dim`, now bounded by its guard); no kernel gained a check.
  The catalog's bounds (3,301) and overflow (6,050) call sites are
  unchanged: no example kernel has a guard between two parameters in the
  wrong name order. The report's hint for a product now names the factors
  in declaration order (`n * dim <= length(m)`, was `dim * n`).
- **Run time** (`bench/gather_layer.exs`, 4,096 rows of 16 terms, best of
  9, us per row, two interleaved runs a side): the unguarded kernel, whose C
  did not change, 0.018 / 0.018 on `main` (one first run 0.023) and 0.018
  / 0.018 on the branch; the guarded kernel 0.018 / 0.014 on `main` and
  0.012 / 0.012 on the branch, about 0.75 ns per term where it was
  0.9-1.1. So the one dropped check is worth 15-30% of this loop, and the
  loop is now 1.5x the unguarded one. Against the prototype's 0.378 us
  per item (a different kernel on a loaded machine) nothing is comparable;
  the hand-written C of that study is gone with it.
- **Compiler time** (two interleaved `mix dump_c` rounds a side,
  `dev/compile_time.exs`): +0.5% of
  the compiler's work (reductions; +0.3% without `SatEx.Kernels`, which
  dominates the prover's cost), +0.8% of its time (-0.3% without), with
  `SatEx.Kernels` +0.29M reductions. The chain of ADR-0007 is at about
  +4.0% of the work before step 1 (-1.9% without `SatEx.Kernels`), under
  its ceiling.
- **Conditions:** M-series Mac, on battery; other processes at 0.1-0.7 cores before
  each timed run (the ps quiet test); the compiler-time rounds on the same
  machine, one job at a time.
- **Source:** `defk-w8r.3`, [`bench/gather_layer.exs`](https://github.com/DanielLuning/defk/blob/main/bench/gather_layer.exs); the proof's
  tests: `test/condition_facts_test.exs` ("a guard between two
  parameters": the gather with both name orders, the extremes of the
  dropped check, and the agreement properties).
- **Status:** measured.

### 6.46 Yield bookkeeping: one countdown instead of two counters halves fuzzy_search's per-word cost; Keccak's spills come from the safepoint's saves and the resume dispatch, not from the counters

Two hot short loops paid for yielding where the yields themselves are
free (6.4): Keccak's round loop (24 trips, no safepoint inside; the
block loop around it has one per iteration) spilled per round in the
yielding kernel and not under `yield: false`, and fuzzy_search's word loop
(a safepoint per word, as each word holds a short inner loop) ran +19-31%
over its `yield: false` twin. `bench/keccak_yield.exs` compiles the
example's kernels twice and counts the stack loads and stores in the
hottest round block of the assembly (`cc -S` with the build's flags, the
block with the most `ror`, cut at its back-edge: the stores after it are
the loop's exit path, once per block) beside the 16 MB time;
`examples/fuzzy_search/bench/yield_cost.exs` gives the per-word gap.

- **Before** (quiet): Keccak 12 stack stores and 12 loads per round, 164
  instructions, against 0 / 0 and 109 under `yield: false`; 16 MB 23.1 /
  23.3 ms (best / median of 7) against 17.2 / 17.6, 1.32-1.34x. 6.8's
  9-11 spills were counted on the compiler of 2026-10-10 and its 20.7 vs
  18.3 ms under load; today, with the exit path left out, the count is 12
  / 12, and quiet the gap is a third. fuzzy_search:
  yielding 5.1-5.4 ms a query against 3.9-4.1 blocking, +30-31% (three
  runs; `defk-l2g`'s +19% was under load), 18-19 yields a query: about
  5 ns per word on 17.
- **The counters** (`defk-w8l`'s experiment (a); each variant changes
  every yielding kernel's C):
  - *V1, one countdown.* `defk_ticks` counts down from the budget and a
    safepoint tests `<= 0`; the budget lives only in the clock
    (`defk_clk.budget`), where `defk_tick` keeps it anyway. Keccak: 12 / 12
    spills, 23.3 / 23.5 ms, unchanged. fuzzy_search: 4.6-4.8 ms, +16-17%
    (three runs: +17.4, +16.2, +15.7), 16.5 yields a query: about 3 ns
    per word. **Adopted**: it removes one live value and one compare per
    safepoint, and the semantics are the same (ticks >= budget is
    budget - ticks <= 0; the resume restores the saved budget as before).
  - *V2, charge a plain short loop on entry* (as a loop a halt can leave
    already is): Keccak 12 / 12, 23.0 / 23.2 ms; fuzzy_search +21%. Alone
    or with V1 (+17.5%) nothing beyond V1; not adopted.
  - *V3, no bookkeeping register at all*: the countdown in the frame
    (`F->ticks`), the dispatch test on `F->resume`, `env` in the clock so
    the tick call needs no register. Keccak 12 / 12 spills, 22.6 / 23.1
    ms: unchanged. fuzzy_search +19.6% (two runs): the memory
    read-modify-write per word costs more than the register it frees.
    Not adopted.
- **Where Keccak's spills come from** (the yielding kernel's C with one
  piece of the safepoint removed, assembled, the same count; the C of V3,
  so no counter is in a register): as emitted 12 stores / 12 loads; the
  tick call removed 15 / 16; the saves (`DEFK_SAVE`, the stores of the
  enclosing loops' live locals and the 25 lanes into the frame at a yield)
  removed 4 / 4; call and saves removed 4 / 4; no safepoint at all but the
  resume dispatch kept 4 / 4; no dispatch either 1 / 1 and 118
  instructions, the `yield: false` shape. So 8 of the 12 spills are the
  saves and 3 the dispatch (the `if (resuming) switch` at each loop body's
  top and the arrival labels in front of the loops), and the counters are
  none of them. The 25 lanes are the block loop's accumulators, live in
  both kernels; what the saves change is clang's allocation around a cold
  block that reads 35 values. Neither can go without a redesign (the saves
  are the resume; the dispatch is how a resume re-enters the loops through
  their headers, 6.4), so Keccak keeps its 1.3x and 6.8's "bookkeeping
  held in registers" is superseded by this entry.
- **fuzzy_search's per-word cost, what remains after V1** (timing only,
  the variants break resuming; two runs each): the resume
  dispatch compiled out (`DEFK_RESUMING 0`: a resumed call re-enters only
  through the kernel's top dispatch) +25-26%, worse, with more yields a
  query (17.6): not a measurement of the test's cost, so it stays at "a
  load and a branch per word"; the inner loop's strip form compiled out
  (`DEFK_SHORT(R) 1`, so each word's loop is the plain loop and its trips
  are charged on entry) +15-16% against V1's +17.6-18.4% in the same
  session: about 2 points, inside the noise. What remains is the shape of
  the word loop's body in a kernel that can yield, as in Keccak.
- **A cheaper shape for the outer loop:** one safepoint per N words would
  let N x DEFK_STRIP inner trips run unchecked, past the tick-gap
  contract; charging the outer loop in strips by the inner loop's trip
  count is what the per-iteration safepoint already does (the inner loop
  charges its trips on entry, the outer safepoint tests the countdown),
  and after V1 that test is one subtract and one branch per word. The
  per-word cost that remains is code shape, as in Keccak, not the check.
- **Checks:** `bench/tick_gap.exs` (3 runs a side): the yielding kernel's p99
  gap 2.27 ms on the branch against 2.25 on `main`, worst 2.3-2.5 against
  2.3; the early-exit kernel 2.27 / 2.27; unchanged. `mix test` green, the
  forced-yield tests included (2309 passed).
- **Conditions:** M-series Mac, on battery, other processes at 0.2-0.8
  cores before each Keccak block (one block at 2.0: V1+V2, whose numbers
  are not used); fuzzy_search runs on 12 schedulers, 20 queries x 5
  rounds, medians.
- **Source:** `defk-w8l` (and `defk-w8r.1`, merged into it), [`bench/keccak_yield.exs`](https://github.com/DanielLuning/defk/blob/main/bench/keccak_yield.exs),
  [`examples/fuzzy_search/bench/yield_cost.exs`](https://github.com/DanielLuning/defk/blob/main/examples/fuzzy_search/bench/yield_cost.exs); `DEFK_SP` and
  `DEFK_TICKS` in `lib/defk/compiler.ex` (`sp_macro/3`, `run_preamble/1`).
- **Status:** measured.

### 6.47 Releasing a dead copy early makes a per-iteration copy 2-7x cheaper: the slot and the binary are reused instead of growing the table

Since `defk-c1e` a copy is released where its last variable dies
(docs/language.md, Copies; ADR-0012), so `b = a; a[i] = x; ... b[0]` in a
loop body holds two copies at a time instead of one per iteration. The
release itself is one call (a backward scan of the owned table, usually
one step, and `enif_release_binary`), and it pays for itself at once: the
next copy takes the freed slot and, from the allocator, usually the freed
binary, so the table never grows and the copy stays in cache. Before, each
iteration took a new binary and, every power of two, a bigger table.

- **Numbers** (`copy_loop` of
  [`test/owned_budget_test.exs`](https://github.com/DanielLuning/defk/blob/main/test/owned_budget_test.exs), median of 7 calls, ns per
  iteration): 16 i64 elements, 1M iterations: `main` 92.3, with the
  release 41.7 (2.2x); 1024 elements, 100k iterations: `main` 864, with
  the release 130 (6.6x). The 6.25 figure (~50 ns per copy iteration at 32
  bytes) was measured at 200k iterations, before the table and the
  allocator's free lists had grown far.
- **Conditions:** M-series Mac on battery, one session, no quiet check;
  provisional.
- **Source:** `defk-c1e`, a scratch script of `copy_loop` on both
  checkouts; `defk_disown` and `defk_own_raw` in [`priv/defk_runtime.h`](https://github.com/DanielLuning/defk/blob/main/priv/defk_runtime.h),
  `Copies.dead/4` in [`lib/defk/copies.ex`](https://github.com/DanielLuning/defk/blob/main/lib/defk/copies.ex).
- **Status:** provisional.

<!-- defk-example skip: kernel-subset code, the shape that is released -->
```elixir
# released: b dies at the end of the iteration, and the previous
# iteration's copy of a with it
for i <- 0..(n - 1)//1, reduce: 0 do
  acc ->
    b = a
    a[0] = i
    acc + b[0] + a[0]
end
# kept until return: c may be b or a, so neither buffer is released
c = if i > 2, do: b, else: a
```

---

## 7. When a hand-written or wrapper NIF is still the answer

### 7.1 Hardware instructions and SIMD libraries beat a portable kernel

- **Numbers:** CRC32C: crc32cer (hardware CRC32C) was 14x faster than the
  table kernel; with the `crc32c/3` hardware builtin (6.21) the kernel is
  0.84-0.91x of it. SHA-256: `:crypto` on the SHA instructions 100-104 ns per chain step
  against 175-178 for the portable kernel. Dense dot-product top-k: Nx +
  EXLA 6-8x faster than defk. Keccak: ex_keccak (tiny-keccak) is ~1.7x faster
  than the kernel on 10k x 32-byte messages (per-message overhead) and level
  at 16 MB (19.1 vs 20.7 ms, under load).
- **Current:** the stored rows: defk at <!-- fig native:hashes_crc32c -->0.82×<!-- /fig --> of crc32cer (4 MB);
  `hash_chain` <!-- fig speedup:hash_chain -->0.57×<!-- /fig --> of `:crypto`; `keccak` at <!-- fig native:keccak -->0.63×<!-- /fig --> of
  ex_keccak (10k x 32 B). Keccak at 16 MB is a stored sweep, in `examples/scoreboard.json`.
- **Source:** [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs), [`hash_chain.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hash_chain.exs), [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs), [`keccak.exs`](https://github.com/DanielLuning/defk/blob/main/examples/keccak.exs).
- **Status:** measured; hash_chain, cosine, the keccak 16 MB comparison provisional.

A target flag does not close these gaps. At every arm64 level, and as
remarks for x86-64 up to v4, clang emits no CRC32, SHA or SHA3 instruction
from the kernels' scalar code: `crc32c` runs at 1.00x with `-mcpu=native`.
Closing them needs a hardware builtin (CRC32C, done: 6.21) or vector values
(UTF-8, base64, substring search). See [`simd.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/simd.md) (`defk-ulk.1`;
provisional).

The wrapper jobs and what would reopen each are in
[examples/README.md, "Where a wrapper is the right choice"](https://github.com/DanielLuning/defk/blob/main/examples/README.md#where-a-wrapper-is-the-right-choice).

### 7.2 A hand-written NIF is not automatically fast

- **Numbers:**
  - Membrane NativeAdder (generic C, a byte loop with format branches)
    0.72-0.75 ms per 1 s of audio; the typed kernel 0.41-0.49 ms.
  - bandit_native (Rust, one byte at a time) 548 us per 1 MiB frame, slower
    than the Elixir hybrid (513 us) and 20x the kernel (27 us).
  - ex_strsim called per pair with `Enum.map`: 35-38 ms for 234k words, 2.2x
    slower than one-process Elixir Myers.
  - ex_data_sketch's Rust HLL NIF: 2.55-2.8 ms at 100k, of which 2.3 ms is
    its Elixir pack (`Enum.map` + iodata); fed defk's packer it takes 0.46 ms.
  - gorilla_stream's C++ NIF (dirty CPU, a scheduler hop per call): 6.0-7.2
    ms for 1,000 100-point blocks, defk 2.1-2.45 ms.
  - vettore's `flat_new_cosine` recomputes norms per row: 33.6-34.2 ms
    against 12.6-12.7 ms for its inner-product index on pre-normalised
    vectors.
  - Level: siphash's C NIF and the kernel batch on 1k keys (0.96-1.0x); the
    fast64 C NIF is 4.1-4.4x slower than the base64 kernel (2.1x before
    `defk-upc`, 6.2).
- **Conditions:** pcm_mix, ws_masking, batched_levenshtein, hll, gorilla,
  cosine under load; hashes and codecs load not recorded.
- **Source:** [`pcm_mix.exs`](https://github.com/DanielLuning/defk/blob/main/examples/pcm_mix.exs), [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs), [`batched_levenshtein.exs`](https://github.com/DanielLuning/defk/blob/main/examples/batched_levenshtein.exs), [`hll_update_many.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hll_update_many.exs), [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs), [`cosine_topk.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cosine_topk.exs), [`hashes.exs`](https://github.com/DanielLuning/defk/blob/main/examples/hashes.exs), [`codecs.exs`](https://github.com/DanielLuning/defk/blob/main/examples/codecs.exs).
- **Status:** mostly provisional.

### 7.3 A NIF on a normal scheduler that doesn't yield blocks it for the whole call

- **Numbers (worst gap of a 1 ms ticker on one scheduler):** NativeAdder 60
  back-to-back 0.7 ms calls 41-43 ms (Elixir 3.2-5.6, defk 2.2-2.3);
  bandit_native one 16 MiB frame 8.9-9.0 ms (Elixir 2.0-2.1, defk 0.44-0.66);
  1BRC Rustler plain NIF on a ~28 MB chunk 55 ms (Elixir 13.3, DirtyCpu
  5.6); ex_keccak on 16 MB ~20 ms (kernel ~2 ms); picosat on a hard random
  3-SAT instance 3,870 ms (`+S 1`); a `yield: false` kernel 867 ms (results snapshot;
  500-570 ms in later runs). Under HTTP load, a blocking kernel pushed
  `/health` to 33 ms median and 77-90 ms p99 against 1.1 ms and 8-10 ms for
  the yielding kernel.
- **Conditions:** most under load; fuzzy_search before its cut-off.
- **Source:** [`pcm_mix.exs`](https://github.com/DanielLuning/defk/blob/main/examples/pcm_mix.exs), [`ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs), [`one_brc/rustler.exs`](https://github.com/DanielLuning/defk/blob/main/examples/one_brc/rustler.exs) (dae1457), [`keccak.exs`](https://github.com/DanielLuning/defk/blob/main/examples/keccak.exs), [`sat-solver.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/sat-solver.md) (2ed5c84), `defk-yzw`, [`fuzzy_search/README.md`](https://github.com/DanielLuning/defk/blob/main/examples/fuzzy_search/README.md).
- **Status:** provisional.

### 7.4 Dirty CPU or yielding

A dirty CPU NIF keeps normal schedulers free, but the process can't be
suspended or garbage-collected until it returns, a killed process doesn't
stop it, and each call pays a hop to the dirty scheduler. defk yields from
normal schedulers instead ([`beam-nifs.md`](https://github.com/DanielLuning/defk/blob/main/docs/beam-nifs.md)).

- **Numbers:** 1BRC 10M / 100M rows: Rustler plain NIF 67 / 760 ms,
  `schedule = "DirtyCpu"` 34 / 318 ms (2.4x faster: the plain NIF shared
  cores with the pread and merge work), Elixir `par_map` 342 / 3535 ms. Small
  calls pay the hop: gorilla_stream's dirty NIF is 2.75-2.9x slower than the
  kernel at 100-point blocks.
- **Conditions:** 1BRC under load (load average ~21), best of 3; Rust 1.94.1, rustler 0.37.4.
- **Current:** the stored `gorilla_encode` row at 100-point blocks: defk at
  <!-- fig native:gorilla_encode -->4.2×<!-- /fig --> of gorilla_stream's NIF.
- **Source:** [`one_brc/rustler.exs`](https://github.com/DanielLuning/defk/blob/main/examples/one_brc/rustler.exs), `defk-n4r.8`, [`gorilla_encode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/gorilla_encode.exs).
- **Status:** provisional.

### 7.5 BLAKE3's NEON build beats a portable kernel; reference-C BLAKE2b ties it

- **Numbers:** BLAKE3, 64 KB / 64 MB: blake3 1.0.2 (Rust blake3 1.3.3,
  NEON on aarch64 by default) 0.033-0.036 ms / 33.7-34.3 ms, kernel
  0.054-0.059 ms / 54.9-59.7 ms (0.6x). BLAKE2b: blake2_elixir 0.9.0 (the
  BLAKE2 reference C, -O3) 0.043-0.046 ms / 44.4-47.8 ms, kernel 1.0x. Both
  NIFs run on a normal scheduler and block it for the whole call: tick gaps
  of 45-49 ms (BLAKE2b) and 34-37 ms (BLAKE3) on a 64 MB hash, against
  2.1-2.7 ms for the kernels.
- **Conditions:** under load (load averages 13-135).
- **Current:** the stored rows at 64 KB: BLAKE3 at <!-- fig native:blake3 -->0.61×<!-- /fig --> of the `blake3`
  package, BLAKE2b at <!-- fig native:blake -->1.0×<!-- /fig --> of blake2_elixir. The 64 MB size is a stored
  sweep, in `examples/scoreboard.json`.
- **Source:** [`blake.exs`](https://github.com/DanielLuning/defk/blob/main/examples/blake.exs), `defk-52v.2`.
- **Status:** provisional.

### 7.6 Hex NIFs built by rebar3's port compiler may be unoptimised; check the flags before comparing

rebar3's `pc` plugin adds no `-O` flag: a package that sets none builds its
C at `-O0`. lz4_erl 0.2.4 (liblz4 1.7.5) sets no CFLAGS; snappyer 1.2.10
sets `-O2` in CFLAGS but compiles its C++ with CXXFLAGS, which has none. So
`mix deps.get` gives -O0 builds of both reference libraries. Rebuilt with
`CFLAGS=-O3 CXXFLAGS=-O2` (a separate `MIX_INSTALL_DIR`, or `mix deps.compile
--force` with the variables set), they are the speed the libraries are known
for, and much faster than a from-scratch kernel.

- **Numbers:** 64 KB / 4 MB JSON-like block: snappyer as installed 99-184 us
  / 5.9-6.8 ms, rebuilt 23-26 us / 1.6 ms; lz4_erl as installed 92-97 us /
  5.2-5.5 ms, rebuilt 8-9 us / 0.9 ms; nimble_lz4 (lz4_flex, a precompiled
  Rust release build) 20-24 us / 1.1-2.3 ms. The kernels 63-77 us / 4.1-4.9
  ms: 1.3-1.6x faster than the as-installed NIFs, 3x (Snappy) and 9x (LZ4)
  slower than the optimised builds. With the range-copy builtins
  (`defk-52v.16`, load 140-195): the kernels 39-46 / 42-49 us at 64 KB and
  3.2 / 2.7 ms at 4 MB, 0.5-0.7x of snappyer -O2 (27-29 us / 1.6 ms) and
  0.2-0.35x of liblz4 -O3 (9-10 us / 0.91 ms). lz4_erl runs on a normal scheduler: a
  4 MB decode gaps a 1 ms ticker by 5.1-11.3 ms as installed, 0.9 ms
  rebuilt; the kernels stay at the ~2 ms floor.
- **Conditions:** under load (load averages 24-85).
- **Source:** [`lz4_snappy_decode.exs`](https://github.com/DanielLuning/defk/blob/main/examples/lz4_snappy_decode.exs) (`LZ_NIF_OPT=1`), `defk-52v.3`, `defk-52v.16`.
- **Status:** provisional.

### 7.7 Argon2 with several lanes: the wrapper's threads win; a sequential kernel is 0.25x

argon2_elixir runs `parallelism` lanes on as many pthreads inside its dirty
NIF. A kernel call is one thread, and splitting lanes across kernel calls
would copy the whole block array at each of the 4 x t sync points under
value semantics (`defk-52v.17`), so the kernel computes the lanes in
sequence.

- **Numbers:** argon2id at argon2_elixir's defaults (t=3, 64 MiB, 4 lanes):
  argon2_elixir 19.5-24.4 ms, kernel 75-90 ms (0.25-0.29x); 256 MiB, 4
  lanes: 87-120 vs 340-523 ms (0.23-0.28x). 24 hashes at the defaults
  started at once (12 dirty schedulers x 4 threads against kernels on 12
  normal schedulers): 235-285 vs 275-589 ms, so with every core busy the
  threads buy less. One lane: level (6.19).
- **Conditions:** under load (load averages 14-38).
- **Current:** the stored `argon2` row at the defaults: argon2_elixir
  <!-- fig elixir_ms:argon2 -->18.9 ms<!-- /fig -->, defk <!-- fig defk_ms:argon2 -->69.6 ms<!-- /fig -->, <!-- fig speedup:argon2 -->0.27×<!-- /fig -->. The 256 MiB size is
  a stored sweep, in `examples/scoreboard.json`.
- **Source:** [`argon2.exs`](https://github.com/DanielLuning/defk/blob/main/examples/argon2.exs), `defk-52v.9`, `defk-52v.17`.
- **Status:** provisional.

### 7.8 A killed process does not stop a dirty NIF; a yielding kernel's memory goes at the kill

The tick gap cannot tell a dirty NIF from a yielding kernel: a dirty NIF
never holds a normal scheduler. What tells them apart is the kill. Killing
a process inside a dirty NIF removes the process at once, but the C runs on
to its end on the dirty scheduler, holding that scheduler and its memory.
A probe shows it: with one dirty CPU scheduler online
(`:erlang.system_flag(:dirty_cpu_schedulers_online, 1)`), time a tiny dirty
call started right after the kill.

- **Numbers:** argon2id, t=4, 256 MiB, 1 lane, killed 60 ms in.
  argon2_elixir: process down in 0.0 ms, RSS +135-150 MiB at the kill, the
  probe hash waited 403-498 ms (the rest of the killed hash). Kernel:
  process down in 0.1-0.3 ms, `frames_live` 1 -> 0 and
  `:erlang.memory(:binary)` from +256 MiB to +0 at once, probe 0.0-0.1 ms.
  Tick gaps (1 ms ticker, one normal scheduler, a hash at the defaults, 5
  runs): idle VM 2.0-2.5 ms, argon2_elixir 2.0-2.1 ms, kernel 2.2-2.5 ms;
  5-9 ms outliers on both sides across runs, under load. RSS does not fall
  back within seconds on either side (erts' binary allocator and macOS
  malloc keep the pages): measure release with `frames_live` and
  `:erlang.memory(:binary)`, not RSS.
- **Conditions:** under load (load averages 25-38).
- **Source:** [`argon2.exs`](https://github.com/DanielLuning/defk/blob/main/examples/argon2.exs) (kill section), `defk-52v.9`.
- **Status:** provisional.

<!-- defk-example skip: needs argon2_elixir and a running hash (pid); the probe's shape -->
```elixir
:erlang.system_flag(:dirty_cpu_schedulers_online, 1)
Process.exit(pid, :kill)                       # pid is inside a long dirty NIF
{us, _} = :timer.tc(fn -> Argon2.Base.hash_password("x", "saltsalt", t_cost: 1, m_cost: 3) end)
# us is the rest of the killed hash, not the probe's own ~0.1 ms
```

### 7.9 picosat_elixir holds a scheduler for the whole solve, and is the stronger solver on hard instances

On random 3-SAT at n = 300 (seed 7, SAT), a 1 ms ticker on one scheduler
waits 1,270-1,342 ms while picosat_elixir solves (1.27-1.30 s, one
uninterrupted normal-scheduler NIF call), 2.5-6.0 ms (p99 2.3) beside the
CDCL kernel (1.95-1.98 s) and 2.1-3.0 ms beside the Elixir CDCL (10.8-11.3 s;
one run had a 136 ms gap, under load); the idle floor was 2.0 ms. PicoSAT's search
is stronger than the kernel's (MiniSat-style: Luby restarts, LBD reduction,
local minimisation): 86-88 against 170-171 ms on an UNSAT n = 200 instance, and at
n = 300 the kernel did not finish in 60 s on 4 of 7 seeds where picosat
took 3.9-16.7 s. A kernel matches the C only where it runs the same
algorithm (6.19); here the yield and the budget (`status 2` instead of a
blocked scheduler) are what it adds.

- **Conditions:** load 3.5-7.7, four runs.
- **Source:** [`cdcl_sat.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat.exs), [`sat-solver.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/sat-solver.md), `defk-52v.15`.
- **Status:** provisional.

### 7.10 A port program as the isolation boundary costs 8 us per call and 2-4 GB/s; a kernel call costs 13 ns

Running a kernel's C outside the VM (a port program, or an `erl_interface`
C node) isolates even a wild write that never faults, which in-VM fault
containment (ADR-0009) cannot. The floor of that design is two pipe
transfers per call. `bench/port_roundtrip.exs` measures it against a kernel
call that reads one byte of the binary (zero-copy: its cost does not grow
with the size), with a port program that answers 8 bytes (`ack`: one copy
in) or the whole binary (`echo`: one copy each way, as a kernel returning an
output array would).

- **Numbers** (us per call, best of five rounds, one process, default VM):

  | input | kernel call | port, ack | port, echo |
  |---|---|---|---|
  | 8 B | 0.013 | 7.75 | 8.00 |
  | 1 KB | 0.014 | 8.34 | 8.41 |
  | 64 KB | 0.016 | 27.7 | 38.4 |
  | 1 MB | 0.017 | 263 | 402 |
  | 16 MB | 0.016 | 4,430 | 7,262 |

- **What it means:** the port boundary is 600x a kernel call at small
  sizes and moves bytes at 2.5-4 GB/s one way (a kernel's input is a view).
  It pays only where one call does far more than 8 us of work per call and
  far more than ~0.25 us of work per KB moved: a password hash (argon2,
  20-90 ms per call, small arguments) would not notice it; the LZ4 and
  Snappy decoders (0.04 ms per 64 KB block, 0.18 ms per 4 MB) would spend
  1-5x their whole runtime in the pipe; a scalar or small-input kernel loses
  by three orders of magnitude. A C node adds term encoding on top of these
  numbers. So the verdict can say: a port backend is a deployment choice
  for long, coarse calls on untrusted input, never the default boundary.
- **Conditions:** M4 Pro, macOS, OTP 29, Elixir 1.20.2, `cc -O2` port
  program, load 3.0-3.3 on 12 cores (quiet by the catalog's rule, one run).
- **Source:** [`bench/port_roundtrip.exs`](https://github.com/DanielLuning/defk/blob/main/bench/port_roundtrip.exs), [`bench/port_echo.c`](https://github.com/DanielLuning/defk/blob/main/bench/port_echo.c), `defk-7dm`.
- **Status:** one quiet run; rerun with `defk-sgw.4`'s snapshot if the verdict cites it.

### 7.11 CSV to terms: a kernel that cleans the separators for `:binary.split` is 2.1-2.2x the best Elixir; rusty_csv builds the sub-binaries in C, 2.6x faster again

A kernel cannot build terms, but it can make the input easy for the BIFs:
a cleaned copy with byte 31 between fields and byte 30 after each row,
quotes removed, that two `:binary.split/3` passes turn into NimbleCSV's
rows. A tape of field events walked in Elixir is slower: reading the tape
costs as much as the splits.

- **Numbers** (20 MB, a 200k-row export with quoted fields; a fresh process
  per parse): NimbleCSV 308-315 ms; the best Elixir (lines by
  `:binary.split`, unquoted lines split on commas, quoted lines walked with
  `:binary.match`) 274-299 ms; the cleaned copy 131-142 ms end to end
  (2.09-2.23x; the copy 36 ms, the splits 125-131 ms); an `[i64]` tape of start
  and length per field 152-158 ms (scan 28 ms, rows from it 119-127 ms;
  only walking its 1.4M entries took 39 ms); rusty_csv 0.4.6 49.5-53.5 ms.
- **Heap state decides term-building benchmarks:** timed in one long-lived
  process, best of 15, the same code gave NimbleCSV 134-358 ms and the copy
  96-264 ms, 0.81x to 2.08x between runs, with or without a GC before each
  run. A fresh process per run grows its heap from nothing every time; the
  spread was 2% (median against best).
- **What it means:** the 13x gap between scanning and term creation that
  `string-workloads.md` measured holds for Elixir, not for C: rusty_csv's
  sub-binaries cost little. For CSV to rows, rusty_csv is the fastest; a
  kernel's cleaned copy is a middle option without another NIF, and yields
  on a normal scheduler. JSON to terms is not measured.
- **Conditions:** M-series Mac, OTP 29, Elixir 1.20.2; four runs with a
  fresh process, five before in a long-lived one.
- **Current:** the stored `tape_csv` row: the best Elixir <!-- fig elixir_ms:tape_csv -->274 ms<!-- /fig -->, the
  cleaned copy <!-- fig defk_ms:tape_csv -->131 ms<!-- /fig -->, <!-- fig speedup:tape_csv -->2.1×<!-- /fig -->; defk at <!-- fig native:tape_csv -->0.38×<!-- /fig --> of
  rusty_csv.
- **Source:** [`tape_csv.exs`](https://github.com/DanielLuning/defk/blob/main/examples/tape_csv.exs), `defk-9p6.30`.
- **Status:** measured (the stored run, quiet); the rest provisional.

---

## 8. Myths we disproved and open questions

### 8.1 Myths

| Myth | What we measured | Entry |
|---|---|---|
| `Enum.sum` is just `:lists.sum` | 4.6 vs 4.9 ms on 1M floats | 1.1 |
| Wider words make Elixir byte loops faster | 64-bit words are about 2x slower than Bandit's 32-bit loop | 2.6 |
| Packed column binaries beat tuples in Elixir | ~31 ms vs ~24 ms (tuples) vs ~22 ms (one interleaved binary) | 2.10 |
| Bit syntax beats shifts for splitting a bignum | 4.0 vs 3.3 ms | 2.5 |
| Batching always beats one call per item | batching from a list of pairs was slower (18 vs 13 ms) | 5.4 |
| Per-pair NIF calls are always too expensive | a quadratic DP per pair outweighs the call: 3.2-3.4x at 8-16 bytes | 5.4 |
| A kernel per solve is marginal for SAT (the pre-registered guess) | 2.4-2.8x at 26-28 variables, 4-5x from 50; poor only under ~12 variables (0.6-0.9x) | 5.11 |
| A hand-written NIF beats Elixir | ex_strsim 2.2x slower than Elixir Myers; bandit_native slower than the Elixir hybrid at 1 MiB | 7.2 |
| Nx makes numerics fast | only with EXLA; `BinaryBackend` is slower than plain Elixir | 3.8 |
| Parallel chunks always help | HLL fan-out 4.4 vs 3.3 ms; short kernel chunks stay on 2-3 schedulers | 4.5, 4.1 |
| Branch-free code is always faster | `cond` 27 vs branch-free 45 ns per spin; branchless check flags 6-15% slower on a scalar loop | 6.7, 6.5 |
| Tiling helps a matrix multiply kernel | no faster at 64 to 1024 | 6.9 |
| Yielding costs throughput | ~0% after reducible resume (one loaded run disagrees) | 6.4 |
| `-ffp-contract=off` makes float kernels slow | no measurable cost on dot, sum, mean_var | 6.6 |
| The generated Elixir (Elixir mode) could serve calls below the crossover | 7-17x slower than the kernel at 1 B, 12-15x on a kernel with no loop; its entry alone is ~230 ns | 5.14 |

### 8.2 Open questions

- **Per-call cost** (settled by 5.13). Sources gave ~10 ns (`poor_tiny_calls`), 12 ns (results snapshot
  micro-benchmark), ~35 ns more than a NIF call (`hashes`), ~0.1-0.2 us
  (`per_pair_distance`) and ~0.12-0.13 us (`ws_masking`, under load), and a
  bitstring result adds ~0.1 us (`defk-cao`). The quiet breakdown: a kernel
  without a loop 11-13 ns (6 of it the BEAM's NIF call and the terms); a
  yielding kernel 37 ns, 21 after the cheaper slice clock, the rest the
  run-queue hint; a one-buffer result adds ~45 ns (5.2). `hashes`' 35 ns
  over siphash's NIF was a yielding kernel's clock read and hint.
- **Geohash batch break-even.** The `geohash_crc.exs` header says the encode
  crossover is about 100 points (1 point 0.5x); its report reason and the
  catalog row say a batch of 10 breaks even.
- **`mean_std` float-check cost** reads 23%, 29-33%, ~30% and 37-39% on main
  in different sessions, depending on load; only the `defk-hki` result
  (+7.1-8.5%) has its own same-session comparison.
- **`yield: false` worst gap**: 867 ms in the results snapshot, 500-570 ms in later
  demo runs (`defk-yzw`).
- **Not tried or not profiled yet:** Elixir on a one-scheduler VM is slower
  per spin than one process on 12 (185 vs 109 ns, `monte_carlo_rtp`); why
  Gorilla's middle block sizes gain most; parallel Elixir sorting
  (`sort_u64_keys`); 64-bit hashes in 16-bit limbs in Elixir (`hashes`);
  libvips for the image jobs; x86-64 timings at the target
  levels (`defk-ulk.1`, remarks only so far); Linux on a quiet machine with
  more than 2 cores (every number here is macOS on arm64, except 6.31: one
  run on a 2-vCPU Linux x86-64 runner).
- **Quiet-machine snapshot.** Most provisional entries wait for `defk-sgw.4`.
- **Tie band.** Verdicts at 1.0x and 2x flip with noise until `defk-9p6.24` lands.

---

## Sources covered

The first harvest (`defk-djy.10`) read every source below. When you add an
example or close a workload ticket, add its entries and its line here.

- Example headers and code: every `examples/*.exs` (including `_template.exs`,
  which holds no findings), `examples/fuzzy_search/`,
  `examples/one_brc/`, `examples/release_debian/` (build cost only, no
  runtime findings).
- [`examples/README.md`](https://github.com/DanielLuning/defk/blob/main/examples/README.md): every row, "Measuring
  correctly", "How verdicts work", "Where a wrapper is the right choice".
- [`beam-nifs.md`](https://github.com/DanielLuning/defk/blob/main/docs/beam-nifs.md), [`verdict.md`](https://github.com/DanielLuning/defk/blob/main/docs/verdict.md) (no numbers yet),
  [`fast-path-report.md`](https://github.com/DanielLuning/defk/blob/main/docs/fast-path-report.md), the results snapshot, design
  decisions and Known limitations, `docs/adr/`, `docs/cold-tests/` (no
  performance content), [`language.md`](language.md) (copies, bounds facts,
  strips), `bench/`.
- Research: [`nif-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/nif-workloads.md),
  [`string-workloads.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/string-workloads.md),
  [`nx-boundary.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/nx-boundary.md) (inferred from source, not
  measured), [`sat-solver.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/sat-solver.md),
  [`predictable-subsets.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/predictable-subsets.md) (no performance
  findings).
- Tickets: the children of `defk-9p6` and `defk-52v`, and `defk-8qs`,
  `defk-6lr`, `defk-6tt`, `defk-hki`, `defk-agp`, `defk-88q`, `defk-5s3`,
  `defk-nua`, `defk-j3h`, `defk-jaj`, `defk-jp3`, `defk-7q5`, `defk-id9`,
  `defk-zep`, `defk-w8l`, `defk-ktw`, `defk-i5r`, `defk-oed`, `defk-upc`,
  `defk-siy`, `defk-n7k`, `defk-pic`, `defk-fun`, `defk-cao`, `defk-jlk`,
  `defk-t11.5`, `defk-6g6`, `defk-j5n`, `defk-qx3`, `defk-z69`, `defk-t11.2`,
  `defk-wnu`, `defk-9p6.24`, `defk-9p6.27`, `defk-m4b`, `defk-klw`,
  `defk-l2g`, `defk-yzw`, `defk-dtw.2`, `defk-dtw.20`, `defk-dtw.21`,
  `defk-sve`, `defk-sve.1` ([`state-copy-cost.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/state-copy-cost.md)), `defk-ulk`, `defk-ulk.1` ([`simd.md`](https://github.com/DanielLuning/defk/blob/main/docs/research/simd.md)), `defk-33b`,
  `defk-ulk.4`, `defk-52v.15` ([`cdcl_sat.exs`](https://github.com/DanielLuning/defk/blob/main/examples/cdcl_sat.exs)), `defk-tif`, `defk-gqk`, `defk-6ag`,
  `defk-7dm` ([`bench/port_roundtrip.exs`](https://github.com/DanielLuning/defk/blob/main/bench/port_roundtrip.exs)), `defk-1ub`,
  `defk-o08.2`, `defk-o08.3`, `defk-o08.4`, `defk-o08.5`, `defk-o08.6`,
  `defk-w8r.2`, `defk-25s` ([`bench/call_cost.exs`](https://github.com/DanielLuning/defk/blob/main/bench/call_cost.exs)),
  `defk-vcx.2` ([`bench/elixir_mode.exs`](https://github.com/DanielLuning/defk/blob/main/bench/elixir_mode.exs)),
  `defk-w8r.3` ([`bench/gather_layer.exs`](https://github.com/DanielLuning/defk/blob/main/bench/gather_layer.exs)),
  `defk-w8l` ([`bench/keccak_yield.exs`](https://github.com/DanielLuning/defk/blob/main/bench/keccak_yield.exs)).
