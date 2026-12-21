defmodule Defk.Examples.Tables do
  @moduledoc false
  # Renders the catalog's result tables from the stored scoreboard
  # (`Defk.Examples.Snapshot`) and the hand-written text in
  # examples/_tables.exs; `mix defk.docs` (Defk.Docs) writes them between
  # marker comments:
  #
  #   examples/README.md  <!-- scoreboard:start --> ... <!-- scoreboard:end -->
  #   examples/README.md  <!-- sweeps:start --> ... <!-- sweeps:end -->
  #   README.md           <!-- summary:start --> ... <!-- summary:end -->
  #
  # The numbers come only from the snapshot, so a number a report measures is
  # never typed into a table.

  alias Defk.Examples.Result

  @text "examples/_tables.exs"
  @targets [
    {"examples/README.md", "scoreboard"},
    {"examples/README.md", "sweeps"},
    {"README.md", "summary"}
  ]

  @doc "The files and marker names the tables are written to."
  def targets, do: @targets

  @doc "The hand-written table text."
  def text(file \\ Path.join(Defk.Examples.root(), @text)) do
    {text, _} = Code.eval_file(file)
    text
  end

  @doc """
  `{:ok, %{marker => markdown}}` for `snapshot` and `text`, or `{:error,
  problems}` listing every problem: an example without text, text without an
  example, a placeholder naming no report, a value a report did not record,
  a summary group whose examples disagree on the verdict.
  """
  def render(snapshot, text) do
    rows = rows(snapshot)
    index = index(snapshot)
    {scoreboard, p1} = scoreboard(snapshot, rows, index, text)
    {summary, p2} = summary(snapshot, rows, index, text)

    case coverage(rows, text) ++ p1 ++ p2 do
      [] ->
        {:ok, %{"scoreboard" => scoreboard, "sweeps" => sweeps(snapshot), "summary" => summary}}

      problems ->
        {:error, Enum.uniq(problems)}
    end
  end

  # ---- the snapshot ---------------------------------------------------

  # example name => its first report (the line the runner reads)
  defp rows(snapshot) do
    for %{"name" => name, "results" => [first | _]} <- snapshot["examples"],
        into: %{},
        do: {name, Result.decode(first)}
  end

  @doc false
  # report name => report; an example name no report has => its first report
  def index(snapshot) do
    reports =
      for e <- snapshot["examples"], r <- Enum.map(e["results"], &Result.decode/1), into: %{} do
        {r.example, r}
      end

    Map.merge(rows(snapshot), reports)
  end

  defp coverage(rows, text) do
    measured = Map.keys(rows)
    written = Map.keys(text.examples)

    Enum.map(measured -- written, &"#{&1}: measured, but examples/_tables.exs has no text for it") ++
      Enum.map(
        written -- measured,
        &"#{&1}: examples/_tables.exs has text, but the scoreboard has no result"
      )
  end

  # ---- examples/README.md ---------------------------------------------

  defp scoreboard(snapshot, rows, index, text) do
    runs = Map.new(snapshot["examples"], &{&1["name"], &1["run"]})
    quiet = Map.new(snapshot["examples"], &{&1["name"], &1["quiet"]})
    newest = newest_run(snapshot)
    loaded = loaded(snapshot)

    {measured, problems} =
      rows
      |> Enum.filter(fn {name, _} -> Map.has_key?(text.examples, name) end)
      |> Enum.map_reduce([], fn {name, r}, acc ->
        t = text.examples[name]
        {native, p1} = fill(Map.get(t, :native, "–"), name, index)
        {line, p2} = fill(t.line, name, index)

        cells = [
          Result.mark(r),
          "[`#{name}`](#{name}.exs)" <>
            note(r, runs[name], newest, loaded == :some and quiet[name] != true),
          t.job,
          speedup_cell(r),
          native,
          line
        ]

        {{{Result.rank(r), 0, -(r.speedup || 0)}, cells}, acc ++ p1 ++ p2}
      end)

    # an app's row comes after the measured rows of its verdict
    apps =
      for a <- text.apps do
        {{Result.rank(a.verdict), 1, 0},
         [
           Result.mark(a.verdict),
           "[`#{a.name}/`](#{a.name})",
           a.job,
           a.value,
           Map.get(a, :native, "–"),
           a.line
         ]}
      end

    lines =
      (measured ++ apps)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {_, cells} -> "| " <> Enum.join(cells, " | ") <> " |" end)

    block =
      conditions(snapshot) <>
        "\n\n| | Example | The job | defk vs best Elixir | vs the package's NIF | In one line |\n" <>
        "|---|---|---|---|---|---|\n" <> Enum.join(lines, "\n") <> "\n"

    {block, problems}
  end

  # One run: its conditions. Several (rows replaced with --snapshot --only):
  # the span and the newest run's conditions; each older row says when.
  defp conditions(s) do
    machine = "#{s["machine"]} (#{s["logical_cores"]} logical cores)"
    n = newest_run(s)

    newest =
      "OTP #{n["otp"]}, Elixir #{n["elixir"]}: `#{n["command"]}`. A quiet measurement: " <>
        "other processes used at most #{n["quiet_limit"]} cores before and after it."

    head =
      case runs(s) do
        [_] ->
          "Measured on #{day(n)} at commit `#{n["commit"]}` on #{machine}, " <> newest

        runs ->
          "Measured on #{machine} in #{length(runs)} runs, #{span(s)}. The newest at commit " <>
            "`#{n["commit"]}`, " <>
            newest <> " A row from an earlier run says when it was measured, and at which commit."
      end

    head <>
      case loaded(s) do
        :none -> ""
        :all -> " **No row was measured quietly: every number is provisional.**"
        :some -> " **A row not measured quietly says provisional.**"
      end
  end

  defp runs(s), do: s["examples"] |> Enum.map(& &1["run"]) |> Enum.uniq()

  defp newest_run(s), do: s |> runs() |> Enum.max_by(& &1["measured_at"])

  defp span(s) do
    case s |> runs() |> Enum.map(&day/1) |> Enum.uniq() |> Enum.sort() do
      [d] -> "on #{d}"
      days -> "from #{hd(days)} to #{List.last(days)}"
    end
  end

  # whether the rows were measured quietly
  defp loaded(s) do
    case s["examples"] |> Enum.map(&(&1["quiet"] == true)) |> Enum.uniq() do
      [true] -> :none
      [false] -> :all
      _ -> :some
    end
  end

  defp day(%{"measured_at" => at}), do: String.slice(at, 0, 10)

  # A row not measured in the newest run (an older run's row, or a result
  # the cache reused) says when it was measured and at which commit, from
  # its report's stamp; a row not measured quietly among quiet ones says
  # provisional.
  defp note(r, run, newest, provisional?) do
    earlier? = run != newest or Result.reused?(r)

    parts =
      if(earlier?, do: ["measured " <> measured(r, run)], else: []) ++
        if provisional?, do: ["provisional"], else: []

    if parts == [], do: "", else: " (" <> Enum.join(parts, ", ") <> ")"
  end

  defp measured(%Result{stamp: %{"measured_at" => at} = stamp}, _run),
    do: String.slice(at, 0, 10) <> at_commit(stamp["commit"])

  defp measured(%Result{cache: "reused", measured_at: at}, _run), do: String.slice(at, 0, 10)
  defp measured(_r, run), do: day(run) <> at_commit(run["commit"])

  defp at_commit(nil), do: ""
  defp at_commit(commit), do: " at `#{commit}`"

  defp speedup_cell(%Result{speedup: s, verdict: "good"}) when is_number(s),
    do: "**#{times(s)}**"

  defp speedup_cell(%Result{speedup: s}) when is_number(s), do: times(s)
  defp speedup_cell(_), do: "–"

  # ---- examples/README.md: the sweeps ---------------------------------

  # Every report that ran a size sweep, in the stored scoreboard's order: the
  # report's first line names it, the example's script, when it was measured
  # and its crossover; one line per size.
  defp sweeps(snapshot) do
    lines =
      for %{"name" => name, "results" => results} = example <- snapshot["examples"],
          r <- Enum.map(results, &Result.decode/1),
          r.sweep != [],
          {point, i} <- Enum.with_index(r.sweep) do
        report = if i == 0, do: sweep_report(r, name, example), else: ""

        "| #{report} | #{cell(point.size)} | #{sweep_ms(point.elixir_ms)} | " <>
          "#{sweep_ms(point.defk_ms)} | #{sweep_speedup(point)} |"
      end

    "Each report's size sweep, as `examples/scoreboard.json` stores it, measured on " <>
      "#{snapshot["machine"]} (#{snapshot["logical_cores"]} logical cores). A size is timed " <>
      "best of its runs and never changes a verdict. A time is stored to 0.001 ms, so a " <>
      "shorter one shows as < 0.001 ms, with no ratio. The crossover is the first size at " <>
      "which defk is at least 2× the best Elixir.\n\n" <>
      "| Report | Size | best Elixir | defk | defk vs best Elixir |\n" <>
      "|---|---|---|---|---|\n" <> Enum.join(lines, "\n") <> "\n"
  end

  # provisional: the report's stamp failed the quiet test; a report with no
  # stamp has its row's quiet, as in the scoreboard
  defp sweep_report(r, name, %{"run" => run} = example) do
    quiet? = if is_map(r.stamp), do: Result.quiet?(r), else: example["quiet"] == true
    provisional = if quiet?, do: "", else: ", provisional"

    crossover =
      case value("crossover", r) do
        {:ok, c} -> ", crossover #{c}"
        {:error, _} -> ""
      end

    "[`#{r.example}`](#{name}.exs) (measured #{measured(r, run)}#{provisional})#{crossover}"
  end

  defp sweep_ms(x) when is_number(x) and x > 0, do: ms(x)
  defp sweep_ms(_), do: "< 0.001 ms"

  # a ratio of a time under the stored resolution is no ratio
  defp sweep_speedup(%{elixir_ms: e, defk_ms: d, speedup: s})
       when is_number(s) and is_number(e) and is_number(d) and e > 0 and d > 0,
       do: times(s)

  defp sweep_speedup(_point), do: "–"

  defp cell(x), do: x |> to_string() |> String.replace("|", "\\|")

  # ---- README.md ------------------------------------------------------

  defp summary(snapshot, rows, index, text) do
    {lines, problems} =
      Enum.map_reduce(text.summary, [], fn g, acc ->
        {verdict, value, p1} = group(g, rows, text)
        {job, p2} = fill(g.text, nil, index)
        {"| #{Result.mark(verdict)} | #{job} | #{value} |", acc ++ p1 ++ p2}
      end)

    block =
      "Speedups over an optimised Elixir baseline, measured end to end on " <>
        "#{snapshot["machine"]} #{span(snapshot)} (one machine, so measure your own job). " <>
        "✅ defk helps; 🟡 and ❌ use Elixir.\n\n| | The job | defk vs best Elixir |\n|---|---|---|\n" <>
        Enum.join(lines, "\n") <> "\n"

    {block, problems}
  end

  defp group(%{app: app} = g, _rows, text) do
    case Enum.find(text.apps, &(&1.name == app)) do
      nil -> {nil, "?", ["summary: no app #{app} in examples/_tables.exs"]}
      a -> {a.verdict, Map.get(g, :value, a.value), []}
    end
  end

  defp group(%{examples: names} = g, rows, _text) do
    case Enum.reject(names, &Map.has_key?(rows, &1)) do
      [] ->
        found = Enum.map(names, &rows[&1])

        case Enum.uniq(Enum.map(found, & &1.verdict)) do
          [verdict] ->
            {verdict, Map.get_lazy(g, :value, fn -> range(found) end), []}

          verdicts ->
            {nil, "?",
             [
               "summary: #{Enum.join(names, ", ")} have different verdicts (#{Enum.join(verdicts, ", ")})"
             ]}
        end

      missing ->
        {nil, "?", Enum.map(missing, &"summary: #{&1} is not in the scoreboard")}
    end
  end

  defp range(reports) do
    case reports |> Enum.map(& &1.speedup) |> Enum.filter(&is_number/1) |> Enum.sort() do
      [] ->
        "–"

      [lo | _] = all ->
        hi = List.last(all)
        if number(lo) == number(hi), do: times(lo), else: number(lo) <> "–" <> times(hi)
    end
  end

  # ---- placeholders and formats ---------------------------------------

  @placeholder ~r/\{(speedup|native|crossover)(?::([a-z0-9_]+))?\}/

  # `{filled_text, problems}`; `own` is the example a bare placeholder means
  defp fill(text, own, index) do
    @placeholder
    |> Regex.split(text, include_captures: true)
    |> Enum.map_reduce([], fn part, acc ->
      case Regex.run(@placeholder, part) do
        nil ->
          {part, acc}

        [whole, field | name] ->
          name = if name in [[], [""]], do: own, else: hd(name)

          case value(field, name && index[name]) do
            {:ok, v} -> {v, acc}
            {:error, why} -> {"?", acc ++ ["#{inspect(text)}: #{whole} #{why}"]}
          end
      end
    end)
    |> then(fn {parts, problems} -> {Enum.join(parts), problems} end)
  end

  @doc """
  `{:ok, text}` for one recorded value of report `r` (nil: no such report),
  as the tables and the inline figures (`Defk.Examples.Figures`) print it:
  `speedup` and `native` as `times/1`, `elixir_ms` and `defk_ms` as
  `ms/1`, `crossover` as stored. `{:error, why}` otherwise.
  """
  def value(_field, nil), do: {:error, "names no report"}

  def value(field, r) when field in ["elixir_ms", "defk_ms"] do
    case Map.fetch!(r, String.to_existing_atom(field)) do
      x when is_number(x) -> {:ok, ms(x)}
      _ -> {:error, "but report #{r.example} recorded no #{field}"}
    end
  end

  def value("crossover", r) do
    cond do
      not Result.crossover?(r) -> {:error, "but report #{r.example} has no sweep"}
      is_nil(r.crossover) -> {:ok, "none"}
      true -> {:ok, to_string(r.crossover)}
    end
  end

  def value(field, r) when field in ["speedup", "native"] do
    key = if field == "native", do: :native_speedup, else: :speedup

    case Map.fetch!(r, key) do
      x when is_number(x) -> {:ok, times(x)}
      _ -> {:error, "but report #{r.example} recorded no #{key}"}
    end
  end

  def value(field, _r),
    do: {:error, "has no field #{field} (speedup, native, elixir_ms, defk_ms, crossover)"}

  @doc false
  # 209×, 7.3×, 0.28×: whole numbers from 10, one decimal from 1, two below
  def times(x), do: number(x) <> "×"

  @doc false
  # 1650 ms, 72.6 ms, 5.27 ms, 0.316 ms: three significant digits, whole from 100
  def ms(x) when x >= 100, do: Integer.to_string(round(x)) <> " ms"
  def ms(x) when x >= 10, do: :erlang.float_to_binary(x * 1.0, decimals: 1) <> " ms"
  def ms(x) when x >= 1, do: :erlang.float_to_binary(x * 1.0, decimals: 2) <> " ms"
  def ms(x), do: :erlang.float_to_binary(x * 1.0, decimals: 3) <> " ms"

  defp number(x) when x >= 10, do: Integer.to_string(round(x))
  defp number(x) when x >= 1, do: :erlang.float_to_binary(x * 1.0, decimals: 1)
  defp number(x), do: :erlang.float_to_binary(x * 1.0, decimals: 2)
end
