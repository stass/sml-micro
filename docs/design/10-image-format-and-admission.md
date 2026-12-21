# 10 Image format and admission

## Container version 1

All multibyte integers are little-endian regardless of any wire protocol. Fields are decoded with checked loads. No runtime structure is serialized as a C struct.

| Offset | Field | Definition |
|---:|---|---|
| 0 | magic[4] | ASCII `SMLM`. A format identifier only. |
| 4 | major, minor | Two u8, 1 and 0 in version 1. Unsupported versions are rejected. |
| 6 | header bytes | u16, 32 in version 1 |
| 8 | total bytes | u32, including directory and padding |
| 12 | required features | u32 bit set. An unknown set bit rejects the image. Version 1 defines no bit. |
| 16 | directory offset | u32, 32 in version 1 |
| 20 | section count, cost profile | Two u16. At most 32 sections. Cost profile 1 (section 11) is the only one. |
| 24 | process class count, import ABI | Two u16. The classes and their entry functions are listed in the quota section. Import ABI 1 is the only one. |
| 28 | CRC32 | IEEE reflected CRC-32 of the whole image with this field zero. Detects accidental corruption only. |

A directory record is 12 bytes: `u16 kind, u16 flags, u32 offset, u32 bytes`. Offsets count bytes from the start of the image. Sections are four-byte aligned, disjoint, in ascending order of offset, outside the header and directory, with zero padding and at most one record per kind. The records may list the kinds in any order, and a section may be empty. The image ends at the end of its last section rounded up to four bytes, and the total size in the header says exactly that, so there is no trailing data. The last section is the one with the greatest end offset. Kinds 1 to 7 are always present, with a zero count in an empty table. Kind 8 is optional. A record of any other kind rejects the image. Bounds are checked by subtraction. Flags are zero in version 1. The header, the values of a version 1 header and the section kinds are specified in `spec/image`.

| Kind | Section |
|---:|---|
| 1 | Code |
| 2 | Functions |
| 3 | Shapes |
| 4 | Constants |
| 5 | Message schemas |
| 6 | Imports, quotas and process classes (one section) |
| 7 | Root maps |
| 8 | Debug metadata, optional |

Code offsets count code units from the start of the code section. Static tables use zero-based IDs. There are no relocations and no pointer patches.

The code section is a sequence of 16-bit code units, at most 2²⁴ of them, so that a PC fits in 24 bits. The function table is a sequence of 32-bit words, one for each function and at most 65,536 of them, so that a function ID fits in one code unit. Bits 23…0 of a function's word are its entry offset and bits 31…24 are the number of its last slot. Neither section has a count field: the count is the size of the section divided by the size of an entry. The count of functions can be 65,536, so it is held in a type wider than a function ID. The entries ascend strictly, the first is 0 and the last is below the count of code units. The functions therefore tile the code section (section 9): every code unit belongs to exactly one function, every function has at least one unit, and no end offset exists that could contradict an entry. An image with no function has an empty code section. Argument and result widths are not in the table, because neither the interpreter nor the verifier reads them; the debug section carries them for listings.

Three rules refuse an image whose code and functions do not have this form, before any function is admitted. `code_section_size` refuses a code section with an odd count of bytes or more than 2²⁴ code units. `function_table_size` refuses a function table whose size is not a multiple of four bytes or that holds more than 65,536 words. `functions_do_not_tile` refuses entries that do not start at 0, do not ascend strictly or do not end below the count of code units, and code with no function. A function with no code is one of those cases, so no rule of its own refuses it. The three rules are tried in this order and come before every rule of section 9. The table layouts inside each section are frozen by a golden emitter and decoder test before any image is distributed. Until the 0.1 release, version 1 is experimental.

## Constants

