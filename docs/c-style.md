# C style

Extends [code style](style.md); binds SM C + Arm assembly. Abbrevs: as
[CLAUDE.md](../CLAUDE.md).

Scope: `runtime/` (RT, ports, sim), C tools under `tools/`, generated C,
C tests. C23 (below). Two kinds: **RT** = freestanding (below);
**hosted** = sim host layer, tools, test harnesses (libc allowed).
Imported code keeps upstream style. No formatter.

## Language and compiler

* **C23** (`-std=c23`, no GNU dialect) for every C file of ours, except
  what a firmware host compiles w/ its own toolchain: `include/smlmicro.h`
  + port glue the host builds (Zephyr module sources) = plain C compiling
  as C99 + C11 under GCC 12 + clang, `-Wpedantic`. Oldest such host:
  Zephyr 4.1 w/ Alif's SDK (GCC 12.2, C99 default); design 14 "Building
  the runtime". Header checked by tests `header_c99_*`, `header_c11_*`
  (clang; the oldest gcc installed, if any).
* **clang >= 20, only**, for every C build of ours: RT library, host
  tests, sanitizer + fuzz builds, sim, device builds, C tools. Never gcc:
  project chose clang for the code it generates for the interp. Floor 20
  = first clang w/ every C23 feature below (fixed-type enums, N3030:
  "Clang 20" in `clang/www/c_status.html` at `llvmorg-23.1.7`, SHA-256
  `0ecc069e...7c325abb`). Configure refuses another compiler + upstream
  clang < 20, then compiles `runtime/cmake/c23_probe.c` w/ the RT flags:
  the check that also holds for Apple's clang, whose version numbers
  aren't LLVM's.
* C23 used: `constexpr` objects; enums w/ fixed underlying type;
  `typeof`; `nullptr`; `bool`/`true`/`false` + `static_assert` as
  keywords; `[[nodiscard]]`, `[[maybe_unused]]`; checked arithmetic via
  `<stdckdint.h>` (`ckd_add`, `ckd_sub`, `ckd_mul`); `unreachable()` from
  `<stddef.h>`. `<stdckdint.h>` + `unreachable()` come w/ the compiler, so
  `-nostdlibinc` leaves them visible. `[[gnu::always_inline]]` only where a
  cost property rests on inlining (interp: `take_step()`, `step()`,
  `step_end()`, `cold_step()`, `cold_meaning()`, the meanings + cold legs (inlined once `step()` is, so
  not at -O0), `charge()`, `after()`,
  `check_point()`, the switch strategy's dispatch, so each dispatch's
  mode is a constant; object memory `object_access.h`: the resolver's near
  leg `resolve_word()` + `placed_in()`, `starts()`, `accepts()`, `writable_of()`,
  `payload_word()`, `near_load_field()`, `near_load_tag()`, `heap_store_field()`,
  `create_whole()`, `create_array_whole()`, `reserved_at_once()` + their helpers, so the common case
  of an object step makes no call + LOAD/STORE fold to one shape compare; codec:
  message_decode.c `take_narrow()`, so a column's loop tests neither width nor
  sign, utf8.c `followers()`, so a character above ASCII makes no call; object.c
  `element_at()`, so the element load + store keep the description in
  registers + describe w/o a call), on the definition; clang-only
  RT. Labels as values + computed goto (GNU extensions;
  `-Wgnu-label-as-value` silenced by a
  `#pragma clang diagnostic` around the one function using them) and
  `[[clang::musttail]]` w/ `[[clang::preserve_none]]` (x86-64, arm64;
  every function of that convention `static`, its one ordinary caller
  `noinline`): only in the interpreter's dispatch strategies
  (design 9), which configure probes per target. A label table is
  `static const`, never written (link check `static_state`).
  `[[clang::likely]]`: only on a branch every step runs, where the
  disassembly shows clang otherwise turns it into a select or lays the
  rare side in the hot path (`load.h` `smlm_operands_at()`).
  `[[clang::unlikely]]`: on the rare side of such a branch, or of one every
  end of a turn runs (`sched.c`), where a board's cycles w/ + w/o it show
  that it pays; a mark that changes no cycles goes.
