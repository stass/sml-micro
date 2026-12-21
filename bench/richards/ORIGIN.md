# Richards: origin

- **Source**: Octane 2.0, `richards.js` (bench/README.md, sources P2 and
  P6), a JavaScript version of Martin Richards' BCPL benchmark. The check
  counts are Are We Fast Yet's, `benchmarks/Java/src/richards/Scheduler.java`
  line 206 (P1), whose idle task is scheduled 10,000 times
  (`IdleTaskDataRecord.java` line 33); AWFY's code is not a source of the
  port.
- **Revision**: `chromium/octane` commit
  `570ad1ccfe86e3eecba0636c8f932ac08edec517`; archive SHA-256
  `c355dd9a37df421826f3d8028d89e8c8b58faa12a49da88fa2641788f9482fe7`, as
  design appendix C records; `richards.js` SHA-256
  `1246a64a24b931158bf01c24640343259fa74b0226e73bad630bd1f686aa0fa7`,
  the same from the archive and from the file fetched at that commit. AWFY
  at `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6` (archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`);
  `Scheduler.java` SHA-256
  `0a79fa254f1da5a06b69b0e5c2f10f1e65527e9c0be587835919c20f67d7befb`,
  `IdleTaskDataRecord.java` SHA-256
  `b88ee9a0a2baf6c6c3d47d315b3e60764a1c49f69a94cf3aa9c5242d12025a93`.
- **License**: BSD-3-Clause, the V8 authors' notice at the head of
  `richards.js`, which both files keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`), with
Octane's structure kept: the scheduler keeps the running block and its id
in `currentTcb` and `currentId`, each task kind's run is one function, and
the fields keep Octane's names.

- Both: the idle task is scheduled 10,000 times (`idleCount`,
  `IDLE_COUNT`; Octane's `COUNT` is 1,000), AWFY's size, and a run
  verifies AWFY's counts, 23,246 packets queued and 9,297 holds. Octane's
  own counts at 1,000, 2,322 and 928, were checked on the evaluator and
  the VM with `idleCount` set to 1,000. `innerBenchmarkLoop` returns 23246
  when every run verifies and -1 when one does not, where Octane throws.
- Both: a task has no scheduler field; the scheduler is passed to its run
  function as an argument. A packet's data starts as zeros where Octane's
  array starts `undefined`; every element is written before it is read.
- `richards.sml`: Octane's `null` is a nullary constructor, `NoPacket` and
  `NoTask`, so an empty link allocates nothing. Where Octane dereferences
  `currentTcb`, a `case` has a `NoTask` arm, which is never met and would
  end the run and fail its check. A packet, a task control block and each
  kind of task are records whose mutable fields are `ref`s (tracker
  `bench_mutable_object_shape`); a packet's data is an `int array` of
  four, Octane's `new Array(DATA_SIZE)`, and the scheduler's `blocks` an
  array of its own, as in Octane. A packet is passed as its value and its
  record where a function both stores it and changes it, since building
  the value again from the record would allocate. The four kinds of task
  are a datatype and `run` dispatches over them by `case`, the polymorphic
  `task.run`. A task's state is a `u32` of Octane's bits, and the idle
  task's seed a `u32` shifted and XORed as in Octane (it stays below
  2^16). Octane's loops, `addTo`'s, the worker's `for` and `schedule`'s
  `while`, are tail-recursive local functions.
- `richards.c`: written from the JavaScript. Each object Octane allocates
  (the scheduler, six control blocks, six tasks, eight packets) is
  `malloc`ed per run and freed at its end; the eight packets are recorded
  in a local array to be freed, as AWFY's C++ port records its objects
  (`object_tracker`). A packet's data and the scheduler's `blocks` are
  arrays inside their structs, as AWFY's C++ port has them (`std::array`
  in `richards.h`). A task is a struct whose first member is its run
  function, which each kind's struct embeds: the function table of design
  16's porting rule.

## Sizes and check value

- Harness: unit iteration, check 23246.
- Problem size: the idle task scheduled 10,000 times; 23,246 packets
  queued and 9,297 holds per run. The check value is 23246.
- Inner iterations: `innerIterations` in `richards.sml`, the first
  argument of `richards.c` (default 1). AWFY's `rebench.conf` runs 100.
- The VM spends 10,155,200 fuel per inner iteration (bench runner, every
  dispatch strategy); the native C program takes about 0.36 ms per inner
  iteration (macOS x86-64, clang 23 at `-O2`).

## Check

| Evaluator | VM | C |
|---|---|---|
| 23246, and 2322 at Octane's size | 23246 on the bench runner of each dispatch strategy, and 2322 at Octane's size; -1 with a hold count seeded wrong | 23246, also under ASan and UBSan |
