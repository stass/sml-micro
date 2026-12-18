# Budget

The memory ledger and the configuration checks of one firmware build, from the [design](../../docs/design/README.md): section 12 ("Messages", "Arrival order", "Routes between apps", "Manifest", "Failure and supervision"), which names this specification as the owner of the manifest format, the framing and the admission checks of a class,, section 13 ("Imports", "Scoped resources", "Requests and transfers"), section 14 ("C interface", paragraph "Memory classes", and "Boot and update") and section 16 ("RAM", "Planning report"). The facts are a board description, the engine configuration, the structure sizes of the C build, the app manifests, the host policy and the message schemas of the images. The rules derive every line of the ledger, and the declarations and constraints reject a configuration that cannot work. `smlmc plan` and build-time admission are meant to run it.

```sh
ruby -I tools/strata/lib spec/budget/test_budget.rb
```

## Files

| File | Content |
|---|---|
| `budget.dl` | The specification: vocabulary, fact declarations, ledger rules and constraints. |
| `cases/demo_four_apps.dl` | The illustration of section 16 "RAM": four apps of two processes in 128 KiB. |
| `cases/single_process.dl` | The one-process app with an 8 KiB heap of section 16, "Sensitivity". |
| `cases/manifest_example.dl` | The reference manifest example, with its defaults applied, and a second app that receives its route. |
| `test_budget.rb` | The table `BROKEN`: 32 broken configurations, each `manifest_example.dl` with one edit (two steps in five cases, where one alone would bring an unrelated finding or cannot make the point). The edit and the expected findings of a case stand side by side there and nowhere else. The file asserts the complete findings of all 35 cases, the ledger rows of the three clean ones and of a heap whose last block is partial, and that every constraint has a case in which its finding is the only one, named after its label. |

## Fact schema

A facts file states the relations below and nothing else. The rows of one app are written as a block: the `app` fact is its head, and each `app_import`, `app_pool_quota`, `process` and `route` fact inside leaves `app` out. A `process` fact is in turn the head of its `restart_bound` and `heartbeat`, which leave `process` out. Every column is mandatory, so a fact that leaves a maximum out does not load. Identifiers (`id`, `name`) are symbols, an ASCII letter and then letters, digits and underscores; import names, entry points, type names and digests are strings.

### Board description and engine configuration

| Relation | Columns | Source |
|---|---|---|
| `engine_abi` | `version` | The import ABI of the engine (section 14 "Boot and update", Compatibility). Exactly one row. |
| `arena` | `memory` (`fast`, `normal`, `dma`), `bytes` | One arena per memory class (section 14, Memory classes). One row per class; a class the board lacks has 0 bytes. |
| `reservation` | `kind` (`engine_tables`, `diagnostics`, `loader_scratch`), `bytes` | The engine-wide lines of section 16 "RAM". One row per kind. |
| `engine_config` | `name` (`region_marks`, `guard_reserve`, `mark_stack_entries`), `value` | Engine configuration (section 16 "RAM"): the region marks of every process, the alignment and guard reserve of one app in bytes, and the entries of every process's mark stack (section 6 "Collection"). One row per name. |
| `pool_class` | `id`, `block_bytes`, `blocks` | One pool class of the board (section 16 "RAM", the example pool). |
| `driver` | `id`, `transfer_records`, `receive_queue`, `doorbell_slots`, `pool_class` | One driver: its transfer records, its receive queue depth in blocks and the pool class it draws from (section 13 "Requests and transfers"), and the capacity of its event ring (Open 11). |
| `board_import` | `id`, `shared` | One native operation of the board manifest and whether its device is shared between apps (section 13 "Imports"). |
| `driver_import` | `import`, `driver` | The driver of an asynchronous import (section 13 "Requests and transfers"). At most one row per import; an import without a row is not asynchronous. |
| `board_register` | `id`, `resource`, `offset`, `width` (8, 16, 32), `readable`, `writable`, `effect` (`none`, `write_one_to_clear`, `clear_on_read`) | One register (section 13 "Imports", Registers). The build offers `<id>.read` when `readable` is not zero, `<id>.write` when `writable` is not zero, and `<id>.update` when both are and `effect` is `none`. |

