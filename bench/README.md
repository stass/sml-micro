# Benchmarks

This directory holds SMLMicro's benchmark set: each benchmark as an
SMLMicro program and as a C version that is compiled natively and to
WebAssembly for the speed baselines. Design section 16 ("Benchmark set")
gives the criteria, the purpose of each tier and the porting rules; this
file is the one list of the set. Results and raw samples go to the records
repository, never here.

## Layout

One directory per benchmark, named as in the tables below in lower case. It
holds the SMLMicro program, the C version and an `ORIGIN.md` that names the
source program, its pinned revision, the SHA-256 of what was read, its
license and what the port changed. `components/` holds no benchmark but the
library of the component interfaces (tier 8): each of those programs is one
source file, ahead of which the harness puts `components.sml`, and its C
version includes `components.h`. To build one by hand, put the two files
together:

    cat bench/components/components.sml bench/rows/rows.sml > rows.sml

A port keeps the copyright notice of the program it is derived from. The
protocol workloads of tier 5 that have no outside source have no `ORIGIN.md`.

The section "Sizes and check value" of a ported benchmark's `ORIGIN.md`
opens with the one line the host timing harness `bench/run.rb` reads for
the benchmark's unit of work and check value:

- `- Harness: unit iteration, check V.` The count is a number of
  iterations, each the same work, and every count returns V.
- `- Harness: unit node, sizes S and L.` The count is a tree depth (only
  binary-trees), the work is the number of nodes built, which is also the
  check value, and every implementation runs at sizes S and L.

`layout_pad.c` is the padding object of the harness's layout probe: a
second build of the bench runners links it ahead of everything else, so
the two builds differ only in where the code sits.

`images.rb` builds benchmark programs for a board's firmware, as constant data
with the result and the step count of a run on the host
(`make measure-alif-hp` runs eight tuning programs; `make
measure-nrf54l15` and `make measure-rp2040` the seven of them their heaps
hold).

`starts.rb` writes how often each instruction of a tuning program starts, one
line for each. It refuses a held-out program. `tools/isa-search` ranks
instruction patterns by these counts, and `tools/avoidable-work` traces the same
programs for steps that need not run.

`profile.rb` makes the profiles that a target's runtime is laid out by, from
runs of the tuning programs and never of a held-out one
(`make runtime-profile`).

## Tuning and held-out programs

Every program of the set but the protocol table's is in one of two groups, so that the interpreter
and the compiler are not fitted to the programs they are judged by.

- **Tuning**: anyone may profile these, read their emitted code and
  optimize for them.
- **Held-out**: run only to judge a finished change or a milestone, by the
  group's mean of wall time, or of instructions and of cycles, which move
  less than time with other load on the host. A held-out program is never
  profiled, traced or disassembled, and never used to pick a constant or an
  instruction. One
  that must be opened to fix a wrong result may be, for correctness only,
  and `bench/check.rb` runs them all to check their results, never a time.
  One that is ever studied for speed moves to tuning for good with its
  family, and a new family of its kind replaces it in the held-out group.

Both groups' means stand side by side in every report, and one of a group
that did not run says so. The record of a change comes from a run of both
(`--group tuning,held-out`), and a change that gains on tuning and not on
held-out is named so there.

| Kind | Tuning | Held-out |
|---|---|---|
| Calls and integers | tak+recursive towers charger+control-loop debounce+stepper+thermostat | psdes-random |
| Objects and allocation | richards bounce list binary-trees+splay+storage boyer+knuth-bendix life twenty-four astar | deltablue havlak ui hash-table |
| Arrays | fannkuch+permute mpuz+queens crypto aes sensor-filter flames+lava+ripples+sparks | cml-sieve+nsieve-bits+sieve+stream-sieve dot-product+fir bytecode |
| Bytes and parsing | crc32+ethernet-udp+frame-decoder md5+sha1+sha256 | cbor+json inflate base64 |
| Floats | cd navier-stokes raytrace math-cordic oscillator partial-sums | mandelbrot nbody spectral-norm gaussian-blur dft+fft cube |
| Text | fasta | number-text text-build |
| Processes | resource-server | pingpong+ring |
| Component interfaces | feed+grid+rows+todo | minireact |

A name is the program's directory, and names joined by `+` are one family:
programs that share an algorithm or grew from one source or skeleton. A
family stays in one group, since a near copy of a tuning program among the
held-out ones would show a gain that is only the tuning's. `bench/run.rb`
reads this table, the one place that holds a program's group.

