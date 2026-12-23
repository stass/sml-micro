# 14 Firmware integration

An SMLMicro engine is a library inside a firmware image, or inside a program on a POSIX host (section 21), that somebody else owns. This section is the contract between the two, the same for both: the C interface, the ports, how C code calls a service, and what the engine tells the host about health, sleep, boot and storage.

## C interface

```c
size_t        smlm_required(const smlm_config_t *cfg, smlm_memory_class cls);
smlm_err      smlm_size_arenas(smlm_arena_t arenas[], size_t count,
                               const smlm_config_t *cfg);
smlm_err      smlm_init(smlm_engine_t **out, const smlm_arena_t arenas[],
                        size_t count, const smlm_config_t *cfg,
                        const smlm_port_t *port);
smlm_err      smlm_verify(const void *image, size_t bytes,
                          void *scratch, size_t scratch_bytes);
smlm_err      smlm_load(smlm_engine_t *e,
                        const smlm_catalog_entry_t selection[], size_t count);
smlm_err      smlm_start(smlm_engine_t *e);
smlm_result_t smlm_run(smlm_engine_t *e, uint32_t fuel, uint64_t deadline);
void          smlm_request_stop(smlm_engine_t *e);
bool          smlm_post_isr(smlm_engine_t *e, uint32_t queue,
                            const smlm_event_t *event);
smlm_err      smlm_stop(smlm_engine_t *e, smlm_app_id_t app);
void          smlm_health(const smlm_engine_t *e, smlm_health_report_t *out);
size_t        smlm_snapshot(const smlm_engine_t *e, void *buffer, size_t bytes);
```

The caller owns the RAM and the image bytes for the engine's lifetime. The runtime never calls `malloc`.

**The runtime as C.** The portable runtime is freestanding C23. It has no heap allocator: its memory is the arenas and the buffers that a call hands it. It uses no C library beyond the freestanding headers and `memcpy`, `memmove`, `memset` and `memcmp`, which the toolchain or the port supplies, and no stdio. It has no mutable object of static storage duration, so its `.data` and `.bss` are empty: all state is reached through the engine pointer or the arguments of the call. A port may keep statics, because an interrupt handler has no argument to carry a pointer. The runtime recurses only through tail calls that the compiler must turn into jumps (section 9: no C recursion implements a call; the only `musttail` cycle the design plans is the tail-call dispatch strategy of section 9), and uses no variable-length array and no `alloca`, so its native stack has a static bound. Every global symbol begins with `smlm_`. This buys several engines in one host process, which the tests and the fuzzers use; a runtime image that is read-only apart from the arenas; one engine per core later; and an engine whose whole state is in its arenas, which is what lets a raw dump be decoded (section 17). The link asserts that `.data` and `.bss` are empty, a symbol check rejects a global outside the prefix, and a static check rejects recursion.

**Building the runtime.** The runtime is built by clang, at the floor the plan's toolchain table names, and by no other compiler: the project chose clang for the code it generates for the interpreter. The runtime's build refuses any other compiler and any clang that does not compile the C23 the runtime uses. What it produces, for a device or for a POSIX host, is a static library of native code for one CPU and ABI. A host builds its own code with its own toolchain, which may be another compiler or an older one, and links that library: the Zephyr build of the Alif E8 compiles Zephyr and the port's glue with the GCC of Alif's SDK, and never compiles a runtime source, and a program on a POSIX host is built by whatever C or C++ compiler its platform has (section 21). What a host compiles of ours is the interface header `include/smlmicro.h` and the glue of its port, and both are plain C that compiles as C99 and as C11, the standards of the oldest supported host (Alif's Zephyr defaults to C99: `zephyr_alif` at `70e2551a`, `Kconfig.zephyr` line 392); the header also compiles as C++11 and later, with C linkage. A test compiles the header alone under each. Because the library is native code, no link-time optimization of the host reaches into it.

The runtime's build for a host takes every flag that decides the ABI from that host's build, the one source of them: the CPU (`-mcpu`), the procedure-call standard and floating-point ABI (on Arm, AAPCS with hardware or software floating-point arguments), byte order, relocation model, and any option that changes the size of a type, its alignment or the packing of structures. Each interface structure has fixed-width members only, no enumeration type crosses the interface, and the header asserts each structure's size, alignment and member offsets for the target it is compiled for, in a form a C99 compiler checks, so a host whose flags change a layout fails to compile. The runtime's calls of `memcpy`, `memmove`, `memset` and `memcmp` and of the compiler's helper routines, which on Arm are the `__aeabi_` functions of the Arm run-time ABI, resolve at the final link to whichever library the host links, the host toolchain's or the runtime toolchain's. A floating-point helper is a numerical dependency as well as an ABI one: it computes float steps, and the ABI does not promise section 9's results (section 9, "Every implementation gives these results"). Each supported build, a port with its core configuration and the toolchain that makes its final link, therefore qualifies the floating-point helpers it links: the float vectors of section 9 run on its firmware as linked, and for an operation whose helper fails them, that build's runtime computes the operation with its own correctly rounded C, selected when the runtime is built. The symbol check compares the runtime's undefined symbols with an allow-list of its build: what the build's compiler references for code with no floating point (the four functions above under the names it gives them, such as `__bzero` on macOS or `__aeabi_memclr4` on Arm, the integer helpers, and the stack protector's symbols where the compiler enables one), and of the floating-point helpers only those its build qualified, so a call of `sqrt` or of an unqualified floating-point helper fails the build. What no compile-time assert sees, a calling-convention or floating-point mismatch that leaves layouts alone, or an instruction the host's CPU lacks, is the integration's obligation: the board suite runs the linked firmware of each port.

**Types.**

