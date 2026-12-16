# The Strata language

Strata is a stratified Datalog with typed, named columns, run in the Ruby
process that uses it. This is its reference: every numbered rule (R1,
R2, ...) is precise enough to write a program's expected rows, findings
or error from it, and each has at least one case in
`test/spec/` (see "Testing" at the end). The design, the Ruby
interface and the reasons behind the language are in
[docs/design.md](docs/design.md); where this
reference names a Ruby method it is the one that document defines.
Where it says *the tables*, it means the profile tables of Strata's
first user (docs/design.md section 1), the programs the language was
designed against. A feature enters the language only when a user needs
it, with its rule here and its spec cases.

Terms used throughout:

* A *rules source* and a *facts source* are the two roles a source text
  is given (R2). A *program* is built from rules sources; a *database* is
  a program plus facts sources and rows added from Ruby.
* *Raises X* means the operation raises `Strata::X`. Each error names the
  *stage* that raises it: building the program, building the database, an
  edit, a check, or a query.
* A *finding* is a value in `db.check.findings`, never an exception
  (R47 to R53). The seven kinds are `Violation`, `Misfit`, `Dangling`,
  `Duplicate`, `Missing`, `Restated` and `Failure`.

## 1. Sources and lexical syntax

**R1. Source text.** A source is a byte string. It is read as UTF-8 and
must decode completely, contain no NUL character (U+0000) and be at most
16,777,216 bytes long; otherwise building the program (for a rules
source) or the database (for a facts source) raises `SourceError`.

**R2. Roles.** A rules source may hold every kind of statement:
declarations, facts and blocks, rules and constraints. A facts source may
hold only facts and blocks (R19, R21); any other statement in it raises
`ParseError` when the database is built. Which relations a facts source
may state is R23.

**R3. Whitespace, comments and locations.** Space, tab, carriage return
and line feed are whitespace and separate tokens. Outside a string, `#`
starts a comment that runs to the end of the line. A location is a line
and a column, both counted from 1: the line is one more than the number of
line feeds before the position, and the column one more than the number of
characters (code points, a tab counting as one) since the last line feed.
A token's location is that of its first character. A character that
starts no token (R4 to R9) raises `ParseError` located at that character.

**R4. Names and reserved words.** A name is a lower-case ASCII letter
followed by any number of lower-case ASCII letters, digits and
underscores (`[a-z][a-z0-9_]*`). Relations, columns, variables and
constraint labels are names. The words `if`, `not` and `mod` are
reserved: where a name is expected, one of them raises `ParseError`.
`relation` and `forbid` begin a declaration or a constraint only at the
start of a statement and followed by a name; anywhere else they are
ordinary names, so a column may be called `relation`. Every other word
(`one`, `lone`, `some`, `per`, `in`, `count`, `sum`, `min`, `max`, `join`,
the type and function names) is an ordinary name outside the place that gives it a
meaning. An upper-case letter outside a symbol, string or comment starts
no token (R3).

**R5. Column tokens.** A name immediately followed by a colon, with
nothing between them, is a column token (`width:`); the colon belongs to
it whatever follows, so `a::b` is the column token `a:` and the symbol
`:b`. A name and a colon separated by whitespace are two tokens, which no
rule of the grammar accepts where a column is expected.

**R6. Integer literals.** An integer literal is `0`, a decimal numeral
without a leading zero (`[1-9][0-9]*`), or `0x`, `0o` or `0b` followed by
at least one hexadecimal (either case), octal or binary digit. A decimal
numeral with a leading zero (`017`), a prefix without digits, and a
literal immediately followed by a letter, digit or underscore that is not
part of it (`0x1g`, `12a`, `0o8`) raise `ParseError`. A literal whose
value is 2^64 or more raises `ParseError`. Where the grammar asks for a
constant (a fact's value, a term of an atom, an interval bound), a `-`
immediately before a literal, with nothing between them, negates it
(`-0` is `0`); a `-` followed by whitespace there raises `ParseError`. In an expression `-` is unary
minus (R33), with the same result.

**R7. Symbols.** A symbol literal is a colon immediately followed by
the symbol's name: an ASCII letter of either case and then any number of
ASCII letters, digits and underscores (`:[A-Za-z][A-Za-z0-9_]*`), as in
`:iob`, `:hasOwnProperty` and `:Has`. Every name of R4 is a symbol name,
the reserved words included (`:if`); the colon starts the token, so the
upper-case letters a symbol name may hold change no rule about names.
Symbols differing only in case are different values, ordered by R11
(`:Has` before `:hasOwnProperty`). A symbol value is the Ruby `Symbol`
of that name; a Ruby `Symbol` whose name is not a symbol name is not a
Strata value (R56).

**R8. Strings.** A string literal is text between double quotes. Within
it, `\"`, `\\`, `\n`, `\t` and `\r` stand for a double quote, a backslash,
a line feed, a tab and a carriage return; a backslash followed by
anything else raises `ParseError`, and so do a raw line feed inside the
quotes and a literal with no closing quote. A raw control character other
than tab and carriage return (U+0001 to U+001F, U+007F) inside the
quotes raises `ParseError`; every other character stands for itself.

A *text block* is a string literal over several lines, written raw: it
has no escapes, and `\`, `"` and `#` in it stand for themselves. It opens
with `"""`, which only spaces and tabs may follow on its line. The first
line after that one to hold `"""` is its closing line: its first `"""`
closes the block, only spaces and tabs, the block's *indentation*, may
come before it, and tokens may follow it. The lines between are the
body. The line feed that ends a line, and a carriage return just before
it if there is one, are not part of the line. A body line of only
spaces and tabs stands for an empty line; every other body line must
begin with exactly the indentation, compared character by character, so
a tab never matches spaces, and stands for the rest of the line. The
value is those lines joined by line feeds: the line feeds after the
opening `"""` and before the closing line are not in it, so an empty
line before the closing line ends the value with a line feed. A `"""`
that starts a literal always opens a text block, so `"""x"` is not `""`
joined with `"x"`. Each of these raises `ParseError` located at a
character of the source (R3): text after the opening `"""` on its line,
at its first character; other text before the closing line's first
`"""`, at that `"""`, so no body holds three quotes in a row; a body
line that does not begin with the indentation, at its first character
that differs; and a control character in a body line other than tab and
carriage return, as in quotes, at that character. A text block with no
closing line raises `ParseError` at its opening `"""`.

A text block opened with `""">` instead of `"""` is *folded*. Its body
is read and checked as a text block's is; its value is the body lines,
each without the indentation and then without its leading and trailing
whitespace (R3), joined by single spaces. Only spaces and tabs may
follow `""">` on its line. A body line that is empty once trimmed raises
`ParseError` located at its line, column 1. A folded block with no body
line is `""`.

String literals, text blocks among them, separated only by whitespace
and comments are one string, their texts joined, so prose can span
lines. A string value, after indentation is removed, folded blocks are
folded and literals are joined, is at most 65,536 bytes in UTF-8; a
longer literal raises `LimitError`.

**R9. Punctuation and statements.** The other tokens are `(` `)` `{` `}`
`,` `.` `..` `=` `!=` `<` `<=` `>` `>=` `+` `-` `*` `/`; the longest
token wins, so `0..7` is `0`, `..`, `7`. A source is a sequence of
statements. A statement is a declaration (R12), a fact (R19), a block
(R21), a rule (R24) or a constraint (R47). Every statement but a block
ends with `.`; a block ends with `}`. An atom followed by `.` is a fact,
by `{` a block, by `if` a rule. Anything outside this grammar raises
`ParseError` at the first token that does not fit.

## 2. Values and order

**R10. Values.** A value is an integer, a symbol or a string; these are
the three base types. There is no null, no floating point and no
compound value. An integer n has |n| <= 2^64 - 1. A string is a
sequence of Unicode characters, at most 65,536 bytes in UTF-8, holding
no control character (U+0000 to U+001F, U+007F) other than tab, line
feed and carriage return. Values of different
base types are never equal: `1`, `"1"`, `:a` and `"a"` are four distinct
values.

**R11. Order.** Integers order numerically. Symbols order by the code
points of their names and strings by their code points, both
lexicographically, a proper prefix first. Values of different base
types meet only in a row with a misfit value (R20); there an integer is
less than a symbol, and a symbol less than a string. Rows of one relation
order lexicographically by their columns in declaration order. Every
list of rows Strata hands out (`rows`, a finding's rows, a query's
answers) is in this order.

## 3. Declarations

**R12. Declaration form.** `relation name(column: type, ...) clauses.`
declares a relation: at least one column, the column names distinct
(otherwise building the program raises `ProgramError`), then optional
clauses (R15, R63). Every relation that a fact, a block, an atom, a head or a
type names must be declared exactly once across the program's rules
sources; an undeclared one, or a second declaration, raises
`ProgramError`. A relation may not be named `integer`, `symbol` or
`string` (`ProgramError`). A declaration may stand after the statements
that use it.

**R13. Types and domains.** A column's type is `integer`, `symbol`,
`string`, an interval `lo..hi` of two integer constants (R6) with
lo <= hi, or the name of a declared relation, a *domain*. An interval
with lo > hi and a name that is no type and no relation raise
`ProgramError`. An interval's base type is integer. A domain column's
base type is the base type of the domain's first column, followed
through domains until a base type or interval is reached; first columns
that lead back round to a relation already passed raise `ProgramError`.
The values of a domain are the first-column values of all the domain's
rows, stated and derived.

A *reference* of a relation is a list of its columns, in the
reference's own order (for a parent, the clause's), and a *target*
relation: the columns' values, taken together, must be the first
values of some row of the target, its first column's value for the
first column of the reference and so on. A relation's references
are: each column typed by a domain, a reference of that one column to
its domain, in column order; then its parent clause (R63), a reference
of the columns its parent clause names, in the clause's order, to its
parent. A parent that is also the domain of
its one column is one reference with that column's.

