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

The constant section holds the immutable values the program reads in place: the image singletons of nullary constructors that null does not stand for (section 6), byte constants, functions with an empty environment and the values of top-level bindings, which the compiler computes at build time (section 8). One path in the compiler writes all of them. The section is a run of objects from its start to its end, and its layout and rules are specified in `spec/image`. Whatever wrote the section, admission establishes at every load that every object in it is complete, with a header, an immutable shape of the shape table or the built-in byte or bit string shape, and a count that is a non-negative `int` and matches its size, which for an element that occupies no slot, as in a `unit vector`, bounds the count by that range alone, so no instruction writes the section and every access stays inside an object; and that a closure shape names a function of the image (section 6, "What admission binds"). The verifier also establishes, for every image the compiler emits, that every reference in a constant is null or names the start of an object in the section, so a compiled constant reaches no process's memory. No step relies on it, because the resolver tests every word where it is followed, so on a device the catalog entry stands for it. Null is accepted in any reference field, nullable or not, since every access through it faults and the collector skips it (section 20, "Decisions recorded"). Several references may name one object. Once every rule of admission has passed, one walk of the section from object to object derives its start map, which the resolver of section 6 reads and which admitted code holds. Build-time evaluation adds no rule. It makes the section larger and sharing in it common, and no rule depends on either: an object is still bounded by the limits of section 6, and nothing needs the objects to form a tree, because the collector leaves image references alone (section 6).

## Verification

Two checks exist and they do different jobs.

**The verifier** is a C23 library, independent of the OCaml compiler. It decodes an image and checks structure: the form of the code section and the function table, instruction boundaries, branch targets, fall-through, the slots of every operand against its function's frame, table IDs, shape sizes, the order of root-map keys, and stack maxima. Section 9 lists the rules for code, each with its name, and a refusal names the rule and the place the rule is about: the function and the PC of the instruction for a rule of section 9, the section, or the function where there is one, for a rule on form. Before the functions it checks the tables that their rules read, the shape table, the schemas and the form of the constant section, and after them the root-map table, in the order that `spec/image` states (section 6, "What admission binds"). It admits the functions one by one in the order of the function table, each with its own code and its own frame, and stops at the first it refuses: for each it first builds an instruction-start map and then checks every control-flow edge, including those of unreachable code. One input therefore has one refusal, in every decoder. After the functions it admits the process classes in the order of their table, each by the three rules of section 9 in their order: the entry is a function of the image, its frame fits the class's stack, and the frame holds the argument words of the class. Where those rules are applied again when host policy grants a class a smaller stack is settled at the admission gate (section 20). `smlmc` runs it on every image it emits. Its admission half, the form of the code section and the function table, every rule on a table that a step reads (section 6, "What admission binds"), the rules of section 9, and the advances and the constant section's start map that it derives, is the runtime's admission and runs on the device at every load: the interpreter, the collector and the codec read only admitted code (section 9), and the loader treats every image as untrusted input. Because the rest is plain C it can also be linked into firmware; that is optional in 0.1. On a POSIX host, where images arrive as files when the program starts, `smlm` runs the whole verifier on every image before loading it (section 21).

**The loader** always runs on the device. It checks the magic, version, features, sizes, section table, CRC, cost profile and import ABI. The version and the cost profile identify what the image's code relies on: the instruction set, the meaning of every row of the kernel table, its body included, and the costs (section 22, "One compatibility obligation"); a change to any of them changes the identification, so an image built against another meaning is refused, never run. How the identification is represented, and how the build keeps it in step with the table and the bodies, is `spec/image`'s. It compares the requested quotas with policy, and resolves imports. It rejects an image that the firmware catalog does not list. The catalog is generated at build time and records each verified image's length and digest. The loader checks an image against its entry before it reserves anything, and then admits its code; an entry stands for the verifier's other checks, made at build time, which no step relies on, and never for a rule of admission. Execute-in-place storage that is writable or replaceable without platform integrity guarantees is rejected. On a POSIX host the host program authorizes the images and supplies the catalog; `smlm`'s lists the image files its command line names. Each image's bytes are a copy in the host program's own memory, never a file that another process can change, and the whole verifier checks that copy, which validates it and authorizes nothing (section 21). A CRC alone never authorizes execution.

Full type-level verification of unauthenticated images is later work (section 18).