```c
typedef uint32_t	smlm_err;		/* SMLM_OK or an SMLM_ERR_ constant */
typedef uint32_t	smlm_memory_class;	/* an SMLM_MEMORY_ constant */

#define	SMLM_NEVER		UINT64_MAX	/* no deadline, no wake time */
#define	SMLM_ARENA_ALIGN	8

struct smlm_arena {
	void			*base;
	size_t			 bytes;
	smlm_memory_class	 memory_class;
};

struct smlm_config {
	uint64_t	period;		/* ticks in a period, below 2^62; 0: none, and then nothing has a cap */
	uint32_t	fast_bytes;	/* room for what smlm_load reserves in each class */
	uint32_t	normal_bytes;
	uint32_t	apps;		/* app slots */
	uint32_t	queues;		/* producer rings */
	uint32_t	queue_records;	/* records in each ring, a power of two */
	uint32_t	service_cap;	/* fuel per period for service turns; 0: no cap */
	uint32_t	options;	/* SMLM_OPTION_SINGLE_STEP */
};

struct smlm_port {
	void		*ctx;
	uint64_t	(*now)(void *ctx);
	void		(*alarm)(void *ctx, uint64_t at);
	bool		(*trace)(void *ctx, const void *bytes, size_t count);
	void		(*poll)(void *ctx, uint32_t spent);
	uint32_t	tick_hz;
};

struct smlm_result {
	uint64_t	wake;		/* 0: runnable; else a tick count or SMLM_NEVER */
	uint32_t	reason;		/* an SMLM_RUN_ constant */
	uint32_t	spent;		/* at most the grant */
	uint32_t	needed;		/* 0 unless the reason is SMLM_RUN_GRANT */
	uint32_t	unused;		/* 0 */
};
```

No enumeration type crosses the interface, because the size of an enumeration type is implementation-defined and a firmware and a runtime built with different settings would disagree on a structure's layout. For the same reason no structure has padding that depends on the target beyond what the width of a pointer fixes: a 64-bit member sits at a multiple of 8 and a structure with one ends at a multiple of 8, by an explicit member where needed (`unused` above), since clang for 32-bit x86 Linux aligns a 64-bit member in a structure to 4 (Homebrew clang 23.1.7, `-target i386-unknown-linux-gnu`: a structure of one `uint64_t` and three `uint32_t` is 20 bytes) and Arm to 8. A member, a parameter or a return value that carries a code is a `uint32_t` under a typedef, the names are enumeration constants, and the header asserts the size of each structure. The engine copies the configuration and the port structure when it is initialized. The three `_bytes` members are capacity that the host states; an app's weight and cap come with its manifest, which its policy admits or refuses unchanged (section 10). The configuration also names the table of kinds and the table of devices that the board or host build generates (section 13); a device instruction is admitted against the first, and policy's bindings name entries of the second. `smlm_init` records the digest of the board or host manifest the port was built from; the `init` record of a trace carries both, so a load admits against an environment a replay can name (section 10, "The load in a trace"). Gate G8b settles the members that carry them, with the manifest's tables.

**Memory classes and arenas.** The host supplies at most one arena per memory class. `smlm_required` gives what the engine places in each class, and `smlm_size_arenas` gives the size of each arena for the set of classes the host supplies, the size `smlm_init` checks it against, so the rule below lives in the engine alone: `fast` for process blocks that should sit in the core's fastest data memory, such as tightly coupled memory, and `normal` for the other process blocks and engine tables. No arena holds a device's buffers: each driver owns its storage, outside the arenas (section 13). `normal` is required. Without a `fast` arena, what would be placed in `fast` is placed in `normal`, which must then hold what `smlm_required` gives for both; `smlm_size_arenas` refuses a set of classes as `smlm_init` would. An arena is one contiguous range whose base is a multiple of `SMLM_ARENA_ALIGN`. A process block is contiguous inside one arena; the manifest names the class of each process class. The engine structure is at the base of the `normal` arena, followed by the app table and the queues. Every later reservation is taken from the front of what is free in the arena of its class, in the order of the calls of `smlm_load`; a load that fails gives back exactly what it took, and a block the engine keeps is neither moved nor reused for the life of the engine. Placement is therefore a function of the configuration and the order of loads. `smlm_required` returns a multiple of `SMLM_ARENA_ALIGN`, so the sizes of two classes add without padding when one arena holds both, and `smlm_init` checks that sum for overflow. It returns `SIZE_MAX` for a null configuration, for a class that is not defined and for a configuration whose size overflows.

**Reservation.** A load reserves through one funnel of the engine, which commits or rolls back whole. The load states what it needs in each class before anything is taken: the blocks it keeps, and admission's working memory (section 9), which sits in `normal` for the call alone. The funnel checks that demand whole against what is left, takes all of it or none, and lets the load fill its blocks; if the load then fails, the funnel gives back everything it took and fills no app slot, and otherwise it keeps the blocks, gives back the working memory and fills the slot. Since the marks it returns to are its own, taken in the same call, no load can give back the engine's tables or another app's block. Each class is held to its share of the configuration, `fast_bytes` or `normal_bytes`, exactly as configured and whatever the size of its arena: the padding that rounds an arena up to `SMLM_ARENA_ALIGN` is not available to reservations, and a block's size rounded up to that alignment must fit in what is left of the share. `fast` demand placed in `normal` counts against `fast_bytes`. A capacity decision on a layout that is otherwise valid, with arenas and images that do not overlap, therefore does not depend on the size of an arena: a load that succeeds on arenas of exactly the sizes `smlm_required` gives succeeds on larger ones, and one that fails fails on every arena. (Growing an arena over the bytes of an image makes the layout invalid, which `smlm_load` refuses, as "Who owns the memory" below states.) Every block is cleared when the funnel hands it out, so no block that a reader reaches through the engine holds what the host or a failed load left there; free space past the last block is not cleared, and a raw dump of an arena may show it; the cost is one write of each reserved byte at load, on a path that runs once per app.