**R14. Refused column names.** A column may not be named after a method
that every row answers to: building the program raises `ProgramError`
for a column name that is a public instance method of `Data` defined by
Ruby itself: its owner is `Data`, `Object`, `Kernel` or `BasicObject`
and its `source_location` is `nil` or names a file beginning
`<internal:` (`class`, `hash`, `with`, `to_h`, `then`, `inspect` and
others). It also refuses a name beginning with `initialize`, and the
names of the protocols Ruby's core calls on any object that answers to
them: `to_ary`, `to_a`, `to_str`, `to_hash`, `to_proc`, `to_int`,
`to_io`, `to_path`, `to_regexp`, `coerce` and `method_missing` (a row
with a `to_ary` column breaks `puts row` and `[row].flatten`). The test
for Ruby's own methods
asks the running Ruby, not a list; a method a library adds (`to_json`,
`to_yaml`, `pretty_inspect`) has the library's file as its source
location or, when written in C, a module of the library's as its owner,
and does not count, so the answer does not depend on what else the
process has required.

**R15. Clauses.** After the columns' `)` come zero or more clauses,
separated by commas. A clause is a parent clause (R63), or `lone`,
`some` or `one`, optionally followed by `per` and a key: a column name,
or a parenthesised, comma-separated list of column names. Building the
program raises `ProgramError` when a key names an unknown column or
names a column twice; when a `lone` or `one` key names every column of
the relation (such a key always holds, so a relation whose columns are
all parent columns says `some`); when `some` or `one` has a key whose
columns are not exactly the columns of one of the relation's references
(R13), in any order; and when two clauses of one declaration have the
same set of key columns, whatever their words (`lone per a, one per a`;
`lone, some`).

A `some` or `one` key *ranges over* the combinations of values of its
columns that the references admit in the key's columns. The
combinations are the first values of the rows of one target: that of
the first reference in the relation's list (R13) whose columns are
exactly the key's. Every other reference filters them by its *prefix*,
the longest run of its leading columns that lies among the key's: a
combination stays when its values in those columns, in that reference's
order, are the first values of some row of that reference's target. A
domain's prefix is its one column; a parent's is the first j columns
its clause names when those are key columns, so a key over a domain
column that is the first column a wider parent clause names ranges over
the domain's values that begin a row of the parent. A reference whose first column is not in the key
plays no part. Which reference gives the combinations does not change
the range, which prefers no target. A combination outside the range can
be held only by a row that dangles (R20) in the key's columns, so no
`Missing` (R17) asks for one. A combination in the range is not
promised a clean row: completing it may need values in columns outside
the key that no target admits, and such a row dangles there. With a
one-column parent on a domain column the key over that column ranges
over the values both targets hold, and with a parent of several columns
some of which are domain columns, over the parent's combinations whose
values those domains hold. Each reference still reports a row missing
from it on its own (R20).

**R16. `lone`.** `lone per C` allows at most one row for each combination
of values of the columns C. For each such combination held by two or
more rows there is one `Duplicate` finding whose `relation` is the
relation's name, whose `key` maps the key columns, in the clause's
order, to the combination, and whose `rows` are all rows with it. `lone`
without `per` allows at most one row in the relation; more give one
`Duplicate` with the key `{}` and all the rows.

**R17. `some`.** `some per C` requires, for each combination in the
range R15 gives C, at least one row holding the combination in the
columns C. For each combination without such a row there is one
`Missing` finding whose `relation` is the relation's name and whose
`key` maps the key's columns, in the clause's order, to the
combination's values. For a key no other reference filters, the range
is that target's first values: for a domain column c and no parent
clause whose first column is c, the range is every value of the domain, and the
`Missing` findings are `{c: value}` for each of those values that no
row's c holds. `some` without `per` requires at least one row; an empty
relation gives one `Missing` with the key `{}`.

**R18. `one`.** `one per C` is `lone per C` and `some per C` together,
over the same key and so the same range, and `one` without `per` is
`lone` and `some` together: either kind of finding, or both for
different values, can follow from it.

## 4. Facts

**R19. Facts.** A fact is an atom that gives every column of its relation
exactly once, each a constant (R6 to R8), in any order, followed by `.`:
`register(id: :mouse_y, width: 16).` It states that row. A missing
column, an unknown column or a column given twice raises `ProgramError`;
a variable, the `column:` shorthand of R25 or an expression in a fact
raises `ParseError`. Stated rows and derived rows (R26) together are the
relation's rows; a relation is a set of rows.

**R20. Fit.** Each row, stated or derived, is checked against its
relation's column types. A value whose base type is not the column's
base type, or an integer outside the column's interval, gives a `Misfit`
finding (`row`, `column`). A row whose values in a reference's columns
(R13) are not, in order, the first values of some row of the target,
stated or derived, gives a `Dangling` finding with `row`, `columns`, the
reference's columns in order, and `target`, the target's name: for a
domain column, a value of the right base type that is not among the
domain's values. A reference with a `Misfit` in one of its columns gives
no `Dangling`, and each reference reports on its own, so one row may
dangle from several, such as from its column's domain and from its parent at once. The finding's row is the row as stated or derived. A
value whose base type is not its column's binds no variable: an atom
that would bind a variable to it does not match that row, so a rule
never computes with a value of the wrong type.

**R21. Blocks.** A fact followed by `{` instead of `.` is a block head:
it states its row, and the statements up to the matching `}` are its
inner facts, each a fact or itself a block head. An inner fact takes
some columns from the row of the head immediately enclosing it and
gives every other column (R19). When the head's relation is the parent
(R63) of the inner fact's relation, the inner fact takes the columns
its parent clause names, c1 to ck, ci taking the head's i-th value.
Under any other head it takes its first column, which takes the head's
first value. An inner fact that gives a column it takes raises
`ProgramError`, located at the inner fact, whose message names that
column (the first in column order when it gives several); any
statement other than a fact or a block inside the braces raises
`ParseError`. A block may be empty. The values taken are checked
against the inner relation's columns like any other value (R20).
Blocks nest at most 32 deep (R59).

**R22. Restated rows.** A row stated more than once is a finding at
every statement after the first: a `Restated` finding whose `row` is the
row and whose `first` is the location of its first statement. Statements
count in order: the program's rules sources in the order given, then the
database's facts sources in the order given, each in text order, then
rows added by edits (R55), edit by edit in the order the edits were
made. Inner facts of a block
count like any other. A row a rule derives is never a statement, so
deriving a stated row is not a restatement.

**R23. What a facts source may state.** A facts source, like a rules
source, may state rows of any relation, including one a rules source
states and one a rule derives. Such a row is a statement like any other
(R22): one a rules source also states is restated, and one a rule
derives is stated as well as derived.

## 5. Rules

**R24. Rule form.** `head if body.` derives rows. The head is an atom
that gives every column of its relation exactly once, each an expression
(R33); the `column:` shorthand (R25) is allowed there. A missing,
unknown or repeated head column raises `ProgramError`. The body is one or
more literals separated by commas; a literal is a positive atom (R25), a
negated atom (R31), a comparison (R32) or an aggregate (R41).

**R25. Body atoms.** A body atom is `relation(column: term, ...)`. Each
term is a constant (R6 to R8, a negative integer included) or a
variable; `column:` alone, followed by `,` or `)`, is short for
`column: column`, the variable named like the column. A body literal
that begins with a name and `(` is an atom when the next token is a
column token or `)`, and otherwise begins an expression (R33), so
`index(s, "x") = 0` is a comparison and `r()` an atom. Columns left out
match any value, and `r()` matches if the relation has any row. A
variable used in two places must have the same value in both, which is
how atoms join. An unknown relation or column, or a column given twice,
raises `ProgramError`; an expression as a term raises `ParseError`.