The constant section holds the immutable values the program reads in place: the image singletons of nullary constructors that null does not stand for (section 6), byte constants, functions with an empty environment and the values of top-level bindings, which the compiler computes at build time (section 8). One path in the compiler writes all of them. The section is a run of objects from its start to its end, and its layout and rules are specified in `spec/image`. Whatever wrote the section, admission establishes at every load that every object in it is complete, with a header, an immutable shape of the shape table or the built-in byte or bit string shape, and a count that is a non-negative `int` and matches its size, which for an element that occupies no slot, as in a `unit vector`, bounds the count by that range alone, so no instruction writes the section and every access stays inside an object; and that a closure shape names a function of the image (section 6, "What admission binds"). Neither admission nor the verifier checks the unused bytes of a constant's last payload word or the unused bits of a bit string's last byte, which no step reads (section 6, "References and views"). The verifier also establishes, for every image the compiler emits, that every reference in a constant is null or names the start of an object in the section, so a compiled constant reaches no process's memory. No step relies on it, because the resolver tests every word where it is followed, so on a device the catalog entry stands for it. Null is accepted in any reference field, nullable or not, since every access through it faults and the collector skips it (section 20, "Decisions recorded"). Several references may name one object. Once every rule of admission has passed, one walk of the section from object to object derives its start map, which the resolver of section 6 reads and which admitted code holds. Build-time evaluation adds no rule. It makes the section larger and sharing in it common, and no rule depends on either: an object is still bounded by the limits of section 6, and nothing needs the objects to form a tree, because the collector leaves image references alone (section 6).

## Verification

Two checks exist and they do different jobs.

**The verifier** is a C23 library, independent of the OCaml compiler. It decodes an image and checks structure: the form of the code section and the function table, instruction boundaries, branch targets, fall-through, the slots of every operand against its function's frame, table IDs, shape sizes, the order of root-map keys, and stack maxima. Section 9 lists the rules for code, each with its name, and a refusal names the rule and the place the rule is about: the function and the PC of the instruction for a rule of section 9, the section, or the function where there is one, for a rule on form. Before the functions it checks the tables that their rules read, the shape table, the schemas and the form of the constant section, and after them the root-map table, in the order that `spec/image` states (section 6, "What admission binds"). It admits the functions one by one in the order of the function table, each with its own code and its own frame, and stops at the first it refuses: for each it first builds an instruction-start map and then checks every control-flow edge, including those of unreachable code. One input therefore has one refusal, in every decoder. After the functions it admits the process classes in the order of their table, each by the three rules of section 9 in their order: the entry is a function of the image, its frame fits the class's stack, and the frame holds the argument words of the class. Host policy never changes the stack a class states, so these rules are never applied again at load ("Where each check runs" below). Its own checks, those that no step relies on (section 6, "What admission binds"), come last. They run only on an image that every rule of admission has passed, and they read its admitted code, the constant section's start map included. First come the references of the constant section, then the reservation balance of each function in the order of the function table. An image that admission refuses therefore gets the same refusal from the verifier, and the verifier's own checks derive nothing that admission derives. `smlmc` runs it on every image it emits. Its admission half, the form of the code section and the function table, every rule on a table that a step reads (section 6, "What admission binds"), the rules of section 9, and the advances and the constant section's start map that it derives, is the runtime's admission and runs on the device at every load: the interpreter, the collector and the codec read only admitted code (section 9), and the loader treats every image as untrusted input. Because the rest is plain C it can also be linked into firmware; that is optional in 0.1. On a POSIX host, where images arrive as files when the program starts, `smlm` runs the whole verifier on every image before loading it (section 21).

**The loader** always runs on the device. It checks the magic, version, features, sizes, section table, CRC, cost profile and import ABI. The version and the cost profile identify what the image's code relies on: the instruction set, the meaning of every row of the kernel table, its body included, and the costs (section 22, "One compatibility obligation"); a change to any of them changes the identification, so an image built against another meaning is refused, never run. How the identification is represented, and how the build keeps it in step with the table and the bodies, is `spec/image`'s. It compares the requested quotas with policy, and resolves imports. It rejects an image that the firmware catalog does not list. The catalog is generated at build time and records each verified image's length and digest. The loader checks an image against its entry before it reserves anything, and then admits its code; an entry stands for the verifier's other checks, made at build time, which no step relies on, and never for a rule of admission. The loader borrows an image only from the storage the trusted host designates for that image in the catalog, and refuses any other range before reading an image byte; the catalog entry itself supplies the range, so an authorized image cannot be loaded from other storage. The host guarantees that the designated bytes stay readable and unchanged from before the first check until the engine ends (section 14, "Who owns the memory"); the platform establishes that guarantee, against replacement of the storage and writes by other parts of the system included. The loader checks the designation and the image's identity, never the platform's memory protection, which it cannot see. Where the original storage cannot carry the guarantee, or a copy runs faster, the host supplies a private copy that carries it and designates that copy, or leaves the image out; the runtime copies no image bytes. Every check and every later use concerns the same bytes. On a POSIX host the host program authorizes the images and supplies the catalog; `smlm`'s lists the image files its command line names. Each image's bytes are a copy in the host program's own memory, never a file that another process can change, and the whole verifier checks that copy, which validates it and authorizes nothing (section 21). A CRC alone never authorizes execution.