**Initialization.** `smlm_init` checks in this order and returns the first refusal. On a refusal it has written nothing to the arenas and `*out` is unchanged. On success it has zeroed the engine structure, its tables and the queues.

| Code | Refused when |
|---|---|
| `SMLM_ERR_CONFIG` | `cfg` or `out` is null; no app slot; a queue size that is not a power of two, when there are queues; a service cap that is neither zero nor at least `MAXSTEP`; a cap with no period; a period of 2⁶² ticks or more; an option bit that is not defined; a size, or a sum of sizes, that overflows |
| `SMLM_ERR_PORT` | `port`, `now` or `alarm` is null, or `tick_hz` is outside 1,000 to 1,000,000,000 |
| `SMLM_ERR_ARENA_CLASS` | More than two arenas; `arenas` is null, which counts as none; a class that is not defined; two arenas of one class; no `normal` arena |
| `SMLM_ERR_ARENA_ALIGN` | A base that is null or not a multiple of `SMLM_ARENA_ALIGN` |
| `SMLM_ERR_ARENA_OVERLAP` | An arena shares a byte with another arena, with the array of descriptors, with the configuration, with the port structure or with `*out`; the port's `ctx` points into an arena; or a base plus its size wraps |
| `SMLM_ERR_ARENA_SIZE` | An arena is smaller than `smlm_required` gives for what it must hold |

Each gate names the refusals of the calls it settles, in this form.

**Loading and starting.** `smlm_load` takes the selected catalog whole: it loads the required entries, then the optional ones, each binding decided when the later of its two apps is admitted (section 10, "Load"). It returns the first refusal in the one order that `spec/budget` states over the rules of `spec/image` and its own; the table gives what each code covers, not the order. A refusal of the call, of the selection or of a required entry, its bindings included, refuses the call: the engine is left as it was immediately before the call, except that `smlm_health` reports the refusal, with the entry's number (zero for a refusal that names no single entry), the rule and its place. A refusal of an optional entry or of one of its bindings leaves that app out, every binding to it closed, reported by `smlm_health` with the same three facts, and the call goes on. The call writes no memory of the host and calls nothing outside the engine.

| Code | Refused when | Of |
|---|---|---|
| `SMLM_ERR_STATE` | A selection was loaded already, or `smlm_start` was called; nothing is read | The call |
| `SMLM_ERR_CATALOG` | `selection` is null with a count above zero; the count of a policy list is past its bound; a number is zero, above 65,535, repeated or one the manifest gives an endpoint; a device is bound twice; the policy does not agree exactly with the image (a need without one binding, a binding without one need or of another kind, a route without one binding, a binding that names no route); a quota, the weight or the cap is above its ceiling, a cap the manifest leaves out under a finite ceiling included; the app has a cap and the configuration no period; a binding names no service of its target app whose mailbox carries a canonical form, or no endpoint of the manifest, or `spec/codec`'s binding decision on its two forms is `address_on_route` or `forms_differ` | The selection; or the entry, for a policy rule or for a binding the entry completes |
| `SMLM_ERR_STORAGE` | The entry's range wraps or shares a byte with an arena; no byte of it is read | The entry |
| `SMLM_ERR_IDENTITY` | The digest of the range is not the entry's | The entry |
| `SMLM_ERR_IMAGE` | A rule of the image's header or body (section 10, "Verification") | The entry |
| `SMLM_ERR_CAPACITY` | More entries than app slots; the demand exceeds what is left of a class's share | The call, for the count of entries; else the entry |

`smlm_start` refuses nothing. It makes one change for each admitted app that has not been stopped, and a second call does nothing. `smlm_stop` refuses with `SMLM_ERR_NO_APP` a number that names no admitted app; a stop before `smlm_start` leaves the app out of the start, and a second stop of an app does nothing.

**Who owns the memory.** From the return of `smlm_init` the arenas belong to the engine: the host neither reads nor writes them, and reaches their content only through the interface. An arena is storage that the host uses for nothing else while the engine owns it, such as a region reserved by the linker script or a static array. The descriptors, the configuration, the port structure and `*out` lie outside every arena, which the overlap check enforces, and the first three need not outlive the call. The engine keeps the port's `ctx` as a pointer and never follows it: what it points to, and whatever the port's functions reach through it, is the host's, lies outside every arena, and stays valid until the engine has ended and its arenas are quiet. The host owns the storage of each image and designates its exact range in the catalog (section 10). The bytes lie outside every arena, and `smlm_load` refuses an image that shares a byte with one. Before the first check of the image the host establishes that nothing can change or replace its bytes or make them unreadable while they are lent, whatever could write them: the host's code, another core, a DMA transfer or another bus master, or an update. When `smlm_load` returns, the engine holds the ranges of the admitted apps until it ends, and no other range; stopping or restarting an app changes nothing, entries may designate one image or overlapping ranges, and a range the call read for an entry it did not admit is the host's again at the return. Admission reads the bytes more than once, and the interpreter, collector and codec rely on facts it established, so a byte that changed afterward would be run unchecked, with the reach of a native memory error. Every one of these changes of ownership requires the arenas to be quiet ("Ports" below).

