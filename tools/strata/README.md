# Strata

Strata is a stratified Datalog engine that runs inside your Ruby process.
Datalog is a small logic language: you state facts (rows of relations), write
rules that derive more rows from them, recursion included, and ask questions
of the result. In Strata you declare relations with named, typed columns; the
declaration is at once the schema and the row class, so a fact in a file, a
row a rule derives and a row a finding quotes are all the same Ruby `Data`.
A database is an immutable value, and checking it returns structured
findings (constraint violations, misfits, dangling references, duplicates,
missing rows, restated facts, failed expressions) as values you can match
on, not text on standard error.

The syntax reads like Ruby: values are Ruby-style literals (`:symbol`,
`"string"`, `0x1f`), rules are `head if body.` and constraints are `forbid
label if body.`. Text is parsed by Strata's own parser and never evaluated as
Ruby. It needs Ruby 3.2 or later and the standard library only.

Use it to state facts and rules about your data, have them checked, derive
what follows from them and ask questions of the result: the consistency of a
configuration, an inventory or a hardware description, for example.

## Install

```text
gem install strata-datalog
```

or in a `Gemfile`:

```ruby
# Gemfile
gem "strata-datalog"
```

The gem is named `strata-datalog` because `strata` on rubygems.org is an
unrelated gem. The library is still loaded with `require "strata"` and is the
module `Strata`.

## A tour

The tour is one program that builds on itself. Every Ruby block in this file
except the Gemfile runs, in order, in `test/test_readme.rb`, with its `# =>`
comments and printed output checked, and so do the shell commands and their
output below. The first block declares relations, rules and a
constraint:

```ruby
require "strata"

rules = <<~DL
  relation team(id: symbol).
  relation person(id: symbol, team: team, age: 16..70) lone per id.
  relation lead(team: team, person: person) one per team.
  relation follower(person: person).
  relation headcount(team: team, n: integer).

  follower(person: p) if person(id: p), not lead(person: p).
  headcount(team: t, n: n) if team(id: t), n = count { person(team: t) }.

  forbid lead_off_team if
    lead(team: t, person: p), not person(id: p, team: t).
DL

program = Strata.program(text: rules)
```

In a rule, a bare lower-case name such as `p`, `t` or `n` is a variable and
`:core` is a constant. An atom names the columns it matches, `person(team: t)`,
and may leave the others out. `id:` written with no value, as in `person(id:)`,
is shorthand for `id: id`: it binds a variable named like the column.

What each statement does:

* `age: 16..70` is an interval type: an age outside it is a `Misfit` finding.
* `team: team` names a relation as the type, a domain: the value must be the
  first column (`id`) of a `team` row, or it is a `Dangling` finding (a value
  of the wrong type is a `Misfit` instead).
* `lone per id` allows at most one `person` row for each `id`. `one per team`
  requires exactly one `lead` row for each `team`: a team with none is a
  `Missing` finding and a team with two a `Duplicate`.
* `follower(...) if ..., not lead(...)` is a rule with negation: a person who
  leads no team.
* `n = count { person(team: t) }` is an aggregate (`sum`, `min`, `max`
  and `join` exist too): the number of `person` rows of the team `t`.
* `forbid lead_off_team if ...` forbids its body from ever holding, here a
  team whose lead belongs to another team. The label names the violation when
  the body does hold.

Facts are `relation(column: value, ...).` statements. They may be given as
text, as here, or as files with `program.database(files: ["facts.dl"])`;
`Strata.program(files:)` reads rules from files the same way.

```ruby
facts = <<~DL
  team(id: :core).
  team(id: :docs).
  person(id: :ada, team: :core, age: 36).
  person(id: :grace, team: :core, age: 45).
  person(id: :alan, team: :docs, age: 41).
  lead(team: :core, person: :ada).
  lead(team: :docs, person: :alan).
DL

db = program.database(text: facts)
```

A source given as text is named `(text)` in every error and finding it
produces. `name:` names it, on `Strata.program`, `Strata.database` and
`program.database`, so a message points where a file's would: a String
names every text given, and a list of names names a list of texts one by
one. It names texts only, never files, which keep their paths, and it is
a String or a list of Strings: anything else, or a list of another length
than the texts, raises `Strata::ValueError`. A name is copied when given.
`error.location.file` and `program.sources` hold a name as given, bytes
unchanged; only messages and `to_s` are printable.

```ruby
begin
  Strata.program(text: "relation a(x: integer).\na(x: 1", name: "rules/team.dl")
rescue Strata::ParseError => e
  e.message  # => "rules/team.dl:2:7: expected ')', found the end of the source"
end
```

`db.check` returns a report and never raises for bad facts. `db.check!`
returns the model, which has every relation with the rows the rules derived,
or raises `Strata::Rejected` carrying the findings. Reading the model:

```ruby
model = db.check!

model.rows(:person).map(&:id)                   # => [:ada, :alan, :grace]
model.rows(:person, team: :core).map(&:id)      # => [:ada, :grace]
model.fetch(:person, id: :ada).age              # => 36
model.find(:person, id: :nobody)                # => nil
model.rows(:follower).map(&:person)             # => [:grace]
model.rows(:headcount).map { [_1.team, _1.n] }  # => [[:core, 2], [:docs, 1]]
```

