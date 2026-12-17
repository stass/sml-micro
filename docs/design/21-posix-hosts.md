# 21 POSIX hosts

## Decisions every reader needs

- **A host is a board.** macOS, Linux and FreeBSD on 64-bit processors are release targets of 0.1. Their port, the POSIX port, is a port like the E8's (section 14): it supplies the clock, the alarm, the trace sink and the drivers of a board manifest, the **host manifest**, whose devices are the console streams, the program's arguments, calendar time and the file system. The runtime, the instruction set, the image format, the cost profile and the compiler are the ones every target uses, and none of them knows that it runs on a host.
- **Authority comes from the host program, never from an image or a trace.** The host program, `smlm` or one that embeds the runtime, decides which images run and binds every grant. A program reaches a host service only through an import or a route that its app manifest requests and host policy grants (section 12, "Security"), and a file only through a directory or file grant that policy binds to a name the manifest declares. A program sees no environment variable, no current directory and no path outside its grants, and the port follows no symbolic link.
- **Nothing the engine calls can wait.** The port's functions and the host manifest's imports never wait. Every system call that can wait runs on threads of the port, which take the place of the interrupt tier of section 13: they complete transfers, publish their status and ring the doorbell. The engine stays single-threaded, and every native resource that a grant can use is reserved when its app is admitted.
- **Real time by default; a schedule as a mode.** `smlm` reads the operating system's monotonic clock and arms a real alarm. Under a schedule it answers every intake from the schedule, opens nothing and performs no I/O for the programs, which is how tests and replays run (sections 11 and 17).
- **The firmware interface embeds.** A C or C++ program embeds the runtime through `include/smlmicro.h`, exactly as firmware does. The POSIX port is a library it may use, and `smlm` is a small program over the two.

## Context and requirements

Running programs on macOS, Linux and FreeBSD is a supported target of 0.1, not a development feature (section 20, "Decisions recorded"). A host program has its console streams, its arguments and an exit status, the real clock and timers, and files. Sockets come after 0.1. The release platforms are macOS on arm64 and x86-64, Linux on x86-64 and arm64, and FreeBSD on amd64, each with prebuilt `smlm`, `smlmc` and runtime library, tested in continuous integration. A 32-bit Linux build is a test build: it shows that behavior does not depend on the width of a pointer or a `size_t`, which are 32 bits on the M55. It is not released.

The requirements are the rules every target keeps. Apps are isolated by construction on a host as on a board (section 12). Every image is untrusted input to the loader (section 10). No data model of a host operating system reaches a program: an error number, a file descriptor, a flag of `open` or a path rule of one system is never part of what a program sees. The runtime stays freestanding and keeps no static state (section 14), so the host's facilities enter only through the port.

### What a program can rely on

| The same on every target | Different on a host |
|---|---|
| The language and its results, floating point bit for bit, and its faults | Time. No figure of section 16 binds a host: the operating system can preempt the engine at any moment, so neither a stop nor a latency has a bound in time, and a timer fires no earlier than its deadline on the engine's clock (section 14) and as much later as the host's scheduling makes it |
| Fuel counts and scheduling decisions, for the same intakes (section 11) | The imports that exist: a host offers the host manifest's, a board its own, and an image is built against one of them |
| What each app reserves: heaps, mailboxes, quotas and pools have the sizes the manifests declare, however much memory the machine has, so a program that exhausts its heap faults on a host as on a board | The size of the engine's own tables, which depends on the width of a pointer and which no app sees (section 17) |
| Processes, messages, restarts, requests, loans and their outcomes (sections 12 and 13) | Whether two different names denote one file, which is the file system's business and differs between hosts |
| | Speed, which each host platform measures against its own baselines (section 16) |

A program whose source uses only imports that two manifests both offer is built once against each and behaves the same on both, within the right-hand column.

## Overview

### The port and its threads

The engine runs on one thread, as everywhere (section 14). The POSIX port has threads of its own for two jobs, and the engine neither calls nor sees them.