**Lent storage is untyped bytes.** Whatever type the host declared storage with that it lends the runtime, an arena or the storage a runtime interface takes from its caller, the runtime treats it as bytes and places structures of its own in it. ISO C leaves reading a declared object through another type undefined (C11 6.5 paragraphs 6 and 7; C23 keeps the rule), and the usual firmware arena has a declared type: a static array has one, and a linker-script symbol may. The runtime is therefore built without type-based alias analysis (`-fno-strict-aliasing`), every runtime source in every build, and its correctness does not depend on the type, if any, that the host gave the storage. The cost is the alias analysis the compiler gives up inside the runtime; the interpreter loop keeps its hot state in locals, so that a step loses no load to it. A host links the runtime as native code ("Building the runtime"), so a host's link-time optimization cannot re-enable strict aliasing for it. A clang build that compiles runtime sources into its own link-time-optimized program must keep the setting for them, and whether clang does is unverified (`runtime_without_strict_aliasing`).

**Running.** `smlm_run` returns for one of five reasons. Section 11 gives the loop, which tests them in this order.

| Reason | When | `needed` |
|---|---|---|
| `SMLM_RUN_ENDED` | The engine's time has ended: its clock value is 2⁶² − 1 ("The end of the engine's time") | 0 |
| `SMLM_RUN_STOP` | A poll found the stop flag set | 0 |
| `SMLM_RUN_DEADLINE` | The clock value of the last observation is at or past `deadline` | 0 |
| `SMLM_RUN_IDLE` | Nothing is runnable | 0 |
| `SMLM_RUN_GRANT` | The unit that would run next costs more than what is left of the grant | The cost of that unit, from 1 to `MAXSTEP` |

In every case the result carries the fuel spent, which is never more than the grant, and a wake time (see "Sleep"). The end of the engine's time is the one state with a result of its own. Before `smlm_start` no process and no source can run, so nothing is runnable, and the reasons apply as they stand: a pending stop gives `SMLM_RUN_STOP`. An engine whose apps have all stopped is idle only when nothing is left to do for them, and its wake time is that of whatever is still outstanding. The host treats every return alike: it does its own work and calls again when the wake time says so. A wake time is valid until the host next calls the engine: a host that calls `smlm_stop`, a `post` or a `take` after a run calls `smlm_run` again before it sleeps. `smlm_stop` halts the app at the call, which is one bounded change: from its return no process of the app runs an instruction and nothing resolves to one. Ending its processes and the rest of the stop are work of the engine's later runs (section 11); a separate event reports its completion. It ends no turn and reads no clock. `smlm_post_isr` copies one fixed-size record into the ring of the queue it names and publishes it. It returns false, and the ring counts a loss, when the ring is full. It returns false and counts nothing for a queue number outside the configuration, which has no ring to hold a count. Only `smlm_post_isr` and `smlm_request_stop` may be called from an interrupt handler.

## Calling a service from C

Existing firmware talks to an app the way another app would: through a service and a route. For a service that the manifest marks as reachable from the host, and for a route bound to a host endpoint, the build generates a C header from the message schema.

| Generated function | May be called from | Use |
|---|---|---|
| `smlm_<service>_post (engine, &message)` | The engine thread, between calls of `smlm_run` | Makes an observation (section 11), then performs the send and returns its outcome, as `send` does. The host keeps the message, and every range the message references, readable and unchanged from the call to its return, since a message that changes during the walk can reach its receiver with parts from two moments. A message that fails a check of the walk, a text that is not UTF-8 among them, is refused with an outcome of its own and nothing written, where `send` faults its process (section 12). |
| `smlm_<service>_enqueue (queue, &message)` | Any task | Copies the message, its variable-length fields included, into a bounded inbound queue and returns whether the queue took it; the caller's memory is read during that call alone. The engine performs the send when it next runs, checking and encoding the queue's own copy. A send that then fails is counted per service. |
| An event kind for `smlm_post_isr` | An interrupt handler | Posts a fixed-size record. |
| `smlm_<route>_take (engine, &message)` | The engine thread | Takes the next message that an app sent on a route bound to the host. |

Only one thread ever changes engine state. A message that crosses from another task is a copy in a queue until the engine thread takes it, and its variable-length fields are copied into the queue record, whose size the schema bounds. So `enqueue` can say that the queue accepted the message and cannot say that the mailbox did.

A request and its reply are two messages that carry a host-chosen identifier. The host applies its own deadline and can stop waiting at any time, because nothing in the engine is held on its behalf. A synchronous call from C into a pure, bounded SMLMicro function is later work.

## Ports

A port fits the engine to one host. It supplies the clock, the alarm, a trace sink in trace builds and the drivers behind the table of devices. The idle primitive and the doorbell are the port's own, and the engine neither calls nor sees them. A wakeup is a hint that work may be available. Every port rechecks state before sleeping.

| Call | Who calls it, from which context | What it does | What it may not do |
|---|---|---|---|
| `port.now(ctx)` | The engine, on the engine thread, once per observation | Returns the tick count | Block; call the engine, except as an interrupt handler may |
| `port.alarm(ctx, at)` | The engine, on the engine thread, inside `smlm_run` | Replaces the alarm; `SMLM_NEVER` disarms | The same |
| `port.trace(ctx, bytes, count)` | The engine, on the engine thread, in trace builds; may be null | Stores one record of the replay trace; returns false when it has no room. A port has it from `smlm_init` or never: a replay trace starts there (section 11), so no call attaches a sink to a running engine | The same |
| `port.poll(ctx, spent)` | The engine, on the engine thread, in trace builds, before each poll of the stop flag, the engine's before a call and a worker's at a draw alike (section 11), with the fuel the run has spent, which names the poll because no two polls of a run share it; may be null | Whatever a test or a replay does at that moment, such as requesting the stop that a trace recorded there; it learns the fuel alone, and must not read the engine or its processes, whose saved state inside a call is that of the call's start | The same |
| `smlm_request_stop(e)` | The alarm's handler, any interrupt handler, any thread | Sets the stop flag | Be called once the arenas are being made quiet |
| `smlm_post_isr(e, queue, event)` | The one producer of that queue | Copies and publishes one record | Run for one queue in two contexts at once: on two cores, or in a handler that preempts another |
| `smlm_run` and every other call | The engine thread | | Be called from inside a port function or a driver's function |

