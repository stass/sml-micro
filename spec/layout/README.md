# spec/layout: the representation of datatypes and the layout of objects

`layout.dl` is the normative form of the algorithm in section 6 of the [design](../../docs/design/README.md), "Representation of datatypes" (steps 1 to 7 below), and of the object layouts that section 6 leaves to it ("The encodings are `spec/layout`'s"). From the monomorphic type declarations of a program it derives which datatypes are flat and which are boxed, the slot layout of each flat datatype, the null constructor of each datatype represented by one reference, the number of each constructor, and which types are scalar-only; and the shape of each object the program can create: each constructor of a boxed datatype, each ref, array and vector type, each closure, and the four built-in shapes, with the header word, the reference bitmap or element description, the count word, the limit of each kind of shape, and the size of an object created with a given count. The cases are the layout vectors.

```sh
ruby -I tools/strata/lib spec/layout/test_layout.rb
```

| File | Content |
|---|---|
| `object.dl` | The facts of an object that this specification and `spec/image` share, loaded before `layout.dl` by both: the words of an object, the header, the limit of each kind of shape (in words, bytes and bits), the range of a count, the kinds of shape and the four built-in shapes; for the constant section, the image reference bit, the place of the count word and the elements of the byte and bit string shapes. |
| `layout.dl` | The specification. |
| `cases/*.dl` | 41 well-formed cases (the vectors) and 15 malformed ones (`bad_*.dl`). A case that uses a type of another case does not repeat its declaration: its comment names that case's file, and the test loads that file first (`USES` in the test). |
| `broken_merge.dl`, `broken_width.dl`, `broken_tag.dl`, `broken_nullary.dl`, `broken_null.dl`, `broken_linked.dl` | Deliberately wrong additions to the rules. The test loads each with `layout.dl` and shows that the consistency constraints, or the key of `null_constructor`, fire. The test also edits `object.dl` or `layout.dl` in place (`EDITED`), where an addition cannot show a check: a kind of shape given another description in `object.dl`, and a capacity rule that forgets the count word. |
| `test_layout.rb` | For each vector, the exact rows of the result relations and no finding. The rows are written as facts, in a block for each datatype, constructor and shape. For each malformed case and broken or edited variant, the complete list of findings. It also checks that every case has an expectation, that every `forbid` fires somewhere, the rows of the design's table and the rows of the built-in shapes. |

## What is modeled

- Steps 1 to 7 of "Representation of datatypes", the paragraph after them (the null constructor), and every row of its table.
- From "Slots" and "References and views": the slot counts of scalars, 64-bit integers, floats (`f32` one scalar slot, `real` two, as "Floats are never boxed" states), references, views and `unit`, which reference slots may be null, and the label order of record fields that "Slots" leaves to this specification.
- From "Object layout", with the header, limits, kinds of shape and built-in shapes of `object.dl`: the shape of each constructor of a boxed datatype (an image singleton included), ref, array, vector and closure, and the built-in ones; the payload and the reference bitmap of each shape with a bitmap (the loan descriptor's included), payload word i at bit i mod 32 of bitmap word i div 32; the element description of each array (a packed width for which element types, or a run of slots) and of the byte and bit strings, the count word, the slots one element instruction moves, and the largest count of each.
- From "Vectors": a vector shape names the array shape of its element and has no description of its own; a program with a vector type has the array type of its element.
- From "Structural words" and "Limits": the size of an object created with a given count, `Bounds` for a negative count and `ObjectTooLarge` above the limit, the same in every location.
- From "Closures and recursive groups": a closure's shape names its function, and its payload is its captures in order.
- From section 12, "Costs": the property scalar-only (a message whose representation holds no reference), which decides whether a message is received without allocation.

## What is abstracted away

- Types are monomorphic and named. Polymorphism, abbreviations and abstract types are resolved before the facts are written ("an abstract type is represented as its implementation is").
- Step 1's exemption is read from a declaration before specialization, and the facts hold no type parameter, so it is an input: the mark `exempt` on each instance of an exempt declaration. The specification cannot check that a mark matches its declaration; it checks only the consequence step 1 relies on, that no cycle runs through exempt datatypes, tuples and records alone (`forbid infinite_type`); see Resolved 15. The cases mark the instances of exempt declarations with a type parameter (`option`, `result`, `'a maybe`, `'a w`). A declaration whose payloads name no datatype at all is exempt too, but it reaches nothing, so its mark would change no result and the cases leave it out.
- Step 3 reads the exemption with the contents of a `ref` counted as a component, so an exempt declaration may lose it there: the mark `names_in_ref`, an input for the same reason. It refers to `exempt`, so a mark on a datatype that is not exempt is a `Dangling` finding (case `bad_names_in_ref`), and an exempt datatype that names itself inside a ref without the mark is a finding of `unmarked_name_in_ref` (case `bad_unmarked_cell`).
- A managed reference type (ref, array, vector, function type) is one reference slot, and an occurrence under one leads nowhere (step 1), but for the contents of a ref in the question whether a datatype is linked (step 3). A ref, array or vector type names its element (`object_type`), which gives its shape; a function type is opaque (`reference`), and each closure is stated with its captures (`closure`, `capture`), as closure conversion produces them.
- The components of a product are an input, in layout order: position order for a tuple and label order for a record ("Slots"). The facts supply them in that order with their labels, and `forbid label_order` checks the order.
- The numbering of shape IDs and the encoding of a shape in the table are `spec/image`'s, and so are the admission rules on shapes (a vector naming a mutable array shape, a closure naming a function of the image, the built-in shapes of no allocation and no constant) and the checks of constants against these layouts. The header, the limits, the kinds of shape and the built-in shapes are in `object.dl`, which both specifications load.
- Flat refs: the compiler may store the contents of a ref in the place of the ref in a constructor's payload, where the whole program shows that it lives only there (design 6, "A flat ref is a field that is stored into"). The payloads here are those of the types as declared.
- The words of the writer record are section 7's (M7.5, tracker `writer_record_any_image_invariant`): it has a built-in shape here and no payload.
- The order of bytes inside a word of a packed object, the bit order of a bit string, and the order of the two words of a `u64`, `i64` or `real` (low word first, "Slots") are not modeled: a `real` is `ss`.
- A request's count is an input; where it comes from (an allocation's length slot, a decoded length, a constant) is the instruction's, the codec's or the image's.
- The built-in types are `u8 u16 u32 i8 i16 i32 char f32` (scalar), `u64 i64 real` (two scalar slots), `bytes` and `unit`. This list was not checked against section 4; a case declares any other one-slot type with `scalar`.

## Slot sequences