- **The alarm.** A port thread waits until the clock reaches the armed time and then calls `smlm_request_stop`, which the interface allows from any thread. The port uses no signal for it: a signal's disposition belongs to the whole process, which an embedding program owns.
- **Every system call that can wait**: reading and writing the console streams and files, opening and closing a file. A driver adapter hands a transfer to a port thread. The thread makes the calls into or out of the transfer's pool block, writes the status into the transfer record, sets its done flag with release ordering and rings the doorbell, exactly as section 13 says an interrupt handler does. A request that waits on one descriptor delays no request on another.

On a host the `dma` memory class is ordinary memory, which the port's threads read and write as a DMA controller does on a board.

**Native resources are reserved at admission.** Each import of the host manifest states the native resources that one grant of it can hold at once, threads and descriptors among them, including those of requests whose process has ended and whose system call has not yet returned. Admission reserves them with the app's other reservations, checks their total against the limits of the host process, and gives them back on a refusal, so no program obtains a native resource while the engine runs and one app's requests, abandoned or not, take nothing from another's. The port creates its threads before `smlm_start`. The planning report lists these reservations beside the app's memory (section 16).

**What the port shares with the host program.** The port takes nothing of its process beyond what the host program hands it. The console streams are descriptors that the host program names explicitly and keeps open until the port is quiet; the port never assumes that a number denotes a stream. It never changes the flags of a descriptor it was handed, such as making standard input non-blocking, because that open file is shared with other processes, a shell among them. A write to a stream whose reader has gone completes with an error status and never ends the process. Every descriptor the port opens, temporary ones included, is closed on `exec` from the moment it exists, so a child that an embedding program starts inherits none of a program's files. Each port thread blocks every signal from its creation, so no signal meant for the program is handled on it. The port's doorbell can be rung from a signal handler.

**Giving up a wait.** A read that waits for input is canceled, when its request is abandoned or the port is being made quiet, without consuming a byte, so the next read of the stream gets those bytes; a transfer already moving bytes finishes, and is retired as section 13 says. The port makes its arenas quiet (section 14) by canceling every wait, letting the transfers in progress finish and stopping its threads. A system call that never returns, such as a read of a file on a server that has gone, leaves the arenas in use: the host program keeps them, as a board keeps arenas whose hardware cannot be made quiet, and the end of the host process is the reset that frees them.

### Time

**Real time.** The port's `now` reads a monotonic clock of the operating system that keeps counting through a system suspend, so the clock contract of section 14 holds across a laptop's sleep. The alarm fires once the clock has reached the armed time and, when that time passed during a suspend, as soon as the system has resumed. Which clock each operating system offers with these properties, and how the alarm thread waits on it, are facts each port build verifies and that are not assumed here (tracker `host_os_facts_unverified`). The host loop is the one of section 14: a bounded run, then a wait until the wake time or the doorbell, which a port thread rings after it completes a transfer. The wait rechecks the doorbell atomically, as a board's idle primitive does.

**Logical time.** Under a schedule (section 17) the port answers every intake from the schedule: `now` returns the schedule's clock reading, the records posted are the schedule's, the result of an import is the schedule's, and `tick_hz` is the one that the schedule's `init` record states. The alarm never fires by itself; a stop is the schedule's `stop` record, requested from `port.poll`. A schedule or a trace is untrusted input and confers no authority. In logical time the port binds every grant of a recorded policy to nothing real, opens no path, reads and writes no file or stream for the programs, and takes the outcome of each operation from the schedule; what the programs write is in the trace that the run produces. The images are the ones the host program names, and each must have the digest that the trace records. A trace recorded in real time, on a board or on a host, is a schedule like any other. Logical time with real I/O is not offered: completion times would come from the operating system while the clock came from the schedule, so the run would be neither replayable nor real.

**Calendar time** is not the engine's clock. The engine never reads it, so a change of the system's date moves no deadline. A program that needs the date reads it through a synchronous import of the host manifest, whose result is an intake recorded at its crossing like any import's (section 17). (Recommended reading, awaiting the owner: tracker `host_services_scope`.)

