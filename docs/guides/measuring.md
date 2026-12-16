# Measuring

defk exists to help Elixir, not to beat it. Before you use a kernel, measure
whether it helps, and be ready for the answer to be "use Elixir". This guide
is the workflow. The rules the project's own example catalog follows, with
its verdict table, are in
[examples/README.md, "Measuring correctly"](https://github.com/DanielLuning/defk/blob/main/examples/README.md#measuring-correctly).

## The question

Every measurement answers one question: **after making the Elixir version as
fast as you can, is the kernel still clearly better?** The project's bar is
2x:

- at least 2x faster than the best Elixir version: the kernel helps;
- between 1x and 2x (`marginal`): use Elixir, the gain does not pay for
  native code;
- slower, or not expressible as a kernel: use Elixir.

A result where Elixir wins is a result, not a failure.

## 1. Make the Elixir version fast first

A kernel compared with a first attempt in Elixir proves little. Before you
time the kernel:

- try the standard library, Erlang BIFs and modules (`:binary`, `:crypto`,
  `:erlang.crc32/1`, ETS, `:atomics`) and established libraries: many byte
  and number jobs are already native in OTP (`:binary.match/2`, `:crypto`,
  `:erlang.crc32/1`, `:unicode.characters_to_binary/1` for UTF-8);
- try a better data layout or algorithm, and give the kernel the same one:
  counting bytes, for instance, is fastest in Elixir as 16-bit pairs into
  `:atomics`, not a map;
- time the alternatives instead of assuming which is fastest, and write down
  what you tried.

Until that is done, call the Elixir side a first pass and treat any win as
provisional.

## 2. Measure the right build

Time kernels in `:dev` or `:prod`. In `:test`, and in a module with
`use Defk, elixir_mode: true`, every kernel call first checks whether the
process runs in Elixir mode. That costs little next to a long loop but
distorts the cost of short calls. Elixir mode itself is never a baseline: it
is the kernel's meaning in Elixir, not the best Elixir solution.

## 3. Measure end to end, from the data the caller has

- If the data arrives as a list, packing it into a binary is part of the
  kernel's cost. It often costs more than the kernel.
- A call costs tens of nanoseconds or more. One kernel call per element
  inside `Enum.map/2` loses; batch the work into one call.
- Keep shared data where a real application keeps it (`:persistent_term`,
  ETS), not on the benchmark process's heap, where garbage collection
  inflates the Elixir time.
- Compare like with like: one process against one call, or both sides split
  over all schedulers ([below](#comparing-over-all-schedulers)). Elixir
  split over a machine's schedulers often closes much of a one-call gap, so
  report both when the job could run in parallel.
- When you split a kernel over schedulers, give each call a few milliseconds
  of work. Kernel calls shorter than about 1 ms started from
  `Task.async_stream/3` stay on a few schedulers.

## 4. A measuring script

Any benchmarking tool works (Benchee, `:timer.tc/1`); the rules above matter
more than the tool. `Defk.Bench.report/1` is the small harness the project's
own examples use: it checks that the two sides agree, times each end to end
(best of several runs, with a full garbage collection before each), and
prints the speedup and the verdict. It is marked unstable because its options
and output may change between versions, not because its numbers are
unreliable; it is fine for checking your own kernel.

Its `check:` option is a function of no arguments that returns `true` when
the two sides give the same answer. Compare with `===` where the two compute
the same thing the same way (as below). Where the Elixir side is a different
but equivalent formula, for example `log(p) / log(2.0)` against
`:math.log2(p)`, results can differ in the last bit: compare those
within a tolerance, and keep the exact check between the kernel and its own
Elixir mode (`Mod.__defk_elixir__/2`).

Here is a whole script. Run it as `elixir sum.exs` beside a defk checkout. In
your own Mix project, drop the `Mix.install` line, put the file outside
`lib/` and `test/` (say `bench/sum.exs`), and run it with `mix run bench/sum.exs`,
which uses `:dev`; the kernel module can live in `lib/` as usual.

<!-- defk-example script: run with its Mix.install line removed (the project is loaded); the report must say the two sides agree -->
```elixir
Mix.install([{:defk, "~> 0.1"}])

defmodule Sum.Kernels do
  use Defk, elixir_mode: true

  defk sum(xs :: [f64]) :: f64 do
    for x <- xs, reduce: 0.0 do
      acc -> acc + x
    end
  end
end

defmodule Sum.Elixir do
  def sum(bin), do: for(<<x::float-64-native <- bin>>, reduce: 0.0, do: (acc -> acc + x))
end

input = for i <- 1..100_000, into: <<>>, do: <<i / 1.0::float-64-native>>

Defk.Bench.report(
  name: "sum",
  expected: :good,
  baseline: :first_pass,
  elixir: fn -> Sum.Elixir.sum(input) end,
  defk: fn -> Sum.Kernels.sum(input) end,
  check: fn ->
    Sum.Kernels.sum(input) === Sum.Elixir.sum(input) and
      Sum.Kernels.sum(input) === Sum.Kernels.__defk_elixir__(:sum, [input])
  end,
  reason: "a float sum over a packed binary"
)
```

Set `baseline: :optimized` only once you have tried to make the Elixir side
as fast as it can be. `responsiveness: true` adds the worst gap a 1 ms ticker
on one scheduler sees while each side runs, which tells you whether the work
keeps other processes waiting. The options are documented on
`Defk.Bench.report/1`.

### Comparing over all schedulers

To compare both sides split over the machine's schedulers, give each the
same chunks and start them all at once (`Task.async` and
`Task.await_many/2`, which spread better than `Task.async_stream/3` for
short calls). `binary_part/3` gives each chunk without copying the data:

<!-- defk-example script: run with its Mix.install line removed (the project is loaded); the report must say the two sides agree -->
```elixir
Mix.install([{:defk, "~> 0.1"}])

defmodule ParSum.Kernels do
  use Defk, elixir_mode: true

  defk sum(xs :: [f64]) :: f64 do
    for x <- xs, reduce: 0.0 do
      acc -> acc + x
    end
  end
end

defmodule ParSum do
  def elixir_sum(bin), do: for(<<x::float-64-native <- bin>>, reduce: 0.0, do: (acc -> acc + x))

  # one chunk per scheduler, each a sub-binary of whole elements
  def chunks(bin, elem_size) do
    n = System.schedulers_online()
    count = div(byte_size(bin), elem_size)
    per = max(div(count + n - 1, n), 1)

    for start <- 0..(count - 1)//per do
      binary_part(bin, start * elem_size, min(per, count - start) * elem_size)
    end
  end

  # every chunk started at once; the partial sums are added in chunk order
  def run(chunks, fun) do
    chunks
    |> Enum.map(fn chunk -> Task.async(fn -> fun.(chunk) end) end)
    |> Task.await_many(:infinity)
    |> Enum.sum()
  end
end

input = for i <- 1..1_000_000, into: <<>>, do: <<i / 1.0::float-64-native>>
chunks = ParSum.chunks(input, 8)

Defk.Bench.report(
  name: "sum, all schedulers",
  expected: :good,
  baseline: :first_pass,
  elixir: fn -> ParSum.run(chunks, &ParSum.elixir_sum/1) end,
  defk: fn -> ParSum.run(chunks, &ParSum.Kernels.sum/1) end,
  check: fn ->
    ParSum.run(chunks, &ParSum.Kernels.sum/1) === ParSum.run(chunks, &ParSum.elixir_sum/1)
  end,
  reason: "the same float sum, split the same way on both sides"
)
```

Both sides add the partial sums in the same order, so they agree exactly
(a split sum can differ from the one-call sum in the last bits). Give each
chunk a few milliseconds of work at your real input size: kernel calls much
shorter than that may stay on a few schedulers, so a
small input understates what the kernel can do in parallel.

## 5. Explain the number

When a kernel is slower than you expect, `Defk.Report.print(Mod)` prints
each kernel's source with notes on what the compiler did to the hot path:
which bounds checks stayed and why, which branches became selects, where the
safepoints and copies are, and (with `use Defk, report: :full`) which loops
the C compiler vectorised. `Defk.Report` describes each note.

## 6. Call the kernel only where it wins

Many kernels win only above some input size. Below it, the call costs more
than the work, and the best Elixir version is as fast or faster. You do not
need to choose one side for all inputs: a guard clause on the size sends
small inputs to Elixir and large ones to the kernel. defk does not switch for
you; the clause is yours, so you see and test it.

Here WebSocket masking XORs a payload with a 32-bit key, byte `i` with key
byte `rem(i, 4)`. The Elixir loop works 32 bits at a time, which the JIT
compiles well:

```elixir
defmodule Mask do
  use Defk, elixir_mode: true
  import Bitwise

  # below 1 KiB the Elixir loop is about as fast as a kernel call
  def mask(payload, key) when byte_size(payload) < 1024, do: mask_elixir(payload, key)
  def mask(payload, key), do: mask_kernel(payload, key)

  def mask_elixir(payload, key), do: mask_elixir(payload, key, <<>>)

  defp mask_elixir(<<w::32, rest::binary>>, key, acc),
    do: mask_elixir(rest, key, <<acc::binary, bxor(w, key)::32>>)

  # the last 0 to 3 bytes take the leading bytes of the key
  defp mask_elixir(tail, key, acc) do
    n = bit_size(tail)
    <<t::size(n)>> = tail
    <<k::size(n), _::bitstring>> = <<key::32>>
    <<acc::binary, bxor(t, k)::size(n)>>
  end

  defk mask_kernel(payload :: [u8], key :: i64) :: [u8] do
    n = length(payload)
    out = alloc(u8, n)

    for j <- 0..(n - 1)//1 do
      out[j] = bxor(payload[j], band(bsr(key, 24 - 8 * rem(j, 4)), 255))
    end

    out
  end
end
```

```elixir
iex> Mask.mask(<<1, 2, 3, 4, 5>>, 0x01020304)
<<0, 0, 0, 0, 4>>
iex> Mask.mask(:binary.copy(<<1, 2, 3, 4>>, 512), 0x01020304) == :binary.copy(<<0>>, 2048)
true
```

### Choosing the threshold

- Time both sides over a range of sizes on the machine that runs the code.
  The `:sweep` option of `Defk.Bench.report/1` does this. Its `crossover`
  is the first size where the kernel is at least 2x faster, not the size
  where the two sides break even.
- Put the threshold where the kernel is clearly ahead, not at the break-even
  size. Near the break-even size the two sides cost about the same, so an
  error there costs little; an error far below it costs a slow call on
  every small input.
- Thresholds move with the machine, the OTP version and the load. Measure
  again when one of them changes, and keep a wide margin.
- The Elixir side below the threshold is your best Elixir version, often a
  different algorithm or a BIF, not the kernel's Elixir mode.

### Testing both sides

The two clauses are now two implementations of one function, and each input
size reaches only one of them. Test that they agree on every size, with the
lengths around the threshold among the inputs. `Defk.Test.assert_agrees/3`
checks the kernel against its own Elixir mode; compare your Elixir clause
with the kernel yourself:

<!-- defk-example exunit: Mask from docs/guides/measuring.md -->
```elixir
defmodule MaskTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Defk.Test, only: [assert_agrees: 3]

  @edges [0, 1, 3, 4, 5, 1023, 1024, 1025]

  property "the Elixir clause and the kernel agree" do
    check all(
            n <- one_of([integer(0..100), member_of(@edges)]),
            payload <- binary(length: n),
            key <- integer(0..0xFFFFFFFF)
          ) do
      assert Mask.mask_elixir(payload, key) == Mask.mask_kernel(payload, key)
      assert_agrees(Mask, :mask_kernel, [payload, key])
    end
  end
end
```

The WebSocket masking example in the catalog,
[`examples/ws_masking.exs`](https://github.com/DanielLuning/defk/blob/main/examples/ws_masking.exs),
is the measured case: the kernel's lead over the best Elixir version is
smallest at 125-byte frames and grows with the frame size. Its rows in the
[scoreboard](https://github.com/DanielLuning/defk/blob/main/examples/README.md#scoreboard)
hold the figures, and
[`examples/scoreboard.json`](https://github.com/DanielLuning/defk/blob/main/examples/scoreboard.json)
holds the stored sweep over frame sizes.