A slot sequence is a string with one letter for each slot: `s` is a scalar, `r` a reference its type makes non-nullable, `n` one its type makes nullable. Null appears only in nullable slots of a value code can observe; an array the Basis is still filling holds null in its unwritten elements, `r` ones included, which no code reads (design 6, "References and views"). Positions count from 1; position 1 is the first payload slot, and the tag of a flat datatype, when it has one, is slot 0 (step 4). The payload words of an object count from 0, as the reference bitmap needs: payload word i holds the slot at position i + 1.

## Fact schema

A case states these relations. `ord` counts from 0 without gaps. A datatype is a block that holds its `exempt` mark and its constructors, and a constructor is a block that holds its components, so `constructor` takes `datatype` from the block, and `arg` takes `ctor`:

```
datatype(id: :u32_option) {
  exempt().
  constructor(id: :NONE, ord: 0).
  constructor(id: :SOME, ord: 1) { arg(ord: 0, type: :u32). }
}
```

| Relation | Meaning |
|---|---|
| `scalar(id)` | A one-slot type that is not a reference, besides the built-in ones. |
| `reference(id)` | A function type: a reference to a closure. |
| `object_type(id, kind, element)` | A ref, array or vector type (`kind` `:cell` for a ref, `:array` or `:vector`, `object.dl`'s names) and its element type. One of each kind for each element. |
| `product(id)` | A tuple or record type. |
| `field(product, ord, type)` | Component `ord` of a product: a tuple's in position order, a record's in label order. `type` names a declared or built-in type. |
| `label(product, ord, name)`, `number_label(product, ord, value)` | The label of a record field: a name (a string) or a numeric label. A tuple has none. |
| `closure(id, function)`, `capture(closure, ord, type)` | A closure, the function its shape names, and its captured values in the order closure conversion fixes. |
| `request(id, shape, count)` | The creation of an object of a shape with an element description (its own or, for a vector, its array's) and a count. Any other shape is a `Dangling` finding (case `bad_request_shape`). |
| `datatype(id)` | A datatype. |
| `constructor(id, datatype, ord)` | Constructor `ord` of a datatype, in declaration order. `ord` is the constructor's number of step 7. A constructor has the name the program gives it (`:SOME`, `:TooLarge`). Constructor names are unique in a case and differ from type and closure names, so the second instance of `option` in a case has `:NONE2` and `:SOME2`, or a letter for its type (`:NONE_p`). |
| `arg(ctor, ord, type)` | Payload component `ord` of a constructor. A constructor declared without a payload has none. `type` names a declared or built-in type. |
| `exempt(id)` | The datatype's declaration is exempt from step 1: its payloads reach a datatype only through its own type parameters. |
| `names_in_ref(id)` | An exempt declaration that is not exempt for step 3: a payload reaches a datatype through a `ref` otherwise than through a type parameter. |

Results:

| Relation | Meaning |
|---|---|
| `repr(datatype, representation)` | `:scalar` (only a tag), `:nullable` (step 5's nullable reference), `:flat` or `:boxed`. Exactly one row for each datatype. A datatype with one constructor that is not boxed is `:flat` without a tag, whatever its payload: over a nullable reference it is one `n` slot. |
| `expansion(ctor, slots)` | Step 2: the expanded payload of a constructor. |
| `layout(datatype, tag, width, kinds)` | For a datatype that is not boxed: whether slot 0 is a tag, the number of payload slots, and their kinds. |
| `slot(datatype, pos, kind, nullable)` | The same layout, one row for each payload slot. `kind` is `:scalar` or `:reference`. |
| `inactive(ctor, pos, fill)` | A payload slot the constructor does not use, and what it writes there: `:zero` or `:null`. |
| `boxed(datatype, why)` | Why a datatype is boxed: `:recursive`, `:wide`, `:mixed` or `:linked`. |
| `wide(ctor, width)` | A constructor whose payload has more than three slots. |
| `mixed(datatype, pos)` | A position that is a scalar under one constructor and a reference under another. |
| `shape(id, kind)` | A shape and its class: one of `object.dl`'s kinds of table shape (`:constructor`, `:cell`, `:closure`, `:array`, `:vector`), which says whether it has a reference bitmap or an element description and whether a store may name it, or `:builtin`. A shape is named by what it describes: a constructor of a boxed datatype other than its null constructor (image singletons included), an object type, a closure, or one of the four built-in shapes, which every program has. |
| `box(shape, words, bytes)` | The object of a shape with a reference bitmap: payload words, and bytes with the header. The writer record has none (see above). |
| `box_ref(shape, word)` | The payload words, from 0, that hold a reference. |
| `bitmap(shape, index, bits)` | Bitmap word `index` of the shape as an integer: bit `i mod 32` of word `i div 32` is set when payload word i holds a reference. One row for each 32 payload words or part of them; none for a shape without payload. |
| `packed(shape, bytes)`, `bit_count(shape)` | The element description of a packed array, byte string or bit string: its width, one or two bytes; a bit string counts in bits. |
| `element_slots(shape, slots)` | The slots of one element of an array or vector shape, the width of an element instruction's value operand: one for a packed element, the run's otherwise. |
| `run(shape, slots)` | The element description of any other array: the slots of one element. |
| `count_word(shape, word)` | The payload word that holds the count, word 0, where the shape has one: a packed shape and a run of no slot. The elements follow it. |
| `freezes(vector, array)` | The array shape a vector shape names, whose description is the vector's. |
| `capacity(shape, count)` | The largest count of a shape with its own element description. |
| `created(request, words, bytes)` | A request that creates its object: payload words, the count word included, and bytes with the header. |
| `refused(request, fault)` | A request that faults: `:bounds` (a negative count) or `:object_too_large`. |
| `tag(ctor, datatype, value, role)` | Step 7: the constructor's number and what it is: `:tag` (slot 0 of a flat datatype), `:value` (a scalar datatype) or `:shape` (the tag in the shape of a boxed one). No row for a datatype without a tag slot, nor for a null constructor ("Null carries no number"). |
| `null_constructor(ctor, datatype)` | The datatype's null constructor: the nullary constructor of a `:nullable` datatype, and the first nullary constructor of a boxed one. At most one for each datatype; none for a datatype of one constructor. |
| `singleton(ctor)` | A nullary constructor of a boxed datatype after its null constructor: an image singleton. |
| `scalar_only(type)` | The representation of the type has no reference slot. |
| `expand(type, slots)` | The slots of a value of any type as a component. |
| `weak(ctor, slots)` | The expanded payload of a constructor with `r` replaced by `n`: the form step 3 compares and step 4 stores. |

## Rules and the design

| Design text | Relations and constraints |
|---|---|
| Slots: 32-bit slots; `f32` one scalar slot; `u64`, `i64`, `real` and a writer two, views three, `unit` none | `basic`, `builtin(:unit)`, `bound(:word_bytes)` |
| Slots: tuple components in position order, record fields in the label order this specification fixes: numeric labels by value, then the others by byte comparison | `field.ord` (an input), `label`, `number_label`, `labeled`, `label_before`; `forbid label_order` |
| References and views: a view is owner reference, bit offset, bit length | `basic(form: :view)` = `rss` |
| References and views: "Null appears only in slots declared nullable" | letter `n`, `slot.nullable`, `forbid null_in_nonnullable` |
| Step 1: a datatype that reaches itself is boxed, every such datatype and not one for each cycle; it reaches through payloads, tuples and records, not through a reference | `inside`, `reaches`, `recursive`, `boxed(why: :recursive)` |
| Step 1: unless its declaration is exempt; every cycle holds a datatype that is not exempt | `exempt` (an input), `not exempt` in `recursive`; `transparent`, `nests`, `forbid infinite_type` |
| Step 2: expansion into slots, in order, a nested tag slot included | `expand`, `prefix`, `seq`, `expansion`, `weak` |
| Step 2: a constructor whose payload has no slots counts as nullary | `occupies`, `carries`, `nullary`, `has_nullary`; `forbid nullary_disagrees` |
| Step 3: at most three payload slots, one kind for each position, no reordering | `merge`, `agreed`, `unboxed`; the failures `wide` and `mixed`; `forbid position_of_two_kinds`, `forbid flat_too_wide` |
| Step 3: not flat when linked: it reaches itself through a ref, its declaration not exempt with the contents of a ref counted, and a payload has two slots or more | `component`, `links`, `names_in_ref` (an input), `exempt_in_refs`, `links_itself`, `linked`, `boxed(why: :linked)`, `bound(:linked_payload_slots)`; `transparent_in_refs`, `unmarked`, `forbid unmarked_name_in_ref`; `forbid linked_in_slots` |
| Step 4: tag in slot 0, payload from slot 1, as wide as the widest constructor | `tagged`, `layout`, `slot`, `pos`; `forbid tag_missing` |
| Step 4: one constructor: no tag, exactly its payload, nullability included | `untagged`, `layout(tag: 0)`, the `untagged` rule of `expand` |
| Step 4: unused slots are zero or null; reference slots are nullable | `inactive`, `kind.fill`; `weak`, and through `agreed` the `expand` of a tagged datatype |
| Step 5: two or more constructors, all nullary: a scalar | `repr(representation: :scalar)` |
| Step 5: exactly two constructors, one nullary and one whose payload is one non-nullable reference, in either order: that reference, nullable | `pair_payloads`, `niche`, `repr(representation: :nullable)`; the second `tagged` rule |
| Step 6: everything else is boxed; the first nullary constructor is null, further ones are singletons; a boxed datatype with a nullary constructor is a nullable reference | `boxed`, `box`, the `boxed` rules of `expand`, `later_nullary`, `singleton` |
| The paragraph after the steps: null is the first nullary constructor wherever a datatype with one is one reference; a datatype of one constructor has none of its own | `null_constructor` and its key, one for each datatype |
| Steps 1 to 6 give one representation | `forbid no_representation`, `forbid two_representations` |
| Step 7: constructors numbered from zero in declaration order; the number is the tag, the value or the shape tag; null carries no number | `constructor.ord`, `tag` and its keys; `not null_constructor` in `tag`; `forbid constructor_order` |
| Object layout: a header holds a shape ID and the payload size in words | `object.dl` (header bounds, `forbid header_not_one_word`) |
| Object layout: a shape has a reference bitmap or an element description, and states whether it is mutable; four shapes are built in | `object.dl` (`description`, `shape_kind`, `builtin_shape`); `shape_class`, `object_kind`, `shape`; the rules of `payload`, `packed`, `run`, `freezes` and `element_slots` keyed on `shape_kind.described`; `forbid shape_without_description` |
| Object layout, Closures, Records of a scope: boxed datatypes, refs and closures have bitmap shapes; a closure's payload is its captures; the loan descriptor, pointer-free, holds a block index, a generation and a length (Open 12) | `payload`, `box`, `closure`, `capture` |
| Object layout: one bitmap bit for each payload word, set where it holds a reference | `box_ref`, `bitmap_length`, `bitmap`, `bound(:bitmap_word_bits)` |
| Limits: 256 payload words for a bitmap shape; a larger static one is rejected at compile time | `bound(:object_payload_words)`, `bound(:bitmap_words)` (object.dl), `forbid object_too_large` |
| Object layout: an element description is a packed width or a run of slots; a packed object, and an array of elements of no slot, has a count word; an element instruction moves one element's slots | `packing`, `packed`, `bit_count`, `run`, `count_word`, `element_slots` |
| Vectors: a vector shape names the array shape it freezes and reads its description | `freezes`, `described_by`; `forbid shape_without_description` |
| Limits and Structural words: an element-described object holds what the size field can state, a count word included; every count is a non-negative `int` | `capacity`; `bound(:element_payload_bytes)`, `bound(:element_payload_bits)`, `bound(:element_payload_words)`, `bound(:max_count)` (object.dl); `forbid created_beyond_size_field` |
| Structural words, Limits: creation derives the size from the count; a negative count is `Bounds`, one above the limit `ObjectTooLarge`, in every location | `request`, `described_by`, `elements`, `created`, `refused`, `refusal` (spec/isa's fault names) |
| Section 12, Costs: no reference in the representation, no allocation | `scalar_only` |

Malformed input is reported by the key of `name` (types, constructors and closures share one name space, so a constructor or closure named as a type, or a closure named as a constructor, is a duplicate), by `forbid component_order`, `constructor_order`, `infinite_type`, `label_order` and `shape_without_description` (a vector without the array type of its element), by the key of `shape` (an object type, closure or constructor named like a built-in shape), by the `type` columns of `field` and `arg` (a component of an undeclared type), and by the clauses of the input relations (a datatype without a constructor, a type declared twice).

### Why the rules walk the constructors

The representation of a datatype depends on the representation of the datatypes inside it: a boxed component is one slot and a flat one several. A stratified Datalog cannot negate a relation inside its own recursion, so "flat" cannot be written as "not boxed". The specification states both sides positively. `merge` walks the constructors in order and holds while each agrees with those before it; two payloads agree exactly when one is a prefix of the other, because a constructor uses positions 1 to its width. `wide` and `mixed` are the failures of step 3, stated without the walk. The constraints `no_representation` and `two_representations` check that the two sides cover every datatype and never overlap. Step 5 is stated positively too: the two payloads of a datatype of two constructors, written one after the other, are `r` exactly for step 5's case, so `niche` asks for `r` and the second `tagged` rule for anything else.

The only relations negated inside the walk are `recursive`, `links_itself` and `has_nullary`, and all three follow from the declarations alone: step 1 is decided for the whole program before any payload is expanded, and so is whether a constructor is nullary. `has_nullary` needs its own derivation. Step 6 makes a boxed datatype `n` when it has a nullary constructor and `r` when it has none, and "nullary" means "no payload slot", so read off the expansion it would depend on itself: in `datatype expr = Num of u32 | Neg of expr` the expansion of `Neg` needs that of `expr`, which needs to know that `Neg` is not nullary. `occupies` decides whether a type has at least one slot without expanding it (a basic slot, a tag, a datatype step 1 boxes, or a component that occupies one), and `forbid nullary_disagrees` checks the result against the expansion of every constructor.

## Layout vectors

`tag` is the tag slot. Payload letters are as above. "References" lists the payload words of an object, from 0, that hold a reference. Constructors are numbered from zero in declaration order in every case (step 7). "Null" names the datatype's null constructor, which has no number stored anywhere. The test holds the exact rows, the numbers included.

| Case | Datatype | Representation | Inactive slots | Scalar-only |
|---|---|---|---|---|
| `u32_option` | `u32 option` | Flat: tag, s | `NONE`: 1 zero | yes |
| `result_unit_send_error` | `sendError` = `Full`, `Closed` or `TooLarge` | Scalar: 0, 1, 2 | | yes |
| | `(unit, sendError) result` | Flat: tag, s. `Ok of unit` counts as nullary | `Ok`: 1 zero | yes |
| `left_right` | `Left of u32` or `Right of u32 * u32` | Flat: tag, s, s | `Left`: 2 zero | yes |
| `data_retry` | `Data of bytes` or `Retry of bytes` | Flat: tag, n, s, s | | no |
| `empty_pair` | `Empty` or `Pair of bytes * u32` | Boxed, wide: `Pair` has 4 slots. `Pair`: 4 words, 20 bytes, references {0}. `Empty`: null | | no |
| `lexeme` | `Eof`, `Comma` or `Word of bytes * u32` | Boxed, wide. `Word`: 4 words, 20 bytes, references {0}, shape tag 2. `Eof`: null. `Comma`: singleton, shape tag 1 | | no |
| `value_error` | `Value of bytes` or `Error of u32` | Boxed, mixed at position 1. `Value`: 3 words, 16 bytes, references {0}. `Error`: 1 word, 8 bytes, no reference | | no |
| `end_next` | `c` = `End` or `Next of c` (the form of `nat`) | Boxed, recursive. `Next`: n; 1 word, 8 bytes, references {0}. `End`: null | | no |
| `u32_list` | `u32 list` = `nil` or `::` (`cons`) `of u32 * u32 list` | Boxed, recursive. `cons`: s, n; 2 words, 12 bytes, references {1}. `nil`: null | | no |
| | `u32 list option` | Flat: tag, n (`nil` already takes null) | `NONE`: 1 null | no |
| `tree` | `Leaf` or `Node of tree * u32 * tree` | Boxed, recursive. `Node`: n, s, n; 3 words, 16 bytes, references {0, 2}. `Leaf`: null | | no |
| `recursive_option` | `Node of u32 * node option` | Boxed, recursive, no nullary constructor: a non-nullable reference. `Node`: 2 words, 12 bytes, references {1} | | no |
| | `node option` | Nullable reference: n. `NONE`: null | `NONE`: 1 null | no |
| `presence` | `Absent` or `Present of node`, declared after `node` | Nullable reference: n. `Absent`: null | `Absent`: 1 null | no |
| | `mnode maybe`, `'a maybe` = `MAbsent` or `MPresent of 'a` (exempt) | Nullable reference: n. `MAbsent`: null | `MAbsent`: 1 null | no |
| | `MNode of u32 * mnode maybe` | Boxed, recursive. `MNode`: 2 words, 12 bytes, references {1} | | no |
| | `TNode of u32 * tpresence` and `tpresence` = `TAbsent` or `TPresent of tnode`, declared together | Both boxed, recursive. `TNode`: s, n; 2 words, references {1}. `TPresent`: r; 1 word, references {0}. `TAbsent`: null | | no |
| `option_of_self` | `s` = `A` or `B of s option` | Boxed, recursive. `B`: s, n; 2 words, 12 bytes, references {1}. `A`: null | | no |
| | `s option` | Flat: tag, n | `NONE`: 1 null | no |
| `tagged_wrapper` | `Item of u32 * item tagged`, `'a tagged` = `Tagged of 'a option * u32` (not exempt) | Boxed, recursive. `Item`: 2 words, 12 bytes, references {1} | | no |
| | `item tagged` | Boxed, recursive (the conservative box of step 1). `Tagged`: n, s; 2 words, 12 bytes, references {0} | | no |
| | `item option` | Nullable reference: n. `NONE`: null | `NONE`: 1 null | no |
| `wrapped_pair` | `T of (t w * u32) option`, `'a w` = `W of 'a * u32 * u32` (exempt) | Boxed, recursive. `T`: n; 1 word, 8 bytes, references {0} | | no |
| | `t w` | Flat: no tag, r, s, s | | no |
| | `(t w * u32) option` | Boxed, wide: `SOME` has 4 slots and allocates. `SOME`: 4 words, 20 bytes, references {0}. `NONE`: null | | no |
| `zero_slot_payload` | `z` = `Z` | Flat: no tag, no slot | | yes |
| | `Empty of z` or `Present of u32 vector` | Nullable reference: n. `Empty`: null | `Empty`: 1 null | no |
| | `PresentR of u32 vector` or `EmptyR of z` | Nullable reference: n. `EmptyR`: null | `EmptyR`: 1 null | no |
| `real_option` | `real option` | Flat: tag, s, s | `NONE`: 1 and 2 zero | yes |
| | `f32 option` | Flat: tag, s | `NONE_f`: 1 zero | yes |
| `float_payload` | `Muted` or `Level of {gain : f32, offset : real}` | Flat: tag, s, s, s (`gain`, then the two words of `offset`) | `Muted`: 1, 2 and 3 zero | yes |
| | `Fix of real * real` or `Lost of f32` | Boxed, wide: `Fix` has 4 slots. `Fix`: 4 words, 20 bytes. `Lost`: 1 word, 8 bytes. No reference | | no |
| | `Mark of u32 * real * bytes` or `Unmarked` | Boxed, wide: 6 slots. `Mark`: s, s, s, r, s, s; 6 words, 28 bytes, references {3}: the `real` at payload words 1 and 2, directly after the `u32`, with no alignment beyond four bytes. `Unmarked`: null | | no |
| `nested_option` | `u32 option option` | Flat: tag, s, s (the inner tag, then the value) | `NONE`: 1 and 2 zero | yes |
| `span_point` | `Span of u64 * u64` or `Point of u32` | Boxed, wide: `Span` has 4 slots. `Span`: 4 words, 20 bytes. `Point`: 1 word, 8 bytes. No reference | | no |
| `bytes_option` | `bytes option` | Flat: tag, n, s, s | `NONE`: 1 null, 2 and 3 zero | no |
| `summary_record` | `Summary of {flags : u8, t : i16, peak : u32}` | Flat: no tag, s, s, s (`flags`, `peak`, `t`) | | yes |
| `enum` | `Low`, `Mid` or `High` | Scalar: 0, 1, 2 | | yes |
| `mutual_recursion` | `a` = `Stop` or `Go of u32 * b` | Boxed, recursive. `Go`: s, r; 2 words, 12 bytes, references {1}. `Stop`: null | | no |
| | `b` = `Back of a` | Boxed, recursive. `Back`: n; 1 word, 8 bytes, references {0} | | no |
| `u64_payload` | `Never` or `At of u64` | Flat: tag, s, s | `Never`: 1 and 2 zero | yes |
| | `Span of u64 * u64` | Boxed, wide: 4 slots. `Span`: 4 words, 20 bytes, no reference | | no |
| | `u64 * u64` (a tuple) | Four slots: s, s, s, s | | yes |
| `nested_tag` | `Idle` or `Reading of u8 * u32 option` | Flat: tag, s, s, s | `Idle`: 1, 2 and 3 zero | yes |
| | `Both of u32 option * u32 option` | Boxed, wide: 4 slots. `Both`: 4 words, 20 bytes, no reference | | no |
| `option_boxed` | `outcome option`, `outcome` boxed without a nullary constructor | Nullable reference: n. `NONE`: null | `NONE`: 1 null | no |
| | `outcome option option` | Flat: tag, n | `NONE`: 1 null | no |
| `option_flat` | `either option`, `either` = tag, s, s | Flat: tag, s, s, s | `NONE`: 1, 2 and 3 zero | yes |
| | `packet option`, `packet` = tag, n, s, s | Boxed, wide: `SOME` has 4 slots. `SOME`: 4 words, 20 bytes, references {1}. `NONE`: null | | no |
| `option_in_cycle` | `Queue of u32 * (queue * u32) option` | Boxed, recursive. `Queue`: 4 words, 20 bytes, references {2} | | no |
| | `(queue * u32) option` | Flat: tag, n, s | `NONE`: 1 null, 2 zero | no |
| | `Chunk of (chunk * bytes) option` | Boxed, recursive. `Chunk`: n; 1 word, 8 bytes, references {0} | | no |
| | `(chunk * bytes) option` | Boxed, wide (step 6, not step 1): `SOME` has 4 slots. `SOME`: 4 words, 20 bytes, references {0, 1}. `NONE`: null | | no |
| `single_nullary` | `Token` | Flat: no tag, no slot | | yes |
| | `token option` | Scalar: `NONE` 0, `SOME` 1 | | yes |
| `reference_wrappers` | `u32 ref option` | Nullable reference: n. `NONE`: null | `NONE`: 1 null | no |
| | `Handle of u32 ref` | Flat: no tag, r | | no |
| | `handle option` | Nullable reference: n. `NONE`: null | `NONE`: 1 null | no |
| | `Nil` or `Box of u32 ref` | Nullable reference: n (step 5 by shape). `Nil`: null | `Nil`: 1 null | no |
| | `Start`, `At of u32 ref * u32` or `Shared of u32 ref` | Flat: tag, n, s | `Start`: 1 null, 2 zero. `Shared`: 2 zero | no |
| | `Shelf of u32 ref option` | Flat: no tag, n. No null constructor of its own: `Shelf NONE` is the payload's null | | no |
| | `shelf option` | Flat: tag, n | `NONE`: 1 null | no |
| `reference_cycle` | `Leaf` or `Node of tree array` | Nullable reference: n. `Leaf`: null | `Leaf`: 1 null | no |
| | `Stream of unit -> stream` | Flat: no tag, r | | no |
| `linked` | `node` = `End` or `Node of u32 * node ref` | Boxed, linked. `Node`: s, r; 2 words, 12 bytes, references {1}. `End`: null | | no |
| | `Disk of u32 * disk option ref` | Boxed, linked, no nullary constructor. `Disk`: 2 words, 12 bytes, references {1} | | no |
| | `disk option` | Nullable reference: n. `NONE`: null | `NONE`: 1 null | no |
| | `page` = `Page of u32 * entry ref` and `entry` = `Entry of page ref`, declared together | `page`: boxed, linked; 2 words, references {1}. `entry`: flat, no tag, r: one payload slot | | no |
| | `link` = `Link of hop * u32` and `hop` = `Hop of u32 * link ref`, declared together | `link`: boxed, linked; 2 words, references {0}. `hop`: boxed, linked; 2 words, references {1} | | no |
| | `stage` = `Idle`, `Done` or `Stage of u32 * stage ref` | Boxed, linked. `Stage`: 2 words, 12 bytes, references {1}. `Idle`: null. `Done`: an image singleton | | no |
| `linked_exempt` | `Item of u32 * (item * u32) option ref` | Boxed, linked. `Item`: 2 words, 12 bytes, references {1} | | no |
| | `(item * u32) option` | Flat: tag, n, s: exempt in both readings | `NONE`: 1 null, 2 zero | no |
| | `u32 cell`, `'a cell` = `Cell of 'a * 'a cell ref` (exempt, `names_in_ref`) | Boxed, linked. `Cell`: 2 words, 12 bytes, references {1} | | no |
| `unlinked` | `chain` = `Stop` or `Next of chain ref` | Nullable reference: n. `Stop`: null | `Stop`: 1 null | no |
| | `step` = `Halt`, `Skip` or `Jump of step ref` | Flat: tag, n | `Halt`, `Skip`: 1 null | no |
| | `grid` = `Blank` or `Grid of u32 * grid array` | Flat: tag, s, n: an array leads nowhere | `Blank`: 1 zero, 2 null | no |
| | `Table of u32 * table array ref` | Flat: no tag, s, r: the ref is looked through, the array in it is not | | no |
| | `gauge` = `Off` or `Gauge of u32 * chain ref` | Flat: tag, s, n: `chain` does not lead back to it | `Off`: 1 zero, 2 null | no |
| | `tree entry`, `'a entry` = `Entry of 'a * int option ref` (exempt, `names_in_ref`), with `tree` = `Leaf` or `Tree of tree entry` | Flat: no tag, n, r: its cycle passes through no ref. `tree`: boxed, recursive; `Tree`: 2 words, references {0, 1}. `Leaf`: null | | no |
| `bitmap_words` | `Big of u32 ref * w32 * u32 ref * u32 * u32 ref`, `w32` a tuple of 32 scalar slots | Boxed, wide: 36 slots. `Big`: 36 words, 148 bytes, references {0, 33, 35}; bitmap word 0 is 1, bitmap word 1 is 10 | | no |
| `reference_cycle` | `Bare` or `Grove of forest vector` | Nullable reference: n (a vector makes no cycle). `Bare`: null | `Bare`: 1 null | no |
| `record_labels` | `{10 : u32, 2 : u8, a : u16, B : u32}` | Fields in the order 2, 10, B, a | | yes |

Shapes. "Count word" is payload word 0 holding the count; "capacity" is the largest count.

| Case | Shape | Layout |
|---|---|---|
| (every case) | byte string, bit string | Packed a byte wide, count in bytes and in bits; count word; capacity 262,136 bytes, and 2,097,088 bits |
| | loan descriptor | 3 words, 16 bytes, no reference |
| | writer record | No payload stated (section 7's) |
| `lexeme` | `Comma`, an image singleton | 0 words, 4 bytes: a header alone |
| `reference_wrappers`, `bitmap_words`, `refs_closures`, `arrays_vectors` | `u32 ref` | 1 word, 8 bytes, no reference |
| `refs_closures` | `real ref`, `bytes ref`, `unit ref` | 2 words, no reference; 3 words, reference {0}; 0 words |
| | closure of `even` capturing `k : u32`; a reader capturing a view and a `u32 ref`; a closure capturing nothing | 1 word; 4 words, references {0, 3}, bitmap 9; 0 words |
| `zero_slot_payload` | `u32 array`, `u32 vector` | Run `s`, capacity 65,535; the vector freezes the array |
| `reference_cycle` | `tree array`, `forest array`, `forest vector` | Run `n`, capacity 65,535; the vector freezes `forest array` |
| `arrays_vectors` | `u8 array`, `u8 vector`, `char array` | Packed a byte wide, count word, capacity 262,136; one slot an element |
| | `{a : u8} array`, `(u8 * unit) array` | Packed a byte wide as `u8 array` is, capacity 262,136; `(u8 * u8) array` is run `ss`, capacity 32,767 |
| `token_product` | `(u8 * token) array`, `token` = `Token` | Run `s` (two leaves), capacity 65,535 |
| | `u16 array` | Packed two bytes wide, count word, capacity 131,068 |
| | `(u32 * bytes) array`, its vector | Run `srss`, capacity 16,383 |
| | `u32 ref array`, its vector | Run `r`, capacity 65,535 |
| | `real array` | Run `ss`, capacity 32,767 |
| | `unit array`, `unit vector` | Run of no slot, count word, capacity 2^31 - 1 |
| `requests` | byte string of 262,136 and 262,137 bytes | 65,535 words, 262,144 bytes; `ObjectTooLarge` |
| | bit string of 2,097,088, 2,097,089 and 9 bits | 65,535 words; `ObjectTooLarge`; 2 words |
| | `u16 array` of 131,068 and 131,069 | 65,535 words; `ObjectTooLarge` |
| | `u8 vector` of 5, `u8 array` of 0 | 3 words, 16 bytes; 1 word, 8 bytes |
| | `(u32 * bytes) vector` of 16,383 and 16,384 | 65,532 words; `ObjectTooLarge` |
| | `unit vector` of 2^31 - 1; byte string of -1 | 1 word, 8 bytes; `Bounds` |

## Findings

The specification was first written against an earlier text of section 6 and found fifteen points the text left open or decided badly. Draft 0.4 of the design decides all fifteen. They are listed first, each with the decision of the present text and the sentence of the design that states it. "Open" lists what the present text still leaves to a reading, and the reading the specification takes. Subsections of section 6 are named without the section number.

### Second review

1. **X19, constructor order of `sendError`.** The case listed `Full | TooLarge | Closed`; the design declares `Full | Closed | TooLarge`. The case now follows the design, so the tags are Full 0, Closed 1, TooLarge 2 (case `result_unit_send_error`, README table row and test updated).

### Resolved by the design

1. **`option` inside a recursive datatype was boxed.** The earlier text put `node option` in the cycle of `datatype node = Node of u32 * node option` and boxed it, so the nullable reference was lost where linked structures need it.
   - Decision: step 1 exempts a declaration by its structure, not by name: one whose payloads reach a datatype only through its own type parameters, as `option`'s do. A user datatype of option's form is therefore not boxed where `option` is not, and no representation depends on the order or grouping of declarations.
   - Design, step 1: "A datatype is **boxed** when it reaches itself, unless its declaration is **exempt**: its constructor payloads [...] reach a datatype only through one of the declaration's own type parameters". "Every cycle holds a datatype that is not exempt [...] so every cycle is broken."
   - Specification: `exempt` marks an instance of an exempt declaration, and `recursive` excludes it; every other datatype that reaches itself is boxed. Cases `recursive_option` and `option_in_cycle` (the options stay unboxed), `presence` (`Absent | Present of node` declared after `node`, as `'a maybe`, and together with `node`), `tagged_wrapper` (a wrapper that names `option` is boxed on a cycle) and `wrapped_pair` (the exempt `t w` is flat and the option around it boxed by step 6).
2. **Steps 4 and 5 disagreed on a datatype with one nullary constructor.**
   - Decision: it has no slot; a scalar needs two or more constructors.
   - Design, step 4: "A datatype with one constructor has no tag slot: it is represented exactly as its payload, nullability included, and occupies no slot when that constructor is nullary." Step 5: "A datatype with two or more constructors, all nullary, is a scalar."
   - Specification: unchanged (case `single_nullary`).
3. **Step 2 did not give the size of `unit`.**
   - Decision: no slot, and a constructor without payload slots is nullary.
   - Design, step 2: "`unit` none", and "A constructor whose payload has no slots counts as nullary." Slots: "`unit` occupies no slot."
   - Specification: unchanged; the relation `nullary` now states the second sentence (cases `result_unit_send_error`, `single_nullary`).
4. **Step 5 named `option` only.**
   - Decision: `option` is not special; step 5 decides by shape.
   - Design, step 5: "A datatype of exactly two constructors, one nullary and one whose payload is one non-nullable reference, is that reference, nullable, with null for the nullary constructor. `option` of such a type is the common case."
   - Specification: `niche` reads the two payloads, in either order, and no relation names `option`. Cases `reference_wrappers` (the user datatype `link` = `Nil | Box of u32 ref` is a nullable reference), `reference_cycle` (`Leaf | Node of tree array` too) and `zero_slot_payload` (both orders, and a nullary constructor whose payload has a type without a slot).
5. **Which types are "one non-nullable reference".**
   - Decision: a datatype with one constructor keeps the nullability of its payload; a tag makes reference slots nullable; and a boxed datatype is nullable exactly when it has a nullary constructor, whose first one is null.
   - Design, step 4: "it is represented exactly as its payload, nullability included". Step 6: "A boxed datatype with a nullary constructor is therefore a nullable reference, and one without is not." The paragraph after the steps: "A datatype of one constructor has no null constructor of its own".
   - Specification: `expand` gives a boxed datatype `n` or `r` by `has_nullary`; `null_constructor` names the null constructor and `singleton` only the nullary constructors after it; `tag` has no row for null. Cases with a nullable boxed datatype: `empty_pair`, `end_next`, `mutual_recursion`, `tree`, `u32_list` (and `u32 list option`, a tag and a reference), `lexeme` (a second nullary constructor is a singleton), `option_of_self` (`A | B of s option`, the option flat), the `packet option` of `option_flat` and the `(chunk * bytes) option` of `option_in_cycle`. `option_boxed` wraps `outcome`, which has no nullary constructor: the option of a non-nullable reference.
6. **Nesting: does a nested tag count against the three slots.**
   - Decision: it does.
   - Design, step 2: "a tuple, record or flat datatype contributes its own slots in order, a nested tag slot included". Table: "`u32 option option` | Flat: tag, tag, scalar".
   - Specification: unchanged (cases `nested_option`, `nested_tag`, `option_flat`).
7. **A cycle through a reference type.**
   - Decision: it is not a cycle.
   - Design, step 1: "A cycle runs through constructor payloads, tuples and records. An occurrence under `ref`, an array or a function type is already a reference and makes no cycle."
   - Specification: unchanged; `stream` (a function type) added to case `reference_cycle`.
8. **Slot numbering and record order.**
   - Decision: the tag is slot 0; record fields are sorted by label.
   - Design, step 4: "The tag is slot 0 and the payload starts at slot 1." Slots: "Tuple components are in position order and record fields in sorted label order, so one record type has one layout."
   - Specification: the numbering is unchanged. The order of components stays an input, and the facts now have to supply it in the design's order; case `summary_record` listed its fields as written and now lists them sorted. See Open 3.
9. **A datatype of scalars can be boxed, and section 12 said such a message allocates nothing.**
   - Decision: it is boxed, and section 12 speaks of the representation.
   - Design, table: "`Span of u64 * u64` or `Point of u32` | Boxed: four payload slots, although every field is a scalar". Section 12, Messages: "A message whose representation holds no reference (section 6) is received into slots and allocates nothing. That is a property of the representation: a datatype that is boxed because a payload is wider than three slots needs a destination even when every field is a scalar."
   - Specification: unchanged; case `span_point` added for the table row. See Open 2 for the datatype with one constructor.
10. **The list of multi-slot values was incomplete.**
    - Decision: tuples, records and flat datatypes are on it.
    - Design, Slots: "Several kinds of value occupy more than one slot: `u64` and `i64` (two slots), views (three slots), flat datatypes, and tuples and records."
    - Specification: unchanged.
11. **The reference bitmap had no width or bit order.**
    - Decision: 32-bit bitmap words, low bit first, at most eight.
    - Design, Object layout: "The bitmap has one bit per payload word, bit *i* mod 32 of bitmap word *i* div 32, set where that word holds a reference. The largest object needs eight bitmap words."
    - Specification: `bitmap(shape, index, bits)` gives each bitmap word and `box_ref` counts payload words from 0. Section 6 has since left the numbering and the eight words to this specification; `bound(:bitmap_words)` is derived from the 256 payload words, so no constraint of its own states it. Case `bitmap_words` has two bitmap words. See Open 4.
12. **Tag values were not specified.**
    - Decision: the constructor's number in declaration order.
    - Design, step 7: "Constructors are numbered from zero in declaration order. That number is the tag of a flat datatype, the value of a scalar one and the tag in the shape of a boxed one."
    - Specification: the relation `tag`, listed in every vector. See Open 5.
13. **Step 2 did not say when "has no slots" is decided.** A constructor is nullary when its payload has no slots, and step 6 makes a boxed datatype with a nullary constructor a nullable reference. On a cycle, as in `datatype expr = Num of u32 | Neg of expr`, the expansion of `Neg` needs that of `expr`, which needs to know whether `Neg` is nullary.
    - Decision: whether a payload has slots is decided from the declarations and step 1 alone, before any payload is expanded; a boxed datatype is one slot whatever its constructors are.
    - Design, step 2: "Whether a payload has slots is decided from the declarations and step 1 alone, before any payload is expanded".
    - Specification: `occupies` decides it, and `forbid nullary_disagrees` checks it against the expansion of every constructor (`broken_nullary`). Case `wrapped_pair` needs it: `t` has no nullary constructor, and its expansion is needed by `t w`, the option and `T` itself.
14. **The paragraph after the steps called `Shelf of u32 vector option` a nullable reference.** It is a datatype of one constructor, which step 4 represents as its payload; it has no null constructor of its own.
    - Decision: it is flat without a tag, one slot, and that slot is the payload's nullable reference with the payload's null. "Nullable reference" names step 5's shape only.
    - Design, the paragraph after the steps and the table row for `Shelf`: "flat without a tag, one slot, and that slot is the payload's nullable reference".
    - Specification: unchanged; `repr` keeps step 4's shape (`:flat`, no tag) for every datatype of one constructor, and `null_constructor` has no row for it.
15. **The design called this specification normative while the exemption is an input.** Which declarations are exempt is read from polymorphic declarations, which the facts do not hold.
    - Decision: the compiler computes the exemption from the declarations and gives it to the specification as the mark `exempt` on each instance. The specification checks a mark only by its consequence, that no cycle runs through exempt datatypes alone (`forbid infinite_type`); a wrong mark that closes no such cycle goes unseen (marking `'a tagged` exempt would leave `item tagged` flat inside `item`, and `tagged_wrapper` would still pass). An oracle of the criterion is tracker item `layout_exemption_oracle`.
    - Design, "Representation of datatypes": "which declarations are exempt (step 1) is computed by the compiler from the polymorphic declarations [...] and is given to it as a mark on each instance".
    - Specification: unchanged; `exempt` stays an input.
16. **A product of one slotted packed component was a run, and the compiler packed it.** `packing` was keyed on the element type, so `{a : u8} array` and `(u8 * unit) array` derived a run of one slot while the compiler, whose core IR spreads a tuple or record into its leaves and has no leaf for `unit`, saw the leaf list `[u8]` and packed the elements a byte wide. The layout dump states a one-leaf element as that leaf, so the comparison could not show it.
    - Decision: an element's packing follows its leaves. A product with one leaf is represented as that leaf and packs as it does, because a one-field product and its field are one representation. A leaf is any type but a product, so a datatype is a leaf even when it occupies no slot.
    - Design, section 8, "Lower": "tuples and records are spread into leaves"; section 6, "Object layout": an element's description follows its leaves.
    - Specification: `packing` derives from `packed_scalar` (the integers of 8 and 16 bits and `char`) and, through a product, from its one leaf (`has_leaf`, `other_leaf`). A first form of the rule counted slots, not leaves, and packed `(u8 * token)` for a payloadless one-constructor `token`, which the compiler holds as two leaves and lays out as a run; case `token_product` pins it. A datatype does not pack, whatever its payload. Case `arrays_vectors` (`{a : u8} array` and `(u8 * unit) array` packed a byte wide, `(u8 * u8) array` a run `ss`).

### Open

No decision is impossible to model, and none makes the algorithm ill-defined for a well-formed program. The points below are readings the text does not state.

1. **Step 1: a cycle made only of exempt datatypes, tuples and records.** Step 1 boxes no exempt datatype, so such a cycle would have no finite representation: steps 2 to 6 for the datatype would need its own slots. No program contains one, and the design now gives the argument: "a step out of an instance of an exempt declaration leads to a datatype inside one of its type arguments, a proper part of its own type, so a path through exempt instances alone shrinks the type at each step and never returns to where it began", and a tuple or record is a finite type expression. Every cycle therefore holds a datatype that is not exempt, which reaches itself and is boxed. What the text still leaves to a reading: "applied ... in dependency order" does not say that step 1 is decided for all declarations before step 2 runs for any, although "Exemption is read from the declaration before specialization" and the boxing of every datatype that reaches itself make it so. Choice: step 1 is computed from the declarations alone. Facts that state a cycle through exempt datatypes and products alone are malformed input, reported by `forbid infinite_type` (cases `bad_product_cycle`, `bad_exempt_cycle`), and the datatype then also has no representation.
2. **Steps 3 and 4: a datatype with one constructor and more than three payload slots.** Step 4 says such a datatype "is represented exactly as its payload", and read alone that would spread `Span of u64 * u64` over four slots as the tuple is. The sentence stands in the step that describes a flat datatype, and step 3 has already boxed this one. The table's new row has two constructors and does not settle it. Choice: step 3 decides, so the datatype is boxed (case `u64_payload`, `span`).
3. **Slots: "sorted label order" has no stated comparison.** Closed by the design: "Slots" now puts record fields "in the label order that `spec/layout` fixes". The specification fixes numeric labels first, by value (as a tuple's positions are), then the other labels by byte comparison, and checks the stated order against the labels (`forbid label_order`; cases `record_labels`, `summary_record`, `bad_label_order`).
4. **Object layout: the index i of the bitmap and the number of bitmap words.** Section 6 leaves the bitmap's numbering to this specification. Choice: payload words count from zero, as they must for 256 payload words to fit in eight bitmap words; payload word i is the slot at position i + 1; and a shape has one bitmap word for each 32 payload words or part of them, so none to eight.
5. **Step 7 and a datatype without a tag.** Closed by the design: step 5 now says "with null for the nullary constructor", and step 7 "Null carries no number: the type says which constructor it is". `tag` has no row for the constructors of a nullable datatype or of a flat one with one constructor, nor for the null constructor of a boxed datatype; `null_constructor` names it, and `inactive` gives it the null slot where it has one.
6. **Object layout: which elements are packed.** "The description is a packed width of one or two bytes" does not say which element types pack, and "Floats are never boxed" calls an array of `f32` or `real` "packed, four or eight bytes to an element", a use of the word for elements that the description states as a run of slots. Vectors' "packed by monomorphization at a scalar element" is no list either. Choice: the integers of 8 and 16 bits pack (`u8`, `i8`, `u16`, `i16`), and so does `char`, which section 4 makes a distinct 8-bit type "represented as `u8`" and which this specification therefore treats as a built-in scalar packed at 8 bits; every other element, `bool` and other enumerations included, is a run of its slots, an `f32` one scalar word and a `real` two. A product with one leaf that packs packs as that leaf (Resolved 16).
7. **Object layout: where the count word is.** The text says a packed object "carries one extra payload word with its logical element count" and does not say which. Choice: payload word 0, with the elements after it.
8. **Object layout: the bit string's width.** Settled in `layout.dl`: the bit string is packed a byte wide (`packed`) and counts in bits (`bit_count`), so it holds `object.dl`'s `element_payload_bits`, 2,097,088 bits.
9. **Records of a scope: the writer record's size.** Section 6 gives it a built-in shape and says it is pointer-free and of fixed size; its words are section 7's, settled with M7.5 (tracker `writer_record_any_image_invariant`). The specification states its shape and no payload.
10. **Limits: a request's count above 2^31 - 1.** An allocation reads its length as an `int`, so no request holds one; the specification refuses only a negative count with `Bounds`. A unit vector of 2^31 - 1 elements is created, a count word alone.
11. **Object layout: header bit 31.** The header's encoding is `object.dl`'s, which keeps the top bit clear; no sentence of section 6 says what reads it.
12. **Records of a scope: the loan descriptor's size.** Section 6 no longer states "a header and three words"; it is this specification's fact, derived from what the descriptor holds: the block index, its generation and its length (References and views), a word each.

## Strata features used

- **References.** `field.type` and `arg.type` are typed by the relation `type`, so a component of an undeclared type is a `Dangling` finding of that row. It replaces `forbid undeclared_type`. Case `bad_undeclared_type` now has that one finding: the relations that depend on `arg` are skipped, so the `no_representation` violation that followed the old one is no longer reported.
- **Parent clause and blocks.** `constructor` is `in datatype(datatype)`, so the cases nest constructors in their datatype's block and components in their constructor's.
- **Upper-case symbols.** Constructors have their names in the language (`:NONE`, `:TooLarge`, `:Err`) and `sendError` its own. A constructor may now be named like its datatype in another case (`:Span` of `span`).
- **`replace`.** The weak form of a slot sequence is `replace(s, "r", "n")`, computed once in `weak`. `basic`, `expand`, `prefix` and `seq` no longer carry it as a second column.
- **Edits from text and the counts of a check.** The test states a vector as facts in blocks. It adds them to the case with `with(text:)`, removes the derived rows with `without`, and compares `stats.stated` with the case's: the two sets of rows are equal exactly when both steps succeed.

## What Strata could not express directly

- "Flat" as the negation of "boxed": negation inside a recursion is not stratified. See "Why the rules walk the constructors".
- A slot sequence as a value: Strata has no lists, so a sequence is a string of letters and positions are read with `substr`.