**R26. Meaning of rules.** A relation's rows are its stated rows plus
the least set of rows such that, for every rule with that head and every
binding of the rule's variables that satisfies its body (R40), the
head's row, evaluated under the binding, is a row. Rules may be
recursive. Relations are sets: a row derived several ways, or both
stated and derived, is one row.

**R27. Variables used once.** In a rule, every variable must occur at
least twice in its scope; a variable that occurs once raises
`ProgramError`, since the usual cause is a misspelt join variable. The
scope of a variable local to an aggregate (R42) is that aggregate's
braces together with the `x` of its `sum(x)`, `min(x)` or `max(x)` and
the `w` of its `join(w, sep)` (R65); the scope of every other variable is the whole rule, head included. In a
constraint (R47) and in a query (R58) a variable may occur once.

**R28. Safety.** Every variable must be bound. Outside aggregate braces a
variable is bound by a positive atom, by an assignment (R29) or, in a
query, by a keyword (R58). Inside aggregate braces it is bound by a
positive atom inside the same braces or is a shared variable (R42). A
variable that is not bound, for example one that occurs only in negated
atoms, comparisons or the head, raises `ProgramError`.

**R29. Assignment.** A *candidate* for a variable v is a comparison
`v = e` outside aggregate braces whose left side is v alone, or an
aggregate `v = ...` (R41).

* When a positive atom outside braces or a query keyword (R58) binds v,
  every candidate for v is a comparison.
* Otherwise v is bound by its candidates: by its only candidate if it
  has one; by the aggregate, the others being comparisons, if it has
  several of which exactly one is an aggregate. Any other number or mix
  of candidates raises `ProgramError`.

An assignment may read variables that other
assignments bind; a cycle of assignments raises `ProgramError`. Nothing
inside aggregate braces is an assignment: `=` there is a comparison.
`e = v` with the variable on the right is always a comparison.

**R30. Typing.** Every variable has exactly one base type, taken from the
columns it fills, the expression assigned to it, the aggregate that
binds it, or the keyword value bound to it. Two base types on one
variable raise `ProgramError`, and so do: a constant in an atom whose
base type is not the column's; a head expression whose base type is not
its column's; a comparison between two base types; an operator or
function argument of the wrong base type (R33 to R38). A variable bound
by a `join` is a string (R65).

A constant *stands for* a column when it is the term of that column in
a positive or negated atom, inside aggregate braces or outside, or the
expression of that column in a head; and when it is compared by `=` or
`!=`, on either side, with a variable that fills that column in a
positive atom of the same body, inside aggregate braces or outside
(R42). A variable written in parentheses counts as the variable. An
assignment (R29) is such a comparison: with `r`'s column `w` declared
`1..8`, `h(n:) if w = 99, n = count { r(w:) }.` raises `ProgramError`.
A *constant* here is an integer literal under any number of parentheses
and `-` signs (R6), or a symbol or string literal under any number of
parentheses, so `(99)`, `-1`, `-(1)` and `-(-9)` are constants; any
other expression stands for no column. A constant that reaches a column
only through a variable that `=` binds and that fills no column of a
positive atom (`h(k:) if k = :zz, not r(k:).`) stands for no column,
and neither does the separator of a `join` (R65). A
constant that stands for a column and lies outside the
interval the column's type leads to (R13, through domains) raises
`ProgramError`, in rules, constraints and queries alike. Comparisons by
`<`, `<=`, `>` and `>=` order values and may name a bound that is no
value of a column. A fact's value outside its column's interval, and a
head value a rule computes outside it, are findings (R20).

**R31. Negation.** `not atom` holds for a binding when no row of the
relation has, in every column the atom names, the value the atom's term
has under the binding; columns left out match any value. Every variable
of a negated atom must be bound elsewhere (R28).

**R32. Comparisons.** A comparison is two expressions joined by exactly
one of `=`, `!=`, `<`, `<=`, `>`, `>=`, comparing values by R11 (equal
values are equal in the same base type only, R10). A second operator
(`a < b < c`) raises `ParseError`.

## 6. Expressions

**R33. Expression grammar.** A primary expression is a constant, a
variable, a function call `name(argument, ...)` or a parenthesised
expression. Unary `-` applies to a primary or to another unary `-`. `*`,
`/` and `mod` bind tighter than binary `+` and `-`; each level groups to
the left, so `a - b - c` is `(a - b) - c` and `2 + 3 * 4` is `14`. The
operators take and give integers. An expression's depth is 1 for a
constant or variable and one more than its deepest operand for an
operator, call or parenthesised expression, so `((1))` has depth 3.
In an expression `-1` is unary minus applied to `1`, of depth 2. A
depth above 32 raises `LimitError` (R59), so no nesting of any kind can
exhaust the parser's stack.

**R34. Integer arithmetic.** `+`, `-` and `*` are exact. `/` divides and
truncates toward zero: `7 / 2` is `3`, `-7 / 2` is `-3`. `a mod b` is
`a - b * (a / b)`, so its sign is the sign of a: `7 mod -2` is `1`,
`-7 mod 2` is `-1`. Division or `mod` by zero, and any result whose
magnitude is 2^64 or more, fail (R39). Unary minus never fails.

**R35. Bit functions.** `band(a, b)`, `bor(a, b)` and `bxor(a, b)` are
the bitwise and, or and exclusive or. `shl(a, n)` is a * 2^n and
`shr(a, n)` is a / 2^n rounded down. A negative operand fails (R39),
checked first. Apart from that, `band`, `bor` and `bxor` never fail,
since two operands below 2^64 give a result below 2^64. For the shifts,
`shl(a, n)` with a > 0 and n >= 64 fails without shifting, as does any
other `shl` result of 2^64 or more; `shl(0, n)` is `0`; and `shr(a, n)`
with n >= 64 is `0`. So no shift count makes a shift slow.

**R36. `min` and `max`.** `min(a, b)` and `max(a, b)` are the lesser and
the greater of two values of one base type, by R11. They never fail. A
`min` or `max` with one argument followed by `{` is an aggregate (R41),
not this function.

**R37. Text functions.** Positions count characters (code points), the
first being 1. The *occurrences* of a non-empty t in s are found from
the left, each search starting where the last occurrence ends, so they
never overlap. The *pieces* of s by t are the texts before the first
occurrence, between each two and after the last; a piece may be empty.
An empty t has no occurrences here, so s is its own one piece; `index`
alone gives 1 for an empty t (decision 1).

* `length(s)` is the number of characters of s.
* `cat(s1, s2, ...)` takes one or more strings and is their
  concatenation; a result over 65,536 bytes fails (R39).
* `substr(s, p, n)` is the string of the characters of s at the positions
  from p to p + n - 1 that exist: `substr("hello", 4, 10)` is `"lo"`,
  `substr("hello", 0, 2)` is `"h"`, and a range holding no position of s
  (n <= 0 included) is `""`. It never fails.
* `index(s, t)` is the position of the first occurrence of t in s, `0`
  if there is none and `1` if t is empty.
* `lower(s)` and `upper(s)` map the ASCII letters A to Z and a to z to
  lower or upper case and leave every other character as it is.
* `replace(s, t, u)` is the pieces of s by t with u between each two:
  every occurrence of t replaced by u, the result not searched again.
  `replace("aaa", "aa", "b")` is `"ba"`, `replace("a_b", "_", "__")` is
  `"a__b"` and `replace(" a  b ", " ", "_")` is `"_a__b_"`. u is text,
  not a template: `replace("x_y", "_", "\\0")` is the four characters
  `x\0y`. An empty t fails (R39), since an empty pattern is a mistake
  with no one meaning. A result over 65,536 bytes fails (R39), as for
  `cat`; its size is known from the number of occurrences before any is
  replaced, so no call builds a long string to refuse it.
* `capital(s, sep)` is the pieces of s by sep, the first character of
  each non-empty piece mapped as `upper` maps it, with sep between each
  two. `capital("line_width", "_")` is `"Line_Width"`,
  `capital("a__b", "_")` is `"A__B"`, `capital("abab", "ab")` is
  `"abab"` (its three pieces are empty), and `capital("line_width", "")`
  is `"Line_width"`: an empty sep makes s one piece, so only its first
  character is mapped. It never fails and never changes length.
  `capital` alters no occurrence of sep, so for a non-empty sep holding
  no upper-case ASCII letter, as `_`, `-` and a space are,
  `replace(capital(s, sep), sep, u)` replaces exactly the occurrences
  `capital` found; with an upper-case letter in sep a mapped character
  can complete a new one: `capital("aAA", "AA")` is `"AAA"`, and
  `replace("AAA", "AA", "_")` is `"_A"`.
* `string(v)` is the text of a value of any base type: for an integer
  its decimal numeral, with `-` before a negative one (`string(-12)` is
  `"-12"`); for a symbol its name, without the colon (`string(:iob)` is
  `"iob"`); for a string the string itself. The base a column prints in
  (R61) plays no part, since a value in an expression has no column. A
  result over 65,536 bytes, which only a symbol with a name that long
  gives, fails (R39), as for `cat`.
