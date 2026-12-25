# Budget

The memory ledger and the configuration checks of one firmware build, from the [design](../../docs/design/README.md): section 11 ("Service work": the mandatory figure of a halt), section 12 ("Processes", "Messages", "Arrival order", "Replies", "Routes between apps", "Manifest", "Failure and supervision", "Interfaces"), which names this specification as the owner of the manifest format, the record framing and padding, ring sizing and the admission checks of a class against its message and argument types, section 10 ("Catalog, load and activation"), which names this specification as the home of the rules of a selection, the policy's members, the exact agreement of policy and image, the order of a load and the facts of the planning test, section 13 ("The board's side", "Choosing a device", "Load and replay"), section 14 ("C interface", paragraph "Memory classes", "Loading and starting" and "Boot and update") and section 16 ("RAM", "Planning report"). The facts are a board description with the table of what an app can be given, the engine configuration, the structure sizes of the C build, the app manifests, the catalog entries and their policies, and the message types of the images. The rules derive every line of the ledger, and the declarations and constraints reject a configuration that cannot work. `smlmc plan` and build-time admission are meant to run it.

```sh
ruby -I tools/strata/lib spec/budget/test_budget.rb
```

## Files

| File | Content |
|---|---|
| `policy.dl` | The members of a policy: the figures a ceiling bounds (`ceiling_figure`), the lists with their bounds (`policy_list_name`), the kinds of a binding's target (`binding_kind`), each with a code. `spec/trace` loads it too, so a load's records name the same members; the program loads it before `budget.dl`. |
| `budget.dl` | The specification: vocabulary, fact declarations, ledger rules and constraints. |
| `binding.dl` | The entry of a load at which each binding is decided and what it refuses there; the numbers an image gives its descriptors, and what a message step's number is compared with. Loaded after `budget.dl`, by its own tests alone: the ledger reads none of it. |
| `variant_*.dl` | Two variants of `binding.dl`, each with one broken rule. |
| `cases/demo_four_apps.dl` | The illustration of section 16 "RAM": four apps of two processes in 128 KiB. |
| `cases/single_process.dl` | The one-process app with an 8 KiB heap of section 16, "Sensitivity". |
| `cases/manifest_example.dl` | The reference manifest example, with its defaults applied, and a second app that receives its route. |
| `test_budget.rb` | The table `BROKEN`: 73 broken configurations, each `manifest_example.dl` with one edit (more than one step where one alone would bring an unrelated finding or cannot make the point). The edit and the expected findings of a case stand side by side there and nowhere else. The file asserts the complete findings of all 76 cases; the ledger rows of the three clean ones, of a heap whose last block is partial, of a record sized at the limit and padded to words of a type that encodes in no bytes and of a route whose two sides state one form and two largest encodings, and of the halt figures with a window shorter than the period; the load order; that every constraint has a case named after its label that holds it and a case in which its finding is the only one; that every constraint the load runs has its phase in `load_rule`; and that each rule on a need that policy leaves open has a case in which it is the one rule broken. For the record of what is bound it asserts that requests are taken in load order, that policy's bindings come first and stand though their app is left out, that an app left out gives back what its requests took and that one refused for a need is held to no arena. For `binding.dl` it asserts when each binding is decided, each refusal, a route of an app to its own service with and without a form, two images that number one type differently, each step's comparison, and the findings of both variants. |

## Fact schema

A facts file states the relations below and nothing else. The rows of one app are written as a block: the `app` fact is its head, and each `need`, `process` and `route` fact inside leaves `app` out. A `process` fact is in turn the head of its `restart_bound` and `heartbeat`, which leave `process` out, a `need` fact that of its `request`, and a `board_unit` fact that of its `unit_pin` rows. Every column is mandatory, so a fact that leaves a maximum out does not load. Identifiers (`id`, `name`) are symbols, an ASCII letter and then letters, digits and underscores; printed names, kinds of device, entry points and canonical forms are strings.

### Board description and engine configuration

| Relation | Columns | Source |
|---|---|---|
| `engine_abi` | `version` | The import ABI of the engine (section 14 "Boot and update", Compatibility). Exactly one row. |
| `arena` | `memory` (`fast`, `normal`, `dma`), `bytes` | One arena per memory class (section 14, Memory classes). One row per class; a class the board lacks has 0 bytes. |
| `reservation` | `kind` (`engine_tables`, `diagnostics`, `loader_scratch`), `bytes` | The engine-wide lines of section 16 "RAM". One row per kind. |
| `engine_config` | `name` (`region_marks`, `guard_reserve`, `mark_stack_entries`, `period_ms`, `app_slots`), `value` | Engine configuration (section 16 "RAM"): the region marks of every process, the alignment and guard reserve of one app in bytes, the entries of every process's mark stack (section 6 "Collection"), and the configured period in milliseconds (section 11 "Observation"), which an app's cap is fuel per and the halt figure counts restarts in; 0 is no period (section 14 "C interface"), which no app's cap allows (`cap_without_period`); and the app slots of the engine, which a selection's entries may not exceed (section 14 "Loading and starting"). One row per name. |
| `pool_class` | `id`, `block_bytes`, `blocks` | One pool class, for the two pool lines of the ledger, which the design does not have (Finding 41). |
| `driver` | `id`, `transfer_records`, `doorbell_slots` | One driver: its transfer records, for a line of the ledger that the design does not have (Finding 41), and the capacity of its event ring (Open 10). |
| `device_kind` | `id`, `identity` | A kind of the firmware's table of kinds, for example `Pin.output`, and whether it names an identity (section 13 "The board's side"). An identity of several parameters is one value here. |
| `board_unit`, `unit_pin` | `id`, `firmware`; `unit`, `pin` | A unit of the board's table, whether it is the firmware's own, and the pins it occupies (section 13 "The board's side"). |
| `board_entry` | `id`, `name`, `kind`, `unit`, `places` | An entry of the board's table: the printed name, the kind, the unit and the places, 1 where the table states none (section 13 "The board's side"). |
| `endpoint` | `id`, `number` | An endpoint of the board or host manifest and its number, 1 to 65,535, in the number space of the apps (section 10 "Numbers and sender identity"). Gate G8b settles the endpoints' numbers and forms; the cases state none unless a case needs one. |
| `host_window` | `fuel_per_period`, `grants_per_period` | The planning test's facts of the host (section 10 "Where each check runs"; section 11 "The planning test"): the fuel the host gives in a period and the number of grants it gives it in. Exactly one row. |
| `recovery_selection`, `recovery_member` | `id`; `selection`, `app` | A recovery selection the board description declares, and its apps (section 14 "Boot and update"). |

### Structure sizes

`size(name, bytes)`, one row per name, stands for what the C build reports. The values in the cases are stand-ins chosen so that the figures of the illustration come out: "The control lines of the illustration stand in for structure sizes that do not exist yet."

| Name | Meaning |
|---|---|
| `region_mark`, `process_control_base` | Process control is the base plus `engine_config region_marks` marks. Stand-ins: 256 + 16 x 12 = 448. |
| `registration_header` | A registration is the header plus the app's `max_message_bytes` in whole words. |
| `heap_reserve`, `object_header`, `max_object` | The offset-zero reservation of the heap (4), the header of an object (4) and the largest object without its header (1,024: 256 words). |
| `app_control_base`, `handle`, `process_entry` | App control is the base plus one handle per device and per route, plus one process-table entry per slot. Stand-ins: 1,280 + 4 x 32 + 2 x 64 = 1,536, which needs every demo app to hold four handles. |
| `mark_stack_entry` | One entry of the collector's mark stack. Stand-in: 8, so 32 entries take 256 bytes as in section 16. |
| `request_record` | Metadata of one request slot. |
| `transfer_record`, `doorbell_record` | One transfer record, and one record of a driver's event ring. |
| `pool_class_header`, `pool_block_meta` | Pool metadata per pool class and per block. |
| `restart_time` | One time of a restart history, a clock value. Stand-in: 8. |