### Structure sizes

`size(name, bytes)`, one row per name, stands for what the C build reports. The values in the cases are stand-ins chosen so that the figures of the illustration come out: "The control lines of the illustration stand in for structure sizes that do not exist yet."

| Name | Meaning |
|---|---|
| `region_mark`, `process_control_base` | Process control is the base plus `engine_config region_marks` marks. Stand-ins: 256 + 16 x 12 = 448. |
| `registration_header` | A registration is the header plus the app's `max_message_bytes`. |
| `heap_reserve`, `object_header`, `max_object` | The offset-zero reservation of the heap (4), the header of an object (4) and the largest object without its header (1,024: 256 words). |
| `app_control_base`, `handle`, `process_entry` | App control is the base plus one handle per granted import and per route, plus one process-table entry per slot. Stand-ins: 1,280 + 4 x 32 + 2 x 64 = 1,536, which needs every demo app to hold four handles. |
| `mark_stack_entry` | One entry of the collector's mark stack. Stand-in: 8, so 32 entries take 256 bytes as in section 16. |
| `request_record` | Metadata of one request slot. |
| `transfer_record`, `doorbell_record` | One transfer record, and one record of a driver's event ring. |
| `pool_class_header`, `pool_block_meta` | Pool metadata per pool class and per block. |