The families of more than one program: `binary-trees`, `splay` and `storage`
build and drop trees; `boyer` and `knuth-bendix` rewrite terms by matching
and substitution; `cml-sieve`, `nsieve-bits`, `sieve` and `stream-sieve` are the
sieve of Eratosthenes; `fannkuch` and `permute` step through permutations in an
array; `mpuz` and `queens` search by backtracking over flags of what is
taken; `cbor` and `json` decode nested values by recursive descent;
`ethernet-udp` and `frame-decoder` decode checked frames, and `crc32` is
`frame-decoder`'s check over a wider word; `md5`, `sha1` and `sha256` chain
rounds of word operations over padded blocks of 64 bytes; `dft` and `fft` are
one transform by two algorithms, and an output of `fir` is a dot product; `charger` and
`control-loop` run a controller against a simulated plant from one skeleton;
`debounce`, `stepper` and `thermostat` are `while` loops over counters and
flags in refs, written alike; `flames`, `lava`, `ripples` and `sparks` paint
pictures for a strip of lights from one skeleton;
`ring` is `pingpong` with more processes; `recursive` holds Tak beside two
other recursive functions.

The split is drawn, not chosen. Tak, Towers, Richards, Bounce, List,
Storage, binary-trees, Permute and Queens had been tuned on before it, so
they and their families are tuning programs outside the draw. The rest of
the list was drawn at once, programs not written yet included: within a
kind, the families are sorted by the SHA-256 of the seed and the family's
names in alphabetical order, one space before each name, and the first half,
rounded up, is held out. The seed is
`98872f8230669567ef8af49f0474f7bf8ccdadf1`, the commit the list was drawn
on. The bytes and parsing, for example:

    ruby -rdigest -e 's, *f = ARGV
      puts f.sort_by { |x| Digest::SHA256.hexdigest("#{s} #{x}") }.first((f.size + 1) / 2)' \
      98872f8230669567ef8af49f0474f7bf8ccdadf1 \
      'cbor json' 'ethernet-udp frame-decoder' inflate md5

The list was first drawn program by program. It was drawn again by family,
with the same seed and before any drawn program was studied for speed, so
the families were formed by people who knew the first outcome.

A program keeps its group when it is ported. What a port of a held-out
program shows about the language, such as a missing operation or an object's
size, may be recorded, and is then measured on tuning programs. The seed was fixed before
the list and its families were, but known while they were written. A program
added later joins its family's group. New families are drawn the same way
among themselves and move no program already in the table: one commit adds
their names, families and kinds, and the next draws them with that commit's
hash as the seed.

Three sets of new families came this way, those of tiers 6, 7 and 8. Each
family was drawn once, with its own set's seed:

| Set | Seed | Held-out | Tuning |
|---|---|---|---|
| Tier 6 | `d45497ce5c9f8bb7bf0775277543b9233357ad97` | dot-product+fir base64 dft+fft gaussian-blur | aes math-cordic oscillator |
| Tier 7 | `72272ec9b703392d605cda5f5f4ed565b8e66572` | hash-table bytecode number-text text-build cube | astar sensor-filter fasta partial-sums |
| Tier 8 | `a20834f1557576b9d0fb5458317c9984a8c02f78` | minireact | feed+grid+rows+todo |

A seed is the hash that the commit naming the set's families had when they
were drawn: "Bench: new families of kernels listed, before their draw" for tier
6, "Benchmark set: families of common kinds of work, named before their draw"
for tier 7, and "Bench: two families of component interfaces listed, before
their draw" for tier 8. A rebase gives a commit another hash and leaves its
seed as it is here. Within a kind, the families of one set are drawn among
themselves, and the first half, rounded up, is held out.

The draws of tiers 6 and 7 were first read by a count of a third of the kind in
place of the half, which in tier 7's the naming commit had also written into this
rule. That put `base64`, `gaussian-blur`, `dft+fft`, `cube` and `number-text` among
the tuning programs until it was put right. By then only step counts and
other totals of their whole runs, times among them, had been read, never where
the steps go or the emitted code.

`gaussian-blur` is not of the family of `fir`, though both weigh the elements
of a window: it takes a window of two dimensions with a test at its edges and
four sums of doubles, where `fir` takes a run of 16-bit integers into one sum
of 64 bits. Nor is `sensor-filter`: it multiplies nothing, and keeps its window
sorted, or its sum, from one sample to the next.

The draw left the processes without a tuning family, their only one being
held out. `resource-server` was added to give the kind a tuning family, so it
is tuning and outside the draw. It is a server with several clients, since
a pipeline of processes would be a near copy of the held-out `cml-sieve`.

