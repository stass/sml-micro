# spec/bluetooth

What the build, the board's own check and the radio's driver must agree on of the services, the characteristics and the advertisement that an app states: how an identifier is read or derived, which identifiers a place may not have, the rules of the board's check, the bytes of both packets, the rows of the table, and what a phone's read and write are answered. Run with `ruby -I tools/strata/lib spec/bluetooth/test_bluetooth.rb`.

The program is `bluetooth.dl`. A case states one board: its apps in the order of their loads and the effective bindings at the entries of the radio, with what it expects of the packets and the table. `cases/` has the six examples of design 31 (`lamp`, `sensor`, `battery`, `button`, `porch`, `colors`), a product whose policy binds everything (`maker`), lists of both widths (`both_widths`), two apps in one service (`two_apps`), an app that lists another's services (`list_of_another_app`), the identifiers (`identifiers`) and a phone's requests (`requests`). `tools/gen/gen.rb` renders the constants and the tables into `smlm_bluetooth.h` and the module `Bluetooth`: what is kept, the fields of the packets, the flags of each sort of board, the rules of the check with their numbers, the kinds of a table's rows and the answers.

## Relations and the design they come from

| Relation | Content | Design 31 |
|---|---|---|
| `constant` | The bounds of a value, a name, a description, the data, the list and the count; the places; how often a board advertises, in units of 625 microseconds; the pause before a refused update is tried again. What follows from a packet's 31 bytes is derived | "The project file", "The advertisement", "Interfaces" |
| `text_constant` | The namespace and the separator of a derived identifier, the end of a short identifier's long form, the start of the default name | "Identifiers and the description", "The project file" |
| `read_as` | The identifier that a line's text states, in either form | "The project file" |
| `derived`, `hashed_text` | Pairs of names, the text that is hashed for each, and the identifier that another implementation derives | "Identifiers and the description" |
| `sent`, `short_number` | How an identifier goes out, in the table and in a packet | "What an identifier may not be" |
| `kept`, `kept_from` | The identifiers that an image may not state, by the place | "What an identifier may not be" |
| `app`, `binding`, `characteristic`, `allows`, `advertisement` | What the check is handed | "How the lines reach the board"; design 13, a unit's check |
| `packet_field`, `sort`, `filled`, `laid`, `packet_of` | The one calculation of both packets, at three moments: before the program has advertised and after its reset; with data of the greatest length, which alone says whether the lines fit; and with the data that a case states | "The advertisement" |
| `default_name`, `board_name` | The name on the air | "The project file" |
| `check_rule`, `breaks`, `verdict` | The rules of the check, the bindings that break each, and the check's one answer | "The board judges the whole" |
| `row_kind`, `stands_before`, `table_row` | The rows of the table in their order | "Two apps on one board", "Standard services" |
| `answer`, `answered` | What a phone's read and write are answered | "What a characteristic is" |

| Rule of the check | What it refuses |
|---|---|
| `identifier_kept` | A characteristic under an identifier of the table's own grammar or of a characteristic of the firmware's own services; a service, or a line of data, under one of the grammar or of those two services |
| `phone_may_nothing` | A characteristic that lets a phone do nothing |
| `first_too_long` | A first value of more bytes than the value may have |
| `description_not_text`, `name_not_text`, `name_with_zero` | A description or a name that is not UTF-8; a name with a zero byte |
| `data_misstated` | A key of the data that is no identifier and no company's number; a key without data, data without a key |
| `data_without_holder`, `holder_without_data` | Data in a setting; a device of a process with no data |
| `list_cut`, `listed_twice`, `listed_unstated` | A list that ends within an identifier, has one twice, or has one that the bindings give the table no service of |
| `service_of_two_apps` | A service of two apps where a request bound any of its characteristics |
| `packet_too_long` | A list and data that do not fit beside the flags, or a name that does not fit the answer to a scan |

| Constraint | What it refuses |
|---|---|
| `refused`, `packet_differs`, `table_differs`, `reading_differs`, `answer_differs` | A case whose bindings break a rule, or whose packet, table, text or request comes out otherwise than it states |
| `answer_not_one` | A request with no answer or with two |
| `not_loaded`, `case_disordered`, `case_advertises`, `not_bytes` | A case that states what the load refuses before the check runs; bindings of no kind, of two or out of order; data that no program could advertise; a string that is no bytes |
| `default_name_long` | A default name that does not fit |
| `separator_in_name`, `derived_not_by_name` | A name with the separator in it, so that two pairs could have one text; an identifier that is not of the version by names |
| `kept_nothing`, `row_not_kept` | A range that keeps nothing; a row that the firmware makes under an identifier that an image could state |

The tests refuse bindings for each clause of the check, each for its rule alone, and remove each clause in turn, after which something is admitted that was refused. Each other constraint fires on a sample. Faults planted in the calculations (a list always marked complete, data sent before there is any, a broadcaster with a search's flag, an address in lower case, a company's number high byte first, a table in the order of the bindings, a length judged before an offset) each change what the cases expect and nothing else.

## Where the expected values come from

