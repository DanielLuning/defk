defmodule Defk.Examples.Figures do
  @moduledoc false
  # Inline figures: one number from the stored scoreboard inside hand-written
  # Markdown, between an opening and a closing comment on one line:
  #
  #   pack + kernel sum is <!-- fig speedup:poor_list_data -->0.07×<!-- /fig -->
  #
  # `mix defk.docs` (Defk.Docs) rewrites the text between the comments from
  # the report the marker names, and its `--check` fails when the text
  # differs. A marker updates its own number only: a number derived from a
  # stored one gets a marker of its own, or is not written.
  #
  # GitHub renders the comments as nothing; ex_doc escapes inline HTML and
  # shows them as text, so a HexDocs page holds no figure (Defk.Docs refuses
  # one): it links the generated table instead.

  alias Defk.Examples.Tables

  @figure ~r/<!-- fig ([a-z_]+):([a-z0-9_]+) -->([^\n]*?)<!-- \/fig -->/
  @open "<!-- fig "
  @close "<!-- /fig -->"

  @doc "Whether `content` holds a figure marker, whole or broken."
  def any?(content), do: String.contains?(content, [@open, @close])

  @doc """
  The Markdown files of the repository under `root` that may hold figures:
  the top-level pages, docs/ and examples/, without dependencies' files.
  """
  def files(root) do
    ["*.md", "docs/**/*.md", "docs/**/*.cheatmd", "examples/**/*.md"]
    |> Enum.flat_map(&Path.wildcard(Path.join(root, &1)))
    |> Enum.reject(&String.contains?(&1, ["/deps/", "/_build/", "/node_modules/"]))
    |> Enum.sort()
  end

  @doc """
  `{:ok, content}` with every figure's text taken from `index` (report name
  => report, `Tables.index/1`), or `{:error, problems}`: each problem names
  its line, for a marker naming no report, a field the report did not
  record, or a marker without its closing comment on the same line.
  """
  def fill(content, index) do
    {lines, problems} =
      content
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.map_reduce([], fn {line, n}, acc ->
        {new, problems} = fill_line(line, index)
        {new, acc ++ Enum.map(problems, &"line #{n}: #{&1}")}
      end)

    case problems do
      [] -> {:ok, Enum.join(lines, "\n")}
      _ -> {:error, problems}
    end
  end

  defp fill_line(line, index) do
    figures = Regex.scan(@figure, line)

    broken =
      if count(line, @open) == length(figures) and count(line, @close) == length(figures),
        do: [],
        else: ["a figure is #{@open}FIELD:NAME -->text#{@close}, on one line"]

    missing =
      for [_, field, name, _] <- figures,
          {:error, why} <- [Tables.value(field, index[name])],
          do: "#{field}:#{name} #{why}"

    new =
      Regex.replace(@figure, line, fn whole, field, name, _old ->
        case Tables.value(field, index[name]) do
          {:ok, v} -> "#{@open}#{field}:#{name} -->#{v}#{@close}"
          {:error, _} -> whole
        end
      end)

    {new, broken ++ missing}
  end

  defp count(line, part), do: length(String.split(line, part)) - 1
end