`debounce`, `stepper` and `thermostat` were added to show loops written with
`while` over refs, as firmware has them. They were written to show what a
change that removes such refs gives, so they are tuning and outside the draw.

`flames`, `lava`, `ripples` and `sparks` are light effects over arrays and byte
strings. They had been timed beside MicroPython on an RP2040, and where their
steps go had been read, before they were added, so they are tuning and outside
the draw.

The programs of tier 8 had been written and sized by their step counts when
they were drawn. `feed`, `grid`, `rows` and `todo` are one family since they
share the library that compares their trees of elements; `minireact` has
another source and walks a tree of fibers.

The workloads of the protocol table in tier 5 are in neither group. They
are measurements that vary one parameter and record fetches, copies and
collection work, so they are for diagnosis by design and never part of a
mean.

`bench/run.rb` runs the tuning group unless `--group` names another. It runs
the held-out group only as a whole, by any of its metrics, reports its means
and never one program's value, and refuses the layout probe on it. This is
a discipline and not a lock: `results.json` holds every run, and nothing
stops anyone from building a held-out program by hand and profiling it.
What keeps the group honest is that nobody does.

A mean is over the group's ported programs. Two means over different programs
are not compared: that says nothing of a change, and their ratio gives away
the value of a program ported in between.

## Sources

| Suite | Pinned revision | License |
|---|---|---|
| Are We Fast Yet (AWFY) [P1] | `smarr/are-we-fast-yet` commit `8443f811988b9d8774c5c164abb939cf4a8135b6` | Per file: MIT for the SOM-based micro benchmarks, CD, Havlak and Json; Apache-2.0 for Havlak's loop finder; BSD-3-Clause for Mandelbrot and NBody; Richards and DeltaBlue refer to Mario Wolczko's terms, which could not be read (see DeltaBlue) |
| Octane 2.0 [P2] | `chromium/octane` commit `570ad1ccfe86e3eecba0636c8f932ac08edec517` | BSD-3-Clause for the repository; per file as in the tables |
| SML/NJ benchmark suite [P3] | `smlnj/benchmarks` commit `29ccea598f40f0fbe916457fc512cdb7e9fb0e47` | BSD-3-Clause |
| MLton benchmark programs [P4] | `MLton/mlton` commit `4906345074e3d1c494c6772ca60a0acbcb31493e`, `benchmark/tests` | HPND |
| Computer Language Benchmarks Game [P5] | site version 25.03, read 16 December 2026 | BSD-3-Clause ("revised BSD") |
| Martin Richards' benchmark [P6] | README of 23 February 2007 | The author invites re-implementation in any language |
| zlib `puff` [P7] | `madler/zlib` tag v1.3.1, `contrib/puff` version 2.3 | zlib |
| SunSpider 1.0.2 [P8] | `WebKit/WebKit` commit `d55388c0286407afebf578ba9f6e320e1056fba0`, `PerformanceTests/SunSpider/tests/sunspider-1.0.2` | Per file: BSD-3-Clause for `crypto-sha1.js`, BSD-2-Clause for `math-cordic.js`, none stated for `bitops-nsieve-bits.js`. BSD-3-Clause, the Benchmarks Game's [P5], for `string-fasta.js`, which its site publishes; the same, as that site's license names the Computer Language Shootout, for `controlflow-recursive.js` and `math-partial-sums.js`, which the site no longer lists (tracker `shootout_program_licenses`) |
| Kraken 1.1 [P9] | `mozilla/krakenbenchmark.mozilla.org` commit `0112a237e0f3f87a465fd2d04ac9674c27595d76`, `tests/kraken-1.1` | None stated for its audio, blur, AES and `ai-astar` files, LGPL-3.0 or later for its beat detector, so nothing is ported from them |
| Hermes benchmarks [P11] | `facebook/hermes` commit `d660d29e6a5cf6b861ccdae196684a9a4dea98af` (branch `static_h`), `benchmarks/MiniReact` | MIT |
| js-framework-benchmark [P13] | `krausest/js-framework-benchmark` commit `b1b9f732a174c03f5bc9ecc8b1aeec89ff04b144` | Apache-2.0 |

Two more are read as descriptions and no code is taken from them: React's
reconciler [P12] and TodoMVC's specification [P14].

The bracketed names are the references of design appendix C, which records
the SHA-256 of what was read. Every fact in this file was read at those
revisions, except one marked *unverified*.