The framing of a message in a mailbox ring is not a structure size. `budget.dl` states it as the `design_constant` `message_framing`, beside `MAXSTEP` (16), `word_bytes` (4, the unit of the heap, of the collector's bitmap and table and of a start map), `process_block_limit` (2^31, section 6 "References and views"), `marker_bytes` (4, the ring space set aside per registration) and `max_object_words` (256).

### Manifests (section 12 "Manifest")

A column holds the value in force. For a key that has a default the tool that reads the manifest writes the default when the key is left out: `memory` `normal`, `registrations` 0, `slots` the value of `start`, `on_exit` `stop`. The other keys of `[app]` and `[[process]]` in the table have no default and a manifest without one does not load. `restart_limit`, `restart_window_ms` and `heartbeat_ms` have no default either, and leaving them out has a meaning, so they are rows that are there or not.

| Relation | Column | Manifest key |
|---|---|---|
| `app` | `id` | `[app] id` |
| | `abi` | `abi`; must be the `engine_abi` |
| | `weight` | `weight`, 1 to 8 |
| | `fuel_per_10ms` | `fuel_per_10ms` |
| | `max_message_bytes` | `max_message_bytes`, 1 to 256 |
| | `pending_io` | `pending_io`: request slots, shared by the app's processes |
| | `required` | `required`, `:true` or `:false` |
| `app_import` | `app`, `import` | One row per entry of `[app] imports`; the import must be offered by the board |
| `app_pool_quota` | `app`, `pool_class`, `blocks` | One row per entry of the table `[app] pool_blocks`, for example `{ small = 2 }`; the class must be a pool class of the board |
| `process` | `id` | Assigned by the tool, unique in the build, for example `sensor_parser` |
| | `app` | The `[app] id` of the manifest: the head of the block the fact is in |
| | `name`, `entry` | `[[process]] name`, `entry` |
| | `start`, `slots` | `start`, `slots`; `slots` is at least 1 |
| | `memory` | `memory`, `:fast` or `:normal` |
| | `heap_space_bytes`, `stack_bytes`, `scratch_bytes`, `mailbox_bytes` | The keys of the same names; `heap_space_bytes` is the one heap of the process (section 6 "Collection") |
| | `registrations` | `registrations` |
| | `on_fault` | `on_fault`: `:restart`, `:restart_app` (for "restart-app") or `:stop` |
| | `on_exit` | `on_exit`: `:stop` or `:restart` |
| `restart_bound` | `process`, `limit`, `window_ms` | `restart_limit` and `restart_window_ms` of the class, when the manifest writes both. At most one row per class. A manifest that writes one of the two does not load. |
| `heartbeat` | `process`, `ms` | `heartbeat_ms` of the class, when the manifest writes it. At most one row per class; no row means no health deadline. |
| `route` | `id` | Assigned by the tool, for example `sensor_samples` |
| | `app`, `name` | The `[app] id`, from the head of the block, and `[[route]] name` |

### Host policy and image schemas

| Relation | Columns | Source |
|---|---|---|
| `grant` | `app`, `import` | Host policy: an import the app receives. Exactly one row per row of `app_import`. |
| `binding` | `route`, `service` | Host policy: the service a route is bound to. One row per route. A service is the `process` id of a class with `start = 1` (section 12 "Services and addresses"). |
| `host_reachable` | `service` | Host policy: a service the host itself may send to. |
| `schema` | `id`, `type_name`, `digest`, `max_encoded_bytes` | One message type as the schema section of one image carries it: the qualified name, a digest of the structure and the maximum encoded size (section 12 "Routes between apps", "Manifest"). |
| `route_message` | `route`, `schema` | The type a route sends, from the sender's image. One row per route. |
| `mailbox_message` | `process`, `schema` | The type the mailbox of a class takes, from its own image. One row per class. |

## Derivations

| Relation | Rule |
|---|---|
| `process_line` | `heap` = `heap_space_bytes`; `mark_bitmap` = one bit per heap word, in whole words with a partial last word counted whole; `block_table` = one word per block, a block being the heap words of one bitmap word, so the same bytes as `mark_bitmap`; `mark_stack` = `mark_stack_entries` x `mark_stack_entry`; `start_maps` = one bit per word of the heap and of the scratch, each map in whole words; `stack`, `scratch`, `mailbox` are their keys; `registrations` = `registrations` x (`registration_header` + `max_message_bytes` of the app); `control` = `process_control_base` + `region_marks` x `region_mark`. |
| `process_block` | `block_bytes` = the sum of its ten lines; `reserved_bytes` = `block_bytes` x `slots`, in the class's `memory`. |
| `app_line` | `processes` = the sum of the app's reservations in one memory class; `app_control` = `app_control_base` + `handle` x (grants + routes) + `process_entry` x slots; `request_metadata` = `pending_io` x `request_record`; `guard` = `engine_config guard_reserve`. |
| `app_memory`, `app_total` | The app's lines summed per memory class, and in all. |
| `engine_line` | The three reservations; `transfer_records` = all drivers' records x `transfer_record`; `doorbells` = all drivers' `doorbell_slots` x `doorbell_record`; `pool_blocks` = the sum of `block_bytes` x `blocks`; `pool_metadata` = classes x `pool_class_header` + blocks x `pool_block_meta`. |
| `engine_part` | The summary figures of section 16: `engine` = engine tables + transfer records + doorbells, `pools` = blocks + metadata, `diagnostics` = diagnostics + loader scratch. |
| `arena_base` | Per arena: its capacity, the engine-wide lines (`engine`), and those with the lines of the required apps (`required`). |
| `unfit` | An app that does not fit an arena in which it has a share. A required app: `arena_base.required` exceeds the capacity. An optional app: `arena_base.required` plus the app's own share exceeds it. |
| `fitting` | The apps with no `unfit` row. |
| `arena_ledger`, `ledger_total` | Per arena: capacity, the share of the fitting apps, the engine's share and their sum (`reserved`); and capacity and `reserved` over all arenas. |
| `driver_ledger` | Per driver: the sum of `pending_io` of every app that holds a grant for one of its imports, and its transfer records. |
| `pool_ledger` | Per pool class: the quotas of all apps, the receive queues of the drivers that draw from it, and its blocks. |
| `restarts` | The classes with `on_fault` other than `stop` or `on_exit = restart`. |
| `service`, `route_link`, `route_ledger` | The services of the build; each bound route with both schemas; and its encoded size, that size with the framing, the receiver's limit and the receiver's usable ring (`mailbox_bytes` less 4 bytes per registration). |
| `heap_object_ledger` | Per process class, the largest object its heap space can hold: the space less `heap_reserve`, at most `object_header` + `max_object` (1,028). The planning report prints it. |
| `offered` | The native imports and the imports generated for each register. |

The `placement` facts in `budget.dl` give the memory class of every line that is not a process block.

## Rules checked

By declarations. A finding of this kind makes the check skip everything that reads the relation, so it hides later findings until it is fixed.

| Rule | Check | Finding |
|---|---|---|
| No table without an explicit maximum (section 16 "RAM") | Every maximum is a mandatory column, or a row of `engine_config`, `reservation`, `size` or `arena`, each `one per` name | `Missing` |
| A weight is 1 to 8; a message is at most 256 bytes (section 12 "Messages") | Intervals of `app` | `Misfit` |
| The image's import ABI is the engine's (section 14 "Boot and update") | `app.abi` is typed by `engine_abi` | `Dangling` |
| An app requests only imports the board offers, and no masked update of a register with side effects (section 13 "Imports") | `app_import.import` is typed by `offered` | `Dangling` |
| A quota names a pool class of the board (section 12 "Manifest") | `app_pool_quota.pool_class` is typed by `pool_class` | `Dangling` |
| A process block lies in `fast` or `normal` (section 16 "RAM") | `process.memory` is typed by `process_memory` | `Dangling` |
| An app whose requested import is not granted is not admitted (section 12 "Manifest") | `grant` is `some per (app, import)`, a key that ranges over the rows of `app_import` | `Missing` |
| Policy grants nothing the manifest does not list (section 12 "Routes between apps"; Open 4) | `grant` has the parent `app_import(app, import)` | `Dangling` |
| An app whose route is not bound is not admitted (section 12 "Manifest") | `binding` is `one per route` | `Missing` |
| A route is bound to a service that exists | `binding.service` is typed by `service` | `Dangling` |

By constraints. Each label has a case named after it in which it is the only finding. `spawned_class_restarts` is the label of two constraints, and each has such a case.

| Label | Holds when | Design |
|---|---|---|
| `required_app_does_not_fit` | The engine-wide lines and the required apps exceed an arena; one finding per required app with a share in it. An error. | 16 "RAM" |
| `optional_app_left_out` | An optional app's share, beside the engine-wide lines and the required apps, exceeds an arena. A report: the engine starts without the app. | 16 "RAM" |
| `arena_overcommitted` | The engine-wide lines and the apps that fit exceed an arena. It holds when the engine-wide lines alone exceed it, and when optional apps fit one by one and not together (Open 2). | 16 "RAM" |
| `driver_records_short` | The request slots of the apps granted an import of a driver exceed its transfer records. | 13 "Requests and transfers" |
| `pool_blocks_short` | The apps' quotas for a pool class and the receive queues of its drivers exceed its blocks. | 13 "Requests and transfers" |
| `exclusive_import_shared` | Two apps hold a native import whose device is not shared. | 13 "Imports" |
| `fuel_cap_below_maxstep` | `fuel_per_10ms` is below MAXSTEP (16). | 11 |
| `class_started_and_spawned` | A class with `start` above 0 has `slots` other than `start`. | 12 "Manifest" |
| `spawned_class_restarts` | A class with `start = 0` has `on_fault` other than stop (a finding that names the value), or `on_exit = restart`. | 12 "Failure and supervision" |
| `restart_bound_missing` | A class that restarts has no restart limit and window. | 12 "Manifest" |
| `heap_space_misaligned` | `heap_space_bytes` is not a whole number of words (four bytes). | 16 "RAM" |
| `process_block_too_large` | A process block is 2^31 bytes or more, so an offset in it would not be a reference word. | 6 "References and views" |
| `route_bound_within_app` | A route is bound to a service of its own app. | 12 "Routes between apps" |
| `route_schema_mismatch` | The two schemas of a bound route differ in type name, digest or maximum encoded size; one finding per field. | 12 "Routes between apps" |
| `route_message_exceeds_limit` | The sender's maximum encoded size exceeds the receiver's `max_message_bytes`. | 12 "Routes between apps" |
| `route_message_exceeds_mailbox` | The sender's maximum encoded size plus 8 bytes of framing exceeds the receiver's usable ring, `mailbox_bytes` less 4 bytes per `registrations` of the class. | 12 "Routes between apps" |

Strata has one kind of constraint and no severities. `optional_app_left_out` is the only label that is a report; the tool that runs the specification treats every other finding as an error. `check!` raises on a report as on any finding, so the ledger of a build without the app is read from a build that does not list it.

Constraints of the earlier version that are gone, and why:

| Earlier label | What became of it |
|---|---|
| `required_app_unmet` | It never held without `arena_overcommitted`. Replaced by `required_app_does_not_fit`, which holds alone because `arena_overcommitted` now counts only the apps that fit. |
| `mailbox_too_small` | Removed. `route_message_exceeds_mailbox`, which the design states, never held without it or `route_message_exceeds_limit`; now it holds alone. The design does not state the removed rule (Open 5). |
| `start_exceeds_slots` | Removed. `class_started_and_spawned` covers it: a started class has exactly `start` slots. |
| `import_not_granted`, `grant_not_requested` | Replaced by the declaration of `grant`: `some per (app, import)` and the parent `app_import(app, import)`. |
| `spawned_class_restarts_on_exit` | Merged into `spawned_class_restarts`. |
| `driver_blocks_short`, `pool_guarantee_exceeds_blocks` | Removed with the `guaranteed` column. The design now checks blocks per pool class against quotas and receive queues: `pool_blocks_short`. |

## Strata features used

- **References and keys over them.** Every "this name must exist" rule is a column typed by its relation or a parent clause, and every "there must be one" rule a `one per` or `some per` key. Two constraints became declarations of `grant` this way. Their cases keep their names and verdicts; the form of the finding changed: `import_not_granted` is now a `Missing` row of `grant` and `grant_not_requested` a `Dangling` row of `grant` with the target `app_import`. As with every declaration finding, the check then skips what reads `grant`, the ledger included, until the policy is fixed.
- **Parent clauses and blocks.** `process` and `route` have the parent `app(app)`, so the case files write an app as one block and its classes as blocks inside it.
- **One label for several constraints.** `spawned_class_restarts_on_exit` is merged into `spawned_class_restarts`: the design states the rule in one sentence. The two findings differ in their location and in whether `f` is bound.
- **Edits.** A broken case is not a file. The test derives it from `manifest_example.dl` with `replace`, `without` and `with(text:)`; an edit that selects no row or changes nothing raises, so a case cannot pass by missing its row.
- **Symbols with upper-case letters.** The design constant `MAXSTEP` has the design's name.
- **Constants checked when the program is built.** A misspelt size name, configuration name, policy or memory class in a rule is a `ProgramError`, because those columns are typed by domains that `budget.dl` states. The `line` names of the ledger and the names of `design_constant` are plain symbols and are not checked this way.

## Not modeled

- `heartbeat_ms` on a class that has no way to run periodically. Whether a class can meet a deadline depends on its code and its timers, not on this configuration.
- Fuel and timing: weights against the CPU window, import durations, event rates (section 16 "Planning report", the timing part).
- Messages inside one app: whether a class's own message type fits the app's `max_message_bytes` or the class's mailbox.
- What the host sends to a `host_reachable` service. Only the existence of the service is checked.
- The values of restart limits, restart windows and heartbeats, register offsets and masks, entry points: carried and not constrained.
- Spare transfer records for abandoned transfers. "It does not make every submission succeed": the check covers the request slots and no margin.
- Alignment padding inside an arena, beyond the per-app guard reserve.
- Flash.
- The lines of an image: the advances of block fuel charging and the start map of its constant section (section 16 "RAM"). No fact here gives an image's code or constant-section size (tracker `budget_lacks_advances_line`).

The weight interval 1..8 and MAXSTEP = 16 were given to this specification as section 11 values. Section 11 was not read for it.

## Findings

The first version of this specification listed eighteen places where the design text was ambiguous, incomplete, inconsistent or wrong. Draft 0.4 of the design decides fifteen of them, in the fourteen entries below; five leave a remainder that is listed under Open, and three stand as they were. The numbers in brackets are those of the first list.

### Resolved in design draft 0.4

Each entry gives the finding, the decision, the design sentence that states it, and what changed here.

1. **One arena or three** [1]. Decision: one arena per memory class, and the 128 KiB of the illustration is their sum. Section 16 "RAM": "That total is the sum over the arenas of section 14." Unchanged here: three `arena` rows; the demo has 48,128 fast, 75,392 normal and 7,552 dma.
2. **Placement of the ledger lines** [2]. Decision: a process block follows its class, pool blocks and transfer records are `dma`, the rest is `normal`. Section 16 "RAM": "A process block is in the arena of its class. Pool blocks and transfer records are in `dma`. Everything else, including app control, request metadata, pool metadata, doorbells, diagnostics and loader scratch, is in `normal`." The `placement` facts already said so; the guard reserve and the engine tables, which the sentence does not name, are "everything else".
3. **Region marks have no key; the guard reserve is no structure** [3, 17]. Decision: both are engine configuration. Section 16 "RAM": "The guard reserve and the number of region marks are engine configuration." The relation `engine_config` replaces `limit` and the structure size `app_guard`.
4. **App control is one number but holds tables** [4]. Decision: a base and per-entry sizes. Section 16 "RAM": "App control is a base plus one entry per handle and per process." The formula is unchanged. A handle is counted for each granted import and each route (section 12 "Manifest": "For each authorized import and bound route the host issues an opaque, typed, generation-checked handle"), and a process is one slot of a class.
5. **The Sensitivity figure kept app control at the two-process value** [5]. Decision: the figure is the derived one. Section 16 "RAM": "An app that runs as a single process with an 8 KiB heap uses 15,232 bytes of the same envelope, 14.9 KiB, a little less than the sum of the lines because app control loses one process entry." The test asserts that the lines of the tables come to 15,232 bytes and that their sum, 15,296, is one `process_entry` more; the start maps are Open 1.
6. **Request metadata** [6]. Decision: one record per request slot, and the slots belong to the app. Section 16 "RAM": "Request metadata is one record per `pending_io` slot." Section 12 "Manifest", the comment on `pending_io = 2`: "request slots, shared by the app's processes". Section 13 "Scoped resources": "registrations per process, requests and owned blocks per app". Unchanged here: `pending_io` x `request_record`.
7. **Requests per driver, and what "guaranteed" blocks are** [7]. Decision: the board names drivers and their capacities, and the checks are per driver and per pool class. Section 13 "Requests and transfers": "The board manifest names the driver of each asynchronous import and, for each driver, its transfer records, its receive queue depth and the pool class it draws from. Admission checks, per driver, that its transfer records cover the request slots of every app that is granted one of its imports. Per pool class it checks that the blocks cover the apps' quotas together with the drivers' receive queues. The check is a worst case, because `pending_io` is not divided between drivers." `driver` gains `receive_queue`, `pool_class` loses `guaranteed`, and `pool_blocks_short` replaces the two constraints on guaranteed blocks. `driver_records_short` is unchanged.
8. **Pool quota was one number and was not checked** [8]. Decision: a table per pool class, covered by the pool. Section 12 "Manifest", the comment on `pool_blocks = { small = 2 }`: "owned blocks, per pool class of the board"; and the pool sentence of entry 7. The relation `app_pool_quota` replaces the column `app.pool_blocks`, and the quotas enter `pool_blocks_short`.
9. **Framing** [10]. Decision: 12 bytes for every message, outside the limit (draft 0.4; the second review below changed it to 8). Section 12 "Messages": "In the ring each message has 12 more bytes of framing: its length, its sequence number and the sender's identity. The limit does not count the framing." The design constant `message_framing` replaces the structure size `mailbox_frame`; the limit was already compared without framing.
10. **Keys the manifest example omits** [12]. Decision: stated defaults. Section 12 "Manifest": "Sizes have no defaults. `memory` defaults to `normal`, `registrations` to 0, `slots` to `start` and `on_exit` to `stop`. A class without `heartbeat_ms` has no health deadline. `on_fault` is always written, and the restart limit and window are written for any class that restarts." The columns with a default hold the value in force; the relations `restart_bound` and `heartbeat` replace three columns that used 0 for "not written"; `restart_bound_missing` is new.
11. **Spawned classes and mixed classes** [13]. Decision: no mixed class, `start` is a count, and a spawned class stops on fault and on exit. Section 12 "Manifest": "A class is either started at admission, with `start` processes and no further slots, or spawned, with `start = 0`." Section 12 "Failure and supervision": "A class whose processes are created by `spawn` cannot be restarted, because the runtime does not keep the argument: both `on_fault` and `on_exit` must be `stop` for it." `class_started_and_spawned` is new and covers `start_exceeds_slots`; the two constraints on spawned classes are unchanged.
12. **Message types are not in the manifest** [14]. Decision: they are image facts. Section 12 "Manifest": "Message types and their maximum encoded sizes are not in the manifest. They come from the schema section of the image." Unchanged here: `schema`, `route_message` and `mailbox_message`.
13. **Requests that policy does not grant** [15]. Decision: the app is not admitted. Section 12 "Manifest": "An app whose requested import is not granted, or whose route is not bound, is not admitted, so neither is discovered at run time." Here: `grant` is `some per (app, import)` over the requests, and `binding` is `one per route`.
14. **Required and optional apps** [18]. Decision: two outcomes. Section 16 "RAM": "A required app that does not fit is an error. An optional app that does not fit is reported and left out." `required_app_does_not_fit` and `optional_app_left_out` are separate findings, and an app that does not fit is set aside before `arena_overcommitted` is evaluated.

### Open

Places where the design is still ambiguous or silent, or where the new text raises a question, with the choice made here.

1. **Start maps in the Sensitivity figure** (16 "RAM", Sensitivity; 6 "What a process holds"; new). Section 6 places the start maps of the heap and the scratch in the process block, and section 16 gives them apart from its tables (160 bytes for the illustrated process, 1,280 for the eight, which leave 26.75 KiB unassigned). The Sensitivity sentence, "uses 15,232 bytes of the same envelope", leaves out the 288 bytes of start maps of its 8 KiB heap and 1 KiB scratch; with them the app takes 15,520. Choice: a process block holds its start maps, so `app_total` is 15,520, and the test asserts 15,232 for the lines of the tables. (tracker `sensitivity_figure_omits_start_maps`)
2. **Optional apps that fit one by one and not together** (16 "RAM"; from [18]). The design gives no order in which optional apps are admitted, so it does not say which one is left out. Choice: each optional app is tested alone beside the engine-wide lines and the required apps; if those that pass still exceed an arena, the finding is `arena_overcommitted`, an error that names no app.
3. **What a left-out app still counts for** (16 "RAM"; 12 "Manifest"; new). An optional app that is left out holds no request slot, quota or exclusive device, and a route bound to one of its services has no receiver. The design says none of this. Choice: the driver, pool, import and route checks count every app of the build. Nor does the design say whether a missing grant or binding of an optional app is an error or a report. Choice: a finding either way, without regard to `required`.
4. **A grant the manifest does not request** (12 "Manifest", "Routes between apps"; from [15]). "Host policy decides what each app receives" does not forbid it, but "the rights of an app are exactly its routes and imports". Choice: a finding. `grant` has the parent `app_import`, so such a grant dangles.
5. **A mailbox smaller than the app's message limit** (12 "Messages"; from [10]). The design does not require a ring to hold a maximum message of its own app, and `TooLarge` exists for a message that "can never fit this destination". Choice: not checked; `mailbox_too_small` is removed and only a routed message is held against the receiver's mailbox. Also unstated: whether a byte ring can be filled to its last byte. Choice: yes, "fits" is at most the usable ring, `mailbox_bytes` less one 4-byte marker per registration.
6. **`slots` of a spawned class** (12 "Manifest"; new). `slots` defaults to `start`, which is 0 for a spawned class, so a spawned class without `slots` could never hold a process. Choice: `slots` is at least 1, and a row with 0 is a `Misfit`.
7. **Which classes restart** (12 "Manifest", "Failure and supervision"; new). "Any class that restarts" does not say whether `on_fault = "restart-app"` counts. Choice: it does, as `on_exit = "restart"` does. Bounds written for a class that never restarts are accepted, and no value of a limit or window is rejected.
8. **Receive queues and transfer records** (13 "Requests and transfers"; from [7]). The design does not say whether a queued receive holds one of the driver's transfer records, or whether the queue of a driver none of whose imports is granted still takes blocks. Choice: transfer records are held against request slots only, and every driver's queue counts against its pool class.
9. **Pool metadata** (16 "RAM"; [9]). 1,024 bytes for 20 blocks is 51.2 bytes a block, so it is not a per-block size. Choice: a header per class plus a record per block. Stand-ins: 2 x 32 + 20 x 48.
10. **Maximum object** (16 "RAM"; [11]). Settled by the second review (X26): see below. The structure size `max_object` is 1,024 and no rule relates a heap space to it.
11. **Engine tables are not enumerated** (16 "RAM"; [16]). "Engine tables" is one figure shared with transfer records and doorbells, so the rule that no table lacks a maximum cannot be applied to it. Choice: one reservation in bytes from the board, which cannot be checked against the number of apps, processes or routes. No size is given for a doorbell ring; choice: `doorbell_slots` x `doorbell_record` per driver. "Diagnostics plus bounded loader scratch" is given as a sum; the demo splits it 6,144 + 2,048.
12. **Loans** (13 "Scoped resources"; from [12]). "Scoped calls nest up to the number of loans the manifest grants", but the manifest has no loans key and the ledger no line for them. Choice: not modeled.

### Second review

1. **X26, maximum heap object.** The cases set `max_object` to 1,016 so that the 1,024-byte worker heap space passed a check that a heap space holds the largest object. The largest object has 256 payload words: 1,024 bytes, 1,028 with its header. Section 6 "Object layout" and section 16 "RAM" now say that a heap space may be smaller than the largest object and that an allocation that does not fit is a `HeapLimit` fault. Decision: `max_object` is 1,024 everywhere; `heap_space_too_small` and its case are removed; `heap_space_misaligned` stays; `heap_object_ledger` derives per class the largest object its space holds (4,096-byte space: 1,028; 1,024-byte space: 1,020).
2. **Message framing (F08, in part).** Section 12 "Messages" now gives 8 bytes of framing, and section 12 "Arrival order" sets aside 4 bytes of ring per registration. Decision: `message_framing` is 8; the usable ring of a class is `mailbox_bytes` less 4 x `registrations`; `route_ledger` and `route_message_exceeds_mailbox` use it. The case `route_message_exceeds_mailbox_markers` has a ring that holds the message until the markers are taken out.

The rest of F08 (loans column, host routes, canonical schema, device identity) waits for real structure sizes.