**Imports that no board runs.** A synchronous import declares a maximum duration measured on its target and a fuel cost, and the cost floor ties that cost to the reference board's cycles for the stop bound (section 11). The host manifest's synchronous imports, the arguments and calendar time, run on no board and do bounded work: they copy bytes or read a clock. Each has a fuel cost fixed in the host manifest, so fuel counts stay deterministic and replay, and its duration is measured on each host platform, where no stop bound in time is claimed. How a manifest prices an import that no board runs is settled with imports at gate G7a.

### Host services

Each service is an import or a route of the host manifest, requested by the app manifest and granted by host policy; an app whose request is not granted is not admitted (section 12). Each takes its form from sections 12 and 13, so a host adds no new kind of resource, request or message.

| Service | Form | Granted |
|---|---|---|
| Standard input | A byte stream read by asynchronous requests: each read completes with a message, and its block is lent to the process through a scoped observation (section 13) | To one app at most |
| Standard output and standard error | Byte streams written by asynchronous requests, each through a writer, as `Tx.send` writes (section 13) | To each app that requests them |
| Arguments | Synchronous imports: the number of arguments, and one argument's bytes copied into the caller's buffer up to its length, with the full length returned so that a short buffer is seen | To each app that requests them |
| Exit status | A route bound to `smlm`'s exit endpoint, whose message is the status | To one app, a right to end every app |
| Calendar time | A synchronous import that reads the system's real-time clock | To each app that requests it |
| Timers | The `Timer` operations of the Basis, on the engine's clock, as on every target | Always: they are not a host service |
| Files | Asynchronous requests to open, read, write and close (below) | Through directory and file grants |