## Status

The status of a benchmark is the earliest milestone of the implementation
plan whose features it needs, or what it waits on, until it is ported:

- **ready**: the compiler has all it needs; it waits only to be written.
- **ported**: its directory holds the SMLMicro program, the C version and
  `ORIGIN.md`, which records the problem size, the iteration counts and
  the check value the evaluator, the VM and the native C program gave.
- **M4**: first-order integer code and floating point (`f32` and 64-bit
  `real`, plan M4.11 to M4.13). Every float benchmark here is double
  precision, so 64-bit `real` reproduces the suite's check values.
- **M5**: heap data, closures and collection.
- **square root**: waits on a Basis name for the square root (tracker
  `float_square_root_name`).
- **M7**: byte access in the Basis structure `Bytes`.
- **M8**: processes and messages.
- **license**: waits on the owner's decision about its source.

Bit patterns in `case`, the `parse` form and builds with bit syntax compile,
so a program that needs only bit syntax is ready.

## Tier 1: Are We Fast Yet

The cross-language core. AWFY's rules fix one program shape for every
language, so a result compares across languages and implementations.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| Richards | Octane `richards.js` [P2], [P6]; AWFY's check values | BSD-3-Clause (V8 authors) | Records with mutable fields, dispatch over task kinds | ported | Written from `richards.js` |
| DeltaBlue | AWFY [P1] | Refers to Wolczko's terms (see below); MIT for the vector | Records, mutable fields, object identity, growable vectors | ported | Written from AWFY's ports |
| Havlak | AWFY [P1] | MIT, Apache-2.0 | Growable vectors, sets and identity dictionaries | ported | Written from AWFY's Java port |
| Json | AWFY [P1] | MIT | A text constant of 25,820 characters, substrings, parse errors as a result | ported | Written from AWFY's JavaScript port |
| CD | AWFY [P1] | MIT for `CD.java`; `cd/*.java` carry no notice (origin CDjs, *unverified*) | Doubles, square root, sine and cosine, red-black tree, vectors | square root | Written from AWFY's ports |
| Bounce | AWFY [P1] | MIT | Records, closures over arrays, AWFY's integer random generator | ported | Written from AWFY's ports |
| List | AWFY [P1] | MIT | Recursive lists | ported | Written from AWFY's ports |
| Mandelbrot | AWFY [P1], from the Benchmarks Game | BSD-3-Clause | Doubles, bit operations | ported | Written from AWFY's ports |
| NBody | AWFY [P1], from the Benchmarks Game | BSD-3-Clause | Doubles, square root, records | square root | Written from AWFY's ports |
| Permute | AWFY [P1] | MIT | Small arrays, recursion | ported | Written from AWFY's ports |
| Queens | AWFY [P1] | MIT | Small arrays of booleans | ported | Written from AWFY's ports |
| Sieve | AWFY [P1] | MIT | An array of 5,000 flags | ported | Written from AWFY's ports |
| Storage | AWFY [P1] | MIT | Allocation of a tree of arrays, random generator | ported | Written from AWFY's ports |
| Towers | AWFY [P1] | MIT | Linked disks, recursion | ported | Written from AWFY's ports |

AWFY has no C port. Its C++ port does not build for a WebAssembly
interpreter without a C++ runtime: it uses `std::function`, `std::any`,
exceptions and iostreams. The C versions are therefore written for this
set under AWFY's rules, with the memory rules of its C++ port (no leaks;
ownership as that port assigns it, per benchmark). On hosts, the C++ port
runs beside them as a cross-check of results.

**Richards** is ported from Octane's `richards.js`, which is BSD-3-Clause,
and not from AWFY's version, whose license refers to Wolczko's terms. Martin
Richards invites re-implementation in any language [P6]. The two versions
check counts consistent with one algorithm (queue 2322 and hold 928 at
1,000 iterations; 23246 and 9297 at AWFY's size), which is not proof that
they are identical; the port checks AWFY's counts.

**DeltaBlue** is ported from AWFY's version, the one cross-language
comparisons use, by the owner's decision (tracker
`deltablue_source_license`). Its header refers to Maloney's and Wolczko's
1996 terms, which sit behind a click-through that was not accepted; the
owner accepted adopting it with those terms unread. Octane's
`deltablue.js` is GPL-2.0 or later and is not a source of the port.

## Tier 2: allocation and collection