The framing of a record in a mailbox ring is not a structure size. `budget.dl` states it as the `design_constant` `message_framing` (12, section 16 "RAM": "Encoded messages, each padded to four bytes and with 12 bytes of framing"), beside `MAXSTEP` (16), `word_bytes` (4, the unit of the heap, of the collector's bitmap and table, of a start map and of a record's padding, and the word a reply address packs its slot numbers in), `process_block_limit` (2^31, section 6 "References and views"), `marker_bytes` (4, the ring space set aside per registration), `max_object_words` (256), `restart_limit_least` and `restart_limit_most` (1 and 16) and `restart_window_least_ms` (1) (section 12 "Failure and supervision"), `turn_size` (Q, 512, `spec/isa`'s `turn_size`); the bound of each policy list is `policy_list_name`'s `most` in `policy.dl` (255, Finding 32). The values of a word, 2^32, are derived from `word_bytes`.

The slot limit of a sendable type (nine) and the other limits of a type are `spec/codec`'s bounds and are checked there, on the descriptor; this specification takes from a type only its canonical form, if it crosses a route, and its largest encoding, which every sendable type has, since a decode creates a bounded number of words (section 12 "Messages"). What a canonical form is, and the rule that a form holding a `pid`, a `service` or a `replyTo` at any depth binds no route, are `spec/codec`'s (`binding`, outcome `address_on_route`, with its nested cases); a route here binds when its two sides carry equal forms, and what a form holds is not seen. `spec/codec`'s outcome is the binding decision; `route_forms_differ` is here because the ring-size argument of `record_exceeds_mailbox` rests on a routed message being an encoding of the receiver's type: a value has one encoding, and every one within the receiver's limit is within the largest encoding of the receiver's type, since `spec/codec`'s `too_many_words` refuses a type of which some encoding within the limit decodes to more words than that figure counts. The largest encoding is a figure of the image's descriptor, which `spec/codec` derives from its table and admission derives again, never taken from an image on trust (section 12 "Invariants", "The engine relies on no figure an image chose"). Two images may state different figures for one form, since each lays its types out by itself (section 12 "Routes between apps").

### Manifests (section 12 "Manifest")

`required` is not a manifest key: it is a member of the app's catalog entry (below). A column holds the value in force, whether the project file states it or the build writes it, so no figure of an image is absent here. `class_default` has the figures that the build writes for the message limit, `start` and the sizes but for a heap: a class whose file leaves its heap out is a row of `heap_left_out`, and its column holds the share that `shared_heap` gives every such slot of the app's default memory; the other keys of a class are `main` for `entry`, its last word for `name`, the value of `start` for `slots`, `normal` for `memory` and `stop` for `on_fault` and `on_exit`. `slots` is stated where `start` is 0. The remaining keys of `[app]` have no default and a manifest without one does not load. `restart_limit`, `restart_window_ms` and `heartbeat_ms` have no default either, and leaving them out has a meaning, so they are rows that are there or not.

`spec/budget`'s section `defaults` is the one source of those figures: the compiler and the runtime's counting test take them as generated (`tools/gen`).

| Relation | Column | Manifest key |
|---|---|---|
| `app` | `id` | `[app] id` |
| | `abi` | `abi`; must be the `engine_abi` |
| | `weight` | `weight`, 1 to 8 |
| | `max_message_bytes` | `max_message_bytes`, 1 to 256 |
| | `pending_io` | `pending_io`: request slots, shared by the app's processes |
| `app_cap` | `app`, `fuel_per_period` | `fuel_per_period`: the app's cap, fuel per configured period (`engine_config period_ms`), at least MAXSTEP. The key may be left out: an app without the row is uncapped (section 11). |
| `need` | `id` | Assigned by the tool, unique in the build, for example `sensor_thermo` |
| | `app`, `name`, `index`, `kind` | Not a key of the manifest: a need of the image, the `[app] id` from the head of the block, the name of the field that holds the device, the need's place in the image's order and its kind, which the firmware has (section 13 "Load and replay") |
| `request` | `need`, `name`, `identity` | The need's line of `[devices]`, as the image carries it: the printed name, and the identity, 0 where the kind names none. At most one row per need (section 13 "Choosing a device") |
| `process` | `id` | Assigned by the tool, unique in the build, for example `sensor_parser` |
| | `app` | The `[app] id` of the manifest: the head of the block the fact is in |
| | `name`, `entry` | `[[process]] name`, `entry` |
| | `start`, `slots` | `start`, `slots`; `slots` is at least 1 |
| | `memory` | `memory`, `:fast` or `:normal` |
| | `heap_space_bytes`, `stack_bytes`, `scratch_bytes`, `mailbox_bytes` | The keys of the same names; `heap_space_bytes` is the one heap of the process (section 6 "Collection") |
| | `registrations` | `registrations` |
| | `on_fault` | `on_fault`: `:restart`, `:restart_app` (for "restart-app") or `:stop` |
| | `on_exit` | `on_exit`: `:stop` or `:restart` |
| `restart_bound` | `process`, `limit`, `window_ms` | `restart_limit` (1 to 16) and `restart_window_ms` (at least 1) of the class, when the manifest writes both. At most one row per class. A manifest that writes one of the two does not load. The columns take any value a manifest can write, and two constraints hold them to the range. |
| `heartbeat` | `process`, `ms` | `heartbeat_ms` of the class, when the manifest writes it. At most one row per class; no row means no health deadline. |
| `route` | `id` | Assigned by the tool, for example `sensor_samples` |
| | `app`, `name` | The `[app] id`, from the head of the block, and `[[route]] name` |

### Catalog entries, policy and message types

An entry is written inside the block of its app; the policy's rows name the app or the route they belong to. A policy list is a list: `item` is a member's place in it, so a member listed twice is two rows. A policy has no path member and no count of native resources: both are the host program's, which prepares what its devices need before the load.

| Relation | Columns | Source |
|---|---|---|
| `entry` | `app`, `number`, `position`, `required` | The app's catalog entry (section 10 "The catalog and the selection"): its number, 1 to 65,535, its place in the host's order and whether it is required. One per app; numbers and places unique. |
| `device_binding` | `need`, `entry`, `identity`, `item` | Policy: the entry of the board's table that a need is bound to, with the identity, 0 where the kind names none. At most one row per need; a need without one is bound by its request. |
| `device_choice` | `app`, `entry` | Policy: an entry that the app's requests may name. An app without a row has no request let through. |
| `binding` | `route`, `kind` (`app`, `endpoint`), `target`, `item` | Policy: what a route is bound to, a service of an app (a `process` id of a class with `start = 1`, section 12 "Services and addresses") or an endpoint of the manifest. Exactly one row per route. |
| `ceiling` | `app`, `figure`, `value` | Policy: a ceiling on a figure the image states (`ceiling_figure`: `weight`, `cap`, `max_message_bytes`, `pending_io`, `pool_blocks`, on which it holds nothing since an image states no such figure (Finding 41), and the class sizes `slots`, `heap_space_bytes`, `stack_bytes`, `scratch_bytes`, `mailbox_bytes`, `registrations`). At most one per figure; a figure without a row has no ceiling. |
| `host_reachable` | `service` | Host policy: a service the host itself may send to. |
| `canonical_form` | `type`, `form` | The canonical form of a type that crosses a route: the type written out with the names in it (section 12 "Routes between apps"). The type of a route has one (`route_message` names a `canonical_form`), and so has that of a mailbox which a route or the host may reach; no other type needs any. A `host_reachable` class whose type has none is not refused here until the owner says which mailboxes are opened (tracker `mailbox_open_to_routes`). The cases write a form as readable text that stands for its bytes. |
| `message_type` | `id`, `largest_encoding` | One message type of an image, named by the tool, with the largest encoding of a value of it (section 12 "Messages"; a figure `spec/codec` derives). The two sides of a route may name one row where their images state one figure. The largest encoding may be 0 (`unit`) and may exceed every limit: a value above the limit is refused at the send. |
| `route_message` | `route`, `type` | The type a route sends, from the sender's image. One row per route. |
| `mailbox_message` | `process`, `type` | The type the mailbox of a class takes, from its own image. One row per class. |
| `spawn_argument` | `process`, `type` | The argument type of a spawned class (`start = 0`), from its own image (section 12 "Processes"). One row per spawned class; a row for a started class dangles, since a started class starts with `unit` and writes no argument record. |

## Derivations

| Relation | Rule |
|---|---|
| `process_line` | `heap` = `heap_space_bytes`; `mark_bitmap` = one bit per heap word, in whole words with a partial last word counted whole; `block_table` = one word per block, a block being the heap words of one bitmap word, so the same bytes as `mark_bitmap`; `mark_stack` = `mark_stack_entries` x `mark_stack_entry`; `start_maps` = one bit per word of the heap and of the scratch, each map in whole words; `stack`, `scratch`, `mailbox` are their keys; `registrations` = `registrations` x (`registration_header` + `max_message_bytes` of the app in whole words); `control` = `process_control_base` + `region_marks` x `region_mark`. |
| `process_block` | `block_bytes` = the sum of its ten lines; `reserved_bytes` = `block_bytes` x `slots`, in the class's `memory`. |
| `app_line` | `processes` = the sum of the app's reservations in one memory class; `app_control` = `app_control_base` + `handle` x (needs + routes) + `process_entry` x slots; `request_metadata` = `pending_io` x `request_record`; `guard` = `engine_config guard_reserve`; `restart_history` = the times of the app's `restart_history` rows x `restart_time`. |
| `app_memory`, `app_total` | The app's lines summed per memory class, and in all. |
| `engine_line` | The three reservations; `transfer_records` = all drivers' records x `transfer_record`; `doorbells` = all drivers' `doorbell_slots` x `doorbell_record`; `pool_blocks` = the sum of `block_bytes` x `blocks`; `pool_metadata` = classes x `pool_class_header` + blocks x `pool_block_meta`. |
| `engine_part` | The summary figures of section 16: `engine` = engine tables + transfer records + doorbells, `pools` = blocks + metadata, `diagnostics` = diagnostics + loader scratch. |
| `stated_figure` | Per app, each figure a ceiling can bound as the image states it; a class size as the largest of the app's classes. |
| `policy_list` | Per app, the members of its list of device bindings (`grants`) and of its list of route bindings (`bindings`). |
| `load_order` | The rank of each entry in the load: the required entries by `position`, then the optional ones by `position`. |
| `pin_shared` | Two units with a pin that both occupy. A fact of the table, and no conflict by itself. |
| `unit_in_use`, `bound_identity` | The record at its beginning: the firmware's own units and those of policy's bindings, of every app of the selection; and the identities those bindings hold, for kinds that name one. |
| `open_need`, `request_step` | The needs without a binding of policy, and their one sequence: the load order of their apps, then the image's order. |
| `requested`, `requested_identity` | What a request finds: the entry of its name and its need's kind among those that policy lets the app name, its unit, and the identity it asks for. |
| `request_barred`, `request_clash`, `request_pair` | The rules a need breaks whatever earlier requests took; those it breaks beside one earlier request; and what that request adds to its count of places and of such rules. |
| `arena_supply` | What an entry's demand is held against: an arena less the engine-wide lines. |
| `demand` | Per app and arena, 0 where it has none: its lines in the arena. |
| `request_reached`, `request_stands`, `request_given_back`, `request_compared`, `request_bound` | The open needs of an entry, decided in sequence until the first that is refused. Each is held against policy's bindings and the earlier requests that stand, those of its own app and of admitted apps; what an app left out had asked for is given back. |
| `device_refusal`, `devices_bound` | The refusal of an app for a need, one row for each rule the need breaks; and the entries whose needs are all bound. |
| `arena_index`, `used`, `fits_through`, `admitted`, `refusal`, `left_out` | The load, entry by entry in `load_order`: an entry whose needs are bound is admitted when every arena holds its demand beside what the entries admitted before it use, and is otherwise refused on each arena it exceeds. An entry refused for a need or for its demand is left out and holds nothing. `used` is what the admitted entries hold after each rank. |
| `call_refused`, `call_refused_before` | The ranks of the required entries refused: the first refuses the call. |
| `arena_ledger`, `ledger_total` | Per arena: capacity, the share of the admitted apps, the engine's share and their sum (`reserved`); and capacity and `reserved` over all arenas. |
| `restarts` | The classes with `on_fault` other than `stop` or `on_exit = restart`. |
| `spawned` | The classes with `start = 0`. |
| `mailbox_capacity` | Per class, the usable capacity of its ring: `mailbox_bytes` less `marker_bytes` per registration (section 12 "Arrival order": marker space is set aside per configured slot). The one capacity every record check reads. |
| `class_record` | Per class and kind (`message`, and `argument` for a spawned class), the largest record that can enter its empty ring: the message is the lesser of the app's `max_message_bytes` and the type's largest encoding (a send or spawn refuses a larger value), and the record is `message_framing` plus the message padded to whole words; beside it the usable capacity. |
| `slot_identity_ledger` | Per app, its process slots, the most registrations of any of its classes, their product with the registrations at least one (the identities a reply address word must tell apart), and the values of a word. |
| `planning_uncapped`, `planning_test` | The admitted apps without a cap; and, when there is none, the planning test's terms: the caps of the admitted apps, Q (`turn_size`, 512), a fragment of MAXSTEP - 1 for each grant of the host, and the host's fuel per period. |
| `restart_allowance` | Per started class with a restart bound, the restarts one slot can ask for in one period: `limit` x (`period_ms` / `window_ms` + 1), integer division (Open 17). |
| `app_restart_halts`, `halt_ledger` | Per class whose `on_fault` is `restart_app`, its slots times its allowance; per app, H, the halt traversals that can do work in one period, for an app with a cap (section 11: "For an app with a cap"): those restart halts, one escalation if a class of the app restarts, and one traversal carried from an earlier period; H x the app's slots in tranches, one slot a tranche; and the tranches of each host stop, the app's slots (section 11 "Service work"). |
| `service`, `bindable`, `route_link`, `one_form`, `route_ledger` | The services of the build, and those whose mailbox type states a canonical form; the bound routes whose two types state one form; each bound route with the type it sends and the type its receiver takes; and the type's largest encoding with the sender's and the receiver's limits, the line of the build report. |
| `restart_history` | Per class that restarts and has a restart bound, its slots times its `restart_limit`: the times its history keeps. The app line `restart_history` is the sum over the app's classes times `restart_time`, in `normal` (section 16 "RAM": "charged to the app's reservation"), so it is reserved only for an app that fits (decision 26). |
| `heap_object_ledger` | Per process class, the largest object its heap space can hold: the space less `heap_reserve`, at most `object_header` + `max_object` (1,028). The planning report prints it. |

In `binding.dl`:

| Relation | Rule |
|---|---|
| `binding_entries`, `decided_at`, `closed` | Per route bound to an app the load admits, the ranks of its two entries; and the entry at which the load decides the binding, the later of the two: the app's own for a route to a service of its own, and the sender's for a host endpoint and for a target no app has. A binding to an app that is not admitted is `closed` and decided by nothing. `admitted` is decided by the needs that policy leaves open and by capacity, so an optional app refused for a binding keeps its rank here. |
| `binding_refusal` | A binding refused there, by the load rule of its outcome: `binding_target_unknown` for a target that is no service, an endpoint the manifest lacks or a mailbox without a canonical form, whoever owns the route, and `forms_differ`. `address_on_route` is `spec/codec`'s, since a form is a text here. |
| `descriptor` | Facts: the number an app's image gives the descriptor of a type. Types with one table share one, so a number may stand for several types; that types with different tables never do is `spec/codec`'s. |
| `message_step` | The steps that encode or decode, with what each addresses: a send inside an app and `Reply.send` the mailbox of their destination, a send on a route the route, a receive and a registration their own mailbox, a spawn the argument of its class. |
| `image_endpoint`, `compared_with` | The endpoints of each image with the type its schema section states for them, and the number a step is compared with: the one the step's own image gives the endpoint. |
| `step_runs`, `step_faults` | A step whose number is that one runs; any other faults the process that executes it. |

The `placement` facts in `budget.dl` give the memory class of every line that is not a process block.

## Rules checked

By declarations. A finding of this kind makes the check skip everything that reads the relation, so it hides later findings until it is fixed.

| Rule | Check | Finding |
|---|---|---|
| No table without an explicit maximum (section 16 "RAM") | Every maximum is a mandatory column, or a row of `engine_config`, `reservation`, `size` or `arena`, each `one per` name | `Missing` |
| A weight is 1 to 8; a message is at most 256 bytes (section 12 "Messages") | Intervals of `app` | `Misfit` |
| An app's number is 1 to 65,535 and names one app (`number_out_of_range`, `number_repeated`; section 10 "Numbers and sender identity") | Interval and `lone per number` of `entry` | `Misfit`, `Duplicate` |
| Every app of the build has an entry | `entry` is `one per app` | `Missing` |
| The image's import ABI is the engine's (section 14 "Boot and update") | `app.abi` is typed by `engine_abi` | `Dangling` |
| The firmware has the kind of every need (section 13 "Load and replay") | `need.kind` is typed by `device_kind` | `Dangling` |
| A name with a kind stands once in the board's table (section 13 "The board's side") | `board_entry` is `lone per (name, kind)` | `Duplicate` |
| A process block lies in `fast` or `normal` (section 16 "RAM") | `process.memory` is typed by `process_memory` | `Dangling` |
| Each binding of a device names a need, and a need has at most one (`device_binding_without_need`; section 10 "Load") | `device_binding.need` is typed by `need`; `lone per need` | `Dangling`, `Duplicate` |
| Each route has exactly one binding (`route_without_one_binding`) | `binding` is `one per route` | `Missing`, `Duplicate` |
| Each binding names a route (`binding_without_route`) | `binding.route` is typed by `route` | `Dangling` |
| A spawned class has an argument type, and only a spawned class has one (section 12 "Processes") | `spawn_argument` is `one per process` over `spawned` | `Missing`, `Dangling` |
| A type has at most one canonical form (section 12 "Routes between apps") | `canonical_form` is `lone per type` | `Duplicate` |
| The type of a route has a canonical form (section 12 "Routes between apps") | `route_message` names a `canonical_form` | `Dangling` |

By constraints. Each label has a case named after it that holds it, and a case in which its finding is the only one. `figure_above_ceiling`, `required_route_may_close`, `spawned_class_restarts` and `restart_limit_out_of_range` are each the label of two constraints and `binding_target_unknown` that of three, and each constraint has such a case. The case `optional_app_left_out` is the one section 10 names: the required `sensor` bound to the optional `logger`, which does not fit, holds both reports.

| Label | Holds when | Design |
|---|---|---|
| `selection_exceeds_app_slots` | The selection has more entries than the engine has app slots. | 14 "Loading and starting" |
| `policy_list_past_bound` | A policy's list of device bindings (`grants`) or of route bindings has more than its `most` (255) members. | 10 "Load" |
| `number_names_endpoint` | An app's number is one the manifest gives an endpoint. | 10 "Numbers and sender identity" |
| `firmware_unit_bound` | Policy binds a need to an entry of a unit that the firmware uses itself. | 13 "The board's side" |
| `pin_bound_twice` | Two units among those that policy binds and the firmware's own occupy one pin. | 13 "The board's side" ("A pin has one unit") |
| `places_exceeded` | Policy binds an entry more often than it has places. | 13 "The board's side" ("A device has one holder") |
| `identity_bound_twice` | Two bindings of policy within one unit, of kinds that name an identity, have one value of it, whatever their entries and kinds. | 13 "The board's side" ("A device has one holder") |
| `binding_of_another_kind` | Policy binds a need to an entry of another kind. | 10 "Load" ("every binding of a device names one need, of the same kind") |
| `required_app_device_refused` | The first required entry in load order that is refused has a need `d` that is not bound, by the rule `x` (below). An error: it refuses the call. | 13 "Choosing a device", "Load and replay"; 10 "Load" |
| `optional_app_device_refused` | The same for an optional entry, when no required entry was refused. A report: the load leaves the app out, which gives back what its requests took, and goes on. | 13 "The board's side"; 10 "Load" |
| `figure_above_ceiling` | A figure the image states is above its policy's ceiling (binding `f` and `v`), or the app has no cap under a cap ceiling (binding neither): an absent cap is unlimited. | 10 "Where each check runs" |
| `cap_without_period` | `period_ms` is 0, no period, and the app has a cap. One finding per capped app. | 14 "Loading and starting" (`SMLM_ERR_CATALOG`) |
| `required_app_does_not_fit` | The first required entry in load order whose demand on an arena (`m`), beside what the entries before it use (`u` with its demand), exceeds what the arena holds (`s`). An error: it refuses the call. | 10 "Load"; 16 "RAM" |
| `optional_app_left_out` | An optional entry whose demand exceeds an arena in the same way, when no required entry was refused. A report: the load leaves the app out and goes on. It assumes each entry's storage holds its image. | 10 "Load"; 16 "RAM" |
| `arena_overcommitted` | The engine-wide lines exceed an arena by themselves; the admitted apps fit by construction. | 16 "RAM" |
| `fuel_cap_below_maxstep` | A written `fuel_per_period` is below MAXSTEP (16). | 11 |
| `caps_exceed_host_fuel` | The caps of the admitted apps and Q exceed the host's fuel in a period less a fragment per grant. A report of the planning test; with an uncapped admitted app there is no sum and no finding. | 10 "Where each check runs"; 11 "The planning test" |
| `class_started_and_spawned` | A class with `start` above 0 has `slots` other than `start`. | 12 "Manifest" |
| `spawned_class_restarts` | A class with `start = 0` has `on_fault` other than stop (a finding that names the value), or `on_exit = restart`. | 12 "Failure and supervision" |
| `restart_bound_missing` | A class that restarts has no restart limit and window. | 12 "Manifest" |
| `restart_limit_out_of_range` | `restart_limit` is below 1 (a finding that binds `l`) or above 16 (one that binds `m`). The upper end also bounds the restart history a slot keeps. | 12 "Alternatives considered" and 16 "RAM" (at most 16, the restart history); the lower end is this specification's (Open 22) |
| `restart_window_too_short` | `restart_window_ms` is below 1, which would let a slot restart without bound. | 12 "Failure and supervision" (the allowance per window); the bound is this specification's (Open 22) |
| `heap_space_misaligned` | `heap_space_bytes` is not a whole number of words (four bytes). | 16 "RAM" |
| `heap_not_the_share` | A class leaves its heap out, and the figure in force is not the equal share of the app's default memory, rounded down to words, or the least heap where that is more. | 12 "Manifest", 16 "The default class" |
| `process_block_too_large` | A process block is 2^31 bytes or more, so an offset in it would not be a reference word. A load refuses it in its capacity phase, before it compares the demand with what is left. | 6 "References and views" |
| `slot_identities_exceed_word` | An app's process slots times the most registrations of any of its classes (at least one) exceed the values of a word, so a reply address could not name its process slot and registration slot in one word. | 12 "Replies" ("keep both slot numbers within one word") |
| `record_exceeds_mailbox` | The largest record of a class's mailbox type (`k` = `message`), or of a spawned class's argument type (`k` = `argument`), exceeds the usable capacity of its ring. A message over a route is of the receiver's type and within both limits, so this check covers it. | 12 "Routes between apps" ("Admission sizes every mailbox for the largest message its type and limit allow"), "Processes" (spawn writes the argument as the first record), "Arrival order" (marker space) |
| `binding_target_unknown` | A binding of kind `app` names no service (binding `p`) or one whose mailbox's type carries no canonical form (binding `p` and `t`), or one of kind `endpoint` names no endpoint of the manifest (binding `e`): a refusal, not a closed route. | 10 "The catalog and the selection", "Load"; 12 "Routes between apps" |
| `route_forms_differ` | The canonical forms of the type a bound route sends and of the type its receiver's mailbox takes differ, a name in them included. Their figures are not compared. | 12 "Routes between apps" ("Binding succeeds only when the two forms are equal") |
| `required_route_may_close` | A required app's route is bound to an optional app, or (binding `s`) to an app a declared recovery selection that holds the sender leaves out. A report: the binding is valid and closed while its receiver is not admitted. | 10 "The catalog and the selection" |

The rules by which a need that policy leaves open is refused, the values of `x` in the two constraints on devices, in the order of their ranks. Each has a case named after it in which it is the one rule broken.

| Rule | Holds when | Design |
|---|---|---|
| `need_unbound` | The image states no request for the need. | 13 "Choosing a device" |
| `request_finds_no_entry` | The table has no entry of the request's name and the need's kind, or policy does not let the app name it. | 13 "Choosing a device" ("if the name and the kind find an entry among those the app may name") |
| `firmware_unit_requested` | The entry is of a unit that the firmware uses itself. | 13 "The board's side" |
| `requested_pin_in_use` | The entry's unit and another in use, the firmware's or one that is bound, occupy one pin. | 13 "The board's side" ("A pin has one unit") |
| `requested_places_taken` | Every place of the entry is taken. | 13 "The board's side" ("A device has one holder") |
| `requested_identity_in_use` | A binding within the unit has the request's identity. | 13 "The board's side" ("A device has one holder") |

Strata has one kind of constraint and no severities. `optional_app_left_out`, `optional_app_device_refused`, `required_route_may_close` and `caps_exceed_host_fuel` are the labels that are reports; the tool that runs the specification treats every other finding as an error. `check!` raises on a report as on any finding, so the ledger of a build without the app is read from a build that does not list it.

### Bindings and steps (`binding.dl`)

| Constraint | Rule | Design | Broken variant |
|---|---|---|---|
| `load_refuses_binding` | A binding the load refuses, with the entry that is refused for it. | 10 "Catalog, load and activation", step 2 | Facts: a mailbox without a form, forms that differ, an endpoint the manifest lacks. |
| `binding_undecided` | Every binding of an admitted app is decided at some entry or closed. | 10, the invariant on bindings | `binding_earlier_only`: an entry's bindings are decided only against the apps admitted before it, so a route of an app to its own service is decided by nothing, and one to a mailbox without a form is bound. |
| `step_walks_another_type` | A step that runs names the descriptor of its endpoint's type in its own image. | 12 "One codec: descriptors" | `step_other_image`: a send on a route is compared with the receiving mailbox's number in the receiver's image, so a send by a `bytes` table is admitted to a `string` mailbox, with its text unchecked. |
| `step_refused_wrongly` | A step that names it is not refused. | 12 "One codec: descriptors" | `step_other_image`: the legitimate `string` send is refused. |
| `step_on_no_endpoint` | A step acts on an endpoint of its kind in the app that executes it. | 12 "One codec: descriptors" | Facts: a route step on a mailbox, and a step on another app's mailbox. |
| `endpoint_unnumbered` | An endpoint a step acts on has a descriptor number in its image. | None: a check of the case | Facts. |

### The order of a load

Section 10 states the phases of a load and leaves their order to this specification and `spec/image`. `load_phase` states it: the call; the selection, decided once in the pass that reads it; then, for each entry in `load_order`, storage and identity, the image's header, policy, capacity, the image's body and the bindings the entry completes. A binding is decided when the later of its two apps is admitted, as that app's last phase; a binding whose receiving app is never admitted is closed and decided by nothing. `load_rule` gives each rule of this specification that a load runs its phase and its rank, one total order, so an input that breaks several rules gets the refusal of the lowest rank; the rules of storage, header and body are `spec/image`'s. The test asserts that every constraint the load runs has a row there, and names the ones it does not run: the image's rules that this specification checks on the manifests at build, the reports, and the two checks of the configuration alone. The refusal codes are section 14's: `SMLM_ERR_CAPACITY` for the count of entries against the app slots and for every capacity rule, `SMLM_ERR_CATALOG` for the other selection, policy and binding rules.

The capacity phase is predicted the way the load decides it: entry by entry, each held against what the entries admitted before it left, so which optional apps are left out follows from the order. An optional app left out holds nothing, so it counts for no later entry. The policy phase decides the needs that policy leaves open in the same way and before it, so an app refused for a need is held to no arena, and the apps after it find what its requests had taken free.

Constraints of the earlier version that are gone, and why:

| Earlier label | What became of it |
|---|---|
| `required_app_unmet` | It never held without `arena_overcommitted`. Replaced by `required_app_does_not_fit`, which holds alone because `arena_overcommitted` now counts only the apps that fit. |
| `mailbox_too_small` | Removed. `route_message_exceeds_mailbox`, which the design states, never held without it or `route_message_exceeds_limit`; now it holds alone. The design does not state the removed rule (Open 4). |
| `start_exceeds_slots` | Removed. `class_started_and_spawned` covers it: a started class has exactly `start` slots. |
| `import_not_granted`, `grant_not_requested`, `exclusive_import_shared` | A board has no manifest of imports. Policy's bindings and an image's requests name entries of the board's table, and what conflicts is decided on what is bound: `device_binding`, `need_unbound` and the rules on pins, places and identities. |
| `spawned_class_restarts_on_exit` | Merged into `spawned_class_restarts`. |
| `driver_blocks_short`, `pool_guarantee_exceeds_blocks`, `pool_blocks_short` | Removed. A device's storage is its driver's, outside the arenas, so no app has a quota of blocks. |
| `route_message_exceeds_mailbox` | Replaced by `record_exceeds_mailbox`, which holds every class's ring, routed to or not, against the largest record of its message type and of its argument type. A routed message is of the receiver's type and within both limits, so it is never larger. |
| `route_schema_mismatch` | Replaced by `route_forms_differ`, one finding per route instead of one per field. A type is its canonical form, so the type name, the digest and the largest encoding of the two sides are no longer compared apart: a name is part of the form, the digest is gone with byte equality of forms, and the largest encoding is each image's own figure, which `message_type` holds (`test_one_form_two_figures`). |
| `route_message_exceeds_limit` | Removed. A send refuses a message above the sender's or the receiver's limit with `TooLarge` (section 12 "Messages"), so a type whose largest encoding exceeds a limit is admitted and its record sized at the limit. Whether a type whose smallest encoding exceeds the limit is refused is Open 23. |
| `route_bound_within_app` | Deleted (section 10): a binding to a service of its own app prevented no failure. |
| `driver_records_short` | Removed. A driver has no transfer records that the engine counts, and the load counts no native resource: an arena is all that an entry's demand is held against. |

## Strata features used

- **References and keys over them.** Every "this name must exist" rule is a column typed by its relation or a parent clause, and every "there must be one" rule a `one per` key. As with every declaration finding, the check then skips what reads the relation, the ledger included, until the fact is fixed.
- **Recursion without negation.** A request's outcome depends on which earlier apps were admitted, and an admission on the outcomes of the app's requests, so the two are one recursion, in which nothing may be negated or counted. What a request conflicts with is settled beforehand (`request_barred`, `request_clash`), and the recursion walks the earlier requests one by one (`request_compared`), each of which stands or was given back.
- **Parent clauses and blocks.** `need`, `process` and `route` have the parent `app(app)`, so the case files write an app as one block and its classes as blocks inside it.
- **One label for several constraints.** `spawned_class_restarts_on_exit` is merged into `spawned_class_restarts`: the design states the rule in one sentence. The two findings differ in their location and in whether `f` is bound.
- **Edits.** A broken case is not a file. The test derives it from `manifest_example.dl` with `replace`, `without` and `with(text:)`; an edit that selects no row or changes nothing raises, so a case cannot pass by missing its row.
- **Symbols with upper-case letters.** The design constant `MAXSTEP` has the design's name.
- **Constants checked when the program is built.** A misspelt size name, configuration name, policy or memory class in a rule is a `ProgramError`, because those columns are typed by domains that `budget.dl` states. The `line` names of the ledger and the names of `design_constant` are plain symbols and are not checked this way.

## Not modeled

- `heartbeat_ms` on a class that has no way to run periodically. Whether a class can meet a deadline depends on its code and its timers, not on this configuration.
- Fuel and timing beyond the planning test: import durations, event rates, the service cap against the host's window (section 16 "Planning report", the timing part). The planning test leaves out each capped app's mandatory figure, whose fuel waits for the price of a tranche (below); without it the test finds fewer configurations that cannot fit and never refuses one that can.
- Which optional apps a declared recovery selection leaves out. The binding report holds for each recovery selection; the capacity prediction runs on the full catalog only (tracker `budget_recovery_selection_capacity`).
- A binding to a host endpoint beyond the endpoint's existence: its form and `spec/codec`'s binding decision on it wait for gate G8b.
- A null selection and the call's state: facts of a call, not of a build. They have their place in `load_rule`.
- What the host sends to a `host_reachable` service. Only the existence of the service is checked.
- The values of heartbeats and entry points: carried and not constrained.
- The fuel of the halt figure. The figure is stated in tranches, one slot each; its fuel is that count times the price of a tranche, `halt_tranche` of `spec/sched`, which this ledger does not read. The rest of the mandatory figure (expiries, mark removals, the marks an app can hold and make), the cost of a cleanup and of clearing a stack, and the price per descriptor of a messaging step wait for the engine costs that `spec/sched` and `spec/isa` do not state yet (tracker `cost_profile_in_specs`).
- Of a device, its parameters beside the identity and its end policy: that a binding and a request state as many values as the kind has parameters, each among those the entry admits (section 13 "Load and replay", step 2). A request's form, with the grammar and the bound of a name, is `spec/image`'s.
- The holder that a refusal names beside the need (section 13 "Choosing a device"), and which place of an entry a binding takes.
- Native code that shares a unit with apps and holds a place and an identity there (Finding 42).
- Alignment padding inside an arena, beyond the per-app guard reserve.
- Flash.
- The line of an image: the start map of its constant section (section 16 "RAM"). No fact here gives an image's constant-section size (tracker `budget_lacks_start_map_line`).

The weight interval 1..8 and MAXSTEP = 16 were given to this specification as section 11 values. Section 11 was not read for it.

## Findings

The first version of this specification listed eighteen places where the design text was ambiguous, incomplete, inconsistent or wrong. Draft 0.4 of the design decides fifteen of them, in the fourteen entries below; five leave a remainder that is listed under Open, and three stand as they were. The numbers in brackets are those of the first list.

### Resolved in design draft 0.4

Each entry gives the finding, the decision, the design sentence that states it, and what changed here.

1. **One arena or three** [1]. Decision: one arena per memory class, and the 128 KiB of the illustration is their sum. Section 16 "RAM": "That total is the sum over the arenas of section 14." Unchanged here: three `arena` rows; the demo has 48,128 fast, 75,392 normal and 7,552 dma.
2. **Placement of the ledger lines** [2]. Decision: a process block follows its class, pool blocks and transfer records are `dma`, the rest is `normal`. Section 16 "RAM": "A process block is in the arena of its class. Pool blocks and transfer records are in `dma`. Everything else, including app control, request metadata, pool metadata, doorbells, diagnostics and loader scratch, is in `normal`." The `placement` facts already said so; the guard reserve and the engine tables, which the sentence does not name, are "everything else".
3. **Region marks have no key; the guard reserve is no structure** [3, 17]. Decision: both are engine configuration. Section 16 "RAM": "The guard reserve and the number of region marks are engine configuration." The relation `engine_config` replaces `limit` and the structure size `app_guard`.
4. **App control is one number but holds tables** [4]. Decision: a base and per-entry sizes. Section 16 "RAM": "App control is a base plus one entry per handle and per process." The formula is unchanged. A handle is counted for each granted import and each route (section 12 "Manifest": "For each authorized import and bound route the host issues an opaque, typed, generation-checked handle"), and a process is one slot of a class.
5. **The Sensitivity figure kept app control at the two-process value** [5]. Decision: the figure is the derived one. Section 16 "RAM" gives the lines of the single-process app as 15,232 bytes, "a little less than the sum of the lines because app control loses one process entry". The test asserts that the lines of the tables come to 15,232 bytes and that their sum, 15,296, is one `process_entry` more; the start maps are decision 15.
6. **Request metadata** [6]. Decision: one record per request slot, and the slots belong to the app. Section 16 "RAM": "Request metadata is one record per `pending_io` slot." Section 12 "Manifest", the comment on `pending_io = 2`: "request slots, shared by the app's processes". Section 13 "Scoped resources": "registrations per process, requests and owned blocks per app". Unchanged here: `pending_io` x `request_record`.
7. **Requests per driver, and what "guaranteed" blocks are** [7]. Decision: the board names drivers and their capacities, and the checks are per driver and per pool class. Section 13 "Requests and transfers": "The board manifest names the driver of each asynchronous import and, for each driver, its transfer records, its receive queue depth and the pool class it draws from. Admission checks, per driver, that its transfer records cover the request slots of every app that is granted one of its imports. Per pool class it checks that the blocks cover the apps' quotas together with the drivers' receive queues. The check is a worst case, because `pending_io` is not divided between drivers." `driver` gains `receive_queue`, `pool_class` loses `guaranteed`, and `pool_blocks_short` replaces the two constraints on guaranteed blocks. `driver_records_short` is unchanged. Superseded by decision 41.
8. **Pool quota was one number and was not checked** [8]. Decision: a table per pool class, covered by the pool. Section 12 "Manifest", the comment on `pool_blocks = { small = 2 }`: "owned blocks, per pool class of the board"; and the pool sentence of entry 7. The relation `app_pool_quota` replaces the column `app.pool_blocks`, and the quotas enter `pool_blocks_short`. Superseded by decision 41.
9. **Framing** [10]. Decision: 12 bytes for every message, outside the limit (draft 0.4; the second review below changed it to 8). Section 12 "Messages": "In the ring each message has 12 more bytes of framing: its length, its sequence number and the sender's identity. The limit does not count the framing." The design constant `message_framing` replaces the structure size `mailbox_frame`; the limit was already compared without framing.
10. **Keys the manifest example omits** [12]. Decision: stated defaults. Section 12 "Manifest": "Sizes have no defaults. `memory` defaults to `normal`, `registrations` to 0, `slots` to `start` and `on_exit` to `stop`. A class without `heartbeat_ms` has no health deadline. `on_fault` is always written, and the restart limit and window are written for any class that restarts." The columns with a default hold the value in force; the relations `restart_bound` and `heartbeat` replace three columns that used 0 for "not written"; `restart_bound_missing` is new. Superseded for the sizes, `registrations` and `on_fault`, which a file may leave out: `class_default`.
11. **Spawned classes and mixed classes** [13]. Decision: no mixed class, `start` is a count, and a spawned class stops on fault and on exit. Section 12 "Manifest": "A class is either started at admission, with `start` processes and no further slots, or spawned, with `start = 0`." Section 12 "Failure and supervision": "A class whose processes are created by `spawn` cannot be restarted, because the runtime does not keep the argument: both `on_fault` and `on_exit` must be `stop` for it." `class_started_and_spawned` is new and covers `start_exceeds_slots`; the two constraints on spawned classes are unchanged.
12. **Message types are not in the manifest** [14]. Decision: they are image facts. Section 12 "Manifest": "Message types and their maximum encoded sizes are not in the manifest. They come from the schema section of the image." Unchanged here: `schema`, `route_message` and `mailbox_message`.
13. **Requests that policy does not grant** [15]. Decision: the app is not admitted. Section 12 "Manifest": "An app whose requested import is not granted, or whose route is not bound, is not admitted, so neither is discovered at run time." Here: `grant` is `some per (app, import)` over the requests, and `binding` is `one per route`. For devices superseded by `need_unbound`.
14. **Required and optional apps** [18]. Decision: two outcomes. Section 16 "RAM": "A required app that does not fit is an error. An optional app that does not fit is reported and left out." `required_app_does_not_fit` and `optional_app_left_out` are separate findings, and an app that does not fit is set aside before `arena_overcommitted` is evaluated.
15. **Start maps in the Sensitivity figure** (16 "RAM", Sensitivity; 6 "What a process holds"). Decision: section 6 places the start maps of the heap and the scratch in the process block, and section 16's Sensitivity sentence counts them: the single-process app takes 15,520 bytes, its lines 15,232. `app_total` is 15,520, and the test asserts 15,232 for the lines of the tables.

### Open

Places where the design is still ambiguous or silent, or where the new text raises a question, with the choice made here.

1. **Optional apps that fit one by one and not together** (16 "RAM"; from [18]; closed by 27). The design gives no order in which optional apps are admitted, so it does not say which one is left out. Choice: each optional app is tested alone beside the engine-wide lines and the required apps; if those that pass still exceed an arena, the finding is `arena_overcommitted`, an error that names no app.
2. **What a left-out app still counts for** (16 "RAM"; 12 "Manifest"; new; closed by 28). An optional app that is left out holds no request slot, quota or exclusive device, and a route bound to one of its services has no receiver. The design says none of this. Choice: the driver, pool, import and route checks count every app of the build. Nor does the design say whether a missing grant or binding of an optional app is an error or a report. Choice: a finding either way, without regard to `required`.
3. **A grant the manifest does not request** (12 "Manifest", "Routes between apps"; from [15]; closed by 29 and, for devices, by `device_binding_without_need`). "Host policy decides what each app receives" does not forbid it, but "the rights of an app are exactly its routes and imports". Choice: a finding. `grant` has the parent `app_import`, so such a grant dangles.
4. **A mailbox smaller than the app's message limit** (12 "Messages", "Routes between apps"; from [10]). The check is decision 15: "Admission sizes every mailbox for the largest message its type and limit allow". Every class's ring, routed to or not, is held against the record of the lesser of its app's limit and its type's largest encoding (`record_exceeds_mailbox`), and a spawned class's ring also against its argument record. Closed by section 12, "Arrival order": a record takes exactly its size in the ring wherever the head stands, so a record fits when it is at most the usable capacity.
5. **`slots` of a spawned class** (12 "Manifest"; new). `slots` defaults to `start`, which is 0 for a spawned class, so a spawned class without `slots` could never hold a process. Choice: `slots` is at least 1, and a row with 0 is a `Misfit`.
6. **Which classes restart** (12 "Manifest", "Failure and supervision"; new). "Any class that restarts" does not say whether `on_fault = "restart-app"` counts. Choice: it does, as `on_exit = "restart"` does. Bounds written for a class that never restarts are accepted; their values are held to the range like any other.
7. **Receive queues and transfer records** (13 "Requests and transfers"; from [7]). The design does not say whether a queued receive holds one of the driver's transfer records, or whether the queue of a driver none of whose imports is granted still takes blocks. Choice: transfer records are held against request slots only, and every driver's queue counts against its pool class. Superseded by decision 41.
8. **Pool metadata** (16 "RAM"; [9]). 1,024 bytes for 20 blocks is 51.2 bytes a block, so it is not a per-block size. Choice: a header per class plus a record per block. Stand-ins: 2 x 32 + 20 x 48.
9. **Maximum object** (16 "RAM"; [11]). Settled by the second review (X26): see below. The structure size `max_object` is 1,024 and no rule relates a heap space to it.
10. **Engine tables are not enumerated** (16 "RAM"; [16]). "Engine tables" is one figure shared with transfer records and doorbells, so the rule that no table lacks a maximum cannot be applied to it. Choice: one reservation in bytes from the board, which cannot be checked against the number of apps, processes or routes. No size is given for a doorbell ring; choice: `doorbell_slots` x `doorbell_record` per driver. "Diagnostics plus bounded loader scratch" is given as a sum; the demo splits it 6,144 + 2,048. The restart history is not part of it (decision 26).
11. **Loans** (13 "Scoped resources"; from [12]). "Scoped calls nest up to the number of loans the manifest grants", but the manifest has no loans key and the ledger no line for them. Choice: not modeled.

### Second review

12. **X26, maximum heap object.** The cases set `max_object` to 1,016 so that the 1,024-byte worker heap space passed a check that a heap space holds the largest object. The largest object has 256 payload words: 1,024 bytes, 1,028 with its header. Section 6 "Object layout" and section 16 "RAM" now say that a heap space may be smaller than the largest object and that an allocation that does not fit is a `HeapLimit` fault. Decision: `max_object` is 1,024 everywhere; `heap_space_too_small` and its case are removed; `heap_space_misaligned` stays; `heap_object_ledger` derives per class the largest object its space holds (4,096-byte space: 1,028; 1,024-byte space: 1,020).
13. **Message framing (F08, in part).** Section 12 "Messages" now gives 8 bytes of framing, and section 12 "Arrival order" sets aside 4 bytes of ring per registration. Decision: `message_framing` is 8; the usable ring of a class is `mailbox_bytes` less 4 x `registrations`. Decisions 14 and 15 below replace the framing figure and the check: `record_exceeds_mailbox` reads the usable capacity, and its case `record_exceeds_mailbox_markers` has a ring that holds the record until the markers are taken out.

The rest of F08 (loans column, host routes, canonical schema, device identity) waits for real structure sizes.

### Messaging and lifecycle revision (gate G6)

14. **Framing** (16 "RAM"; supersedes 13 for the framing). Section 16 gives "Encoded messages, each padded to four bytes and with 12 bytes of framing", and section 12 says each record carries the sender's identity and its arrival time. Decision: `message_framing` is 12 and a record is the framing plus the message padded to whole words. Section 12 "Interfaces" names this specification as the owner of framing and padding; section 12 itself states no figure.
15. **One usable capacity and the argument record** (12 "Processes", "Routes between apps", "Arrival order"; simplicity review finding 6). A spawned class can have a small message type and a wider argument type, and spawn writes the argument into the empty ring as its first record. Decision: `mailbox_capacity` is the one usable capacity, markers excluded, and `record_exceeds_mailbox` holds the largest ordinary record and the argument record against it. The case `record_exceeds_mailbox_argument` has a ring that holds every message of its type and not its argument.
16. **The lesser of limit and largest encoding** (12 "Messages", "Routes between apps"). "`TooLarge` when the message exceeds the sender's or the receiver's limit", so a type's largest encoding may exceed a limit. Decision: the record is sized at min(limit, largest encoding); `message_type.largest_encoding` has no cap of its own; `route_message_exceeds_limit` is removed.


### Open (continued)

17. **Halts with a window shorter than the period** (12 "Failure and supervision"; 11 "Service work"). Section 12 says the halts an app can cause in a period "are bounded by the histories of its started slots whose policy restarts the app, plus the one escalation". A history holds `restart_limit` times, but the allowance is per window of time alive, and time alive in one period can span several windows when `restart_window_ms` is shorter than the period, so a slot can ask for more restarts in a period than its history holds. Choice: the allowance per period is `limit` x (`period_ms` / `window_ms` + 1), which equals the history when the window exceeds the period. Settled for any window: a slot's time alive in one period is at most the period, since its incarnations do not overlap. The design should state the bound it means, or require a window of at least the period.
18. **The period and the cap key** (11 "Observation"; 12 "Manifest"; 14 "C interface"; closed by 30). Section 11 has a configured period, and this specification owns it and the manifest keys; the key `fuel_per_10ms` assumed a period of 10 ms. Decision: the key is `fuel_per_period`, fuel per `engine_config period_ms`; a period of 0 is none (section 14), which a cap does not allow (`cap_without_period`). Still open: section 11 makes the cap optional ("an optional cap per period") and section 14 lets a host run with no period and no caps, while the manifest key here is mandatory and at least MAXSTEP, so every app has a cap and `cap_without_period` refuses any build with a period of 0. Choice: kept mandatory; an optional key (absent: no cap) with the constraint per capped app is the alternative (tracker `optional_app_cap`).
19. **How a reply address packs its two slot numbers** (12 "Replies", "Alternatives considered"). "Its process slot and registration slot in one word" does not say how the word is divided. Choice: one number, the process slot times the registrations plus the registration slot, so the check is the product of the app's slots and its largest class's registrations (at least one) against 2^32. A division into fixed bit fields would be stricter, and an engine that packed the word that way would wrap a slot number this check admits: the packing is a fact the engine and this check must share, and it is not yet stated as one. Section 12 "Interfaces" gives the wire form of a `replyTo` to the schema specification, which `spec/codec` is; its `reply_target` states the same packing (the process slot times the owner's registration count, plus the registration slot), so this bound is that fact and is derived from it once the specs share it (tracker `codec_spec_form_bytes`).
20. **What counts towards H** (11 "Service work"). Choice: the escalation counts once for an app of which any class restarts, by `on_fault` or `on_exit`, since a restart past any allowance stops the app; the carried traversal counts once for every app, since a host stop in an earlier period can leave one under way; a traversal is counted at every slot of the app, a whole traversal for the carried one too.
21. **The restart history in the engine tables** (16 "RAM"; 14 "C interface"). Settled by the restart history placement decision: see decision 26 below.
22. **The lower ends of the restart keys** (12 "Failure and supervision", "Interfaces"). The design states at most 16 restarts and no lower end; this specification owns the keys' ranges. Choice: `restart_window_ms` at least 1, since a window of 0 bounds nothing; `restart_limit` at least 1, the range of gate G6's revision, since a class that restarts with a limit of 0 escalates at its first restart, which `on_fault = "stop"` says plainly.
23. **A type none of whose values fits the limit** (12 "Messages", "Processes", "Routes between apps"). A send or spawn refuses a value above the limit (`TooLarge`, `ArgTooLarge`), so a type whose smallest encoding exceeds the app's limit makes every send to the class, every spawn of it or every send over the route a refusal. The design states no admission check for it, and nothing unsafe follows: the record is sized at the limit. Choice: admitted, and no smallest encoding is carried, since no rule here would read it. Section 12 "Interfaces" names `spec/codec` as the home of the codec's facts, and its `no_value_within_limit` checks a type's smallest encoding against the descriptor's limit, a check against a type-level limit; the open question here is the app's limit, and one check should serve both. The design should say whether such a class or route is refused (tracker `smallest_encoding_above_limit`).
24. **Every sendable type has a largest encoding** (12 "Messages"). A `bytes` field or a vector has no length bound of its own, but section 12 bounds the words a decode creates and prices a send by its type's largest encoding, so a `bytes` value, which decodes into the words of one object, is bounded, and so is every type. Decision: `largest_encoding` is mandatory and starts at 0 for `unit`; its figure is `spec/layout`'s, and the bound of decoded words is `spec/codec`'s (tracker `message_codec_spec_rest`).
25. **Delivery into an empty mailbox** (12 "Routes between apps"). "A message that is not `TooLarge` can always be delivered to an empty mailbox" holds only if an empty ring takes a record of exactly its usable capacity. Closed by section 12, "Arrival order": a record that reaches the ring's end continues at its start, so the record check here (Open 4) holds wherever the head stands; the ring's C test checks it (section 12, "Verification").

### Restart history placement (decided after consultation)

26. **The restart history is an app line** (16 "RAM"; 14 "C interface"; 12 "Failure and supervision"; closes Open 21). Section 16 placed the history "in the engine tables", which section 14 sizes at initialization from a configuration that knows no manifest; the line this specification derived from the manifests reserved an optional app's history when the app was left out, so that history counted against the required apps' fit. Decision (design 20, "Restart history placement"): the history is kept in the app's control storage across the app's restarts and charged to the app's reservation. Section 16 "RAM": "The restart history is one time for each allowed restart, at most 16, of each process slot of a class that restarts, kept in the app's control storage across the app's restarts and charged to the app's reservation". Here: `restart_history` is an `app_line` placed in `normal`, part `app`; fit, leaving out and the arena ledger count it with the rest of the app's lines and need no rule of their own. It is a line of its own beside `app_control`, so app control keeps the meaning of the illustration's figure, a base plus one entry per handle and per process. The `engine_tables` reservations of the cases return to 7,424 (demo, single process) and 4,096 (manifest example); the per-app figures grow by the history (demo: 80 per app, 64 for control; single process: 40; manifest example: 40 each). The case `optional_app_left_out_with_history` has an arena that holds exactly the engine-wide lines and the required app, and an optional app whose history of 16 times is reserved only in its own share.

### Catalog, load and activation (gate G8a)

27. **The order of a load** (10 "Load"; 14 "Loading and starting"; closes Open 1). Section 10 loads the required entries, then the optional ones, each in the host's order, and each entry is admitted only if its demand fits what the entries before it left. Decision: `load_order`, `load_phase` and `load_rule` state the order, and the capacity prediction follows it, so two optional apps that fit one by one and not together leave the later one out (case `optional_apps_fit_in_order`) instead of the error `arena_overcommitted`.
28. **What a left-out app counts for** (10 "Load"; closes Open 2). An app left out holds nothing: its memory and what its requests took count for no later entry, and a binding to it is closed. Policy's bindings of its needs still count, in the record of the whole selection. A missing binding of an optional app is a policy refusal of that entry at load; at build it is a finding either way.
29. **Exact agreement** (10 "Load"; closes Open 3). Each binding of a device names a need, and policy binds exactly the routes; a duplicate member is a member without its counterpart. Here: `device_binding` is `lone per need` and typed by `need`, `binding` `one per route` and typed by `route`; `item` makes a duplicate member a row of its own.
30. **An optional cap** (11; 10 "Load"; closes Open 18 and tracker `optional_app_cap`). An absent cap is unlimited; a finite cap ceiling refuses it (`absent_cap_under_ceiling`); `cap_without_period` holds per capped app; the halt figure is derived for capped apps only.
31. **Which figures a ceiling bounds** (10 "Where each check runs": "a ceiling for each quota and for the weight and the cap"). The design does not list the quotas. Choice: the figures `ceiling_figure` names, each a figure of the manifest but `pool_blocks` (decision 41); a ceiling on a class size bounds every class of the app.
32. **The bound of a policy list** (10 "The load in a trace": "each bounded by a figure the configuration or `spec/budget` gives"). No figure is given. Choice: 255 for the bindings of devices (`grants`) and the bindings of routes of one policy, each list's `most` in `policy.dl`. A ceiling is one row per figure of a closed set, so its list needs no bound of its own. A load's `policy_item` records (`spec/trace`) are bounded by this figure.
33. **The fragment of a grant** (11 "The planning test": "less a fragment per grant"). The design does not give its size. Choice: MAXSTEP - 1, the most a grant can leave that no step fits, since a step costs at most MAXSTEP and runs only if its cost fits.
34. **The image's rules in this specification** (10 "Where each check runs"). The header and body rules are the image's, run by the verifier and admission from one generated table. This specification still checks those of them that read the manifest (`class_started_and_spawned`, `spawned_class_restarts`, `restart_bound_missing`, the restart ranges, `heap_space_misaligned`, `process_block_too_large`, `slot_identities_exceed_word`, `record_exceeds_mailbox`, `fuel_cap_below_maxstep`, the weight and limit intervals), so a rule is stated in two specifications until `spec/image` states it (tracker `budget_image_rules_one_source`). The cases of section 10 that pair an image rule with another, a malformed schema with an undersized mailbox and a bad function with a weight out of range or a heap above its ceiling, need the schema and function rules, which this specification does not model: they are `spec/image`'s forbidden samples. Here, `figure_above_ceiling` is a policy rule and `record_exceeds_mailbox` reads only a schema's figures.
35. **The planning finding for a binding** (10 "The catalog and the selection"). A required app bound to an optional app, or to one a declared recovery selection leaves out, is valid and reported: `required_route_may_close`, beside `optional_app_left_out`. The full catalog's clean cases therefore make every app a route of a required app reaches required.
36. **The order inside a phase** (10 "Decisions every reader needs": "Each rule has one position"). The design names the phases and leaves the order within one to this specification. Decision: `load_rule.rank`, a total order, in the order section 10's funnel reads the selection (the count, the lists, then the rules on the whole selection) and, for bindings, `address_on_route` before `forms_differ`. Still open: the order of the several bindings one entry completes (tracker `budget_load_order_rest`).
37. **Q in the planning test** (11 "The planning test"). Q is `spec/isa`'s `turn_size`; `spec/sched` takes a quantum as a case fact. Choice: `turn_size` 512 as a design constant, copied as `MAXSTEP` is, until the specs share one source (tracker `budget_load_order_rest`).

### Devices

40. **One record, two times of judgment** (13 "The board's side"; 10 "Load"). Decided by the design: policy's bindings and the firmware's units are judged once, before any image is read, and requests in load order against what is left. So each of the rules on pins, places and identities stands twice in `load_rule`, in the selection phase under the name of a constraint and in the policy phase as a rule on a need. The kind of a binding of policy is compared with its need's in the policy phase, since only the image states the need's.
41. **Lines of the ledger that the design does not have** (16 "RAM"; tracker `budget_spec_lags_devices`). The design has no pools, no transfer records and no request metadata. Their ledger lines stay with the reference budget, whose figures are computed again on real sizes: `pool_class`, the column `transfer_records` of `driver`, `app.pending_io`, the `dma` arena, and the ceiling figures `pool_blocks` and `pending_io`, whose codes in `policy.dl` a trace holds. No rule holds an app to them but its own `request_metadata` line. The policy list `grants` counts policy's bindings of devices and keeps its name for the same reason.
42. **Native code beside apps on one unit** (13 "The board's side"). It "holds a place and an identity there, in the record from the start as a binding of policy is", but the design does not say where the entry and the identity are stated: the board's table marks whole units as the firmware's, and a binding of policy belongs to an app. Not modeled.
43. **Two units of the firmware that share a pin** (13 "The board's side"). The design has no two bound units on one pin and counts the firmware's among those in use, and does not say what follows when two of its own share one. Choice: `pin_bound_twice`, which refuses every selection on such a table.
44. **The bound of the list of entries that requests may name** (13 "Choosing a device"; 10 "The load in a trace"). A policy's lists are bounded before they are read, and the ready-made firmware lets an app name any entry, but the design gives neither a bound nor a form for "any". `policy.dl` lists no such list, so its length is not checked here.
45. **The order of the rules on one request** (13 "Load and replay", step 3; 10: "Each rule has one position"). The design has a bus with every place taken refused for its places and not for its addresses, so places come before identities. Choice for the rest: the firmware's unit, pins, places, identities; the same order for policy's bindings.

### Bindings and the descriptor of a step

38. **When a binding is decided** (10 "Catalog, load and activation", step 2). Decided by the design: with the entry that completes it, a route of an app to a service of its own at that app's entry. `binding.dl` states it as a rank.
39. **Whose number a step is compared with** (12 "One codec: descriptors"). Decided by the design: the one its own image gives what the step addresses, for every step that encodes or decodes. `spawn` addresses the argument of its class, a registration the process's own mailbox.