A port function may call the two functions that an interrupt handler may call, and no other. An interrupt can arrive while any of them runs, so the engine is built for exactly that. The engine thread is whichever thread makes the calls of the last row: calls that change one engine are never concurrent, and a host may make the next one from another thread when it orders that call after the previous call's return, as a lock or a thread join does, because the runtime keeps no record of threads (section 21). Each port function has a worst duration that the board measures, and the stop bound counts it (section 16).

**The clock.** `now` returns a 64-bit count of ticks that never decreases, never wraps and stays below 2⁶² − 1 for the life of the engine; a port whose hardware counter is narrower extends it. A narrower counter needs no extension when it cannot wrap within the time the device can be powered: one that software cannot raise, that starts at zero when the device powers on, and that wraps only after a longer time than that, such as 52 bits of microseconds (142.7 years), is zero-extended. At the largest `tick_hz` the limit of 2⁶² − 1 is 146 years from a count that starts at zero, and longer at every smaller one. The engine treats a reading at or above 2⁶² − 1 as that value, which ends the engine's time ("The end of the engine's time"), and nothing it computes wraps. The count advances at `tick_hz` ticks per second of real time, a constant of the port, keeps counting in every sleep mode in which the engine stays initialized, and does not depend on the CPU frequency. Every time that crosses the interface is an absolute tick count on this clock, and `SMLM_NEVER` means none. The engine calls `now` once per observation and at no other time, and keeps the larger of the reading and its previous one. In logical time the clock is whatever the schedule says (section 17).

The engine converts time in one direction. A duration from a manifest becomes ticks once, at load, with checked arithmetic and rounding up; the image format bounds every duration so that none reaches 2⁶² ticks at any tick rate an engine admits (section 10, "Where each check runs"), so the conversion refuses nothing. A program's duration is a non-negative count of microseconds in 64 bits, and the step that takes it converts it, rounding up as well: the one that starts a timer, and the one that makes an instant, a clock value, of a duration counted from the engine's clock value. In a program that step is `Time.deadline`. It is also how a program reads the clock, with a duration of zero, as `Time.reached` does, and it refuses nothing: a program can hand it any 64 bits, which it reads unsigned, and a product or a sum past the range saturates as below, for a timer's duration and due time as for an instant. A step that is handed an instant reads it unsigned as well, and one past the range is its end. So the reading a program sees is the last observation's, an intake of the replay trace, never a second reading of the port. A deadline is a clock value plus a duration, and a period boundary is a clock value plus at most a period, so the sum is below 2⁶³ and none wraps. The end of the current period is only ever compared with the clock value and stays that sum. One rule bounds the rest: a time that is acted on or handed out, a wake time or an instant, saturates at 2⁶² − 1, a value the clock may read and to which the engine clamps a higher reading, so none equals `SMLM_NEVER`. The deadline that the host passes to `smlm_run` may be any value, and one that the clock does not reach means what `SMLM_NEVER` means. Ticks are never converted back: an arrival time and an age are clock values (section 12), reports give ticks, and the host has `tick_hz`. **A duration starts at the engine's clock value**, which is the reading of the last observation and so can be older than the operation that starts the duration, by at most the time of one turn and of the mandatory work that follows it. Rounding never makes a timeout early; the age of the reading can, by that much. The board measures the longest time between two observations, and the planning report states it beside the timeouts it lists.

**The end of the engine's time.** The time of an engine whose clock value has reached 2⁶² − 1 has ended. Every other statement of this design about a run, what is runnable, wake times, polls and the `STOP` result, holds for an engine whose time has not ended. The end of its time is not the end of the engine ("Quiescence"): the engine keeps its arenas and every ownership it holds until the host gives them up as it gives up any engine. The run whose observation leaves the value there returns `SMLM_RUN_ENDED` at once, keeping the units it committed before that observation, and every later run returns `SMLM_RUN_ENDED` at its entry observation with nothing spent; the wake time is `SMLM_NEVER`. That the time has ended is the clock value itself, which never decreases, so the engine keeps no state for it, and no app can bring it about, because only the port's clock moves that value. At that value nothing runs and nothing falls due: no unit commits, no scope opens, and what is outstanding, processes, open scopes with their loans, halts not carried out, records in rings, stays as it was, so a deadline that saturated is never acted on early. The other calls keep their contracts, and nothing they leave runs. The host's recourse is the one it has for any engine it gives up: it makes the arenas quiet ("Quiescence"), which completes or aborts every transfer into a lent buffer, then initializes the engine again or resets the device, and the outstanding work is abandoned as at any reset. No orderly retirement is owed past the clock's range, which is at least 146 years of engine time ("The clock"): only a clock that breaks its contract, or a schedule that sets the clock there (section 17), ends an engine's time.

**The alarm.** The port has one alarm, and the engine owns it from the entry of `smlm_run` to its return. After `alarm(at)` returns, once the clock reaches `at` the port calls `smlm_request_stop`, as soon as its interrupt latency allows, and at once if `at` has already passed. One function, `arm`, holds the rule: the alarm is armed for the run's deadline. It calls the port only when that differs from what is armed, and the engine calls it before every call of a worker that hands out fuel; nothing else arms. The run's deadline is the only one the alarm serves, since no scope has a deadline (section 13), so the rule holds at every call of a worker, however much fuel a call spends. The engine disarms before it returns, and a run that hands out nothing does not touch the alarm. A firing carries no information: it sets the stop flag, the run returns, and the next entry's observation reads the clock. A firing that is stale, early or left from an earlier setting costs at most one run that returns at once.