A program's bytes are bytes: an argument, a line of input or a file's content has no encoding that the port imposes. A program's output reaches its stream unchanged, as a native program's does, also when the stream is a terminal. (Recommended reading, awaiting the owner: tracker `host_terminal_output`, since the project's rule for untrusted text on a terminal could be read to cover it.)

**A write's outcome.** The port writes each block in full before it starts the next block for the same stream or file, so blocks from several processes or apps never interleave, and it continues a write that the system accepted only in part. A write completes with the number of bytes written and, when that is less than the block, the error that stopped it: no space, stream closed or failed. Output is never dropped without a completion that says so.

The errors a program sees form one closed datatype of the host manifest, the same on every operating system, with cases such as not found, not permitted, already exists, no space, not a regular file, stream closed and failed. An error number of the operating system never reaches a program; one that the datatype does not name is reported as failed.

Whether a console write can be submitted without a completion message, so that a program prints without a receive, is the discard of an unobserved result that gate G7b settles (section 20).

### Files and grants

**What a program may reach.** An app manifest declares a name for each directory and each file it needs, with the rights it needs: read, or read and write. Host policy binds each name to a directory or a file of the host with rights no wider than its own; `smlm` takes the bindings from its command line. The build generates one value for each name, of an abstract type that a program cannot forge (section 4), and every file operation names one of them. (Recommended reading, awaiting the owner: tracker `host_file_grants`.)

**What a grant denotes.** The port opens the directory of each grant once, when the app is admitted, and keeps it open for the app's life: for a directory grant the bound directory, for a file grant the directory that holds the bound file, together with the file's name. A grant therefore denotes that directory object, not its path, so renaming or replacing the path afterward changes nothing the app can reach. A file grant is a directory grant limited to one name, which the program does not spell: the file need not exist at admission, so a grant can name an output file, and a replaced file is found under its name. A bound path whose directory is not a directory refuses admission and names the grant. A directory granted to two apps is shared by them, as policy chose; isolation between apps holds for everything policy does not share.

**Resolving a path.** A program opens a file beneath a directory grant by a relative path, which is copied into the request and is untrusted input to the port. It is a sequence of components that can only descend: the port refuses an absolute path, an empty one, an empty component, a component `.` or `..`, a byte zero, and a path or component longer than the bounds of the host manifest, which are the same on every host, before it touches the file system. It then follows the components from the grant's directory through real directory entries only: it follows no symbolic link at any component, wherever the link points, and never resolves the path as a whole string that another process could change between a check and the open. Each port chooses the mechanism that gives this on its platform. A program therefore cannot reach, by any path it writes, an object outside its grant. What lies beneath a grant is trusted to everyone who can write there: another process with that right can move a directory out of the grant while the port is following it, or place a file in it, and so change what a path reaches, but only to objects it could as well have moved beneath the grant itself. A grant extends the program's trust to the writers of its directory, as sharing a directory does between users.

**Refusing without effect.** Acquiring or refusing a file has no effect on it beyond the rights of its grant. The port establishes that the object it reached is a regular file before any operation that can act on it, and it truncates or writes only a regular file that it holds open and has checked, so a named pipe, a device or a socket is refused without being opened for use and a refused file keeps its content. A writer beneath the grant that substitutes another object during the check can make the port reach only what that writer put there. Which calls give this on each platform is a fact to verify (tracker `host_os_facts_unverified`).

**The host's own files are no program's.** The store's directory (section 14) and a trace file belong to the host program and are never reachable through a program's grant. The host program refuses a policy in which a grant's directory is the store's directory, one of its ancestors or the directory of the trace file, compared by the identity of the directories and not by their paths, so another path to the same directory does not evade the check. A file system mounted twice is the system's configuration, beyond what the check can see.

**Operations.** Open, read, write and close are asynchronous requests (section 13). An open reads, writes from the start of a truncated file, appends, or creates a file that must not exist yet, within the rights of its grant, and completes with a handle or an error. Every open yields a handle of its own, with its own position and mode, whether its grant is a directory or a file. A handle is a slotted resource, with a quota of open files per app that the manifest declares: it has an explicit close, and a forgotten handle keeps its slot until its process ends (section 13). Reads and writes are sequential: a read returns the next bytes of the file, and a write puts its block after the last. A handle has at most one request in flight in each direction, and a second submission returns `Busy`. Closing is a request too, because closing a written file can report an error, which its completion carries. Seeking, listing a directory, renaming, deleting and reading a file's attributes come after 0.1. (Recommended reading, awaiting the owner: tracker `host_services_scope`.)

**Ownership of a descriptor.** An open takes its handle slot when it is submitted, and the descriptor it creates belongs to that slot from the moment the open succeeds, whatever has become of the request. An open whose requester has ended, timed out or canceled therefore leaves no descriptor behind: the descriptor is closed when its transfer is retired, and the slot is free only then. A close that fails, or whose process has ended, still closes the descriptor. When a process ends, its handles and requests are released as section 13 releases any: a transfer in progress is abandoned and retired when its system call returns, and the port closes the descriptor of a handle once no transfer on it is outstanding. The handle's slot and blocks count against the app's quota until then, so the quarantine of section 13 covers files with no pool of its own.

### `smlm`

`smlm` runs images on a host. It is a small program over the runtime and the POSIX port, and its command line states host policy: the images to run, the bindings of their directory and file grants, which app has standard input when more than one requests it, which app holds the exit route, and the arguments. The spelling belongs to the user guide.

**Which images run.** On a host the authority to run an image is the host program's, as a board's is its firmware's catalog. `smlm` runs exactly the image files its command line names: the user who names one vouches for it as for a native program they run, and the file's permissions are what keep others from replacing it before it is read. `smlm` reads each file once, from a regular file only and up to a size bound of its own checked before it allocates, with the total of all images under a bound as well, into memory that nothing else writes while the engine lives (section 14); it never runs an image in place from a file that another process could change (section 10). The verifier then checks that copy whole before `smlm_load`. Verification validates the bytes, and the command line authorizes them: neither stands for the other. The catalog that the loader checks lists the images so named and read. A refusal names the image, the rule and the place, passes any text that came from the image through the escaping funnel, and runs nothing.

**The console.** Before it opens anything, `smlm` checks that each of the three standard descriptors is open and names to the port those that are. A closed one is not granted, so an app that requires it is not admitted, and `smlm` holds its number so that no descriptor opened later takes it.

**Ending.** `smlm` ends in one of four ways, each with its own exit status.

- A message on the exit route: the first that `smlm` takes sets the status, and later ones are ignored.
- No app has a live process or a pending restart. `smlm` ends with success if every process last ended by returning, and with a failure status if a process last ended by a fault or an app was stopped by an escalation, as the health report states for each process (section 14).
- A refusal at load, before anything runs.
- An interrupt or termination signal, which `smlm` handles because it owns its process. Its handler records the request, requests a stop and rings the doorbell, as section 14 asks of any requester that wants the host loop's attention, so a sleeping `smlm` wakes. A second signal ends `smlm` at once, without the orderly end below.

Except at that second signal, `smlm` ends in order. It stops every app and keeps running the engine, with the port still completing transfers, until every halt has been carried out and nothing is outstanding; it then makes the port quiet, so every transfer the port has taken has completed or failed. Output that a program submitted before its app was stopped is therefore written, and a write that fails then is reported by `smlm` and turns a success status into failure. A stream whose reader never takes the output holds `smlm` as a full pipe holds any writer. `smlm` never releases its arenas: the end of its process does, so a signal handler that runs during the end finds them still there.

**Build profile and traces.** `smlm` is built in the trace profile (section 17), so one command runs, records and replays, and the release carries the runtime library in both the production and the trace profile. (Recommended reading, awaiting the owner: tracker `smlm_build_profile`.) `smlm` writes a replay trace only when its command line asks for one, to a new file that only its user can read, because a trace holds every byte the apps received (section 17).

### Embedding

A C or C++ program embeds the runtime through `include/smlmicro.h`, the interface that firmware uses (section 14). The release carries the runtime as a static library for each platform, built by clang for the platform's processor and ABI. The header compiles as C99, C11 and C++11 or later, with C linkage, so a program built by the platform's own compiler links the library. The POSIX port is a second library with a header of its own: it supplies a port structure, with the clock, the alarm and a trace sink, and the drivers of the host manifest. A program may use it or supply a port of its own, and it adds imports of its own through a board manifest, as firmware does. How one manifest takes devices from another is settled with device identity at gate G7a.

An embedding program is the host program: it decides which images run, by a catalog built with it or by its own means, and it states host policy through the POSIX port library. It owns its process, and the runtime and the port take nothing of it beyond what it hands them: no signal disposition, no signal mask outside the port's threads, no environment variable, no current directory, no descriptor they did not open or were not given, and no static state. An embedding program may:

- **run several engines**, each with its own arenas and port, which share nothing because the runtime keeps no static state;
- **drive an engine from one thread at a time**: calls that change one engine are never concurrent, and a later call may come from another thread when the program orders it after the earlier call's return, as a lock or a thread join does, since the runtime keeps no record of threads. Every thread that calls an engine keeps the floating-point environment of section 14, and its stack holds the runtime's native stack bound, which the build reports for each platform, plus what the port's functions and the imports use;
- **call `smlm_request_stop` from any thread or signal handler**, because it is one store to a lock-free atomic, `smlm_post_isr` from the one producer of its queue, and a generated `enqueue` from any thread (section 14). Before it makes the arenas quiet, it ensures that none of these callers can reach the engine any more (section 14, "Quiescence").

It may not call an engine from inside a port function or an import (section 14), or from a child created by `fork`, in which the port's threads do not exist.

### Release and continuous integration

For each release platform the release carries `smlm`, `smlmc`, `smlm-verify`, `smlm-inspect`, the runtime library and the POSIX port library with their headers, installable without a network connection. Continuous integration builds and runs the host suites of `make gate` on each of the five release platforms for every landing, the 32-bit Linux build beside them, and the QEMU suite on one of them. Before a release it builds each platform's archive from a clean checkout, installs it on a clean machine of that platform, and runs the examples and the embedding examples, which the platform's own C and C++ compilers build. Which machines run each platform is the plan's and the owner's (tracker `host_ci_platforms`).

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| A program reaches only what its app was granted | Host services are imports and routes granted at admission; files are reached through generated grant values that a program cannot forge; a path only descends from the grant's directory through real entries, following no link | An import of the host manifest offered without a grant; resolving a path as one string; following a link | A test for each refusal of a path and of admission, with the seeded failure below |
| Authority comes from the host program | Images run only from the host program's catalog; a schedule binds grants to nothing real | Admitting an image because it verifies; opening a path that a trace's policy names | The replay test below, which a trace naming a real path must not touch |
| Nothing the engine calls makes a system call that can wait | Driver adapters hand transfers to port threads; the port's functions and the host manifest's synchronous imports only copy bytes, read a clock and signal a thread | A synchronous import that reads a file or the console | A build check of the code that the engine calls, the port's functions, adapters and imports, against an allow-list of the system calls it may make; the stalled-input test below |
| Every descriptor has one owner | An open's slot is taken at submission and owns the descriptor from success, through abandonment, to retirement | A descriptor created for a request that has gone | The abandoned-open test below |
| What a port thread writes is complete before the engine reads it | Section 13's completion protocol: the status, then the done flag with release ordering, read with acquire ordering | A status written after the flag | The port's suites under ThreadSanitizer on 64-bit hosts; the traces of the ownership model |
| An image runs as it was verified | `smlm` verifies bytes in its own memory, which nothing changes before the engine ends | Running an image from a mapping of a file that another process can write | A test that changes the image file after load and finds the run unchanged |
| The arenas are quiet before they are released | The port cancels waits, lets transfers finish and stops its threads before it reports quiet | Freeing an arena while a port thread writes a block | A test under AddressSanitizer that ends an engine with a read waiting and a write in progress |

## Interfaces

- **The host manifest** declares the devices, imports and exit endpoint above, the closed error datatype, the bounds on paths and components, the fuel cost of each synchronous import, the native resources each grant reserves, and the quota each import counts against (sections 12 and 13). It is the POSIX port's board manifest, and a host image is built against it, or against an embedding program's manifest that takes its devices.
- **An app manifest** requests host imports as it requests any, and declares its directory and file grants by name, with kind and rights.
- **Host policy** decides which images run, grants imports and routes, binds grants to paths, and names the console descriptors. `smlm`'s command line states it; an embedding program states it through the POSIX port library.
- **The POSIX port library** supplies the port structure of section 14 and the drivers, and makes its arenas quiet on request.
- **`include/smlmicro.h`** is unchanged: a host uses the calls and the rules of section 14.

## Failure handling

| Situation | What happens |
|---|---|
| A malformed or oversized image | `smlm` refuses it before loading anything, naming the rule and the place |
| A grant or import that policy does not give, or a grant that reaches the host's own files | The app is not admitted; `smlm` names the grant and ends with the refusal status |
| Native resources that the process's limits cannot hold | The app is not admitted, and its reservations are rolled back |
| A refused path or object | The open completes with an error of the closed datatype; a refusal of the path's form touches nothing in the file system, and a refused object is neither opened for use nor changed |
| A stream that takes no more | Its requests stay outstanding, and further submissions return `Busy` once the app's transfer records or blocks are taken (section 13) |
| A write that ends early | It completes with the bytes written and the error: no space, stream closed or failed |
| A process ended while its request waits | The request is abandoned; a waiting read is canceled without consuming a byte; a transfer in progress finishes and is retired; a descriptor that an abandoned open created is closed at retirement |
| The open-file quota or the request slots exhausted | `Busy` or `Quota`, by section 13's rule for slotted resources |
| A port thread that cannot be created | The port's start-up fails before `smlm_start`, and no engine runs on it |
| A system suspend | The clock counts through it, and an alarm whose time passed fires after the resume |
| A system call that never returns | The port cannot be made quiet, and its arenas stay in use until the process ends |

## Security

The trust model of section 3 holds unchanged: 0.1 runs images from the trusted compiler. On a host, the host program authorizes each image, and for `smlm` that is the user who names it, as for any program they run; the verifier validates the copy, and the loader treats it as untrusted input, so a malformed image is refused without harm. An image crafted to pass the structural verifier and break the rules that the compiler enforces is outside the model, as on a board, and on a host its reach is the host process with the user's account. The grants confine a program that the compiler produced; they are not a sandbox against a hostile image. Confining `smlm` with the operating system's own sandbox is later work (tracker `host_os_sandbox`).

No authority is ambient. A program sees no environment variable, current directory, descriptor or path that a grant does not name, and the console streams are grants too, bound to descriptors the host program names. A path from a program is untrusted input that can only descend and follows no link, and acquiring or refusing a file changes nothing that the grant does not allow. A schedule or trace grants nothing. The host's own store and trace files are outside every grant. The port never changes a descriptor it was handed, opens every descriptor closed on `exec`, and handles no signal. `smlm`'s own diagnostics pass text that came from an image through the escaping funnel. A trace file is created new and readable only by its user.

## Verification

Each check is paired with a seeded failure that must make it fail, which proves that the code under test ran.

- **The same behavior everywhere.** The differential suite and the starvation test of M2 run on each release platform and on the 32-bit build. In logical time their traces agree record for record across all of them and QEMU, on everything but the build identifier of the `init` record, which names the native build that wrote each (section 17). Seed: a decision that reads a value whose width differs between platforms makes the traces differ.
- **Grants.** One test for each refusal of the path rule and of admission; a symbolic link as the last component and as a middle one; a directory replaced by a link while the port follows the path; a named pipe and a device where a file is expected, each left unopened; a refused write leaving the file's content; a grant that reaches the store's directory under another path. Seed: following links lets the link tests reach a file outside the grant.
- **Nothing the engine calls waits.** Standard input is a pipe that never delivers, while a second app's periodic timer keeps firing and a third app reads a file to its end. Seed: making the read on the engine thread starves both, and the harness deadline ends the test as a failure.
- **The alarm.** A busy app under a run deadline, and one holding a loan past its deadline, make the run return through the alarm, with at most `POLL` fuel spent after the stop, on each platform. Seed: an alarm that never fires lets the run end only when its grant is spent.
- **Ending.** Each exit status of `smlm`; a first termination signal while `smlm` sleeps; output submitted just before an exit request written whole; a write that fails during the orderly end turning success into failure. Seed: exiting without running the engine to the end of its halts loses the output.
- **Abandoned requests.** A process ends while its open, its read and its write are in flight. The open's descriptor is closed when it completes, the next read gets the bytes the canceled read did not consume, and each slot is free only after its transfer is retired. Seed: freeing the slot when the process ends fails the ownership checks and the ThreadSanitizer run.
- **Replay grants nothing.** A trace whose policy binds a grant to a real file replays without the file being opened or changed. Seed: admitting the recorded policy through the real-time port opens the file.
- **Embedding.** A C program and a C++ program, each built by the platform's own compiler, link the built libraries and run an image; the header alone compiles as C99, C11 and C++11; two engines run on two threads under ThreadSanitizer, one of them handed between threads. Seed: a C23 construct in the header fails the header test.
- **Replay across hosts.** A trace recorded in real time on each platform replays on every other. Seed: a port decision that reads the clock outside an intake makes the replay diverge.
- **Release.** Each archive is installed on a clean machine of its platform and runs the examples and the embedding examples. Seed: an archive without the runtime header fails the embedding example.

## Costs

| Operation | Work | Least it could be |
|---|---|---|
| A read or write | The system calls on a port thread into or out of the pool block, one in the common case; the port copies no byte; one handoff to the thread and one back through the doorbell | The system call's own copy; the handoffs are the price of an engine that never waits |
| Opening a file | What resolution under the rules above needs on the platform, on a port thread; measured per platform | One call, where a platform offers one that keeps every rule |
| An argument | One copy into the caller's buffer | The same |
| Loading an image | One read into memory and one whole verification | None at load, as on a board, where both happen at build time |
| The alarm | One port thread per engine | The same |

A counting test checks that the port copies no byte of a block and makes two handoffs per request. The cost of the handoffs for small console writes is unmeasured (tracker `host_io_handoff_cost`).

## Alternatives considered

- **Host services in the runtime, as a system-call interface such as WASI.** Rejected: a second model of I/O beside section 13's, with its own authority, failure and trace rules, in a runtime that would then know about hosts. As drivers of a board manifest, the services reuse all of those.
- **Synchronous console and file imports on the engine thread.** Rejected: a read of a terminal, a pipe or a file on a slow server would stall every app and the alarm's work with them, and section 13 has no blocking imports.
- **Non-blocking descriptors polled on the engine thread.** Rejected: making standard input non-blocking changes it for the shell that shares it, and a regular file cannot be made non-blocking, so files would still need threads.
- **An alarm by signal.** Rejected: a signal's disposition belongs to the process, which an embedding program owns.
- **Checking a path as a string**, after resolving it to an absolute path. Rejected: the check and the open can see different file systems when anything is renamed between them, and a link can lead out.
- **Following links that stay beneath the grant.** Rejected for 0.1: it needs a resolver that tracks where each link leads, and refusing every link is simpler, safe, and rarely limits a program's own data.
- **A file grant as a descriptor of the file, opened at admission.** Rejected: every open of the grant would share that descriptor's position and mode, a program could hold one handle at a time, and an output file would have to exist before the program ran. A file grant as its directory and one name gives each open its own handle and uses the one mechanism of directory grants.
- **Ambient file access with a deny list.** Rejected: authority is an allow-list.
- **Admitting any image that the verifier accepts.** Rejected: verification establishes structure, not provenance (section 18), so authorizing by verification would admit any well-formed image.
- **Logical time with real I/O.** Rejected under "Time".
- **An exit import that ends its caller at once.** Rejected: it would need a new way for an import to end a process, while a message on a route has the meaning a programmer expects of a send. The endpoint is `smlm`'s, which an embedding program does not need.
- **Environment variables for programs.** Rejected: ambient authority. A program takes what it needs as an argument or from a granted file.

## Risks and open questions

Five questions wait on the owner, each a tracker item with its options. The text above states the recommended reading of each and marks it.

1. **The file authority model** (`host_file_grants`): grants by name in the app manifest, bound by policy to a directory or to one file in a directory, with read or read-and-write rights, opened at admission, no link followed, and the writers of a granted directory trusted with what it holds. The other options are single-file grants only, and directory grants that follow links staying beneath them.
2. **Calendar time and the file operations of 0.1** (`host_services_scope`): calendar time as one synchronous import; open, sequential read and write, append, create and close, with seeking, listing, renaming, deleting and attributes after 0.1.
3. **The build profile of `smlm`** (`smlm_build_profile`): one `smlm` in the trace profile, or a production `smlm` beside a trace-profile build for recording, replay and schedules.
4. **Where continuous integration runs** (`host_ci_platforms`), for FreeBSD and for macOS on x86-64 in particular.
5. **A program's output on a terminal** (`host_terminal_output`): unchanged, as a native program's, or passed through the escaping funnel when the stream is a terminal.

One risk is technical: a release platform may lack a property this section assumes, such as a clock that counts through suspend, a write to a closed pipe that the port can turn into an error status without a signal reaching the process, a check of an object's kind before an open that acts on it, or a flush that makes a store record durable. Each is a fact to verify per platform (`host_os_facts_unverified`), and a platform that lacks one gets a port-level answer recorded here, not a weaker contract.