* C23 avoided: `<stdbit.h>` (a C library header; no library checked ships
  it, RT sees compiler headers only); `_BitInt` (GCC 14 lacks it on Arm32,
  Xtensa, RISC-V, so never in host-compiled code; no RT consumer);
  anything newer than C99 in the interface header + host-compiled glue.
  `#embed` (clang 19+) only in clang-built sources, never in the header or
  glue (GCC 15+).

## Layout and whitespace

* Tabs, stops every 8 columns. Continuation: 4 columns past the
  statement's indent (tabs, then spaces). No spaces before tabs, no
  trailing whitespace.
* Aim 80 columns; searchable diagnostic strings stay intact (slightly
  longer line OK).
* One blank line between logical blocks (declarations, validation,
  preparation, processing, cleanup), between declarations + statements,
  between functions. Related statements together; no blank line after
  every statement, none just inside a block w/o declarations or before its
  closing brace.
* Spaces after control keywords + commas, around binary operators. None
  after function names, inside `()`/`[]`, between unary operator +
  operand.
* Pointer star on the name: `const char *name`, `smlm_engine_t *engine`.
  Casts + `sizeof` w/o following space: `(size_t)n`, `sizeof(*engine)`;
  `sizeof` operand always parenthesized.
* Long expression wraps w/ operator at end of preceding line. Parentheses
  where they clarify precedence.

## Names, types and declarations

* `lower_snake_case`: functions, variables, struct tags, typedefs.
  Uppercase: constants, enum values, macros w/ side effects. No
  identifiers reserved to the implementation.
* External identifiers: `smlm_` (functions, types, objects), `SMLM_`
  (macros, enum values); link check rejects other RT globals (CLAUDE.md).
  Names that `smlmc kinds` composes keep a declared name's case after the
  prefix (`SMLM_KINDS_END_Pin_output_low`).
* **Every SM struct has a matching `_t` typedef, used in declarations,
  fields, parameters, return types:** `typedef struct smlm_ring
  smlm_ring_t;`. Struct tag only for the definition + interfaces needing a
  tag (`queue(3)` macros).
* Typedef the struct, never its pointer (`smlm_ring_t *`). Each typedef in
  its owning header/source; include, don't duplicate. Forward typedefs for
  opaque + self-referential types:

```c
typedef struct smlm_ring smlm_ring_t;

struct smlm_ring {
	smlm_ring_t	*next;
	size_t		 capacity;
	uint32_t	 head;
	uint32_t	 tail;
};
```

* Shared types in the owning header; private types near top of their
  source. Type definitions apart from object declarations; `extern` for
  shared objects in headers.
* One struct member per line; order: logical use, then size (largest
  first), then name; names aligned w/ one or two tabs (one space after an
  unusually long type). Layout fixed by hardware, img format or ABI: keeps
  it, says so in a comment, pinned by `static_assert()` on size +
  offsets.
* Local declarations at start of their block, by size then name. Simple
  initializers OK; complicated calls in the statement block. `for` may
  declare its counter.