**The queues.** Each producer has its own ring of fixed-size records in the `normal` arena, so a handler never waits for another. A ring has one producer at a time: the port serializes the calls of `smlm_post_isr` for one queue, across cores as well as across interrupt priorities. Three words of a ring are read by one side and written by the other, each a 32-bit atomic whose accesses never wait: the build asserts it lock-free, or, on a core with no exclusive access instructions, links access functions that the port supplies and that never wait (section 23). None is ever updated by a read-modify-write in a handler.

| Word | Written by | Read by | Rule |
|---|---|---|---|
| Published index | The producer, after it has written the bytes of the record, with a release store | The engine, once per observation, with an acquire load | The engine reads only records below the value it loaded, so it reads only bytes that were complete before the store |
| Released index | The engine, when the tranche that consumed a record has finished with its bytes, with a release store | The producer, with an acquire load, before it writes | The producer writes a slot only when the ring is not full, so it never writes a slot the engine may still read. No reference into a slot outlives the tranche that released it. |
| Loss count | The producer, when it finds the ring full | `smlm_health`, when asked | It stops at 2³² − 1. No decision of the engine reads it, so it is not an intake, and an observation does not read it. |

The indices are free-running 32-bit counts that wrap, and every comparison of two of them is one unsigned subtraction. The ring holds the published index minus the released index, modulo 2³², which is between zero and the capacity. It is full when that difference equals the capacity, and the producer writes only when it is less. The capacity is a power of two, so at most 2³¹, and a slot is an index modulo the capacity on both sides of a wrap. What an observation admits is the published index it loaded minus the one it loaded before. The stop flag is the fourth such word: a requester stores it, a poll loads it, and only the return path of `smlm_run`, on the engine thread, exchanges it. The exchange reads the latest store in the flag's own order, so a store is either consumed by it or left for the next run. The flag guards no other data, so none of the three operations needs an ordering stronger than relaxed. Ordering decides which run consumes a request, not how soon a poll sees it: a poll sees a request that happens before it, and a port that accepts requests from another core or thread states how long such a store takes to become visible to the engine's core, which the board measures and the stop bound counts (section 11, "The stop flag"). Whatever a driver's handler or thread writes for the engine to act on, the ready flag of a device and what its functions then answer (section 13), follows the same rule: complete before it is published, read at an intake and once for each decision, and recorded there in a trace build.

**The host loop.** On bare metal:

```c
for (;;) {
	port_doorbell_clear();
	result = smlm_run(engine, SLICE_FUEL, port_now() + SLICE_TICKS);
	if (firmware_work(engine))	/* true if it called the engine */
		continue;
	port_idle_until(result.wake);	/* returns at once if the doorbell rang or wake has passed */
}
```

The doorbell is cleared before the run, and the idle primitive tests it and sleeps atomically. Ringing it is a release and clearing it an acquire, or stronger, so whatever was made visible before a ring that the clear removes happens before the run's observation, which therefore sees it; clearing can never discard a publication. Whoever gives the host loop something to do while it may be asleep rings the doorbell after making the thing visible: an interrupt handler rings it after it posts, so a post that lands after the engine's last observation keeps the host awake. A stop request interrupts a run; it does not wake a sleeping host. A requester that wants the loop's attention in either case makes its condition visible, requests a stop, and rings the doorbell, in that order, and the loop looks at its own conditions after every return. The return of `smlm_run` consumes the stop request, whatever its reason, so no order of the three can lose the condition: the loop sees it after the run that the request cut short, or the doorbell keeps the loop awake. A request that lands after the exchange on the return path is consumed by the next run's return instead, whether that run returns `SMLM_RUN_STOP` or for another reason (section 11, "The stop flag"), and the loop sees the condition after that return. The condition and the doorbell are the host's own objects, and the host makes them visible to its loop by its own means.

| Host | Event loop and sleep rule | Release |
|---|---|---|
| POSIX hosts | One engine thread. The port's own threads run the alarm and every system call that can wait, and signal as a driver's interrupt handler would (section 13). The loop above, waiting on the doorbell until the wake time. The operating system's monotonic clock, or logical time from a schedule. (Section 21.) | 0.1, on macOS, Linux and FreeBSD |
| Bare metal | The loop above: a bounded engine slice, then sleep until the wake time. Recheck the doorbell and sleep atomically with the BSP's race-free idle primitive. Interrupt masking stays out of dispatch. | 0.1 |
| Zephyr | One preemptible engine thread. Fixed `k_msgq` records posted with `K_NO_WAIT` from permitted ISRs, or a wake signal plus a reserved ring. Only the engine thread blocks when idle. The VM loop never runs on a shared workqueue. [H5] | 0.1, on the boards that section 3 lists for Zephyr |
| FreeRTOS | One statically provisioned engine task. An ISR-safe ring with a direct task notification as doorbell. The payload stays in the ring because notifications coalesce. Honor the port's interrupt priority limit, wake flag and ISR-exit yield. [H6] [H7] | Later |