* `symbol(s)` is the symbol whose name (R7) is s, the inverse of
  `string` on symbols: `symbol("hasOwnProperty")` is `:hasOwnProperty`,
  and `symbol(string(x))` is x for every symbol x whose name is at most
  65,536 bytes (for a longer one `string` fails). It fails (R39) when s
  is not a symbol name, such as `""`, `"1a"` or `"a b"`.
* `is_symbol(s)` is `1` when s is a symbol name, so that `symbol(s)`
  succeeds, and `0` otherwise; it never fails. A test is an integer
  compared in a literal, as `index(s, t) = 0` is, so `is_symbol(s) = 1`
  guards a `symbol(s)` in the same body wherever the two are written
  (R40).
* `hex(v, w)` and `oct(v, w)` are the digits of v in base 16 or 8, the
  hexadecimal digits a to f in lower case, with no prefix and with zeros
  on the left to make at least w digits. Zero has the one digit `0`, and
  a w at or below the number of digits adds none: `hex(255, 4)` is
  `"00ff"`, `hex(255, 1)` is `"ff"`, `oct(8, 0)` is `"10"` and
  `hex(0, 0)` is `"0"`. A negative v or w fails (R39), and so does a w
  above 65,536, whose result would be over 65,536 bytes; both are
  checked before any digit is written, so no width makes a call slow.

**R38. The function catalogue.** The functions are exactly these; a call
of any other name, or with another number of arguments, raises
`ProgramError`, and so does an argument of another base type.

| Function | Arguments | Result | Can fail |
|---|---|---|---|
| `band`, `bor`, `bxor`, `shl`, `shr` | 2 integers | integer | yes |
| `min`, `max` | 2 values of one base type | that type | no |
| `length` | string | integer | no |
| `cat` | 1 or more strings | string | yes |
| `substr` | string, integer, integer | string | no |
| `index` | 2 strings | integer | no |
| `lower`, `upper` | string | string | no |
| `replace` | 3 strings | string | yes |
| `capital` | 2 strings | string | no |
| `string` | integer, symbol or string | string | yes |
| `symbol` | string | symbol | yes |
| `is_symbol` | string | integer | no |
| `hex`, `oct` | 2 integers | string | yes |

## 7. Failures

