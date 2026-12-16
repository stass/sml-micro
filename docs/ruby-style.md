# Ruby style

Extends [code style](style.md); binds SM Ruby. Functional, idiomatic,
elegant.

Scope: host tooling only (spec tests, generators, reports, harnesses,
tracker command). Ruby >= 3.2 (Strata needs it). Reads like the problem,
not like Java or a shell script. CLAUDE.md language rules still apply; no
extra language exceptions here.

## Prefer

* **Immutable values**: `Data.define`, frozen `Struct` instances,
  `# frozen_string_literal: true`, frozen constants + configuration.
* **Pure functions + pipelines**: `Enumerable`, `Enumerator::Lazy`, `then`,
  `filter_map`, `each_with_object`, `sum`, `tally`, `group_by`, `zip` >
  index loops. Process execution, filesystem changes, other effects at the
  edge, around a pure decision core.
* **Small objects w/ one job.** `call`-style callables for steps when
  composition makes flow clearer:
  `steps.reduce(input) { |value, step| step.call(value) }`.
* **Keyword arguments** for interfaces w/ > 2 parameters + for flags. No
  positional boolean flags.
* **Pattern matching** (`case ... in`) for shape-dependent logic, incl.
  deconstructing structured responses.
* **Explicit domain errors** under the tool's one error class. Failure ->
  raise typed error, never `nil`. `nil` = absent value only; lookup names
  distinguish: `find_entry` may return `nil`, `fetch_entry` returns an
  entry or raises.
* **Endless methods** for clear one-liners; normal body when control flow,
  cleanup or explanation needs space.
* **Private impl methods**, smallest public surface.

## Avoid

* Mutating arguments or shared state. `!` methods only on values the
  operation just created + owns. Local mutation OK for building a result
  or implementing an effect, ownership explicit.
* `unless ... else`, nested ternaries, `and`/`or` as control flow, untyped
  catch-all rescues. Expected boundary failure -> typed error; unhandleable
  error propagates. Cleanup preserves original exception.
* Monkey-patching core classes + third-party gems: wrapper objects or
  narrowly scoped refinements.
* Service classes = bags of static methods. Stateless functions -> module;
  objects when they own state or resources.

E.g. selection states the predicate directly:

```ruby
ImageLimits = Struct.new(:max_section_bytes, :max_sections,
                         keyword_init: true)
DEFAULT_IMAGE_LIMITS = ImageLimits.new(max_section_bytes: 1_048_576,
                                      max_sections: 64).freeze

def oversized_sections(sections, limits:)
  sections.select { |section| section.byte_size > limits.max_section_bytes }
end
```

## Metaprogramming

Only where it earns its keep: removes repetition mirroring data, never for
cleverness.

* Suitable: accessors/validators generated from validated declarations;
  small DSLs for declarative registries + checks; `Module#prepend` for
  cross-cutting instrumentation (timing, run records).
* Spec sources + generated-files check stand (CLAUDE.md): load-time
  metaprogramming doesn't replace readable checked-in generated output.
* Generated methods satisfy `respond_to?`, appear in `methods`.
* Public APIs: no `method_missing`.
* Never `eval` w/ string interpolation.
* Every metaprogrammed surface: comment saying what it generates + test
  exercising a generated member.
* Plain code within ~20% of the length -> write plain code.