Programs whose cost is mostly allocation and collection, with retention
patterns the AWFY micro benchmarks do not reach.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| binary-trees | Benchmarks Game [P5]; SML/NJ's `binary-trees` [P3] | BSD-3-Clause | Datatypes, deep recursion, a long-lived tree beside short-lived ones | ported | The Benchmarks Game's C program `binarytrees.gcc-1` (Kevin Carson): one `malloc` and `free` per node, single-threaded, as the game's rules require |
| Splay | Octane `splay.js` [P2] | BSD-3-Clause (V8 authors) | Doubles as keys, a large retained tree changed in place, payload trees | ported | Written from `splay.js` |

Splay's payload tag is the text of a double key; nothing checks that text,
so each port formats it its own way. At Octane's size the live tree takes
megabytes; device runs use a smaller tree (design section 16, sizes).

## Tier 3: ML style

Programs written for ML compilers: pattern matching over datatypes,
higher-order functions, lists and closures. They exercise what the AWFY
core language, built around objects, leaves out.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| Tak | MLton `tak.sml` [P4] | HPND | Integer calls only | ported | Written |
| Boyer | SML/NJ `boyer` [P3], from the Gabriel benchmarks | BSD-3-Clause | Term datatypes, rewriting; exceptions used for failure become `option` | ported | Written from the SML |
| Knuth-Bendix | SML/NJ `knuth-bendix` [P3], after Huet's CAML program | BSD-3-Clause | Term datatypes, matching; exceptions used for backtracking become `option` | ported | Written from the SML |
| Life | SML/NJ `life` [P3], from Reade's book | BSD-3-Clause | Lists of pairs, higher-order list functions; pair equality written out | ported | Written from the SML |
| stream-sieve | SML/NJ `stream-sieve` [P3], from Racket's gradual typing benchmarks | BSD-3-Clause | Lazy streams as closures | ported | Written from the SML, with closures as function pointer and environment |
| twenty-four | SML/NJ `twenty-four` [P3], from the 3CPS project | BSD-3-Clause | Continuation-passing style, closures, `real` division that yields infinity on a zero divisor | ported | Written from the SML |
| fannkuch | SML/NJ `fannkuch` [P3], from the Benchmarks Game | BSD-3-Clause | Small integer arrays | ported | Written from the SML; the Benchmarks Game's C programs are a cross-check (*unverified*: not read) |
| psdes-random | MLton `psdes-random.sml` [P4] | HPND | 32-bit word operations, a loop of calls | ported | Written from the SML |
| mpuz | MLton `mpuz.sml` [P4] | HPND | Small arrays, closures over them | ported | Written from the SML |
| spectral-norm | Benchmarks Game `spectralnorm-gcc-1` [P5], page SHA-256 `3299b53c37d6089902ef79e8c33988f54ad65c19b43c6fbf42b6f5f0f4098dcb` | BSD-3-Clause | Doubles, square root, arrays of doubles | square root | The Benchmarks Game's C program |

## Tier 4: application workloads