The derived identifiers are those of Python's `uuid.uuid5` over the namespace and the text, and the test computes them a second time with Ruby's SHA-1, after holding that computation to the value that RFC 9562 prints (A.4). The packets were laid out by a script that shares nothing with the specification. What is kept is held to a list in the test, with what lies beside each identifier admitted.

The kept identifiers are those of Assigned Numbers of 9 December 2026: 3.6 (declarations, `2800` to `2803`), 3.7 (descriptors, `2900` to `2917`), 3.4 (the services `1800` and `1801`) and 3.8 (the characteristics); no other number of it lies in the two blocks `28xx` and `29xx`. The characteristics of the board's own services are those of the Core Specification, Vol 3, Part C, table 12.2, and Part G, table 7.1. Of Zephyr v4.5.0, `subsys/bluetooth/host/gatt.c` tells rows apart by `2800` to `2803` (lines 1839 and 1840, 1926, 2211 to 2218, 3661 to 3663) and `2902` (3653 to 3670), and treats `2900` to `2905` apart (678 to 714); it serves `2A05`, `2B29`, `2B2A` and `2B3A` (1111 to 1123), and `subsys/bluetooth/services/gap_svc.c` serves `2A00`, `2A01`, `2AA6` and `2A04` (146 to 177). `subsys/bluetooth/host/uuid.c` compares a short identifier and its long form as one (94 to 104), so a kept one is kept in both. The errors are those of Vol 3, Part F, table 3.4, as `include/zephyr/bluetooth/att.h` has them (lines 42 to 64), and the types of the fields those of Assigned Numbers 2.3.

## What is abstracted

The hash of a derived identifier is the test's and each user's, over the text and the namespace stated here. What the load judges of each binding by itself (its entry, its ranges, its place, its identity) is `spec/budget`'s and `spec/image`'s; `not_loaded` holds the cases to it. Whether bytes are UTF-8 is `spec/codec`'s to say, with the runtime's one judge of it: a case names the bytes that are none (`not_utf8`), and the test holds that to Ruby's judgment. The order of the parameters is that of the kinds' declarations. Time is not here: the effects on a characteristic's state, a notification's debt and an update of the advertisement are the driver's, with their conformance cases. A subscription is no request here, since its row exists only where `phone` has `notify` and the radio's stack answers it; nor are the firmware's own two services, whose rows come before these.

## Choices this specification makes

- **An identifier lies in an image in the order in which it is written,** as RFC 9562 has its bytes, and a company's number too. What prints it copies it, and the driver turns it round once, where it lays a row or a field.
- **The namespace** is a random identifier that was drawn for this and serves nothing else. The text of a characteristic is `lamp/brightness`; no name holds the separator.
- **The blocks of declarations and descriptors are kept whole,** so the list needs no change when Bluetooth assigns another descriptor.
- **Every characteristic that Bluetooth gives the board's own two services is kept,** whether or not the firmware serves it, so an option of the port adds none that an image could have.
- **The fit is the packet itself,** made with data of the greatest length and measured. There is no second count of its bytes.
- **The order in the advertisement** is the flags, the data, the short identifiers, the long ones; within a width, the order of the list.
- **One answer for several faults:** the least number, then the first binding, so an implementation can be held to it exactly.
- **A service of two apps is policy's alone:** one characteristic in it that a request bound is enough to refuse the app that comes second, whichever of the two requested.
- **The rows of a characteristic** are its declaration, its value, the subscription, the description. Services stand by the first binding of each.
- **What is judged first of a phone's write:** whether it asks for an answer, since an unanswered one has none to give; whether it is a part, which the server supports of nothing; then permission, offset and length.
- **The default name ends in the last two bytes of the address** as an address is written, in upper-case digits.
- **The figures:** a board advertises every 100 to 150 ms, which is what Bluetooth recommends for a board that nobody connects to while a person waits (Vol 3, Part C, appendix A, `adv_fast_interval2`; Zephyr's `BT_GAP_ADV_FAST_INT_MIN_2`), and here holds for both sorts and for as long as the board advertises, where Bluetooth recommends a second or more in the background, since design 31 has it several times a second; a refused update waits one second, so a radio that refuses for good costs one try a second; the count stops at 65,535; a description has at most 32 bytes. The 16 places of characteristics are provisional until the firmware is linked with a full table.

## Findings

1. **A short identifier has no short form in an image.** Design 31 had the board refuse a kept identifier "in its short form and in its long one", and has an image state every identifier in full. Resolved: an image has the 16 bytes alone and the two forms meet in the build (`read_as`); design 31 says so.
2. **What data may go out under.** Design 31 kept identifiers from services and characteristics and said nothing of a line of data. Resolved: it is held to a service's rule; design 31 says so.
3. **The table's own identifiers had no extent.** Resolved: the two blocks from which Bluetooth assigns them, whole; design 31 says so.
4. **An advertisement in a setting could state data, and a process could hold one without.** The first would take room for data that nobody can set; the second would have the driver send a field with no identifier. Resolved: two rules of the check; design 31 has them.
5. **A characteristic's name can be longer than its description may be,** and a service's name could hold the separator, so that `a/b` with `c` and `a` with `b/c` would have one identifier. Resolved: the build refuses both; design 31 says so.
6. **Services had no order among themselves.** Resolved: that of the first binding of each; design 31 says so.