**R39. Failing operations.** An operation fails when: `/` or `mod` has a
zero divisor; `+`, `-`, `*`, `shl` or a `sum` aggregate (R43) gives a
result of magnitude 2^64 or more; `band`, `bor`, `bxor`, `shl`, `shr`,
`hex` or `oct` has a negative operand; `shl` has a left operand above 0
and a count of 64 or more; `cat`, `string` or `replace` gives a string
over 65,536 bytes; `replace` has an empty t; `hex` or `oct` has a width
above 65,536; `symbol` has an operand that is not a symbol name (R7); a
`join` aggregate (R65) gives a string over 65,536 bytes. A
`Failure` finding names the `operation` (`:+`, `:-`, `:*`, `:/`, `:mod`,
the function's name as a symbol, `:sum` or `:join`) and its `operands`:
the operand values in order, or for `sum` a one-element list holding the
exact total, and for `join` one holding the number of bytes the result
would have.

**R40. When a failure counts.** A body is evaluated for each combination
of rows matching its positive atoms outside braces.

Under that binding
every assigned variable gets a value or is *failed* (its expression
fails or reads a failed variable), and every other literal is true,
false or failed (an expression in it fails, or it reads a failed
variable). If any literal is false, the binding is dropped, whatever
else failed. Otherwise, if anything failed, the binding fails;
otherwise it satisfies the body, and a rule then evaluates its head
expressions, any of whose failure fails the binding. So a guard such as
`d != 0` protects `n / d` wherever the two are written.

A failing binding
ends its rule's node (R49) or its constraint with exactly one `Failure`
finding; when several bindings fail, which one is reported is not
specified. A node or constraint that fails gives no other findings
(R22's `Restated` aside) and no rows to its readers (R50).

For a recursive node, a binding counts if it fails over the rows the node holds
when no further row can be derived.

## 8. Aggregates

**R41. Aggregate form.** An aggregate is a literal `v = count { body }`,
`v = sum(x) { body }`, `v = min(x) { body }`, `v = max(x) { body }` or
`v = join(w, sep) { body }` (R65), with a single variable v on the left
of `=`. An aggregate anywhere else (inside an expression, on the right of
a comparison, in a head, inside another aggregate's braces) raises
`ParseError`. No function is named `join` (R38), so after `v = join(`
the parser reads a `join`: a variable, a comma, a string literal, `)`
and `{`; anything else there raises `ParseError` at the first token that
does not fit. The braces hold one or
more literals, each a positive atom, a negated atom or a comparison, in
any mix (none of them need be an atom). v stands outside the braces: if
the name v also occurs inside them, that occurrence is shared (R42). If
v is bound otherwise (by a positive atom or a keyword, R29), the
aggregate tests that v equals its result instead of binding v.

**R42. Shared and local variables.** A variable inside the braces that
also occurs outside every aggregate's braces (in the head, in a literal
that is not an aggregate, or as the result variable v of any aggregate)
is shared: it must be bound outside the braces by something other than
this aggregate, and the fold is computed once for each value it has
there. Every other variable inside the braces is local: it is bound
inside (R28) and does not bind anything outside, and a name local to
two aggregates is two unrelated variables. The x of `sum(x)`,
`min(x)` and `max(x)` and the w of `join(w, sep)` must be local and bound by a positive atom inside
the braces; otherwise `ProgramError`.

**R43. Folds.** The fold runs over the braces' solutions: each
combination of rows matching the inner positive atoms that satisfies the
inner literals, under the outer binding (R40 applies inside, and a
failing inner binding fails the aggregate). It counts solutions, not
distinct values: two solutions with equal x both count and both add.
`count` is the number of solutions, `0` for none. `sum(x)` is the total
of x over the solutions, `0` for none, and fails when the exact total
has magnitude 2^64 or more. `min(x)` and `max(x)` are the least and
greatest x by R11; over no solutions the aggregate literal is false and
the outer binding is dropped. `join(w, sep)` is the texts of w in R11
order with sep between them, `""` for none (R65). `count` and `sum` give
integers (`sum` needs an integer x); `min` and `max` give x's base type;
`join` gives a string and needs a string or symbol w, so an integer w
raises `ProgramError`.

## 9. Stratification and evaluation order

**R44. The dependency graph.** A relation depends on every relation in
the body of a rule with that head (in positive atoms, negated atoms and
aggregate braces alike) and on the target of each of its references
(R13), such as the domain typing one of its columns and its parent
(R63). Relations that depend on each other, directly or through others,
form one *node*; a relation that depends on nothing in a cycle
is a node of its own. A constraint depends on the relations of its body.

**R45. Stratification.** A node must be complete before anything negates
it or folds over it: a rule whose head is in a node and that names a
relation of the same node in a negated atom or inside aggregate braces
raises `ProgramError`.

**R46. What order changes.** The rows of every relation, the set of
findings taken without their order, and the class of error a program
raises (a check's `LimitError` aside) do not depend on the order of its
statements, of the literals of a body, of the columns written in an atom
or a fact, or of the clauses of a declaration. The text order fixes
only: locations (R51); the statement order of R22; the order of a
violation's `bindings` and the choice and order of its `rows` (R48); the
key order of a `Duplicate` (R16); the order of the findings list (R52);
which failing binding a `Failure` reports (R40); the base a violation's
binding prints in (R61); the order of a query answer's members (R58);
and whether a check crosses a limit of R60 and which rule or constraint
its `LimitError` names. These depend on the order deterministically: the
same program and data give the same outcome on every run.

When building meets several errors, the one raised is of the first
stage that has one: reading the sources (`SourceError`, R1); parsing
them completely, a `ParseError` winning over the `LimitError` of R8 and
R59; then everything else (`ProgramError`). A query checks its keyword
values (`ValueError`) before it is parsed. An edit checks its rows'
values (`ValueError`) before anything else (`RowError`). Which of
several errors of one class is raised, and so its location, is not
specified.

## 10. Constraints

**R47. Constraint form.** `forbid label if body.` states that the body
never holds. The label is a name, which the constraint's `Violation`
findings carry. Any number of constraints, in one rules source or
several, may carry one label; each is a constraint of its own,
evaluated, skipped and reported on its own, and their findings are told
apart by their locations (R51). A label that is also a relation's name raises
`ProgramError`. The body is a rule body (R24 to R43); its variables
may occur once (R27) but must be bound (R28).

**R48. Violations.** A constraint's variables are those of its body
outside aggregate braces, in order of first appearance. For each
distinct combination of their values over the satisfying bindings
(R40) there is one `Violation` finding: `label`, `bindings` (a hash from
each variable, in that order, to its value; `{}` when there are none)
and `rows`, one row for each positive atom outside braces, in text
order, taken from the least combination of matched rows that gives those
values, combinations comparing atom by atom in text order and rows by
R11. A body without positive atoms outside braces has `rows` `[]`.

## 11. Checking and findings

**R49. Evaluation.** `db.check` evaluates the nodes so that each runs
after every node it depends on. A node that is not skipped (R50) runs its
rules to a fixpoint. If it fails (R40) it gives its `Failure`. Otherwise
each of its relations is checked against its declaration: fit (R20) and
clauses (R16 to R18). Each constraint not skipped is then evaluated.
`Restated` findings (R22) belong to the statements and are always
reported. `check` raises only `LimitError` (R60); everything the data
causes is a finding.

**R50. Skipping.** A node is unclean when it failed or one of its
relations has a finding (`Restated` included). A node that depends on an
unclean or skipped node is skipped: its rules do not run, its relations
are not checked, it reports no findings but `Restated`, and it counts as
unclean for what depends on it; so a relation whose domain or parent
lies in another node that is unclean is skipped (R44). The relations of
one node are not skipped for each other: a relation in the node of its
domain or parent is checked in full beside it, whatever that one's
findings. A constraint that depends on an unclean or skipped node is
skipped. `Report#skipped` lists the names of the skipped relations and
constraint labels as symbols, each once, ordered by R11: a label is
listed when at least one constraint carrying it is skipped. An unclean
node that did not fail is itself evaluated and checked in full; a
failed one reports only its `Failure` (R40).

**R51. Locations.** A finding's location is: for `Misfit` and `Dangling`
of a stated row, its first statement; of a row only derived, the head of
the first rule in statement order (R22) that derives it; for `Duplicate`
and `Missing`, the `relation` keyword of the declaration; for
`Restated`, the repeated statement; for `Violation`, the `forbid`
keyword; for `Failure`, the head of the failing rule or the `forbid`
keyword. A statement's location is its relation name for a fact, an
inner fact and a rule head, the keyword for a declaration and a
constraint. A row an edit adds as a Ruby object is located at the file
and line of the Ruby call that added it, column 0; a row an edit reads
from text is located at its fact, as a facts source's is (R64). A
`RowError` for a fact of an edit from text carries that fact's
location; every other `RowError` carries none. A source given as text,
not as a file, and a text of an edit, has the file name `(text)` or the
`name:` given with it (a String
for every text given, or a list of Strings, one for each text; any other
`name:`, or a list of another length, raises `ValueError`; `name:` names
texts only, never files; a query is always `(query)`). A `text:` that is
not a String or a list of Strings raises `ValueError`, whose `value` is
the first value that is not a String, before any source is read, files
included; so does a query text that is not a String (R58). Statements
given as Syntax nodes (`statements:`) are located in the text they print to, one source named
`(statements)` after every other. A `ParseError` carries the location of
the first token that does not fit, a `ProgramError` that of the
statement at fault. `Error#file`, `Location#file` and `#sources` give a
name as it was given, bytes unchanged; only messages and `to_s` are
printable (R53).

**R52. Finding order.** `findings` is sorted by location (source in the
statement order of R22, then line, then column; rows added by edits come
after every source, edit by edit in the order made, and the rows one
edit adds as Ruby objects share its location; each text of an edit from
text (R64) orders as a source of its own, after every source and every
earlier edit and in the order given, its rows by line and column as a
source's are), then by kind in the order
`Violation`, `Misfit`, `Dangling`, `Duplicate`, `Missing`, `Restated`,
`Failure`, then: violations by their bindings' values in variable order;
`Misfit` by row (R11), then by the column's position in the
declaration; `Dangling` by row, then by the position of the reference's
first column in the declaration, then by the reference's number of
columns, a column's domain before a one-column parent on that column;
`Duplicate` and `Missing` by the clause's position in
the declaration, then by the key's values in key order. Rows of
different relations share a location only when one edit adds them;
their `Misfit` and `Dangling` findings order first by relation name,
then as above, so rows of different relations are never compared.

**R53. Printable reports.** A finding's `to_s` and an error's message are
one line `file:line:column: message` of printable ASCII (bytes 0x20 to
0x7E). Every other byte of a value quoted in it is written `\xHH` with two
upper-case hexadecimal digits (`\x1B`), so a
string in a table cannot drive a terminal.

**R54. Models.** `db.check!` returns the model, which holds every
relation's rows, stated and derived, when the check has no findings, and
raises `Rejected`, carrying the findings, when it has any.

## 12. Edits

**R55. Edit semantics.** `db.with(row, ...)` is a database that also
states the given rows, `db.without(row, ...)` one that states none of
them (every statement of each is removed), and `db.replace(old, new)` is
`db.without(old).with(new)`. Each returns a new database and leaves `db`
as it was; its check equals that of a database stating the same rows
from the start, apart from the locations of the edited rows. An edit that changes nothing raises `RowError`: `with` of
a row already stated or given twice in the call, `without` of a row not
stated or given twice in the call, `with` or `without` given no row,
and `replace` with `old` equal to `new`. `with` takes rows or facts text
(R64).

**R56. Values from Ruby.** A row built in Ruby must hold, in every
column, a Strata value: an `Integer` with magnitude below 2^64, a
`Symbol` in the UTF-8 or US-ASCII encoding whose name is a symbol name
of R7 (`:hasOwnProperty` and `:if` are values; `:_a`, `:"1a"`,
`:"a-b"` and a symbol in UTF-16LE are not), or a `String` in the UTF-8
or US-ASCII encoding whose bytes are valid in it and whose text is a
string value of R10.
The row keeps a frozen copy of a string, so a caller changing its own
string later changes no row. Any other value (`nil`, a `Float`, an
`Integer` out of range, a binary `String`), a missing column or an
unknown column raises `ValueError`. A value of the wrong base type for its column, or outside
its interval, is accepted and becomes a finding (R20).

**R57. What an edit may change.** `with` takes rows of any relation, as
a facts source may state them (R23). `without` and `replace` remove only
a row that no rules source states; removing a row a rules source states
raises `RowError`, so every database of a program states its rules
sources' facts. A row a facts source or an edit states can be removed
when no rules source also states it, whatever its relation.

## 13. Queries

**R58. Queries.** `model.query(text, **bindings)` takes a body (R24) as
text, parses and checks it like a constraint body (variables may occur
once, R27) and returns its answers. The text is a source of its own
named `(query)` (R1, R51), holding the body and nothing after it; the
call takes no `name:`, because a keyword binds the variable of its
name and a query variable may be called `name`. A
keyword binds the variable of its name to the given Ruby value, which
must be a Strata value (`ValueError` otherwise) of the variable's base
type (`ProgramError` otherwise); a keyword that names no variable of the
query raises `ProgramError`. A keyword counts as an occurrence outside
every aggregate's braces, as a rule's head does, so a variable it names
inside braces is shared (R42). The answers are the
distinct combinations of values of the query's other variables outside
aggregate braces, as `Data` whose members are those variables in order
of first appearance, ordered by their values in that order (R11); a
query without such variables has one answer, without members, when it
holds and none otherwise. A member is refused as R14 refuses a column
name: a query with an answer variable named so raises `ProgramError`. A
query whose expressions fail raises nothing: it has no answer for a
failing binding. A query's `ProgramError` is located at its first
literal.

## 14. Limits

**R59. Parsing limits.** A body, and the inside of an aggregate's braces,
holds at most 256 literals, a declaration at most 256 columns, and an
expression has depth at most 32
(R33); more raises `LimitError` while the program, the database, an
edit or the query is built. A block head with 32 blocks around it
raises `LimitError`, located at its relation name, while the source
holding it is read, whether it is a rules source, a facts source or the
text of an edit (R64). The source size limit is R1 and the string size
limit R8. These are structural limits that keep Ruby itself working: a
row class is `Data.define` over its relation's columns, and the engine
compiles bodies and expressions with Ruby recursion no deeper than they
nest. Blocks are read, printed and expanded with no Ruby recursion; the
block limit bounds the syntax trees Strata builds and returns, whose
`==`, `hash` and `inspect` are Ruby's own and recursive. Like the other
limits it is structural, not derived from the program: a parent chain
may be longer than 32, its deeper levels written as separate blocks or
flat, and the first-column rule of R21 lets blocks nest outside the
parent forest.

**R60. Evaluation limits.** `db.check(limits:)` takes `rows:` and
`steps:`, by default 2,097,152 and 100,000,000. These defaults are
provisional until the first user's experiment E1 (docs/design.md
section 1) measures its tables, and stay as they are if it cannot. The
limits are runaway guards: they stop a mistaken program, such as a rule
making a cross product or a recursion that keeps growing, and name what
ran away. They do not bound the time or memory a program or its data
may take; Strata does not defend against adversarial programs or data,
which run under operating-system limits (docs/design.md section 8).

* Each row a rule derives that its relation does not hold yet counts
  one toward `rows:`. Stated rows and findings do not count.
* A step is one candidate row an atom examines. Only the columns an atom
  binds to constants or to variables already bound narrow its
  candidates; comparisons and negations test each candidate. So a body
  counts at least one step for each combination of rows of its positive
  atoms outside braces that agree on their shared variables and
  constants, whether or not its other literals hold. The atoms inside an
  aggregate's braces count their candidates at least once for each
  distinct combination of the shared variables' values (R43). Nothing
  else counts a step.

A check whose count crosses either limit raises `LimitError` and returns
no report. A query (R58) counts its steps the same way, from zero for
each query, against the limits of the check that made its model, and
derives no rows; one whose count crosses the step limit raises
`LimitError` and returns no answers, located at the query's first
literal, its message naming the query. When the rows limit is crossed, the error is located (R51)
at the rule that derived the row that crossed it; when the step limit
is crossed, at the rule or constraint whose atom examined the candidate
that crossed it. The message names that rule's relation or that
constraint's label. Whether a check crosses a limit, and which rule or
constraint it names, may depend on the order of statements and literals
(R46), since the order of a join and of a node's rules do; a test relies
only on the counts above as lower bounds. A check that reuses the results of an earlier
check (docs/design.md section 6.2) counts what the reused work counted
when it ran, so it crosses a limit, at the same rule or constraint,
exactly when a check of a fresh database stating the same rows in the
same order does.

## 15. Printing

**R61. Printing rows.** `Strata.dump(rows)` writes each row as a fact on
a line of its own: `name(column: value, ...).` with the columns in
declaration order, `, ` between them, and a line feed after each. Rows
are grouped by relation, the relations ordered by name (R11) and each
relation's rows ordered by R11. A symbol is written as a colon and its
name, in the case it has (`:hasOwnProperty`). A
string is written in double quotes with `"`, `\`, line feed, tab and
carriage return escaped as in R8 and every other character as itself.
An integer is written in the base in which the upper bound of its
column's interval is written (`0x` with lower-case digits, `0o`, `0b`
or decimal), following a domain column to the interval of its base
column; a negative value is `-` before the prefix. An integer column
without an interval writes decimal. Parsing the text gives the rows
back whenever it is within the source size limit of R1 (a dump that
is not stays readable only split between sources, and one row's text
cannot be split); anything but a row raises `ValueError`. A finding's `to_s` quotes
values the same way, then applies R53;
a violation's binding is written in the base of the first column the
variable fills in the constraint's text, and in decimal if it fills
none.

## 16. Known values

**R62. Constants of a closed domain.** A domain is *closed* when a rules
source states at least one row of it (R19, R21) and no rule derives it;
its *known values* are the first-column values of the rows the rules
sources state. A domain that only facts sources state, and one a rule
derives, is open. In a rule or a constraint, a constant that stands for
a column (R30) whose type is a closed domain, and that is not one of the
domain's known values, raises `ProgramError` when the program is built,
located at the statement, its message naming the constant and the
domain. The domain is the column's own type: a column typed by an open
domain is not checked, whatever domain that domain's first column is
typed by. A row a facts source or an edit states (R23, R57) adds no
known value, since the program is built from its rules sources alone. A
query (R58) is exempt, and may name a value a database added.

## 17. Parents

**R63. Parent clauses.** A clause `in r(c1, ..., ck)`, k >= 1, makes
`r` the relation's *parent*: a reference (R13) of the columns c1 to ck,
in the clause's order, to `r`, so a row's values in c1 to ck, in that
order, must be the first k values of some row of `r`, stated or derived
(R20). c1 to ck are any k distinct columns of the declaration.

```
relation field(record: symbol, column: symbol).
relation field_type(record: symbol, column: symbol, enum: symbol)
    one per (record, column), in field(record, column).
relation unit(name: symbol).
relation port(name: symbol, unit: unit, width: 1..64)
    lone per name, in unit(unit).
```

The clause's order alone matches child columns to parent columns: ci
meets the i-th column of `r`, whatever its place in the declaration;
the declaration's order plays no part in the match. `port` above
stays a domain of its names, and its second column refers to `unit`'s
first.

Building the program raises `ProgramError` when: a declaration has two
parent clauses; `r` is not a declared relation; some ci is not a column
of the declaration; the clause names a column twice; k exceeds the number
of columns of `r`; the base type of some ci is not the base type of the
i-th column of `r`; the first k columns of `r` are no declared key of
`r`; or the parents lead back round to a relation already passed, a
relation that is its own parent included. A one-column parent may stand
beside a domain type on the same column: the type gives the column's
base type and the values the domain allows, the parent the values the
relation nests under and its place in the nesting. Neither set need lie
in the other; a row's value must be in both (R20), and a key over the
column ranges over the values both hold (R15). The parents form a
forest, so a reader can walk the nesting from any relation up to a
relation without a parent.

The first k columns of `r` are a declared key of `r` when `r` has
exactly k columns, or declares a `lone` or `one` clause whose key is
exactly its first k columns, in any order. Anything else is refused: no
clause, a `some` clause, a key over fewer or more columns, and a `lone`
without `per`; a key over fewer of them makes them unique too, but is
more likely a mistaken parent clause than a design. A reader nests each
child row under the parent row its values in c1 to ck name, and a reference
alone says only that such a row exists; with the key, a child row of a
model nests under exactly one parent row: at least one, since a model
has no `Dangling`, and at most one, since it has no `Duplicate` (R16).
The key is declared, not proven: data that breaks it is a `Duplicate`
of the parent. The rule concerns parents only; a domain needs no key
over its first column. The error is located at the declaration holding
the parent clause; its message gives the reason first, before any
name, then the clause the parent needs (`one` in place of a `some` it
has over those columns, else `lone`), the parent's name and the parent
clause:

```
(text):3:1: a parent needs a lone or one clause over its first 2 columns, so that a row nests under one of its rows: lone per (record, column): parent field: in field(record, column)
```

## 18. Edits from text

**R64. Edits from text.** `db.with(text: t, name: n)` is a database
that also states the rows the facts text t states, read as a facts
source is read (R2, R19, R21, R23). Each row is located at its fact, at
`n:line:column` (R51); n names the text as `name:` names a text given
to a database, and is `(text)` when not given. `text:` is one String
or a list of Strings and `name:` one String or a list as long, as for a
database (R51); the texts are read in the order given. It is an edit
like any other (R55, R57): the receiver is unchanged, the rows count as
statements after every source and every earlier edit (R22), and an
edit that changes nothing raises `RowError`, which here is a text that
states no row, a fact stating a row the database already states, and a
row the texts state twice. `with` takes rows or text, never both in one
call: rows together with `text:`, and `name:` without `text:`, raise
`ValueError`, as does any other keyword. A keyword given as `nil` counts
as not given. `without` and `replace` take rows only.

The arguments are checked first; then the texts raise what a facts
source of the same texts raises, at the same location, in R46's stages
(`SourceError`, then `ParseError` or the `LimitError` of R8 or R59, then
`ProgramError`); then the edit raises its `RowError`. A `RowError` of a
fact is located at that fact, for a row stated twice at the second
fact; one of a text that states no row names the text and has no line.
A row's values need no check of R56: a constant of the fact grammar is
a Strata value, and a value of the wrong base type for its column, or
outside its interval, becomes a finding located at the fact (R20).

## 19. Joining text

**R65. `join`.** `s = join(w, sep) { body }` is an aggregate (R41). w
is a variable local to the braces and bound by a positive atom inside
them (R42), of base type string or symbol; `sep` is a string literal
(R8), which may be empty. The result is a string: the texts of w over
the braces' solutions (R43), in the R11 order of w's values, with `sep`
between each two. The text of a string is the string and the text of a
symbol its name without the colon, as `string` gives it (R37). Each
solution contributes, so a value two solutions give appears twice. Over
one solution the result is that value's text; over no solutions it is
`""`. A result over 65,536 bytes fails (R39): the `Failure` names the
operation `:join`, and its `operands` are a one-element list holding
the number of bytes the result would have, the texts' bytes plus the
separator's bytes for each value after the first.

```
relation team(name: symbol).
relation member(team: symbol, who: symbol).
relation roster(team: symbol, names: string).

roster(team:, names:) if
    team(name: team),
    names = join(w, ", ") { member(team:, who: w) }.
```

With `member` rows `(:red, :bob)`, `(:red, :al)` and `(:red, :Al)`,
and a team `:blue` with no member, `roster` holds `(:blue, "")` and
`(:red, "Al, al, bob")`: R11 orders symbols by the code points of their
names, an upper-case letter before every lower-case one. Since the
values of one `join` all have w's base type (R20), R11 never compares
across types here, and since the values are ordered by R11 when the
result is given, the order of statements and of literals changes
nothing (R46).

## Errors

| Error | Raised by | Rules |
|---|---|---|
| `SourceError` | building a program, database or query, or an edit from text: a source not UTF-8, holding NUL, or too long | R1, R58, R64 |
| `ParseError` | building a program, database or query, or an edit from text: text outside the grammar | R2 to R9, R19, R21, R25, R32, R41, R46, R64, R65 |
| `ProgramError` | building a program, database or query, or an edit from text: an ill-formed program or fact | R12 to R15, R19, R21, R24 to R30, R38, R42, R43, R45, R46, R47, R58, R62, R63, R64, R65 |
| `ValueError` | building a row, binding a query keyword or printing a statement's constant: not a Strata value; `Strata.dump` given anything but a row; a source `text:` that is not a String or a list of Strings, a query text that is not a String, or a `name:` that is not a String or a list of Strings as long as the texts; `with` given rows and `text:`, `name:` without `text:`, or another keyword | R51, R56, R58, R61, R64 |
| `RowError` | an edit that changes nothing or removes a row a rules source states; `fetch` finding no row or several | R55, R57, R64 |
| `Rejected` | `check!` on a database with findings | R54 |
| `LimitError` | building or an edit from text (R8, R59), checking or querying (R60) past a limit | R8, R59, R60, R64 |

All descend from `Strata::Error`. Building stops at the first error, and
R46 says which one that is when there are several.

## Testing

The spec cases live in `test/spec/`: `case.rb` defines
`StrataSpec::Case` and documents the format, and each `cases_*.rb` file
defines one frozen array `StrataSpec::<NAME>_CASES` covering a group of
sections of this reference. A case holds the rule tag it tests, a title,
the rules source text (or the texts of several rules sources, in order),
any facts sources, edits, a query, limits, and one expected outcome: the rows of named relations, the complete ordered list
of findings with the skipped names, an error class with its stage, a
query's answers, or the text `Strata.dump` writes. A source is written as
a single-quoted heredoc where it can be, so its backslashes and `#`
reach Strata untouched, and as a double-quoted Ruby string where it needs
a character the ASCII-only source files cannot hold. Findings and rows
are plain hashes and arrays, so the expectations name no engine class;
they are written by hand from this reference, never from an engine's
output.

Ruby data was chosen over a separate data format because the values
Strata deals in (symbols, exact integers, UTF-8 strings) are Ruby's own
literals: a JSON or YAML file would need a convention to tell a symbol
from a string, and keeping the program beside its expectation lets a
reader check one against the other at a glance.
`test/test_strata_spec.rb` checks that every rule of this
reference has a case, that every case names an existing rule, and that
every case has a valid shape, and runs the cases against the engine.

## Decisions made here

These choices go beyond what docs/design.md settles, and are listed
so the owner can check each one.

1. Positions in `substr` and `index` count from 1, and `substr` clamps to
   the text (R37), as awklog does, so the tables' rules keep their
   arithmetic; `index(s, "")` is 1.
2. `lower` and `upper` change ASCII letters only (R37), so the result
   never depends on the Ruby version's Unicode tables and never changes
   length.
3. The function catalogue (R38) holds what the tables call, and more for
   rules beyond them: `bor` and `bxor` complete `band`; `string`, `hex`
   and `oct` write a value as text; `symbol` and `is_symbol` read one
   back (decision 32); and `replace` and `capital` spell a name
   (decision 40). The tables' two uses of awklog's `oct` report a mask
   in octal, which the design does with an octal interval instead.
   `matches` is left out, so no function takes a pattern. `min` and
   `max` are also two-argument functions (R36), which the first user's
   `rules/cadr.dl:199` and `rules/state-image.dl:149` need, and `cat`
   takes one or more arguments (`rules/state-image.dl:101-102`).
4. A failing expression is judged by "false beats failed" (R40): a
   binding with any false literal is dropped even if another literal
   failed. This is a stronger, order-free form of the design's "literals
   that cannot fail run before those that can".
5. `mod` takes the sign of the dividend (R34), to match truncating
   division.
6. Across base types integer < symbol < string (R11), needed only to
   order a misfit row.
7. Reserved words are only `if`, `not` and `mod` (R4); `relation` is a
   column name in five tables, so it and `forbid` are keywords only at
   the start of a statement.
8. A decimal literal with a leading zero is refused (R6), since Ruby
   reads `017` as octal; a negating `-` must touch its literal.
9. A quoted string literal may not hold a raw line feed or a raw control
   character other than tab and carriage return, and its escapes are
   exactly `\" \\ \n \t \r` (R8), the five the tables use; a text block
   holds raw line feeds but refuses the same control characters and has
   no escapes; and a string from Ruby holds the string values of R10
   (R56). So no string value holds NUL
   or a C0 control such as ESC, and `Strata.dump` always writes text
   that parses back. Non-ASCII characters, C1 controls included, are
   values; a report escapes them (R53), `Strata.dump` writes them as
   they are.
10. A variable with several assignment candidates is an error unless
    exactly one is an aggregate (R29), so which `=` binds never depends
    on text order; `n = count {...}, n = 0` keeps working. A query
    keyword binds its variable, so a `=` with it compares.
11. Aggregates stand only as `v = aggregate` and do not nest (R41); a
    variable shared with an aggregate must be bound outside it, and v
    and the results of other aggregates count as outside (R42).
12. One `Violation` per distinct combination of the constraint's variable
    values (R48); its `rows` come from the least matching combination.
13. Constraint labels may not equal a relation name (R47), so
    `Report#skipped` can list both kinds of name in one list (R50).
    Several constraints may share a label, so a copied `forbid` whose
    label was not renamed is not refused, as two rules with one head
    are not; each is still checked on its own, and a violation it finds
    is located at its own `forbid` (docs/design-labels-blocks-and-text.md
    section 2.3).
14. A skipped node reports nothing but `Restated` (R50), and a failed node
    reports nothing else (R40); `Restated` belongs to the statements, so
    it is always reported.
15. A key naming every column is refused for `lone` and `one` (R15), as
    is a repeated key; `some` and `one` with `per` take a key whose
    columns are exactly those of one of the relation's references (R13),
    a domain column or the parent's columns, so the key has a target
    whose first values it ranges over (R17).
16. Findings have a total order (R52), so a negative test compares an
    exact list; that order, a violation's bindings and rows, and a
    duplicate's key follow the text, so the order independence of the
    design's section 4 covers rows and the set of findings (R46).
17. When building meets several errors, the stage decides which is raised
    (R46): source, then parse, then program.
18. Parse limits (body literals, declaration columns, expression depth,
    string length) raise
    `LimitError`, not `ParseError` (R8, R59), and parentheses count
    toward an expression's depth (R33); the source size limit raises
    `SourceError`, as the design's error table says.
19. `with` or `without` of a row given twice in one call, an edit of no
    row, and `replace(r, r)` are refused as no-op edits (R55); `without`
    removes every statement of a row.
20. The refused column names (R14) are the public methods of `Data`
    that Ruby itself defines, told by their source location, so a
    library such as `json`, `psych` or `pp` does not change them, plus the names beginning with `initialize`:
    `Data.define(:initialize)` builds a class whose rows cannot be
    constructed. A closed list adds the names of the conversion and
    dispatch protocols Ruby's core calls implicitly (`to_ary`, `to_str`,
    `coerce`, `method_missing` and the others of R14), since a row
    answering to one breaks ordinary operations on it.
21. A domain column prints in the base of the interval its domain chain
    ends in, the base being that of the interval's upper bound; a
    violation's binding prints in the base of the first column its
    variable fills; `Strata.dump` orders relations by name (R61).
22. Steps count every candidate row an atom examines, and only an atom's
    bound columns may narrow the candidates (R60), so a join that keeps
    nothing still crosses the step limit. The limits of R60 detect a
    runaway rule; they are not resource accounting, so a long string, a
    finding or an index costs nothing of its own. Tests rely only on the
    stated lower bounds. `shl` checks its count before shifting (R35).
23. A query's failing bindings give no answer rather than raising (R58);
    a query has no report to put a `Failure` in.
24. A row an edit adds as a Ruby object is located at its Ruby call's
    file and line, column 0, one it reads from text at its fact (R64), a source given as text is named `(text)`, or
    by its `name:` when one is given, and statements given as nodes
    `(statements)` (R51).
25. A declaration holds at most 256 columns (R59). A row class is
    `Data.define` over the column names, which Ruby takes as arguments,
    and on the Ruby 3.2 floor 200,000 of them overflow the VM stack; 256
    is the body limit and far above any table's width.
26. A misfit value binds no variable (R20): the node holding it is
    reported and its readers skipped anyway, and this keeps rules of the
    node itself from computing with, say, a symbol in arithmetic.
27. A query keyword counts as an occurrence outside braces, as a rule's
    head does, so it can reach inside an aggregate (R58); a query's answer
    members are refused as R14 refuses columns, since an answer is `Data`
    over them as a row is over its columns.
28. A model keeps the limits of the check that made it, and a query counts
    its own steps from zero against them, located in its own source named
    `(query)` (R58, R60); a query takes no limits argument.
29. The conversion to text is named `string`, after the type it gives,
    as awklog names its conversions `symbol` and `integer`. It takes all
    three base types, the identity on a string, so it is well typed
    whatever its argument holds. It fails only past the string size of
    R10, which a symbol's name has no bound to keep it under: a name
    that long is a mistake, and one failure in the function that builds
    the text costs less than a length bound on every name (R4). An integer
    converts in decimal whatever column it came from: a value in an
    expression carries no base, and `hex` and `oct` write the others.
30. `hex` and `oct` write lower-case digits, as R61 writes `0x` digits,
    and no prefix, which a rule adds with `cat` (R37). The width pads and
    never truncates, so no digit is lost. A negative value fails rather
    than giving a two's complement whose word size would be a choice, and
    a negative width fails as a bit function's negative operand does.
    Width 0 is allowed and pads nothing. The width's bound is the string
    size of R10, the bound every computed string obeys; awklog's narrower
    bounds of 16 and 22 digits would only refuse harmless fields.
31. A symbol name is a letter, then letters, digits and underscores, of
    either case (R7), while names stay lower-case (R4): symbols spell
    the member and property names of other languages, which have
    capitals at the start as often as inside, and a name rule allowing
    capitals only after a lower-case letter would be an exception with
    no reason behind it (docs/design-parents-and-symbols.md section 4).
32. `symbol` takes a string only (R37): `string` takes every base type
    because every value has a text, but no integer spells a symbol, so a
    wider argument would only add a way to fail. `is_symbol` gives `1`
    or `0` because Strata has no boolean type, and is compared in a
    literal as `index` is (docs/design-parents-and-symbols.md section 5).
33. A constant that stands for a column is checked against the column
    when the program is built (R30, R62), because a rule or constraint
    naming a value its column cannot hold fails silently: it derives
    nothing, or never fires. A constant outside an interval matches no
    clean row of any database; one outside a closed domain's known
    values names a word the program's own vocabulary lacks. A fact's
    value is data and stays a finding (R20), and order comparisons are
    exempt because a bound need not be a value. A query belongs to a
    database rather than to the program, so R62 leaves it alone. R62
    checks a column against the domain that types it and no further: an
    open domain's values are whatever its rows hold, whichever domain
    its own first column names. Minus signs and parentheses around an
    integer literal count as part of the constant in an expression too,
    so `x != -1` is checked as `r(x: -1)` is
    (docs/design-parents-and-symbols.md section 3).
34. A one-column parent on a domain column leaves the relation two
    references of that column. Both stay in the list and each reports
    its own `Dangling` (R20), the domain's first (R52, which names the
    tie its other keys leave). R63 compares base types only, so a parent
    value the domain lacks is not a `ProgramError` but a `Dangling` from
    the domain of each row that holds it, and a domain value the parent
    lacks a `Dangling` from the parent. A key over the column ranges
    over the values both hold (R15), and in general over what the
    references admit in the key's columns, each by its prefix there: a
    combination one of them lacks can be held only by a row dangling
    from it, so a `Missing` for it is one no clean database can remove.
    The range promises no clean completion: a combination in it may
    still need values outside the key that no target admits. A
    reference whose first column is outside the key would need a
    projection of its target onto a later column and plays no part. The
    range prefers no target, so it does not depend on the list's order.
    A parent that is the column's domain itself is one reference, so a
    row missing from it gives one `Dangling`, not two equal ones
    (docs/design-parents-and-symbols.md sections 2 and 2.4).
35. `with` reads rows from facts text as well as taking them as Ruby
    objects (R64), so a negative test can keep its rows as facts and
    have their findings located at the lines that state them. A text
    edit is read and checked against the declarations by the code that
    reads a facts source, so it accepts the facts one accepts and raises
    the errors one raises; then, as an edit, it refuses with `RowError`
    a row already stated or stated twice, which a facts source would
    report as `Restated` (R22, R55). One call takes rows or text, not
    both, since the two would share one source position while lying in
    two files; `without` and `replace` take rows only, since a removed
    row has no finding to locate (docs/design-join-and-named-edits.md
    section 2).
36. `join` (R65) is an aggregate, not a function, since a list of
    values is a fold over solutions; it joins in the R11 order of the
    values it joins, so it needs no tie-break and no order of another
    variable. Its separator is a string literal, the one text a fold
    has; it joins symbols by their names, so a program need not convert
    first; it counts solutions, not distinct values, as every fold does
    (R43); and over no solutions it gives `""`, as `count` and `sum`
    give `0`, so a rule writing one line for each value of a shared
    variable never loses the line of an empty list. A result over
    65,536 bytes fails as `cat` does, its operand the size it would
    have (docs/design-join-and-named-edits.md section 3).
37. No declaration marks a relation as one that only the rules, or a
    tool, may state: a facts source and an edit may state a row of any
    relation (R23), so the two obey one rule, and negative tests add
    rows to relations the rules state, which such a mark would forbid.
    Which file may state which row is a tool's policy, and one relation
    may be a facts file's in one project and a tool's in another, so a
    declaration cannot carry the answer; a tool that writes some
    relations itself keeps the list of those it owns in its own
    configuration and checks its writes against it
    (docs/design-labels-blocks-and-text.md section 7.2).
38. A folded block (R8) is a raw text block whose lines are trimmed and
    joined by spaces, so every rule about a body holds for it unchanged.
    It is marked `""">` because text after an opening `"""` is a
    `ParseError`, so no program that parses changes meaning, while
    `>"""` would make a new token that changes how `s >"""` reads in a
    body (R9). An empty line is refused rather than given a meaning,
    since in prose it marks a paragraph break, which a folded value
    cannot hold; prose with paragraphs uses the raw block
    (docs/design-labels-blocks-and-text.md section 3).
39. A parent clause names any distinct columns of its declaration, and
    the clause's order, not the declaration's, matches them to the
    parent's first columns (R63). A relation that is a domain keeps
    its values in its first column and orders its rows by it (R11), so
    an owner whose key is not that column could not be named as a
    parent if the clause had to name the first columns. Nothing reads
    the declaration's leading columns: a reference is already any list
    of columns (a domain column is one in any place), and the range of
    a key (R15), the `Dangling` findings (R20, R52) and the forest work
    per reference, in the clause's order (docs/design-labels-blocks-and-text.md
    section 5).
