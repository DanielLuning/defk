# Generated docs

Every generated region of the repository's docs is written by one task and
checked by its `--check`, which `mix ci` runs:

    mix defk.docs           # rewrite every region that is out of date
    mix defk.docs --check   # exit 1 when a region is out of date

The regions are listed in `Defk.Docs` (`dev/defk/docs.ex`). A region is a
whole file, or the lines between `<!-- NAME:start -->` and
`<!-- NAME:end -->` in a Markdown file; the comments render as nothing, in
HexDocs and in a dependent's AGENTS.md. Outside the regions, only the
inline figures are generated ("Catalog figures in hand-written text",
below): edit the rest by hand. Never edit a generated line or figure:
change its source and run the task.

| Region | File | Source |
|---|---|---|
| `codes` | `docs/compile-errors.md`, from the "Codes" heading to the end | `Defk.Errors.reference/0` |
| `planned`, `subset` | `docs/scope.md`, the list under each of "Not yet" and "Won't be" | `Defk.Errors.scope/1` |
| `planned-hexdocs`, `subset-hexdocs` | `usage-rules.md`, `usage-rules/language.md` | `Defk.Errors.scope/2` with the error footer's HexDocs URLs, as the rules are read inside another project |
| the whole file | `priv/defk_messages.h` | `Defk.Messages.header/0` |
| `scoreboard`, `sweeps`, `summary` | `examples/README.md` (the first two), `README.md` | `Defk.Examples.Tables` from `examples/scoreboard.json` |
| inline figures (a `fig` comment pair inside a line) | any page outside HexDocs | `Defk.Examples.Figures` from `examples/scoreboard.json` |

## The compile-error registry

`docs/compile-errors.md` is the error catalogue (its own HexDocs page; the
compile error footer links `<page>#<code>`). The generated region ends with
the "Retired" section, one heading per retired code, so a retired code keeps
its anchor. The headings are the codes (plain `[a-z0-9-]` slugs), so the
anchors are the same on GitHub and on ex_doc; keep it that way for any new
code. To retire a code, set its entry's `kind` to `:retired` and give it
`retired: %{version:, why:}`; `test/stability/codes.txt`, the ledger of
released codes, grows only at release time.

Where the footer of a compile error points (a path or a URL) is set in one
place, `@url_base` in `lib/defk/errors.ex`. The usage rules' other links are
typed with the version in them (`https://hexdocs.pm/defk/<version>/...`);
after a version bump, `test/usage_rules_test.exs` names each one to update.

The usage rules are a condensed view of the docs, not generated text, apart
from those lists: `test/usage_rules_test.exs` also checks that each row of
the main file's "Write this instead" table is a row of the cheatsheet's,
and every example runs (`test/language_doc_examples_test.exs`).
`test/compile_errors_doc_test.exs` and `test/scope_doc_test.exs` check the
hand-written parts of their pages: the anchors, and that "Not yet" names
every planned code.

`reference/0` and `scope/1`/`scope/2` are `@doc false` (ADR-0006): they
exist for this task, not for users.

## The runtime's message defines

`priv/defk_messages.h` is generated from the message templates in
`Defk.Messages` (`lib/defk/messages.ex`): one `DEFK_MSG_<NAME>` define per
template a runtime header site raises, each hole as its C conversion. The
runtime header includes it and never carries a message literal; Elixir mode
(`Defk.ElixirMode.Ops`, `Defk.Bits`) interpolates the same templates with
`Defk.Messages.text/2`; `Defk.Test.agreement_reason/1` maps a message back
to its template's reason.

- After changing a template, run `mix defk.docs` and commit both files. The
  task compiles `lib/defk/messages.ex` on its own when the project is not
  compiled, so a renamed define reaches the header before the C of any
  kernel is built. `test/messages_test.exs` fails while the header is out
  of date, when a runtime header site raises with a literal, or when a
  define is unused.
- A message's text is part of what the stability corpus pins
  (`test/stability/`): a template change is a change to the runtime
  contract.

## The catalog's result tables

Three tables hold the measured catalog numbers: the scoreboard and the
sweeps in `examples/README.md`, and the summary in `README.md`. Each sits
between its marker comments and is generated; outside them, only the inline
figures are.

- The sweeps table lists every report that stored a size sweep (`:sweep`
  in `Defk.Bench.report/1`), in the order of `examples/scoreboard.json`
  (not the scoreboard's verdict order): the report, its example's script,
  when it was measured (from its stamp; provisional when the stamp's quiet
  test failed, or, without a stamp, when its row was not measured quietly),
  its crossover, and one line per size. A
  script's header names this table (`examples/README.md#sweeps`) for its
  sweep. A sweep time is stored to 0.001 ms; a shorter one prints as
  `< 0.001 ms` and its point gets no ratio.

- The numbers come from `examples/scoreboard.json`, which
  `mix defk.examples --bench --all --snapshot --fresh` writes after a run in
  which every example behaved as claimed; `--bench --only a,b --snapshot`
  replaces only those rows. Measure only what the owner or the ticket asks
  for (`docs/agents/runs.md`). Run it on a quiet machine: before each
  report the bench waits for other processes to use at most one core, each
  report's stamp records that test, and a row with a report that failed it
  is marked provisional in the tables.
- The text around the numbers (each row's job, the native comparison, the
  one-line note, the summary's groups) is in `examples/_tables.exs`. A
  number a report measures is a placeholder there (`{speedup:crc16}`), never
  typed.
- `mix defk.docs` rewrites the three tables; without a stored scoreboard the
  task stops and says so. `test/scoreboard_doc_test.exs` tests the
  renderer's rules on a made-up scoreboard.
- A new example needs an entry in `examples/_tables.exs` before the tables
  render.

## Catalog figures in hand-written text

A measured catalog number has one home, `examples/scoreboard.json`. Text
that states one outside the tables does it through an inline figure, which
`mix defk.docs` fills and its `--check` verifies (`Defk.Examples.Figures`):

    pack + kernel sum is <!-- fig speedup:poor_list_data -->0.07×<!-- /fig -->

- The marker names a field and a report: `speedup`, `native` (the
  package's NIF), `elixir_ms`, `defk_ms` or `crossover`, and a report name
  or an example name (its first report). Both comments sit on one line.
  Type anything between them and run `mix defk.docs`.
- Only in pages read on GitHub: `docs/performance.md`, `docs/verdict.md`,
  `docs/beam-nifs.md`, `examples/README.md`. ex_doc shows inline comments
  as text, so a HexDocs page (the `extras` in `mix.exs`) holds no figure:
  name the example and link the table in `examples/README.md`. Nor do the
  usage rules (`usage-rules.md`, `usage-rules/`), which a dependent's agent
  reads as raw text. The task refuses a figure in either. It scans every
  tracked Markdown file except `test/stability/`.
- A marker updates its own number and nothing else. A number derived from
  a stored one ("about 14x slower", the two times behind a ratio) gets a
  marker of its own or is not written. Words that depend on a number's
  size ("level with", "close to") are not written. Verdict words (good,
  marginal, poor, "use Elixir") may stay for an example's first report
  only: `--snapshot` refuses a run in which a first report measures another
  verdict than it claims. A later report's verdict is not compared
  (`argon2_one_lane` claims marginal and measured poor), so words about it
  follow the rule for numbers.
- A marker is live wherever it stands, in a code span or a code block
  too: the example above is a real figure that the task rewrites. To
  write about the syntax, do not write a whole or half marker.
- Figures of another quantity stay typed: another size, a before and
  after, another machine, a dated record. Say which quantity it is.