* Fixed-width types (`uint32_t`; see
  [types](style.md#types-and-representations)); `bool`, `true`, `false`
  (keywords; the interface header includes `<stdbool.h>` for C99 hosts).
  Designated initializers where they identify fields; `static_assert()`
  for compile-time assertions (C11 spelling `_Static_assert()` only where
  C99/C11 hosts compile it, guarded: C99 lacks both).
* **Values that must not be mixed get distinct types** (one-member
  structs, not bare integers/pointers; conversion = named function):
  heap vs scratch vs img offsets, byte vs word vs code-unit offsets, slot
  index vs id w/ generation, fuel vs byte counts.
  * Units (`runtime/src/units.h`): one type per unit, for its positions +
    counts alike (PC + instruction length = code units; frame slot +
    stack length = words); function IDs; fuel. Plain: byte sizes +
    counts; counts named for what they count (function count, mark
    depth); instruction operands (unit depends on form). Byte offsets
    into distinct spaces (heap, scratch, img): a type each w/ the first
    interface carrying one. Width of the integer kept. No struct holds a
    unit type as its only member (clang's `-Wmissing-braces` skips it).
  * Wrap at interfaces between RT modules; arithmetic inside a function
    on `.raw`; checked conversion function only where a conversion can
    overflow. Generated tables stay plain, wrapped at the one lookup per
    column. `include/smlmicro.h` stays plain C (design 14): convert there.

```c
typedef struct smlm_heap_off smlm_heap_off_t;	/* offset in a heap space */
typedef struct smlm_img_off smlm_img_off_t;	/* offset in an image */

struct smlm_heap_off {
	uint32_t	raw;
};

struct smlm_img_off {
	uint32_t	raw;
};
```

* Unused parameters + locals: `SMLM_UNUSED` (RT's private definitions
  header `runtime/src/defs.h`); no `(void)arg;` casts.

## Functions and control flow

* Decide in pure functions, act in a thin effect layer (CLAUDE.md
  "Decisions are pure; effects at the edge").
* Prototypes at file scope: private `static` near top of source, shared
  in owning header; logical order, alphabetical where practical. Prototype
  syntax, `(void)` for no parameters; no K&R.
* Definition: return type on its own line; opening brace on the line
  after the parameter list.
* Control flow: opening brace on the condition's line; `} else {` on one
  line. Braces around a single statement may be omitted when clear;
  consistent within a function.
* `case`/`default` aligned w/ `switch`, bodies one tab in. Intentional
  fallthrough: `/* FALLTHROUGH */`.
* Indefinite loop: `for (;;)`. Empty loop body: semicolon on its own line.
* Compare pointers w/ `NULL`, numbers w/ `0`, characters w/ `'\0'`; only
  booleans tested directly or w/ `!`.
* `NULL` w/o cast when pointer type known; typed null for a variadic
  argument. Never cast a `void *` result.
* Parenthesize returned values: `return (result);`. Void function may end
  w/o `return`.

## Comments

[Comments](style.md#comments) binds; C specifics:

* `/* ... */` for short comments; necessary multiline comment w/ aligned
  leading `*`. Consistent within a file. No decorative banners or
  section-number hierarchies.
* Architectural requirement may cite the Arm Architecture Reference
  Manual rule it implements, in addition to stating the requirement.

```c
static bool
smlm_ring_has_space(const smlm_ring_t *ring, size_t record_bytes)
{
	size_t free_bytes;

	/*
	 * One slot always stays empty so that a full ring and an empty ring
	 * have different head and tail values.
	 */
	free_bytes = ring->capacity - smlm_ring_used(ring) - 1;

	return (record_bytes <= free_bytes);
}
```

## File organization and headers

* Copyright + SPDX (`BSD-2-Clause`) notice at top, comment starting in
  column one, then a blank line. Imported code keeps its attribution; no
  revision-history annotations.
* Include groups, blank line between: (1) system headers (`<sys/...>`
  first, rest alphabetical); RT includes only the compiler's freestanding
  headers (`<stdbool.h>`, `<stddef.h>`, `<stdint.h>`, `<stdatomic.h>`,
  ...); (2) other lib headers, alphabetical; (3) project headers,
  alphabetical.
* `<>` for system + installed lib headers, `""` for local. Headers
  defining an interface between two components (`include/smlmicro.h`,
  the port interface) = strict C99 + C11 ("Language and compiler"),
  include no build-configuration header.
* No function declarations inside functions. A header includes what it
  needs; users don't depend on include order.

## Macros and conditional compilation

* Established lib facilities over custom machinery (hosted: `queue(3)`
  macros for linked lists where suitable).
* Expression-like macro: expansion + arguments parenthesized where
  precedence needs; no argument evaluated twice.
* Statement macro: `do { ... } while (0)`, final semicolon left to caller;
  continuation backslashes aligned.
* Consistent space or tab after `#define`. Macro replacing a function =
  that function's name in uppercase.
* `#endif`/`#else` comments only for long or confusingly nested regions:
  opening condition for `#endif`, inverse for `#else`, one space before.
* No board/OS/architecture conditionals in portable code: the difference
  lives behind a port function, not an `#ifdef` per call site.
* Branch-prediction hints only where measured to help in hot code;
  applied to the complete condition.

## Library calls

* Hosted: prefer BSD memory primitives from `<strings.h>` when they fit:
  `bzero(buf, n)`, `bcopy(src, dst, n)` (source first), `bcmp(a, b, n) ==
  0`; `memset` for nonzero fills, `memcmp` for ordering, `memcpy` when its
  call-site types read clearer. `printf(3)` family for formatted output.
* RT: no libc. Memory primitives = `memcpy`, `memmove`, `memset`,
  `memcmp` only (compilers emit calls to them even freestanding; supplied
  by toolchain or port). No stdio; output crosses the port interface.
* Text labeled w/ its source reaches console/log/host terminal only as
  the escaping funnel's output (CLAUDE.md "Text from untrusted sources").
* Checked arithmetic (`<stdckdint.h>`: `ckd_add`, `ckd_sub`,
  `ckd_mul`) for every size, offset, count from outside the component.

## Runtime and other freestanding code

* RT compiles w/ `-ffreestanding`, no hosted C lib (host-test + sim builds
  of RT sources too).
* RT compiles w/ `-fno-strict-aliasing` (same flag set,
  `SMLM_FREESTANDING`): storage the host lends is untyped bytes to RT,
  whatever type the host declared it with (design 14 "Lent storage is
  untyped bytes"). A pointer to lent storage becomes a pointer to RT's
  private struct in one function per owner (as `store()` in
  `admission.c`), next to static asserts that the storage's size +
  alignment hold the struct.
* **No static state:** no mutable static-storage object in RT (empty
  `.data`/`.bss`, asserted at link); everything via the engine context +
  memory the host passes in. Ports may hold statics (an interrupt handler
  has no argument to carry a pointer).
* RT uses scalar FP only in the arithmetic float steps (design 9
  "Floating point") + the arithmetic inside reference kernels (design
  22); every rule here binds both: each op in its declared type, rounded once; a NaN
  result -> canonical NaN by an integer test of the result pattern. Bit
  ops (sign ops, moves) = integer ops on the words, never a float type
  (an x87 load quiets a signaling NaN). `-ffp-contract=off`; no
  fast-math; `-fno-math-errno` (`__builtin_sqrt`/`__builtin_sqrtf` =
  the core's instruction, not a `sqrt` call: clang 23 on M55 + i386);
  `FLT_EVAL_METHOD == 0` static-asserted; 32-bit x86 host: `-msse2
  -mfpmath=sse` + `__SSE2_MATH__` asserted (SSE w/o SSE2 keeps method 0
  but adds reals on x87); both cover arithmetic only. Float <-> 64-bit integer
  conversions = RT's own integer routine on every build, never a C cast
  (a cast calls `__aeabi_` helpers on the M55 even w/ its FPU, x87 code
  on i386). No `<math.h>` calls (no libm); a float helper links only if
  its build qualified it (design 14). RT code never reads/writes the FP
  control/status register (port's, design 14); a compiler-generated
  save + restore around one instruction is allowed only where the
  generated-code inspection (design 16) finds it restoring within the
  step w/ a result independent of the saved modes. No MVE state; the
  flag that keeps MVE out is chosen per toolchain w/ the first port
  (unverified here).
* **Recursion only via a tail call marked `__attribute__((musttail))`**,
  which the compiler turns into a jump or rejects (state machine / dispatch
  as state functions tail-calling one another is one of three dispatch
  strategies, off on a platform whose compiler cannot build it; design
  section 9 "Dispatch strategies"). A tail call the optimizer happens to make doesn't count.
  Checked, w/ stack depth, by the first port's static stack check:
  whole-program call graph of per-function stack use, rejects any cycle
  not made of `musttail` calls; code review while it is absent.
* No VLAs, no `alloca`. Stacks small + fixed: every frame's size visible
  at compile time; every loop over externally controlled data states its
  bound.
* RT is single-threaded: no locks. Hosted code w/ a lock declares it next
  to a comment naming the data it protects.
* Atomics (`<stdatomic.h>`; interrupt rings, transfer-record handoff, stop
  request): explicit memory order; every order other than
  `memory_order_relaxed` has a comment naming the operation it pairs w/.
* Device registers: only in a port, through the vendor's CMSIS headers or
  generated accessors; never `volatile` pointers or hand-packed masks in
  RT. Register whose reads have side effects: no read-modify-write
  accessor.
* Barriers + cache maintenance (DMA buffers) in named helpers whose
  comments state the architectural requirement they satisfy.
* The invariant-failure funnel is for violated RT invariants only. Nothing
  a program, img or device does reaches it: malformed input fails w/ an
  error or faults the offending process.

## Compiler warnings

Warnings = errors, RT + hosted + generated C: one set, applied by
`runtime/cmake/warnings.cmake` (clang's set: the build refuses other
compilers).

* `-Werror -Wall -Wextra -Wpedantic -Walloca -Wcast-align -Wcast-qual
  -Wconversion -Wdeclaration-after-statement -Wformat=2
  -Wmissing-prototypes -Wmissing-variable-declarations -Wnested-externs
  -Wold-style-definition -Wpointer-arith -Wredundant-decls -Wshadow
  -Wstrict-prototypes -Wswitch-enum -Wundef -Wvla -Wwrite-strings`.
* Why the less obvious: `-Wconversion` (sign conversions too) = 32-bit
  target vs 64-bit hosts; `-Wswitch-enum` = new enumerator revisits every
  switch, `default` or not; `-Walloca`, `-Wvla` = static stack bound;
  `-Wcast-align` = clang's warns on any cast raising the required
  alignment, whatever the host allows;
  `-Wdeclaration-after-statement`, `-Wnested-externs` = rules above;
  `-Wmissing-braces` (in `-Wall`) = a bare integer initializing a
  one-member struct (C elides its braces) is refused, so a distinct type
  holds in initializers too.

Not enabled:

* clang `-Weverything`: mixes contradictory + purely stylistic warnings;
  set stays explicit.
* clang `-Wimplicit-fallthrough`: rejects the `/* FALLTHROUGH */` comment
  this guide requires.
* clang `-Wcovered-switch-default`: a `default` in a covered switch
  catches out-of-range values from untrusted input.
* `-Wpadded`: padding is normal; layouts that matter are pinned by
  `_Static_assert()`.
* `-Wnull-dereference`: result depends on optimization level; false
  positives.
* `-Wfloat-equal`: the float comparison steps are IEEE 754 equality on
  purpose. `-Wdouble-promotion`: promotion is exact, and each float
  step computes in its own format (`steps.h`).
* `-Wframe-larger-than=`, `-Wstack-usage=`: limit comes w/ the static
  stack bound of the first port (its stack check: recursion rule above).

## Arm assembly

* Only where C can't express the operation: reset entry before a stack
  exists, exception entry, sequences the architecture prescribes. Calls
  into C as soon as it has a stack.
* Preprocessed files (`.S`). Each routine bracketed by the project's entry
  + end macros (symbol type + size).
* Instructions lowercase, one tab in; labels in column one; local numeric
  labels for short branches within a routine.
* Every special-register write, barrier, mode or security-state change:
  comment saying what it establishes + why the order matters.
* Offsets into C structs from a generated header checked by
  `_Static_assert()`, never hand-copied constants.