40. `replace` and `capital` (R37) are general text functions, not one
    built-in per naming convention: each spelling of a snake_case name
    is one expression composed of them. Both work on the pieces of one
    definition of occurrences, found from the left without overlap. t
    and u are text, not patterns, so no function takes a pattern
    (decision 3). An empty t fails, since an empty pattern is a mistake
    with no one meaning, while an empty sep is meaningful: s is one
    piece and only its first character is mapped. `capital` maps the
    first character of each piece; the other reading, the first
    character of s and the first after each occurrence of sep, differs
    only when that character begins an occurrence and sep starts with a
    lower-case ASCII letter, where `capital("abab", "ab")` would be
    `"AbAb"`, changing the occurrences themselves. On pieces `capital`
    never changes an occurrence, which is what makes
    `replace(capital(s, sep), sep, u)`, for a non-empty sep holding no
    upper-case ASCII letter, replace exactly the separators `capital`
    found (docs/design-labels-blocks-and-text.md section 4).
41. The columns an inner fact takes (R21) are read from its parent
    clause and not declared on the block; under a head that is not its
    parent it takes its first column. Blocks nest to the depth of the
    expression limit (R59), and every walk over blocks is a loop over
    an explicit stack. Three other fills were weighed. Filling from the
    head relation's key fills the wrong columns: a key says which of
    the head's columns identify its row, not which of the inner
    relation's columns hold them, so by position a one-column key fills
    the first column of `port(name, unit)`, the wrong one, and a
    two-column key of a head that is not the parent fills two columns
    that refer to nothing, silently whenever their base types agree; by
    name, `unit`'s key `name` meets `port`'s own `name`, and every
    rename would change what a block means. Requiring the parent columns
    to lead the declaration fails for a domain, whose values are its
    first column and order its rows (R11), so its owner cannot come
    first. A column list written at the head states again, at every
    block, what the declaration states once. The parent clause is the
    one statement of which inner columns name which head columns
    (docs/design-labels-blocks-and-text.md section 6).
42. No column is filled from the order of a block's inner facts. The
    rows of every relation do not depend on the order of statements
    (R46), and this would be the first exception, in the files edited
    most: a facts file could no longer be sorted, split or merged
    without changing its model, splitting a block would restart the
    count, and a dump (R61) and an edit (R56, R64) would still have to
    write the number. A position that is a value is stated; one that
    only orders its group is stated with gaps, and a dense number the
    output needs is derived by a `count` over the group, as
    docs/design.md section 4 shows
    (docs/design-labels-blocks-and-text.md section 7.1).