Full type-level verification of unauthenticated images is later work (section 18).

## Catalog, load and activation

Gate G8a makes the decisions of this section, before M8: which apps an engine runs, how the host hands them over, where each check of an image and its policy runs, how an app is named, and how the admitted apps start and restart. Sections 12 (processes, routes, the restart rule), 14 (the C interface, memory, boot), 16 (the ledger and the planning report), 17 (the trace) and 21 (POSIX hosts) rely on it.

### Decisions every reader needs

- **One selection, one call.** The host hands `smlm_load` the **selected catalog** whole: the catalog entries it wants this engine to run, each with its number, whether it is required, the range of its image, the image's digest and its policy. The engine loads the required entries first and then the optional ones, each group in the order the host listed them, and either admits every required app or admits nothing. An engine takes one selection, before `smlm_start`, and never unloads an app.
- **A route is bound only to a required app or a host endpoint.** So leaving out an optional app unbinds nothing, and a recovery start is one more selection, checked by the same rule.
- **An app is named by its catalog number**, 1 to 65,535, everywhere: at the C interface, as the sender identity a message carries, and in a trace.
- **The entry is the authority.** The loader reads only the range the entry gives, and refuses the image unless the range's digest is the entry's, before it reserves anything.
- **Each check runs where its inputs are.** A rule on the image alone runs in the verifier and in admission at every load; a rule on the image with its entry and the engine's configuration runs at load; a rule on the whole selection runs at load, once. Policy admits or refuses and never changes a figure the image states, so no rule is ever checked against two figures.
- **The first start is one change per app, made once**, and the start condition holds for it by construction.
- **A host learns that an app ended from the health report, and what it computed from a message the app sends on a route to a host endpoint.**

### Context and requirements