**Floating-point state.** The runtime executes floating-point instructions on the engine thread, in the float steps of section 9 and the reference kernels of section 22, and no runtime code reads or writes a floating-point control or status register: that state is the port's. Before `smlm_init` the port enables the FPU where the core has one and sets IEEE 754's defaults, rounding to nearest with ties to even, subnormals kept and not flushed to zero, no trap, and it keeps them while the engine lives. The invariant is the environment, not the absence of an instruction: these modes hold at every boundary where another party can observe them, the start and end of every step, every port call and call of a driver, and every return of `smlm_run`. A save, change and restore of the control state that the compiler generates around one instruction, as some x87 conversions do on 32-bit x86, is allowed where the inspection of generated code (section 16) finds it restoring within the step and the instruction's result independent of the modes it saved. A port function, a driver's function and an interrupt handler return with the control state as they found it. The status flags, IEEE 754's cumulative exception flags, are not part of that state: every arithmetic step may set them, the runtime never clears them, and on one engine thread they accumulate across apps. So no driver's function or port decision depends on the flags it finds on entry: one that needs them clears them first and reads only what its own work set. The port leaves disabled any interrupt that the core's floating-point exception outputs can raise [H1, page 13-248], so no app's arithmetic starts work in another context. The engine thread's floating-point registers survive interrupts and thread switches: on bare metal through the core's preservation of floating-point state on exception entry (section 15), and under Zephyr with `CONFIG_FPU`, plus `CONFIG_FPU_SHARING` when another thread uses floating point too, since without it only one thread may use the registers (`zephyr_alif` at `70e2551a`, `arch/Kconfig` lines 974–1010). A program on a POSIX host that runs the engine, `smlm` included, keeps every thread that calls the engine at the same defaults. A build for a core with no FPU has none of this state: the helper routines its build qualified, or the runtime's own routines, compute every float step, with the same results. The board suite runs the float vectors of section 9 on the firmware as linked, so a port that leaves a wrong mode set, or links a helper that breaks section 9's rules, fails them.

**Quiescence.** The arenas of an engine are **quiet** when nothing but the engine thread can read or write them and nothing can call the engine from another context. The engine cannot make hardware quiet. The port does, and quiet means all four of these:

1. No transfer by hardware is outstanding in either direction. Every DMA transfer that writes into the arenas or reads from them has completed or has been aborted, and the device has confirmed it or has been reset. A handler that has returned does not show this: a receive still in progress writes after it, and a transmit still in progress reads.
2. No publisher is running or can start. Every interrupt that posts or requests a stop is disabled at its source, no such handler is in progress on any core, and every other thread that could call `smlm_request_stop` has stopped doing so.
3. The alarm is disarmed, and its handler cannot reach the engine or its arenas. A port whose clock needs the handler to keep its time lets it run on, serving no engine.
4. No reference to the engine is left with a handler or a thread: the port has cleared every copy of the engine pointer it handed out.

The arenas must be quiet before `smlm_init`, which holds at power-on, after a warm reset, in which devices may still run while the startup code has reset every static, and before a second initialization. They must be quiet before they are initialized again, handed to other code, or lost to a sleep mode. A host that cannot make them quiet keeps them: it does not reuse or release the memory, and recovers by a reset of the device or of the system, after which the first case applies. A source is enabled only after `smlm_init` has returned and the port has stored the engine pointer for its handlers; records posted before `smlm_start` wait in their rings. No call ends an engine: it ends when the host stops calling it and its arenas are quiet.

**Quiet arenas are not quiet drivers.** A driver's storage lies outside the arenas (section 13), so the four conditions say nothing of it. A host that gives up an engine resets every device and keeps the table of devices, their storage and the native resources reserved for them until every reset has answered done; an accepted write is drained or its failure reported first, where the device's end policy says so. A driver that never answers is recovered as the arenas are, by a reset of the device or of the system.

## Health and the watchdog

The host owns the watchdog and the recovery decision. An engine that keeps returning from `smlm_run` is not thereby healthy: a parser may be receiving nothing, a service may be restarting in a loop, a process may be spinning. So the engine reports facts and the host decides.

`smlm_health` reports:

- scheduler progress: counters of dispatched turns and completed rounds, and whether any app is ready;
- service progress: the age of the oldest reset that is not done, of the oldest open scope, of the oldest signal not yet served, and of the oldest outcome that nobody has taken; each device that is unavailable, with the reason (section 13);
- for each process: its state (running, waiting, restarting, stopped), how its last incarnation ended (by returning, by a fault, which it names, or from outside), the age of the oldest item waiting in its mailbox, and its collection counters (section 6, "Collection counters"). An item is a message or a pending registration. A message's age counts from its arrival and a registration's from the firing that made it pending, wherever its marker lies in the ring;
- for each process class with a `heartbeat_ms`: whether that age exceeds it;
- one progress counter per app, which the app advances with `Process.progress ()` when it completes a unit of its real work;
- for each admitted app: its state in `spec/lifecycle` (admitted, running, restarting, stopped), whether it can run again, which is true while a process is live or a process restart or an app restart is pending, and whether it is quiet, with no cleanup outstanding (section 10, "What the host learns"). A host that waits for an app's program to finish waits until it cannot run again, an app waiting for its restart with every slot empty included, and one that ends in order waits for quiet as well;
- restart counts, escalations, apps that were stopped, the refusal of the last refused `smlm_load`, and optional apps left out at load with the refusal that left each out, one refusal value for both;
- event losses and quota high-water marks, and in trace and debug builds the overruns of device operations.

A heartbeat is a bound on responsiveness. It is not a signal that the process has to send. A process is late when an item has waited in its mailbox for longer than `heartbeat_ms`. An idle process with an empty mailbox is healthy, and a process that spins without receiving is late as soon as something is sent to it. Whether a process does useful work is a different question that only the product can answer, and the progress counter is for that: a parser advances it for each valid frame, and the host knows what rate to expect.

The time of an item is kept with it, in a message's record and in a registration's slot (section 12). It is the clock value of the engine's last observation when the item was written, all 64 bits of it, so an age never wraps. A message that the host posts between two runs does not carry the clock value of the last run: the post observes before it sends. An argument that a new process has not yet taken is an item like a message, with the time of its `spawn`. The oldest item is the older of the earliest pending registration and the first message in the ring, which lies behind at most one marker per registration slot, so a health read looks at the slots and at no more than one record header beyond their number, and decodes nothing. It looks only into the mailbox of a live slot. The age of the record at the head of the ring is not the answer: a marker can be used again by a later registration while an older message waits behind it.

