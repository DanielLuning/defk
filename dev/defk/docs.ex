defmodule Defk.Docs do
  @moduledoc false
  # Every generated region of the repository's docs, behind one task,
  # `mix defk.docs [--check]`: what each region is, where it lives and the
  # text it must hold. A region is a whole file, or the lines between
  # `<!-- NAME:start -->` and `<!-- NAME:end -->` in a Markdown file; the
  # comments render as nothing, in HexDocs and in a dependent's AGENTS.md.
  # The task also fills the inline figures (`Defk.Examples.Figures`): one
  # stored number between two comments inside a line, in a page that is not
  # in HexDocs. Nothing else is generated.

  alias Defk.Examples
  alias Defk.Examples.{Figures, Snapshot, Tables}

  @doc """
  `{file, content, new_content}` for every file with a generated region or
  an inline figure: its regions replaced (`regions/0`), then its figures
  filled from the stored scoreboard. Raises on a region whose markers are
  missing, on a figure `Figures.fill/2` cannot fill, and on a figure in a
  page read elsewhere than on GitHub: a HexDocs page (the `:extras` of the
  project's docs), where ex_doc shows the comments as text, or the usage
  rules, which a dependent's agent reads as raw text.
  """
  def updates do
    root = Examples.root()
    snapshot = snapshot!()
    regions = for {f, m, t} <- regions(snapshot), do: {Path.expand(f, root), m, t}
    index = Tables.index(snapshot)
    figured = for f <- Figures.files(root), Figures.any?(File.read!(f)), do: f
    extras = Enum.map(Mix.Project.config()[:docs][:extras], &Path.expand(&1, root))

    no_figures? = fn file ->
      file in extras or Path.relative_to(file, root) =~ ~r{^usage-rules(\.md$|/)}
    end

    for file <- Enum.uniq(Enum.map(regions, &elem(&1, 0)) ++ figured) do
      content = File.read!(file)

      new =
        Enum.reduce(regions, content, fn
          {^file, marker, text}, acc -> put!(acc, file, marker, text)
          _, acc -> acc
        end)

      new = if file in figured, do: figures!(new, file, no_figures?.(file), index), else: new
      {file, content, new}
    end
  end

  defp put!(content, file, marker, text) do
    case put(content, marker, text) do
      {:ok, new} -> new
      {:error, why} -> raise "#{Path.relative_to_cwd(file)}: #{why}"
    end
  end

  defp figures!(_content, file, true = _refused?, _index) do
    raise "#{Path.relative_to_cwd(file)}: a HexDocs page or a usage rule holds no inline figure " <>
            "(ex_doc and agents show the comments as text); link the table in examples/README.md"
  end

  defp figures!(content, file, false, index) do
    case Figures.fill(content, index) do
      {:ok, new} ->
        new

      {:error, problems} ->
        raise "#{Path.relative_to_cwd(file)}: the figures cannot be filled:\n" <>
                Enum.map_join(problems, "\n", &("  * " <> &1))
    end
  end

  @doc """
  The regions, as `{file, marker | :file, text}`:

    * `docs/compile-errors.md`, the error catalogue from the "Codes"
      heading to the end of the page (`Defk.Errors.reference/0`)
    * `docs/scope.md`, the lists of planned codes and of codes outside the
      subset for good (`Defk.Errors.scope/1`)
    * `usage-rules.md` and `usage-rules/language.md`, the same two lists
      with the error footer's HexDocs links, as the rules are read inside
      another project (`Defk.Errors.scope/2`)
    * `priv/defk_messages.h`, the runtime's message defines, a whole file
      (`Defk.Messages.header/0`)
    * `examples/README.md` and `README.md`, the catalog's result tables
      from the stored scoreboard (`Defk.Examples.Tables`)

  Raises when the tables cannot be rendered: no stored scoreboard, or a
  problem `Tables.render/2` names.
  """
  def regions(snapshot \\ snapshot!()) do
    [
      {"docs/compile-errors.md", "codes", Defk.Errors.reference()},
      {"docs/scope.md", "planned", Defk.Errors.scope(:planned)},
      {"docs/scope.md", "subset", Defk.Errors.scope(:subset)},
      {"usage-rules.md", "planned-hexdocs", Defk.Errors.scope(:planned, :hexdocs)},
      {"usage-rules/language.md", "subset-hexdocs", Defk.Errors.scope(:subset, :hexdocs)},
      {"priv/defk_messages.h", :file, Defk.Messages.header()}
    ] ++ tables(snapshot)
  end

  defp snapshot! do
    case Snapshot.read() do
      {:ok, s} ->
        s

      {:error, why} ->
        raise "no stored scoreboard (#{why}); run mix defk.examples --bench --all --snapshot"
    end
  end

  defp tables(snapshot) do
    blocks =
      case Tables.render(snapshot, Tables.text()) do
        {:ok, blocks} ->
          blocks

        {:error, problems} ->
          raise "the tables cannot be rendered:\n" <>
                  Enum.map_join(problems, "\n", &("  * " <> &1))
      end

    for {file, marker} <- Tables.targets(),
        do: {Path.join(Examples.root(), file), marker, blocks[marker]}
  end

  @doc "`{:ok, content with the region's text replaced}`, or `{:error, why}` when the markers are missing."
  def put(_content, :file, text), do: {:ok, text}

  def put(content, marker, text) do
    case split(content, marker) do
      {:ok, before, _old, after_} -> {:ok, before <> text <> after_}
      :error -> {:error, "no #{start_tag(marker)} ... #{end_tag(marker)} pair"}
    end
  end

  @doc "`{:ok, the region's text in content}`, or `:error` when the markers are missing."
  def get(content, :file), do: {:ok, content}

  def get(content, marker) do
    case split(content, marker) do
      {:ok, _, old, _} -> {:ok, old}
      :error -> :error
    end
  end

  defp split(content, marker) do
    with [before, rest] <- String.split(content, start_tag(marker) <> "\n", parts: 2),
         [old, after_] <- String.split(rest, end_tag(marker), parts: 2) do
      {:ok, before <> start_tag(marker) <> "\n", old, end_tag(marker) <> after_}
    else
      _ -> :error
    end
  end

  defp start_tag(marker), do: "<!-- #{marker}:start -->"
  defp end_tag(marker), do: "<!-- #{marker}:end -->"
end