Larger programs shaped like applications, from Octane, and one user
interface workload of our own, since no standard benchmark measures a
microcontroller user interface written in the language under test.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| Crypto | Octane `crypto.js` [P2] (Tom Wu's `jsbn`, RSA) | MIT-style, with the condition that redistributions keep the notice intact | Arrays of 28-bit digits; a double-precision quotient estimate in division | ported | Written from `crypto.js`, same digit size |
| RayTrace | Octane `raytrace.js` [P2] (Adam Burmister) | Octane's BSD-3-Clause; the ray tracer's own terms are not stated (*unverified*, tracker `raytrace_original_terms`) | Doubles, square root, dispatch over shapes and materials | square root | Written from `raytrace.js` |
| NavierStokes | Octane `navier-stokes.js` [P2] (Oliver Hunt) | MIT | Doubles in large grids | ported | Written from `navier-stokes.js` |
| ui | Ours | BSD-2-Clause | A widget tree, event dispatch, layout, rendering into a byte framebuffer | ported | Written with the SMLMicro program |

The `ui` benchmark delivers a recorded stream of input events to a small
widget tree, a thermostat's panel, lays the tree out, tracks damaged
rectangles and draws text and boxes into an RGB565 framebuffer, and checks a
checksum of the framebuffer.

Box2D (Octane `box2d.js`, zlib-style license, doubles) is a candidate for a
later round: its JavaScript is about 229 KB, so a faithful port costs more
than any other member, and its C++ original is a different version.

## Tier 5: SMLMicro workloads

The workloads of design section 16's benchmark protocol and the parts of
SMLMicro no outside suite measures: processes, messages, fuel across apps,
and wire formats.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| pingpong | SML/NJ `pingpong` [P3] (CML) | BSD-3-Clause | Two processes exchanging messages | M8 | See open decision below |
| cml-sieve | SML/NJ `cml-sieve` [P3] (CML) | BSD-3-Clause | A pipeline of processes, one spawned per prime found | M8 | See open decision below |
| ring | Ours, after the Erlang process ring | BSD-2-Clause | N processes passing M messages around a ring | M8 | See open decision below |
| resource-server | Ours | BSD-2-Clause | A server process that owns a pool of units, and several clients that ask for units, wait for the grant and give them back | M8 | See open decision below |
| Four-app load | Protocol table, design section 16 | BSD-2-Clause | Apps with weights and quotas, an allocator, a busy loop, timer bursts | M9a | None: SMLMicro-only measurement |
| Numeric loop, indirect map, tag dispatch | Protocol table | BSD-2-Clause | Integer loops, arrays, datatype dispatch | M4; hand-assembled at B1 | Written |
| List and tree churn | Protocol table | BSD-2-Clause | Allocation with set survival rates, regions on and off | M5 | Written |
| Telemetry parse | Protocol table | BSD-2-Clause | Bit syntax over the telemetry frame | ready | Written |
| ethernet-udp | Ours, from RFC 791 and RFC 768 framing | BSD-2-Clause | Bit syntax over Ethernet, IPv4 and UDP headers, parsed and built; checksums | ported | Written with the SMLMicro program |
| CBOR | Ours, from RFC 8949 | BSD-2-Clause | Bit syntax, recursive decode and encode | ready | Written |
| CRC-32 | Protocol table | BSD-2-Clause | Bytes, table and bitwise forms | M5 | Written |
| control-loop | Ours | BSD-2-Clause | Fixed-point arithmetic, records, calls: a motor's speed and current controllers over a simulated motor | ported | Written with the SMLMicro program |
| debounce | Ours | BSD-2-Clause | `while` over counters and flags in refs: the presses of a button whose contact bounces | ported | Written with the SMLMicro program |
| stepper | Ours | BSD-2-Clause | `while` over counters in refs: the moves of a stepper motor with a ramp of its speed | ported | Written with the SMLMicro program |
| thermostat | Ours | BSD-2-Clause | Nested `while` loops over refs: a heater switched by the readings of a simulated room | ported | Written with the SMLMicro program |
| sparks | Ours, after the idea of a published fire | BSD-2-Clause | A fade of a byte array: one read, one test and one write a byte | ported | Written with the SMLMicro program |
| flames | Ours | BSD-2-Clause | A cellular fire: neighbors in a byte array, colors from `bytes` | ported | Written with the SMLMicro program |
| lava | Ours | BSD-2-Clause | Three fields added up at every light, a division each, colors from `bytes` | ported | Written with the SMLMicro program |
| ripples | Ours | BSD-2-Clause | The wave equation over `i16` arrays: neighbors in two dimensions | ported | Written with the SMLMicro program |
| charger | Ours | BSD-2-Clause | A battery charger's state machine: a datatype of states, debounced inputs, timers | ported | Written with the SMLMicro program |
| frame-decoder | Ours, after RFC 1662 framing | BSD-2-Clause | Byte arrays, byte stuffing, CRC-16, a decoder fed one byte at a time | ported | Written with the SMLMicro program |
| md5 | Ours, from RFC 1321's description of the algorithm; not from its reference code, nor from MLton's `md5.sml`, whose header states no license | BSD-2-Clause | 32-bit word operations over bytes, tables of constants | ported | Written with the SMLMicro program |
| inflate | RFC 1951; `puff` [P7] | zlib for `puff` | Bit-level reading, Huffman tables, a large output buffer | ready | `puff.c`, its `longjmp` exit on short input replaced by a status return like the SMLMicro port's `result`, and marked as altered as its license requires |

Open decision (tracker `bench_set_ports`): the C baseline of the message
workloads. WebAssembly interpreters run one thread, so the C version is a
single-threaded program in which each process is a state machine with a
queue of copied messages, run to completion in turn. The recommendation is
that form, which does the same copies and the same number of handoffs; on
hosts, the same programs under Erlang/OTP are context, not a target.

## Tier 6: kernels

Small programs that each spend their time in one well-known computation:
digests and checks, ciphers, text forms, filters, transforms and images. The suites of JavaScript engines have such programs too; where the
files of one state no license, the program here is written from the published
algorithm and shares only its subject.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| sha1 | SunSpider `crypto-sha1.js` [P8] (Paul Johnston) | BSD-3-Clause | 32-bit word operations, a schedule changed in place, a text as bytes | ported | Written from `crypto-sha1.js` |
| sha256 | Ours, from FIPS 180-4 [P10] | BSD-2-Clause | 32-bit word operations, a record of 8 words made anew at each step | ported | Written with the SMLMicro program |
| crc32 | Ours, IEEE 802.3's polynomial by a table | BSD-2-Clause | Bytes, a table of words; tier 5's CRC-32 measures forms and sizes, this is a member of the set | ported | Written with the SMLMicro program |
| base64 | Ours, from RFC 4648 [P10] | BSD-2-Clause | A bit pattern over bytes, small tables, a refusal as `option` | ported | Written with the SMLMicro program |
| aes | Ours, from FIPS 197 [P10] | BSD-2-Clause | 32-bit word operations over tables of words, a key expanded for each direction | ported | Written with the SMLMicro program |
| math-cordic | SunSpider `math-cordic.js` [P8] (Rich Moore) | BSD-2-Clause | Doubles cut to integers, shifted and widened again | ported | Written from `math-cordic.js` |
| dft | Ours, the definition of the transform | BSD-2-Clause | Doubles in arrays, tables of the sine and cosine | ported | Written with the SMLMicro program |
| fft | Ours, the radix-2 transform of Cooley and Tukey | BSD-2-Clause | Two arrays of doubles changed in place, tables read with a stride | ported | Written with the SMLMicro program |
| gaussian-blur | Ours, the definition of the convolution | BSD-2-Clause | Bytes to doubles and back, a window of two dimensions | ported | Written with the SMLMicro program |
| oscillator | Ours, a table of one wave read by a phase | BSD-2-Clause | Doubles cut to an index, a table read between its entries | ported | Written with the SMLMicro program |
| dot-product | Ours | BSD-2-Clause | 16-bit fixed-point numbers, a sum in 64 bits | ported | Written with the SMLMicro program |
| fir | Ours, the definition of the filter | BSD-2-Clause | 16-bit fixed-point numbers, a sum in 64 bits, a line of samples moved along | ported | Written with the SMLMicro program |
| nsieve-bits | Ours, after the subject of SunSpider's `bitops-nsieve-bits.js` | BSD-2-Clause | Single bits of an array of words | ported | Written with the SMLMicro program |

## Tier 7: common kinds of work

Small programs, each for one kind of work that programs do often and the
tiers above leave out: tables with keys, text, numbers as text, search, small
interpreters, running filters, recursion and series. A kernel of tier 6 is one
computation; these combine several operations of the language and its Basis.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| recursive | SunSpider `controlflow-recursive` [P8] | BSD-3-Clause | Integer calls: Ackermann's function, Fibonacci numbers, Tak | ported | Written from the JavaScript |
| partial-sums | SunSpider `math-partial-sums` [P8] | BSD-3-Clause | Doubles, `sin`, `cos`, `pow` | ported | Written from the JavaScript |
| fasta | SunSpider `string-fasta` [P8] | BSD-3-Clause | Substrings, texts of characters drawn from a table of frequencies | ported | Written from the JavaScript |
| cube | Ours, from the algorithms: rotation matrices and Bresenham's lines. SunSpider's `3d-cube` [P8] does this work, but states no license | BSD-2-Clause | Doubles in 4 by 4 matrices, `sin`, `cos`, lines into a grid | ported | Written with the SMLMicro program |
| astar | Ours, from Hart, Nilsson and Raphael's algorithm (1968). Kraken's `ai-astar` [P9] does this work, but states no license | BSD-2-Clause | A grid of nodes, records with mutable fields, an open list | ported | Written with the SMLMicro program |
| hash-table | Ours | BSD-2-Clause | A growing table with integer keys and with text keys: insert, look up, delete | ported | Written with the SMLMicro program |
| text-build | Ours | BSD-2-Clause | A long text built from pieces | ported | Written with the SMLMicro program |
| number-text | Ours | BSD-2-Clause | Integers and doubles to text and back | ported | Written with the SMLMicro program |
| sensor-filter | Ours | BSD-2-Clause | Running median and moving average over integer samples | ported | Written with the SMLMicro program |
| bytecode | Ours | BSD-2-Clause | A loop that dispatches on the instructions of a small stack machine in an array | ported | Written with the SMLMicro program |

## Tier 8: component interfaces

A view is a tree of elements that a program makes afresh at each change of its
state. The tree is compared with the last one, and what differs is changed in
what is shown, a document for all but `minireact`. No other tier compares trees
or finds children by key.

| Benchmark | Source | License | Needs | Status | C version |
|---|---|---|---|---|---|
| minireact | Hermes `MiniReact.js` and its form `App.js` [P11] | MIT | Datatypes for elements, components and hosts; mutable fibers linked three ways; hooks whose setters are closures; keyed children; text built from many parts | ported | Written from the JavaScript, with fibers changed in place |
| rows | Written after the operations and the page of js-framework-benchmark [P13], with React's algorithm for keyed children [P12] | Apache-2.0 for the page, BSD-2-Clause | Keyed rows created, moved and removed; a hash table of children; parts that are skipped by comparing their properties | ported | Written with the SMLMicro program |
| todo | Ours, after TodoMVC's specification [P14] | BSD-2-Clause | A state of nested records and lists rebuilt at each event, handlers that hold closures, text trimmed and compared | ported | Written with the SMLMicro program |
| feed | Ours | BSD-2-Clause | A datatype of posts that holds posts, components in components, a window that moves over a vector | ported | Written with the SMLMicro program |
| grid | Ours | BSD-2-Clause | Many comparisons for each change: 140 cells, of which one to three change | ported | Written with the SMLMicro program |

The four that share the library count the elements they compare, the nodes they
insert, move and remove and the texts they change. `minireact` has no document
and writes its tree as text; it counts the components it renders, the fibers it
makes and keeps, the texts it changes and the updates it runs. The counts are
part of the check values.

## Porting rules

Design section 16 gives the rules; these are the mappings that recur:

- An object with fields is a record whose mutable fields are `ref` cells.
- A polymorphic method is a datatype with a match in SMLMicro and a function
  table in C, each its language's idiomatic form, as AWFY's guidelines ask.
- A closure that assigns a variable of its scope captures a `ref` cell, as
  AWFY's Java port does with one-element arrays.
- An exception used for control flow becomes an `option` or `result`
  return; the C version returns the same status.
- Object identity, which SMLMicro does not offer, becomes an integer id
  field; AWFY's identity dictionaries already hash such an integer.
- An array lives on the heap, whatever its length, as in the source program.
  A region holds data only where a benchmark is about regions.
- Problem sizes on a board fit the benchmark app's reservations there. Where the
  suite has a check value at that size, it is checked; otherwise the
  reference evaluator, the compiled program and the C version must agree
  on the output checksum.

## Cut from the proposal

- CoreMark: not a language test (owner, 16 December 2026).
- Octane Gameboy: GPL-2.0, about 500 KB of emulator, and what it measures
  is dispatch, which tiers 1 and 5 cover.
- Octane zlib: its benchmark is zlib compiled by Emscripten, not portable
  source; inflate in tier 5 replaces it.
- Octane EarleyBoyer: generated by scheme2js with no license in its header;
  Boyer comes from the SML/NJ suite instead, and the Earley parser has no
  other source.
- Octane RegExp, CodeLoad, TypeScript, PdfJS (GPL-2.0) and Mandreel: they
  measure a JavaScript engine's own libraries, parser or compiled-code
  handling.
- Kraken audio-beat-detection: its beat detector is LGPL-3.0 or later, and the
  transform it rests on is in tier 6.
- SML/NJ nucleic: floating point is covered by other members, and
  nucleic adds about 3,000 lines of constant data and no construct the
  others lack.
- SML/NJ mazefun, minimax and the remaining programs: covered by Life,
  Boyer and Knuth-Bendix.

## Gaps of the 0.1 language the set shows

Recorded so that a reader of a result knows what a port had to change.
None of them is a request for new language work.

- No exceptions: Boyer, Knuth-Bendix and Json use them for failure or
  backtracking; their ports return `option` or `result`.
- No reference identity and no polymorphic equality: DeltaBlue and Havlak
  compare objects by identity, and Life compares pairs with `=`; ports add
  ids or write the equality out.
- Texts: Boyer's function symbols are numbers, and Crypto's hexadecimal text
  and ui's labels are vectors and lists, written without `String`.
- No reading of a real number from text: number-text has its own reader.
- No square root: nbody, spectral-norm, CD and RayTrace wait for it.
- No identity of values: a component that skips an unchanged part compares its
  properties by value, or by a number that counts the changes, where React
  compares references.
- No update of one field of a record: the component interfaces write every
  field again for each event.
- No mutable global state: AWFY's shared constants become top-level
  constants or are passed along.