| Situation | What the report shows |
|---|---|
| Healthy and busy | Turns advance, mailbox ages are small, progress advances |
| Healthy and idle | No app is ready, no item waits, nothing is outstanding |
| Overloaded | Turns advance, mailbox ages grow, sleeps on caps are counted |
| Stalled process | An item older than its `heartbeat_ms` |
| Running but useless | Ages are small and the progress counter is flat |
| Stalled service | The age of a reset that is not done or of an unserved signal grows |
| Recovery loop | Restart counts grow, then an escalation |
| Thrashing heap | Over a sampling interval a process's collection count rises quickly, with a mean of live words per collection close to its heap (high survival) or well below it (large reservations, such as a receive's for its largest message; section 6, "Collection counters"). Its app's progress slowing and its mailbox ages growing support the reading but need not appear |
| Stalled engine | `smlm_run` does not return. Only the host can see this. |

A typical host policy feeds the watchdog while none of the bad rows has held for longer than a recovery interval.

## Sleep

The engine needs no periodic tick. `smlm_run` returns one wake time. It is zero when something is runnable (section 11), and the host then calls again without sleeping. Otherwise it is the earliest time at which something can become runnable or reportable, or `SMLM_NEVER`. That time is the earliest of every wake source: timers, `receiveBy` deadlines, restart waits, the next period for an app or for service work that waits on its cap, and the heartbeat deadline of a process with a waiting item. Each source contributes the time at which it can next make progress. An owner that has work and waits on its cap contributes the next period boundary, whatever deadlines of its own have passed. A deadline that has passed and whose owner could run would have made the engine runnable. A heartbeat deadline that has passed has been reported and contributes nothing more. A wake time other than zero is therefore later than the engine's clock value, and a host that sleeps until it does not spin. Each source answers from the head of an order it keeps, so the wake time costs a fixed amount of work for each source and each app. With nothing pending, the engine need not be called until something is posted. Each driver also reports its own sleep constraint, the deepest sleep mode that its work in flight allows, so the host does not infer it from a count.

Time across sleep is defined by four rules. The port's clock is monotonic, keeps counting through sleep and does not depend on the CPU frequency; a port that changes frequency converts at the change and keeps armed deadlines absolute. An app's period allowance is replenished once, however many periods passed. A periodic timer that missed several ticks delivers one message with the missed count. Deadlines are absolute. A sleep mode that loses the arenas or makes the bytecode storage unreadable is outside 0.1: the host stops the engine before it and initializes it again after.

## Boot and update

In 0.1 images are bundled with the firmware and replaced with it by the product's existing update mechanism.

- **Quiescence first.** Before `smlm_init` the arenas are quiet in the four senses of "Ports" above: no transfer by hardware is outstanding in either direction, no publisher can run, the alarm is disarmed and no pointer to an earlier engine is left with a handler. Initializing an engine while a peripheral from the previous one still runs is outside the contract.
- **Validate, reserve, then activate.** `smlm_load` takes the selected catalog in one call, loads the required apps first and then the optional ones, each in the host's order, and starts nothing (section 10, "Catalog, load and activation"). `smlm_start` then activates the admitted apps, and no process or adapter runs before it. `required` means that the engine does not run without the app: if a required app cannot be admitted, the call is refused, nothing has run, `smlm_health` says why, and the host chooses a recovery start. An optional app that cannot be admitted is reported and left out; a route bound to it is closed, and its senders see `Closed` as they would for a stopped app.
- **Compatibility.** The loader checks each image's import ABI and cost profile against the runtime and its digest against its entry in the catalog built with the firmware, or on a POSIX host in the catalog of the images that the host program authorized (section 21).
- **Recovery start.** After repeated failures the host can load a subset of the catalog, for example a maintenance app only, into a fresh engine or into the same engine after a refused load. The subset is checked like the whole catalog, and a route of a selected app to an app the subset leaves out is closed (section 10, "The catalog and the selection"), so a maintenance app whose only route is the host's endpoint, or one whose other receivers are absent, loads alike. The crash record of the previous boot tells the host why.
- **Boot report.** The engine reports counts: the bytes of RAM it cleared, the image bytes it digested, and the apps admitted and left out. Neither `smlm_load` nor `smlm_start` reads the clock, so the time each takes, and the time to the first runnable process, are the host's to measure around its calls.

Updating one app independently, with rollback and state transfer, is later work.

## Persistent store

A process restart loses all ordinary state, so products need a standard place for calibration, configuration and identities. Most products already have a storage manager. `Store` is therefore a typed interface that binds to a storage service owned by the host. 0.1 ships the interface and a file backend for POSIX hosts, which keeps its records in a directory that the host program gives it and that no program's grant reaches (section 21), and no flash implementation of its own.

- Records are named, versioned and bounded in size. The bit syntax describes each version's layout.
- A record has one writing app, named in the board manifest, with a limit on write frequency.
- Reads and writes are asynchronous requests. A write completes with `Committed` and the new revision of the record, and only once it is durable.
- A read returns the value with its version and revision, or one of `Missing`, `Corrupt` and `Incompatible`. The three are distinct, and the app decides what a factory default is good for.
- After a reset during a write the record holds the old value or the new one, never a mixture. A reset can also fall after the write became durable and before `Committed` was delivered, so an app that must know reads the revision back.
- Integrity checking, wear, and the scheduling of erase and program operations belong to the backend.

In tests, the file backend can interrupt a write at each of these points.

## Security partitioning

On a target with TrustZone-M the reference deployment puts the engine, all process memory and the drivers it calls in the non-secure world. A secure service is reached through a device whose driver crosses the platform's secure gateway. The service validates buffer ranges and permissions itself, and an app holds only a device of its kind. Debug and update policy stay with the platform. An interpreter in the secure world and apps that distrust each other are outside 0.1.