`rows` returns an `Enumerator` of row objects, in an order that does not
depend on how the rules ran. A row is a Ruby `Data`, so `row.age`, `row.to_h`
and `row in { team: :core }` all work. `fetch` returns exactly one row and
raises `Strata::RowError` otherwise; `find` returns the row or `nil`, and
raises `Strata::RowError` when several rows match. A read
by columns does not scan the relation: the first read by a set of columns
builds an index that later reads by the same columns share.

Now break something. `with`, `without` and `replace` return a new database
and leave `db` as it was. A test of a rule is an edit plus a pattern over the
complete list of findings, so an unexpected second finding fails the test
too:

```ruby
core_lead = db.fetch(:lead, team: :core)
broken = db.replace(core_lead, core_lead.with(person: :alan))   # alan is on :docs

# `=>` raises NoMatchingPatternError unless the findings are exactly this list:
broken.check.findings => [Strata::Violation[label: :lead_off_team, bindings: { t: :core, p: :alan }]]

no_lead = db.without(core_lead)
no_lead.check.findings => [Strata::Missing[relation: :lead, key: { team: :core }]]

begin
  broken.check!
rescue Strata::Rejected => e
  e.findings.size                               # => 1
end
```

A finding is a `Data` with a `location` (file, line and column) and a `to_s`
of one line, always printable ASCII. A `Strata::Violation` has `label`,
`bindings` (the variables' values) and `rows` (the rows its atoms matched).
An edit that changes nothing, such as adding a row that is already stated,
or removes a row a rules source states, raises `Strata::RowError`, so a test cannot pass by selecting the wrong row.

`with` also reads the rows to add from facts text, read as a facts source is,
so a finding of an added row points at the line that states it:

```ruby
hired = db.with(text: <<~FACTS, name: "cases/new_hire")
  person(id: :zed, team: :core, age: 90).
FACTS
hired.check.findings => [Strata::Misfit[column: :age] => misfit]
misfit.location.to_s     # => "cases/new_hire:1:1"
```

```ruby
puts broken.check
```

```text
(text):10:1: constraint lead_off_team holds: t: :core, p: :alan
```

A query is a rule body given as text; keywords bind its variables to Ruby
values, so a value never enters as text. Each answer is a `Data` whose members
are the query's variables outside aggregate braces that no keyword binds
(here `id` and `a`):

```ruby
answers = model.query("person(id:, age: a), a > min", min: 40)
answers.map { [_1.id, _1.a] }                   # => [[:alan, 41], [:grace, 45]]
```

`Strata.dump` writes rows back as facts, in a fixed order and with each
integer in the base of its column's interval, so the text parses back to the
same rows (while it is within the 16 MB limit of one source):

```ruby
puts Strata.dump(model.rows(:headcount))
```

```text
headcount(team: :core, n: 2).
headcount(team: :docs, n: 1).
```

Finally, limits. The two runaway guards, a cap on derived rows and a step
budget, stop a wrong rule (a cross product, a recursion that keeps growing)
with a `Strata::LimitError` naming the rule. The defaults are
2,097,152 rows and 100,000,000 steps; `report.stats` shows what a check counted, so you can choose your own:

```ruby
report = db.check(limits: Strata::Limits.new(rows: 10_000, steps: 100_000))
report.stats.then { [_1.stated, _1.rows, _1.steps] }   # => [7, 3, 10]

begin
  db.check(limits: Strata::Limits.new(rows: 2, steps: 100_000))
rescue Strata::LimitError => e
  e.message  # => "(text):8:1: a rule of headcount runs past the check's limit of 2 derived rows"
end
```

`report.stats.nodes` and `report.stats.constraints` give the rows and steps
each part of the program counted, so you can find the node or constraint that costs the most.

## The `strata` command

The gem installs a `strata` command that checks files and answers queries
from the shell. Save the rules and the facts of the tour as `rules.dl` and
`facts.dl`, then:

```sh
strata rules.dl --facts facts.dl --query 'person(id:, age: a), a > min' --bind min=40 --format tsv
strata rules.dl --facts facts.dl --dump follower --dump headcount
```

```text
id	a
alan	41
grace	45
follower(person: :grace).
headcount(team: :core, n: 2).
headcount(team: :docs, n: 1).
```

The usage is:

```sh
strata --help
```

```text
Usage: strata [options] RULES.dl... [--facts FACTS.dl]...
  -f, --facts FILE         a facts source (repeatable)
  -q, --query TEXT         answer a query on the model (repeatable)
  -b, --bind NAME=VALUE    bind a variable of the query before it (repeatable)
      --format FORMAT      write answers as text (the default) or tsv
  -d, --dump RELATION      write a relation's rows as facts (repeatable)
  -E, --dump-all           write every relation's rows as facts
      --rows N             the most rows the rules may derive
      --steps N            the most steps the check may take
  -v, --verbose            print check statistics to stderr; -vv in detail
  -h, --help               print this text and exit
  -V, --version            print the version and exit
```

* The exit status is 0 when the check finds nothing, 1 when it has findings
  (each is printed to standard output, one a line; no query is answered and
  nothing is dumped), and 2 for an error, for example a usage mistake, a source
  that does not parse or a limit crossed.
* `--bind NAME=VALUE` gives the `--query` before it a value: one constant
  written as in a fact (`16`, `0x1f`, `:iob`, `"text"`; mind the shell's own
  quoting). It is parsed, never evaluated.
* `--format tsv` is for programs. The default, `text`, writes each answer as
  a fact's columns, such as `(id: :alan, a: 41)`.
* `--dump` and `--dump-all` write rows as facts, as `Strata.dump` does, and
  are not given together with a query.
* `-v` writes the check's totals to standard error, and `-vv` adds a line for
  each node and constraint: the numbers of `report.stats`.
* The command reads the files it is named and nothing else: no standard
  input, configuration file or environment variable.

[docs/design.md](docs/design.md) section 10.1 specifies the command in full.

## The language at a glance

* **Declarations.** `relation name(column: type, ...) clauses.` A type is
  `integer`, `symbol`, `string`, an interval `lo..hi`, or the name of another
  relation (a domain). The clauses `lone`, `some` and `one`, each with an
  optional `per` and key, state uniqueness and coverage; a parent clause
  `in r(c1, ..., ck)` nests the relation under `r`: any k distinct columns
  c1 to ck, whose values in that order begin a row of `r`. It needs the
  first k columns of `r` to be a key `r` declares (`lone per ...` or
  `one per ...`) unless they are all of its columns. `program.relations`
  gives the declarations to Ruby.
* **Facts and blocks.** `relation(column: constant, ...).`, or a block that
  states a row and the rows under it, taking their first column from the
  head.
* **Rules.** `head if body.` Recursion is allowed, and relations are sets. A
  body holds atoms, `not` atoms, comparisons over expressions and aggregates.
* **Expressions.** Exact integers with `+ - * / mod` (division truncates);
  `band bor bxor shl shr`; `min` and `max`; the text functions `length cat
  substr index lower upper replace capital string symbol is_symbol hex
  oct`. An operation
  that fails, a division by zero for one, gives a `Failure` finding, never
  an exception, unless a false condition in the same body drops the
  binding first.
* **Aggregates.** `count`, `sum`, `min` and `max` over a braced body, and
  `join(w, ", ")`, which writes the texts of strings or symbols in order
  with a separator between them.
* **Constraints.** `forbid label if body.`
* **Stratification.** A rule may not negate or aggregate over a relation that
  is computed in a cycle with its own head; the engine evaluates the rest in
  dependency order, semi-naively, to a fixpoint.
* **Findings.** `Violation`, `Misfit`, `Dangling`, `Duplicate`, `Missing`,
  `Restated` and `Failure`.
* **Ruby interface.** Programs from files, text or Syntax nodes, and
  databases from files or text; row classes; `rows`, `fetch` and `find`; `with`, `without` and
  `replace`; `query`; `dump`; `Limits` and `stats`.

[LANGUAGE.md](LANGUAGE.md) is the specification: its rules are numbered, and
where it and the design disagree it wins. [docs/design.md](docs/design.md)
holds the design and the reasons for it.

## What Strata is not

**Not a sandbox.** Strata does not defend against hostile programs or
hostile data. Its users' rules and facts are their own reviewed files, and
someone who can commit a hostile `.dl` file could as easily commit hostile
Ruby. So:

* The row cap and the step budget are **mistake detectors**. They stop a rule
  that is wrong and name it, but they are not exact accounting and do not
  bound the time or memory a program or its data may use. Bounding resources
  against adversarial input is a non-goal: run untrusted input under
  operating-system limits.
* Structural limits (a source of at most 16 MB, expressions at most 32 levels
  deep, 256 columns to a declaration) protect Ruby itself, and nothing
  recurses in Ruby in proportion to the data.
* Text in a source is never evaluated as Ruby, and the engine reaches no file,
  process, network or environment variable its caller did not name.

Also:

* **Not compatible with other Datalogs.** The syntax is Strata's own: files
  written for awklog or another Datalog do not load unchanged.
* **No Ruby in rules.** A rule cannot call a Ruby function. A check that
  needs Ruby runs in Ruby, on the checked model.
* **No incremental maintenance.** An edited database evaluates again what
  reads the edit and shares the rest.

## Development

```text
rake check   # the Minitest suite and the ASCII-only check of source files
```

The supported floor is Ruby 3.2; run the suite on it too, for example with
`PATH=/usr/local/opt/ruby@3.2/bin:$PATH rake check`. The README's Ruby
examples are part of the suite. [CLAUDE.md](CLAUDE.md) is the working
agreement and [TODO.md](TODO.md) lists open work. Strata's first user is
[lispm-unkernel](docs/design.md#1-origin-and-first-user).

## Licence

MIT; see [LICENSE](LICENSE). Homepage: <https://github.com/stass/ruby-strata>.