The third review found that a required app can depend on an optional one that is left out (`records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, F5): in `spec/budget`'s example the required `sensor` has a route bound to the optional `logger`, and when `logger` does not fit, the activation must either start `sensor` without its binding, keep an app the build left out, or refuse the catalog. The review asked for a selection rule checked before activation, the same for recovery subsets. The consultation on image storage (`records:reviews/2026-12-17-image-storage-consult.md`) settled that the catalog entry itself supplies an image's range and left to this gate how the entry binds identity, range and length, the place of the storage refusal, and the loan's lifetime on a failed load.

The requirements, from those sources and from gates G1 to G6:

- Validate the whole plan before anything is activated; roll back completely on a refusal; never leave an app half loaded (section 3, "Startup and admission").
- Run on the device, at every load, every rule a step relies on (section 6, "What admission binds"); keep one refusal for one input in every decoder (above, "Verification").
- Name each refusal of the calls settled here, in order (section 14).
- Give every message a sender identity the engine vouches for (section 12, "Security").
- Start an app only when every slot is empty, the first start and each restart alike (section 12, "Failure and supervision").
- Record a load in the trace so that a replay reproduces it (section 17).

### The catalog and the selection

A **catalog** lists the apps a host may run. Each **entry** holds the app's number; whether it is required; the range of storage that holds its image, whose length is the image's length; the image's digest; and the policy under which it runs. On a device the firmware build generates the catalog from the images the verifier passed, and the image's range is resolved when the firmware is linked; on a POSIX host the host program builds it from the images it authorized, `smlm` from the files its command line names, each one required (section 21). Either way the catalog is an array in the host's memory, and there is no other registry: an image runs because an entry of the selection names it, and the engine never takes a range from anywhere else.

The **selection** is the part of the catalog the host passes to `smlm_load`: the whole catalog at a normal boot, a subset of it at a recovery start (section 14, "Boot and update"). Whatever the selection, the engine checks it by one rule, the **required closure**: every route of every selected app is bound to a service of a required app of the selection, or to a host endpoint. Required apps therefore depend only on required apps, and no app depends on an optional one, so whichever optional apps are left out, every binding of every admitted app has its receiver. A recovery subset that keeps an app but not an app it is bound to breaks the rule and is refused before any image is read. The firmware build checks the full catalog and each recovery selection the board description declares with `spec/budget`, which states the rule; the engine checks the selection it is given, so a subset chosen at run time is held to the same rule.

### Numbers and sender identity

Every app and every host endpoint of a catalog has a **number** from 1 to 65,535, unique in the catalog and never zero; the build that makes the catalog assigns them, and `smlm` numbers images in the order of its command line. The number is the app's identity at the C interface (`smlm_app_id_t`, a structure of one member), in the trace, and as the **sender identity** of every message: a message from another app or a host endpoint carries the sender's number, and a message between processes of one app carries that app's own number. The engine vouches for the number and nothing finer, so a process that must know which process of its app sent a message has the sender put its `pid` in the message (section 12, "Security"). Sixteen bits are what a record's framing holds for the identity (`spec/budget`). Because an engine takes one selection and never unloads an app, a number names one admitted app for the engine's life and needs no generation; the engine finds an app by its number among at most its configured app slots.

### Load

`smlm_load` validates and reserves; it starts nothing. Its work is a sequence of decisions, each made before the next takes anything:

1. **The selection**, before any image byte is read: a number is zero or repeated, more entries than app slots, two grants of a device that cannot be shared, a binding that names a number outside the selection, an optional app or the app's own: each refuses the whole selection.
2. **Each entry**, required ones first and then optional ones, each group in the host's order. For an entry the loader refuses, in this order, a range that wraps or shares a byte with an arena or with what the call was handed; a range whose digest is not the entry's; a container or quota section the loader refuses; an image that asks for what its policy or this engine does not grant; a demand that its classes' shares, its pools or its drivers can no longer hold; and then every rule of admission, applied to the image in the blocks reserved for it. The digest is computed over the range before anything is reserved, so an image that is not the verified one reaches neither the reservation nor admission.
3. **The bindings**, once every app is loaded: each binding of an admitted app names a service of its target's image, and both sides carry one canonical form (section 12, "Routes between apps"). A difference refuses the whole selection: the build checked it, so a difference is a catalog that does not match its images.

A refusal of a required entry refuses the whole selection. A refusal of an optional entry leaves that app out and the load goes on: its reservation is given back, which is always possible because it is the last taken, and the app is reported. Placement is therefore a function of the configuration and the selection (section 14, "Memory classes and arenas"), and `spec/budget`'s ledger predicts which optional apps are left out from the same order.

A refused call gives back everything it took: every reservation, those of the apps admitted before the refusal included, and on a POSIX host every native resource the port reserved (section 21). It fills no app slot and leaves the engine as `smlm_init` left it, so the host may call `smlm_load` again with another selection, such as a recovery subset, without initializing the engine again. Once a call has succeeded, or `smlm_start` has been called, a further `smlm_load` is refused: updating an app while others run is later work (section 14).

### Where each check runs

Every check belongs to the smallest set of inputs that decides it, and runs wherever those inputs are first together.

| Rules | Inputs | Where they run |
|---|---|---|
| Container, code and function table, the tables a step reads, the functions, root maps and classes (section 9: `entry_function_missing`, `entry_frame_exceeds_stack`, `entry_arguments_exceed_frame`), and the rules of the quota section on the image alone: each mailbox holds the largest record of its message type and, for a spawned class, of its argument type; a spawned class and only a spawned class has an argument type; slot identities fit a word; restart bounds; class sizes | The image | The verifier at build time and admission at every load, in one order, so one image has one refusal in both |
| Storage, identity, the policy comparison, figures in milliseconds that this engine's tick rate cannot hold (a duration of 2⁶² ticks or more, a scope duration of zero) and the reservation | The image, its entry and the engine's configuration | `smlm_load`, for that entry |
| The required closure, numbers, exclusive devices, bindings and their forms | The whole selection | `smlm_load`, once |
| The planning test of section 11 against the host's window | The board description and the selection | `spec/budget` at build time, never the engine |

The rules of the quota section read the figures that admission derives from the schemas, so they come after the classes; `spec/budget` states them and their order, and the verifier and admission run them from the same generated table. **Policy never changes a figure the image states.** Its members are ceilings and grants that admit or refuse the image as it is: the weight and cap the host gives the app, a ceiling for each quota, the imports it grants and the binding of each route. A host that needs a smaller stack or heap builds the app with a smaller manifest. So `entry_frame_exceeds_stack` and `entry_arguments_exceed_frame` are checked against the one stack the image states, the verifier's verdict on them is the device's, and no rule is applied a second time at load. An image that breaks a policy rule and a rule of admission gets the policy refusal at load, which comes first there, and the admission rule from the verifier, which has no policy.

The planning test checks the caps, the turn in flight at a period boundary and each capped app's mandatory figure against the fuel the host gives in a period less one fragment for each grant (section 11, "The planning test"). The window, the fuel the host gives in a period, and the number of grants in a period are facts of the board description in `spec/budget`. The engine cannot see the host's window, and the test promises no capacity, so it is a report of the planning tool and no check of `smlm_load`.

### Activation and restart

Admission prepares every slot of an admitted app: each ring empty, each heap reset, no entry in the order of due times. `smlm_start` makes one change for each admitted app that the host has not stopped: the app becomes running and every started slot live and ready together, each with the clearing of its stack as its first unit (section 12). It visits no slot. The start condition of section 12, every slot empty, holds at that change by construction, since nothing has run and nothing is retired, so `smlm_start` refuses nothing and has no app it cannot start. It is made once: a second call does nothing and returns success, so a host start is never a halt or a start that section 11's H must count, and an app that has been stopped stays stopped.

Each app restart makes the same change, under the same condition, when the wait of the restart rule has passed (section 12, "The restart rule"). Whether a started slot of the app is retired is recorded on the app's record when the detachment that retires it happens, so neither the restart decision nor the change visits the slots: a restart that would need a retired started slot, or a new app generation when the app's generation is at its last value, is an escalation that stops the app, as `spec/lifecycle` states.

The admitted code of an app, its process slots and its policy live in its app slot from the load until the engine ends. They outlive every process, restart and stop of the app, and nothing frees them, since an engine never unloads an app. `smlm_stop` names an app by its number; a stop before `smlm_start` leaves that app out of the start.

### What the host learns

A refusal of the selection writes the refusal record the host passes: the number of the entry refused, zero for a refusal of the selection that names no single entry, the rule by its code in the generated table of rule names, and its place (above, "Verification"). An optional app left out is reported in the health report as left out, with the same three facts, and appears in no other state. That an app has ended is what the health report says of it: the state of each of its processes and how each last ended, and whether it was stopped, by the host or by an escalation (section 14, "Health and the watchdog"). What an app computed reaches the host only as a message on a route bound to a host endpoint, such as `smlm`'s exit route (section 21); an entry function returns `unit`, and no interface reads a process's stack.

### The load in a trace

The `load` record holds the selection as the host passed it: for each entry in order, its number, whether it is required, the image's length, its digest, and its policy member by member, each at the width its range needs. A list member, such as the grants or the bindings, is a count and then its elements, each count bounded by a figure the configuration or the image gives, and the count of entries by the `init` record's app slots. A member that names a host resource, such as a path on a POSIX host, is recorded as the host stated it and binds nothing in a replay (section 21). No address enters a trace, the range included: a replay finds each image among those its own catalog lists, by digest, and refuses a schedule whose image it lacks. Inside the call each app left out is a decision record with its number and its refusal, and the call's `result` carries the code and the number of the refused entry, or zero. The digest is SHA-256 (FIPS 180-4), 32 bytes, which no accidental or crafted change of an image's bytes is known to keep. An app's number, the build identifier and the set of arena classes are each one 32-bit field: the number is at most 65,535 and zero is none; the build identifier only names the native build that wrote a trace, which the replay reports and never compares (section 17); and the set has a bit for each of three classes. `spec/trace` holds the layout.

### Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| Every binding of every running app has its receiver | Routes bind only to required apps of the selection or host endpoints; a refusal of a required app refuses the selection; an optional app is depended on by none | A binding to an optional app; a closure checked on the full catalog and not on the selection given | `spec/budget`'s case of the third review, which then holds a finding; the engine's test of a recovery subset |
| No app is half loaded and no refused call leaves a trace in the arenas | One call takes every reservation through the funnel from marks of its own, and a refusal returns to the marks the call started from; an optional app's reservation is the last taken when it is given back | Loading apps in separate calls whose marks the next call cannot return to; giving back an optional app's blocks after another app reserved | Rollback tests at each refusal, with the arena marks compared to those after `smlm_init` |
| An image runs only from the range its entry gives and only if the range's digest is the entry's | The entry is the only source of a range; the digest is computed over that range before anything is reserved, and the host keeps the bytes unchanged until the engine ends (section 14, "Who owns the memory") | A separate image argument; a digest computed after admission; a digest over a copy | The interface takes no range but the entry's; identity tests |
| The verifier's verdict on an image rule is the device's | Policy never changes a figure the image states, and both run the rules from one generated table | A policy member that lowers a stack or a ring | Every image rule's forbidden sample, refused alike by the verifier and by `smlm_load` |
| The first start changes each app once and visits no slot | Admission prepared every slot; the start condition holds by construction | A start that prepares slots, or that checks them one by one | A counting test of the slot visits of `smlm_start` |
| A sender identity names the sending app | The engine writes the number of the sending app or endpoint into the record's framing; a process cannot write it | A slot number or a `pid` in its place | A test of a message within an app and one across a route |

### Concurrency and failure

`smlm_load` and `smlm_start` are host calls made on the engine's thread, never from an interrupt handler, with the arenas quiet. The loan of an image's storage begins at the first read of the range (section 14, "Who owns the memory"); it ends at the return of a refused call for every entry, at the return of the call for an optional app left out, and when the engine ends for an admitted app. A selection, an entry or a policy that the host changes during the call is outside the contract, as for any argument. Neither call reads the clock, so a load and a start are deterministic functions of the configuration, the selection and the image bytes, and a replay repeats them.

### Interfaces

Section 14 names the refusals of `smlm_load`, `smlm_start` and `smlm_stop` and their order, and gives their signatures. Precise facts live in specifications:

| Fact | Specification |
|---|---|
| The required closure and the other rules of a selection; the policy's members and their ranges; the rules of the quota section and their order; the order of loading, which decides the apps left out; the window and the grants of the planning test | `spec/budget` |
| The members of a catalog entry, the digest and its width, the order of the rules on the image | `spec/image` |
| The `load` record, the decision for an app left out, and the widths of the app number, the build identifier and the set of arena classes | `spec/trace` |
| App states, left out among them; the start made once; the start condition and the record of retirement on the app | `spec/lifecycle` |

### Security

The selection is trusted: the firmware build or the host program made it (section 3). The image bytes are untrusted input at every load: the digest proves only that they are the bytes the verifier passed, and admission still runs every rule a step relies on. A binding is compared by canonical form at load because a step relies on it: a route whose sender encodes by another form than its receiver decodes would put records into a ring that its receiver's decoder never accepted. The required closure is a rule of availability, not of isolation: it decides which apps are present at the start, and nothing crosses apps that a route did not allow whatever it decides.

### Verification

Each test passes on the design and fails with a planted fault that proves the code under test ran.

| Case | Passing result | Seeded fault and the failure it gives |
|---|---|---|
| The third review's case: `sensor` required, its route bound to the optional `logger` | `spec/budget` reports the required closure, and `smlm_load` refuses the selection before reading an image | The closure checked only for apps that fit: the case reports `optional_app_left_out` alone and the load test admits `sensor` |
| A recovery subset that keeps `sensor` and drops a required app it is bound to | Refused, naming `sensor`'s entry | The rule applied to the full catalog only: the subset is admitted |
| An optional app whose image fails a rule of admission | Left out and reported with its rule; the other apps start; the arena marks equal those of a selection without it | Rollback skipped for an optional app: the marks differ |
| A required app refused at its last rule, after two apps were admitted | `SMLM_ERR_IMAGE` with its number, rule and place; the arena marks equal those after `smlm_init`; a second `smlm_load` with a subset succeeds | Rollback to the refused app's own marks: the earlier apps' blocks stay, and the marks differ |
| An entry whose range holds a different image of the same length | `SMLM_ERR_IDENTITY`, with nothing reserved | The length compared without the digest: the image is admitted |
| A range that shares a byte with an arena | `SMLM_ERR_STORAGE`, with no byte of the range read, by a port that counts reads of the range | The overlap check removed: the refusal comes later, or not at all |
| A designated private copy whose source is changed after the load | The app runs unchanged; `smlm_load` copies no image byte (counting test) | The loader reads from the source: the change shows |
| An image that breaks `entry_frame_exceeds_stack` | The verifier and `smlm_load` give the same rule and place | The load taking a stack from policy: the load admits it |
| A message between two processes of one app, and one across a route | The first carries the app's number, the second the sender's | The slot number written instead: the first test fails |
| `smlm_start` with three apps of many slots | Each app changes once; the slot visits counted are zero; a second call changes nothing | A start that prepares each slot: the count is the slots |
| A load recorded, then replayed from the trace | The replay's `load`, decisions and `result` match record for record, with each image found by digest | The replay taking images by position: a reordered catalog departs |

### Costs

- A load reads each image byte once for the digest, and admission reads it as section 9 states; it copies none (section 14). The digest's cost on the device is to be measured on the E8 (`image_digest_cost`).
- The rules of the selection take work in proportion to the entries, the grants and the bindings, and the comparison of forms work in proportion to the bytes of the two forms of each binding, once per load.
- Each reserved byte is written once when the funnel clears it; a refusal returns the call's marks at once, with no work in proportion to what was taken.
- `smlm_start` takes a constant amount of work per app and none per slot; a restart takes the same.
- Finding an app by its number for `smlm_stop` looks at most at the configured app slots, on a call that is rare.

### Alternatives considered

- *The selection in one call.* Rejected: one call of `smlm_load` per app, which leaves the order of required and optional apps to the host, gives the engine no view of a required app the host never loads, and finds a broken binding only when a later app is loaded, after an earlier app's reservation can no longer be given back.
- *Routes bind only to required apps, for every app.* Rejected: the closure for required apps alone with routes allowed between optional apps, under which leaving out one optional app must leave out every optional app bound to it, which needs an order among them or a repeated pass, and strands the reservations of the apps admitted before; treating a left-out app as a stopped one, under which a required app starts without a receiver that `required` promises, and the binding's forms cannot be compared without the image.
- *The catalog number names the app.* Rejected: an identity the engine chooses, a slot with a generation, which adds a second numbering beside the catalog's, a lookup for the host, a width the trace must carry, and a generation that only matters if an app is unloaded, which no engine does.
- *Policy never changes a figure the image states.* Rejected: a policy that grants a smaller stack, under which the class rules hold against two figures and run again at load, and the verifier's verdict no longer holds on the device.
- *The entry supplies the range.* Rejected: a range passed beside a descriptor and matched against the catalog, which is a second way to name storage (consultation on image storage).
- *SHA-256 as the image digest.* Rejected: the container's CRC, which detects accidental change only; a shorter hash without resistance to crafted collisions; a signature, which establishes provenance and is later work for downloaded images (section 18).
- *The planning test as a report of the planning tool.* Rejected: a check in `smlm_load`, which would need the host's window as an engine input and would still promise nothing.
- *One start, made once.* Rejected: a host start that restarts a stopped app, which section 11's H would have to count as a halt and start of its own, and which the restart rule already provides inside the engine.

### Risks and open questions

- **Routes between optional apps** (owner question, tracker `g8a_admission_activation`). The required closure above refuses any binding to an optional app, so two optional apps cannot talk to each other. Options: (a) refuse it in 0.1, as above; (b) allow it, leaving out with an optional app every optional app bound to it, in an order the build fixes. Recommendation: (a); a product that needs it marks the receiving app required.
- **The digest's cost on the device** (`image_digest_cost`): one pass of SHA-256 over every image at each boot; a hash engine of the port is the remedy if the E8 measurement shows it matters.
- **Host endpoints' numbers and bindings** are gate G8b's, in the same number space.

