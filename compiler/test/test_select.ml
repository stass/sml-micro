(* Tables of instruction selection (Select): the parts, scratch
   constants and steps of each conversion between integer types under
   both misfits, of each constructor that allocates nothing, of the
   operations by signedness and width, and the comparison of each kind of
   switch, every row derived by hand from the designs, not from Select.

   A selection is written "parts / scratch / steps": a part is its
   operand (a variable by its name, a constant by its value) and its
   words, a scratch constant its value and words, and a step its
   mnemonic, "@w" when A is the result's word w, then B: "x.w" a slot of
   x from word w, "sN" scratch word N, "rN" the result's word N, the
   immediate number, or for a window load "sN wW+D": its base at scratch
   word N and its window of W bits, D bits past the base's offset. *)

let span =
  { Span.file = Source_text.path "test.sml";
    start = { line = 1; column = 1 };
    stop = { line = 1; column = 1 } }
let names, authority = Core_name.program_names ()
let types = Core_type.supply ()

let declare name constructors : Core_ir.datatype_declaration =
  {
    declared = Core_type.datatype types name span ~enumeration:false;
    exemption = Not_exempt;
    constructors =
      List.map
        (fun (constructor_name, payload_types) ->
          { Core_ir.constructor_name; payload_types })
        constructors;
  }

(* An enumeration; a list (boxed: recursive; N is null); a boxed datatype
   with no nullary constructor (four payload words), an option of it (a
   nullable reference) and an option of the list (a tag and a nullable
   reference); a boxed datatype with two nullary constructors (the first
   null, the second an image singleton); a flat datatype with a tag, one
   with a tag and a 64-bit payload, and one without a tag. *)
let colour = declare "colour" [ ("R", []); ("G", []); ("B", []) ]
let place =
  let supply, (_ : Core_name.authority) = Core_name.program_names () in
  Place.v span ~written_in:(Core_name.func supply "written" span) ~entered_at:None

let list_type = Core_type.datatype types "list" span ~enumeration:false

let list : Core_ir.datatype_declaration =
  {
    declared = list_type;
    exemption = Not_exempt;
    constructors =
      [
        { constructor_name = "N"; payload_types = [] };
        { constructor_name = "C"; payload_types = [ Integer I32; Datatype list_type ] };
      ];
  }

let four = [ Core_type.Integer I32; Integer I32; Integer I32; Integer I32 ]
let big = declare "big" [ ("Big", four) ]
let maybe = declare "option" [ ("NONE", []); ("SOME", [ Datatype big.declared ]) ]
let list_option = declare "list_option" [ ("NONE", []); ("SOME", [ Datatype list_type ]) ]
let lexeme = declare "lexeme" [ ("Eof", []); ("Comma", []); ("Word", four) ]
let pair = declare "pair" [ ("A", [ Integer I32 ]); ("B", [ Integer I32; Integer I32 ]) ]
let large = declare "large" [ ("P", [ Integer I64 ]); ("Q", []) ]
let wrap = declare "wrap" [ ("W", [ Integer I32; Bool ]) ]
let layout =
  Result.get_ok
    (Layout.program
       [ colour; list; big; maybe; list_option; lexeme; pair; large; wrap ])
let var name leaf : Core_ir.operand = Var (Core_name.var names name leaf span)
let integer integer value : Core_ir.operand = Constant (Integer { integer; value = Exact.of_int value })

let base_name text =
  match String.index_opt text '.' with Some dot -> String.sub text 0 dot | None -> text

let constant_text (constant : Core_ir.constant) =
  match constant with
  | Integer { value; _ } -> (
      match Exact.to_small_int value with Some number -> string_of_int number | None -> "big")
  | Bool value -> string_of_bool value
  | Char _ -> "char"
  | Float _ -> "float"
  | Constructed _ -> "constructed"
  | Object _ -> "object"

let operand_text (operand : Core_ir.operand) =
  match operand with
  | Var var -> base_name (Core_name.var_text var)
  | Constant constant -> constant_text constant

let step_text ({ opcode; a; second } : Select.step) =
  let a =
    match a with
    | Result_word 0 -> ""
    | Result_word word -> Printf.sprintf "@%d" word
    | Scratch offset -> Printf.sprintf "@s%d" offset
    | Value { var; word } -> Printf.sprintf "@%s.%d" (base_name (Core_name.var_text var)) word
    | Immediate _ | Bit_window _ | Value_and_constant _ | Element_at _ -> "@?"
  in
  let rec read (second : Select.second) =
    match second with
    | Element_at { indexed; index; addend } ->
        read indexed ^ "[" ^ read index ^ (if addend = 0 then "" else Printf.sprintf "%+d" addend) ^ "]"
    | Value { var; word } -> Printf.sprintf "%s.%d" (base_name (Core_name.var_text var)) word
    | Scratch offset -> Printf.sprintf "s%d" offset
    | Result_word offset -> Printf.sprintf "r%d" offset
    | Immediate number -> string_of_int number
    | Value_and_constant { var; constant } ->
        Printf.sprintf "%s %d" (base_name (Core_name.var_text var)) constant
    | Bit_window { base; width; displacement } ->
        Printf.sprintf "s%d w%d+%d" base width displacement
  in
  Printf.sprintf "%s%s %s" (Isa.opcode_info opcode).mnemonic a (read second)

let selection_text (selection : Select.selection) =
  match selection with
  | Selected t ->
      let parts =
        List.map
          (fun (part : Select.part) -> Printf.sprintf "%s:%d" (operand_text part.operand) part.words)
          t.parts
      in
      let scratch =
        List.map
          (fun operand ->
            Printf.sprintf "%s:%d" (operand_text operand)
              (Layout.count layout [ Select.operand_leaf operand ]))
          t.scratch
      in
      let reserved =
        match Select.reserved t with
        | Some words -> [ Printf.sprintf "reserve %d" words ]
        | None -> []
      in
      String.concat " / "
        ([
           String.concat " " parts;
           String.concat " " scratch;
           String.concat ", " (List.map step_text t.steps);
         ]
        @ reserved)
  | By_convention -> "by convention"

let check_rows name rows =
  List.iter
    (fun (computation, expected) ->
      Alcotest.(check string)
        name expected
        (selection_text (Select.computation layout (Compute computation))))
    rows

(* Conversions: each pair of integer types, faulting and keeping the low
   bits.  A conversion every value survives is the same both ways. *)

let leaf_of (integer : Types.integer) : Core_type.leaf = Integer integer

let conversion_rows : (Types.integer * Types.integer * string * string) list =
  let same text = (text, text) in
  let row (from : Types.integer) (into : Types.integer) (fault, keep) = (from, into, fault, keep) in
  [
    row I8 I16 (same "x:1 /  / ");
    row I8 I32 (same "x:1 /  / ");
    row I8 I64 (same "x:1 /  / MOV@1 r0, SAR@1 31");
    row I8 U8 ("x:1 /  / FITU 7", "x:1 /  / ZEXT 8");
    row I8 U16 ("x:1 /  / FITU 7", "x:1 /  / ZEXT 16");
    row I8 U32 ("x:1 /  / FITU 7", "x:1 /  / ");
    row I8 U64 ("x:1 /  / FITU 7, LI@1 0", "x:1 /  / MOV@1 r0, SAR@1 31");
    row I16 I8 ("x:1 /  / FITS 8", "x:1 /  / SEXT 8");
    row I16 I32 (same "x:1 /  / ");
    row I16 I64 (same "x:1 /  / MOV@1 r0, SAR@1 31");
    row I16 U8 ("x:1 /  / FITU 8", "x:1 /  / ZEXT 8");
    row I16 U16 ("x:1 /  / FITU 15", "x:1 /  / ZEXT 16");
    row I16 U32 ("x:1 /  / FITU 15", "x:1 /  / ");
    row I16 U64 ("x:1 /  / FITU 15, LI@1 0", "x:1 /  / MOV@1 r0, SAR@1 31");
    row I32 I8 ("x:1 /  / FITS 8", "x:1 /  / SEXT 8");
    row I32 I16 ("x:1 /  / FITS 16", "x:1 /  / SEXT 16");
    row I32 I64 (same "x:1 /  / MOV@1 r0, SAR@1 31");
    row I32 U8 ("x:1 /  / FITU 8", "x:1 /  / ZEXT 8");
    row I32 U16 ("x:1 /  / FITU 16", "x:1 /  / ZEXT 16");
    row I32 U32 ("x:1 /  / FITU 31", "x:1 /  / ");
    row I32 U64 ("x:1 /  / FITU 31, LI@1 0", "x:1 /  / MOV@1 r0, SAR@1 31");
    row I64 I8 ("x:2 /  / FITS64 8", "x:1 /  / SEXT 8");
    row I64 I16 ("x:2 /  / FITS64 16", "x:1 /  / SEXT 16");
    row I64 I32 ("x:2 /  / FITS64 32", "x:1 /  / ");
    row I64 U8 ("x:2 /  / FITU64 8", "x:1 /  / ZEXT 8");
    row I64 U16 ("x:2 /  / FITU64 16", "x:1 /  / ZEXT 16");
    row I64 U32 ("x:2 /  / FITU64 32", "x:1 /  / ");
    row I64 U64 ("x:2 /  / FITU64 63", "x:2 /  / ");
    row U8 I8 ("x:1 /  / FITU 7", "x:1 /  / SEXT 8");
    row U8 I16 (same "x:1 /  / ");
    row U8 I32 (same "x:1 /  / ");
    row U8 I64 (same "x:1 /  / LI@1 0");
    row U8 U16 (same "x:1 /  / ");
    row U8 U32 (same "x:1 /  / ");
    row U8 U64 (same "x:1 /  / LI@1 0");
    row U16 I8 ("x:1 /  / FITU 7", "x:1 /  / SEXT 8");
    row U16 I16 ("x:1 /  / FITU 15", "x:1 /  / SEXT 16");
    row U16 I32 (same "x:1 /  / ");
    row U16 I64 (same "x:1 /  / LI@1 0");
    row U16 U8 ("x:1 /  / FITU 8", "x:1 /  / ZEXT 8");
    row U16 U32 (same "x:1 /  / ");
    row U16 U64 (same "x:1 /  / LI@1 0");
    row U32 I8 ("x:1 /  / FITU 7", "x:1 /  / SEXT 8");
    row U32 I16 ("x:1 /  / FITU 15", "x:1 /  / SEXT 16");
    row U32 I32 ("x:1 /  / FITU 31", "x:1 /  / ");
    row U32 I64 (same "x:1 /  / LI@1 0");
    row U32 U8 ("x:1 /  / FITU 8", "x:1 /  / ZEXT 8");
    row U32 U16 ("x:1 /  / FITU 16", "x:1 /  / ZEXT 16");
    row U32 U64 (same "x:1 /  / LI@1 0");
    row U64 I8 ("x:2 /  / FITU64 7", "x:1 /  / SEXT 8");
    row U64 I16 ("x:2 /  / FITU64 15", "x:1 /  / SEXT 16");
    row U64 I32 ("x:2 /  / FITU64 31", "x:1 /  / ");
    row U64 I64 ("x:2 /  / FITU64 63", "x:2 /  / ");
    row U64 U8 ("x:2 /  / FITU64 8", "x:1 /  / ZEXT 8");
    row U64 U16 ("x:2 /  / FITU64 16", "x:1 /  / ZEXT 16");
    row U64 U32 ("x:2 /  / FITU64 32", "x:1 /  / ");
  ]

let convert ~from ~into misfit operand : Core_ir.computation = Convert { from; into; misfit; operand }

let conversions () =
  let all = [ Types.I8; I16; I32; I64; U8; U16; U32; U64 ] in
  Alcotest.(check int)
    "every ordered pair of different integer types has a row"
    (List.length all * (List.length all - 1))
    (List.length
       (List.sort_uniq compare (List.map (fun (from, into, _, _) -> (from, into)) conversion_rows)));
  List.iter
    (fun (from, into, fault, keep) ->
      let operand = var "x" (leaf_of from) in
      let convert misfit = convert ~from:(leaf_of from) ~into:(leaf_of into) misfit operand in
      check_rows "conversion" [ (convert Fault_overflow, fault); (convert Keep_low_bits, keep) ])
    conversion_rows;
  check_rows "the high word"
    [
      (convert ~from:(Integer I64) ~into:(Integer I32) Keep_high_word (var "x" (Integer I64)), " /  / MOV x.1");
      (convert ~from:(Integer U64) ~into:(Integer U32) Keep_high_word (Constant (Integer { integer = U64; value = Exact.of_int 9 })), " / 9:2 / MOV s1");
    ];
  check_rows "char and u8"
    [
      (convert ~from:Char ~into:(Integer U8) Fault_overflow (var "x" Char), "x:1 /  / ");
      (convert ~from:(Integer U8) ~into:Char Fault_overflow (var "x" (Integer U8)), "x:1 /  / ");
    ]

(* Constructors that allocate nothing: the tag or an enumeration's word,
   the payload's words, a zero in each word the constructor does not
   use. *)

let construct (declaration : Core_ir.datatype_declaration) index payload : Core_ir.computation =
  Core_ir.construct authority
    ~constructor:{ datatype = declaration.declared; index }
    ~placement:(Core_ir.heap authority) ~payload

let constructions () =
  check_rows "constructor"
    [
      (construct colour 2 [], "2:1 /  / ");
      (construct maybe 1 [ var "x" (Datatype list_type) ], "x:1 /  / ");
      (construct maybe 0 [], "0:1 /  / ");
      (construct pair 0 [ var "x" (Integer I32) ], "0:1 x:1 0:1 /  / ");
      (construct pair 1 [ var "x" (Integer I32); integer I32 7 ], "1:1 x:1 7:1 /  / ");
      (construct large 0 [ var "x" (Integer I64) ], "0:1 x:2 /  / ");
      (construct large 1 [], "1:1 0:1 0:1 /  / ");
      (construct wrap 0 [ var "x" (Integer I32); var "b" Bool ], "x:1 b:1 /  / ");
      (construct list 1 [ var "x" (Integer I32); var "t" (Datatype list_type) ], "x:1 t:1 /  / ALLOC r0 / reserve 3");
      (construct lexeme 2 [ var "a" (Integer I32); var "b" (Integer I32); var "c" (Integer I32); var "d" (Integer I32) ], "a:1 b:1 c:1 d:1 /  / ALLOC r0 / reserve 5");
      (construct big 0 [ var "a" (Integer I32); var "b" (Integer I32); var "c" (Integer I32); var "d" (Integer I32) ], "a:1 b:1 c:1 d:1 /  / ALLOC r0 / reserve 5");
      (construct list 0 [], "0:1 /  / ");
      (construct list_option 1 [ var "t" (Datatype list_type) ], "1:1 t:1 /  / ");
      (construct lexeme 0 [], "0:1 /  / ");
    ]

(* Operations: opcodes by signedness and width, the operands exchanged
   for > and <=, the negation of <=, >= and <>, the width step of a
   narrow type, constants in scratch words (two for a 64-bit one) or at
   the result's place, and shifts by a constant below, at and above the
   width. *)

(* Element reads and lengths: the vector's reference is read from a slot,
   so a constant object's image reference is loaded into a scratch word,
   as a value's is read from its own. *)
let object_accesses () =
  let vector : Core_type.leaf = Vector [ Integer I32 ] in
  let table : Core_ir.operand = Constant (Object { object_id = 0; object_type = vector }) in
  let held = var "v" vector in
  let reals = var "r" (Vector [ Float F64 ]) in
  let bytes = var "b" (Vector [ Integer U8 ]) in
  let signed_bytes = var "c" (Vector [ Integer I8 ]) in
  let halves = var "h" (Vector [ Integer U16 ]) in
  let signed_halves = var "i" (Vector [ Integer I16 ]) in
  let triples = var "t" (Vector [ Integer I32; Integer I32; Integer I32 ]) in
  check_rows "object accesses"
    [
      (Core_ir.Length table, " / object:1 / LEN s0");
      (Length held, " /  / LEN v.0");
      (Read_element { indexed = table; index = integer I32 2; addend = 0 }, " / object:1 2:1 / LDEW s0[s1]");
      (Read_element { indexed = held; index = integer I32 2; addend = 0 }, " / 2:1 / LDEW v.0[s0]");
      (Read_element { indexed = reals; index = integer I32 2; addend = 0 }, " / 2:1 / LDED r.0[s0]");
      (Read_element { indexed = bytes; index = integer I32 2; addend = 0 }, " / 2:1 / LDEB b.0[s0]");
      (Read_element { indexed = signed_bytes; index = integer I32 2; addend = 0 }, " / 2:1 / LDEB c.0[s0], SEXT 8");
      (Read_element { indexed = halves; index = integer I32 2; addend = 0 }, " / 2:1 / LDEH h.0[s0]");
      (Read_element { indexed = halves; index = integer I32 2; addend = -1 }, " / 2:1 / LDEH h.0[s0-1]");
      (Read_element { indexed = signed_halves; index = integer I32 2; addend = 127 }, " / 2:1 / LDEHS i.0[s0+127]");
      ( Write_element { array = halves; index = integer I32 2; addend = 1; value = [ var "a" (Integer U16) ] },
        " / 2:1 / STEH@a.0 h.0[s0+1]" );
      (Read_element { indexed = triples; index = integer I32 2; addend = 0 }, " / 2:1 / LDE t.0[s0]");
    ]

(* A window load copies its base, the owner and then the offset, into two
   consecutive scratch words, a value's from its slot as a constant
   object's image reference, and LDW names the window; a byte reversal
   is its operand at the result's place and REV or REV64 by the count. *)
let bit_data () =
  let owner = var "o" Owner and offset = var "p" (Integer I32) in
  let image_owner : Core_ir.operand = Constant (Object { object_id = 0; object_type = Owner }) in
  let window ~owner ~offset width displacement : Core_ir.computation =
    Load_window { owner; offset; counted = In_bits; width; displacement }
  in
  let reverse at count operand : Core_ir.computation = Reverse_bytes { at; count; operand } in
  check_rows "bit data"
    [
      (window ~owner ~offset 1 0, " / o:1 p:1 / LDW s0 w1+0");
      (window ~owner ~offset 16 8, " / o:1 p:1 / LDW s0 w16+8");
      ( Load_window { owner; offset; counted = In_bytes; width = 8; displacement = -3 },
        " /  / LDBY o.0[p.0-3]" );
      (window ~owner ~offset 33 7, " / o:1 p:1 / LDW s0 w33+7");
      (window ~owner:image_owner ~offset:(integer I32 0) 64 1023, " / object:1 0:1 / LDW s0 w64+1023");
      (reverse U32 2 (var "x" (Integer U32)), "x:1 /  / REV 2");
      (reverse U32 4 (integer U32 0x1234), "4660:1 /  / REV 4");
      (reverse U64 3 (var "y" (Integer U64)), "y:2 /  / REV64 3");
      (reverse U64 8 (var "y" (Integer U64)), "y:2 /  / REV64 8");
    ]

let operation operation at left right : Core_ir.computation = Operation { operation; at; left; right }

let integer_operation operation at left right : Core_ir.computation =
  Integer_operation { operation; at; left; right }

let operations () =
  let a at = var "a" (leaf_of at) and b at = var "b" (leaf_of at) in
  let u64_below_bit n : Core_ir.operand =
    let value = Exact.subtract (Exact.shift_left (Exact.of_int 1) n) (Exact.of_int 1) in
    Constant (Integer { integer = U64; value })
  in
  let add at = operation (Arithmetic Add) (leaf_of at) (a at) (b at) in
  let order ordering at = operation (Ordering ordering) (leaf_of at) (a at) (b at) in
  let shift kind at count = integer_operation kind at (a at) (integer U32 count) in
  check_rows "operation"
    [
      (add I32, "a:1 /  / ADDO b.0");
      (add U32, "a:1 /  / ADD b.0");
      (add I8, "a:1 /  / ADDO b.0, FITS 8");
      (add U16, "a:1 /  / ADD b.0, ZEXT 16");
      (add I64, "a:2 /  / ADDO64 b.0");
      (operation (Arithmetic Add) (Integer I32) (a I32) (integer I32 1), "1:1 /  / ADDO a.0");
      (operation (Arithmetic Subtract) (Integer I32) (a I32) (integer I32 1), "a:1 / 1:1 / SUBO s0");
      (operation (Arithmetic Subtract) (Integer I64) (a I64) (integer I64 5), "a:2 / 5:2 / SUBO64 s0");
      (operation (Arithmetic Floor_divide) (Integer U32) (a U32) (b U32), "a:1 /  / DIVU b.0");
      (order Less_than I32, "a:1 /  / LT b.0");
      (order Less_than U32, "a:1 /  / LTU b.0");
      (order Less_than I64, "a:2 /  / LT64 b.0");
      (order Less_than U64, "a:2 /  / LTU64 b.0");
      (order Greater_than I32, "b:1 /  / LT a.0");
      (order Less_or_equal I32, "b:1 / true:1 / LT a.0, XOR s0");
      (order Greater_or_equal I32, "a:1 / true:1 / LT b.0, XOR s0");
      (operation (Equality Not_equal_to) (Integer I64) (a I64) (b I64), "a:2 / true:1 / EQ64 b.0, XOR s0");
      (integer_operation Quotient I8 (a I8) (b I8), "a:1 /  / QUOT b.0, FITS 8");
      (integer_operation Remainder U32 (a U32) (b U32), "a:1 /  / REMU b.0");
      (integer_operation Low_product I32 (a I32) (b I32), "a:1 /  / MUL b.0");
      (integer_operation Low_product I64 (a I64) (integer I64 5), "5:2 /  / MUL64 a.0");
      (integer_operation And I64 (a I64) (b I64), "a:2 /  / AND b.0, AND@1 b.1");
      (* A constant with no word cheaper than the operation is first; an
         identity word takes no step, an and with a word's low bits is an
         extension, and any other word one scratch word of its own. *)
      (integer_operation Xor U32 (a U32) (integer U32 0x8000_0000), "2147483648:1 /  / XOR a.0");
      (integer_operation And U64 (a U64) (integer U64 0x5_0000_0005), "21474836485:2 /  / AND a.0, AND@1 a.1");
      (integer_operation And U32 (a U32) (integer U32 0xFF), "a:1 /  / ZEXT 8");
      (integer_operation And I8 (integer I8 (-1)) (a I8), "a:1 /  / ");
      (integer_operation Or U32 (a U32) (integer U32 0), "a:1 /  / ");
      (integer_operation And U64 (a U64) (u64_below_bit 63), "a:2 /  / ZEXT@1 31");
      (integer_operation And U64 (a U64) (integer U64 0xFF), "a:2 /  / ZEXT 8, LI@1 0");
      (integer_operation And I8 (a I8) (integer I8 0x7F), "a:1 /  / ZEXT 7");
      (integer_operation Or U32 (integer U32 6) (integer U32 0), "6:1 /  / ");
      ( integer_operation Xor U64 (a U64) (Constant (Integer { integer = U64; value = Exact.shift_left (Exact.of_int 1) 63 })),
        "a:2 / 2147483648:1 / XOR@1 s0" );
      (integer_operation And U64 (a U64) (integer U64 0x3FFF_FFFF_0000_0005), "a:2 / 5:1 / AND s0, ZEXT@1 30");
      (shift Shift_left I8 3, "a:1 /  / SHL 3, SEXT 8");
      (shift Shift_left I8 8, "0:1 /  / ");
      (shift Shift_right_arithmetic I8 9, "a:1 /  / SAR 7");
      (shift Shift_right_logical I8 1, "a:1 /  / ZEXT 8, SHR 1, SEXT 8");
      (shift Shift_right_logical U8 1, "a:1 /  / SHR 1");
      (integer_operation Shift_left I32 (a I32) (var "n" (Integer U32)), "a:1 /  / SHLV n.0");
      (operation (Arithmetic Add) (Integer I32) (integer I32 2) (integer I32 3), "2:1 / 3:1 / ADDO s0");
    ]

(* Floats: an opcode for each operation
   and format, [real] in two words; an ordering never negates another,
   which a NaN operand would make wrong, so [>] and [>=] are [<] and [<=]
   with the operands exchanged; a constant operand is a scratch of its
   format's width. *)
let float_operations () =
  let a format = var "a" (Float format) and b format = var "b" (Float format) in
  let at format operation = Core_ir.Operation { operation; at = Float format; left = a format; right = b format } in
  let rows format suffix words =
    let row operation opcode = (at format operation, Printf.sprintf "a:%d /  / %s%s b.0" words opcode suffix) in
    let swapped operation opcode = (at format operation, Printf.sprintf "b:%d /  / %s%s a.0" words opcode suffix) in
    [
      row (Arithmetic Add) "FADD";
      row (Arithmetic Subtract) "FSUB";
      row (Arithmetic Multiply) "FMUL";
      row (Arithmetic Float_divide) "FDIV";
      row (Equality Equal_to) "FEQ";
      row (Ordering Less_than) "FLT";
      row (Ordering Less_or_equal) "FLE";
      swapped (Ordering Greater_than) "FLT";
      swapped (Ordering Greater_or_equal) "FLE";
    ]
  in
  let half = Core_ir.Constant (Float (Float_pattern.of_bits F64 0x3FE0_0000_0000_0000L)) in
  check_rows "float operation"
    (rows F32 "" 1 @ rows F64 "64" 2
    @ [
        (operation (Arithmetic Subtract) (Float F64) (a F64) half, "a:2 / float:2 / FSUB64 s0");
        (operation (Ordering Greater_or_equal) (Float F32) (a F32) (Constant (Float (Float_pattern.of_bits F32 0L))),
         "float:1 /  / FLE a.0");
      ])

(* Each float conversion of spec/isa is one step with no part: A the
   result's place, B the operand's slot, or its scratch words for a
   constant; [toBits] and [fromBits] are their operand placed alone. *)
let float_conversions () =
  let row ~from ~into misfit mnemonic =
    ( convert ~from ~into misfit (var "x" from),
      Printf.sprintf " /  / %s x.0" mnemonic )
  in
  let rounded ~from ~into stem =
    List.map2
      (fun rounding suffix -> row ~from ~into (Rounded rounding) (stem ^ suffix))
      [ Float_rounding.Floor; Ceiling; Truncate; Nearest ]
      [ "M"; "P"; "Z"; "N" ]
  in
  check_rows "float conversion"
    ([
       row ~from:(Float F32) ~into:(Float F64) Nearest_float "F2D";
       row ~from:(Float F64) ~into:(Float F32) Nearest_float "D2F";
       row ~from:(Integer I32) ~into:(Float F32) Nearest_float "I2F";
       row ~from:(Integer I32) ~into:(Float F64) Nearest_float "I2D";
       row ~from:(Integer I64) ~into:(Float F32) Nearest_float "L2F";
       row ~from:(Integer I64) ~into:(Float F64) Nearest_float "L2D";
       row ~from:(Integer U64) ~into:(Float F32) Nearest_float "UL2F";
       row ~from:(Integer U64) ~into:(Float F64) Nearest_float "UL2D";
       ( convert ~from:(Float F64) ~into:(Integer U64) Same_bits (var "x" (Float F64)),
         "x:2 /  / " );
       ( convert ~from:(Integer U32) ~into:(Float F32) Same_bits (var "x" (Integer U32)),
         "x:1 /  / " );
       ( convert ~from:(Integer I64) ~into:(Float F64) Nearest_float
           (Constant (Integer { integer = I64; value = Exact.of_int 3 })),
         " / 3:2 / L2D s0" );
     ]
    @ rounded ~from:(Float F32) ~into:(Integer I32) "F2I"
    @ rounded ~from:(Float F64) ~into:(Integer I32) "D2I"
    @ rounded ~from:(Float F32) ~into:(Integer I64) "F2L"
    @ rounded ~from:(Float F64) ~into:(Integer I64) "D2L")

(* Switches decide by the subject's representation alone; a datatype with
   a null constructor and one other branches, and a boxed one with more
   reads its object's tag.  A boxed case other than null loads its
   payload from fields, every other from the subject's words. *)

let switch_text (switch : Select.switch) =
  match switch with
  | Static -> "static"
  | Branch -> "branch"
  | Compare { equal; below; orders_signed = _ } ->
      Printf.sprintf "%s %s, %d scratch" (Isa.opcode_info equal).mnemonic
        (Isa.opcode_info below).mnemonic (Select.switch_words Compare_then_branch layout switch [])
  | Tag { null } ->
      Printf.sprintf "tag%s, %d scratch" (if null then " after null" else "")
        (Select.switch_words Compare_then_branch layout switch [])

let case (declaration : Core_ir.datatype_declaration) index fields : Ssa_ir.case =
  Constructor_case { constructor = { datatype = declaration.declared; index }; fields; target = 1 }

let switches () =
  List.iter
    (fun (subject, cases, expected) ->
      Alcotest.(check string) "switch" expected (switch_text (Select.switch layout subject));
      List.iter
        (fun (case : Ssa_ir.case) ->
          match case with
          | Constructor_case { constructor; _ } ->
              Alcotest.(check string) "payload source"
                (if Select.is_null layout constructor then "subject"
                 else
                   match Layout.representation layout constructor.datatype with
                   | Boxed _ -> "fields"
                   | Enumeration | Nullable _ | Flat _ -> "subject")
                (match Select.payload_source layout constructor with
                | Subject_words -> "subject"
                | Fields _ -> "fields")
          | Value_case _ -> ())
        cases)
    (List.map
       (fun (subject, expected) -> (subject, [], expected))
       [
      (var "s" (Integer I32), "EQ LT, 1 scratch");
      (var "s" (Integer I8), "EQ LT, 1 scratch");
      (var "s" (Integer U32), "EQ LTU, 1 scratch");
      (var "s" (Integer I64), "EQ64 LT64, 2 scratch");
      (var "s" (Integer U64), "EQ64 LTU64, 2 scratch");
      (var "s" Char, "EQ LTU, 1 scratch");
      (var "s" Bool, "branch");
      (var "s" (Datatype colour.declared), "EQ LTU, 1 scratch");
      (var "s" (Datatype pair.declared), "EQ LTU, 1 scratch");
      (var "s" (Datatype large.declared), "EQ LTU, 1 scratch");
      (var "s" (Datatype wrap.declared), "static");
      (var "s" (Datatype maybe.declared), "branch");
      (var "s" (Datatype list_option.declared), "EQ LTU, 1 scratch");
      (var "s" (Datatype list_type), "branch");
      (var "s" (Datatype lexeme.declared), "tag after null, 2 scratch");
      (var "s" (Datatype big.declared), "static");
      (integer I32 1, "static");
    ]
    @ [
        (var "s" (Datatype list_type), [ case list 0 []; case list 1 [] ], "branch");
        (var "s" (Datatype list_type), [ case list 0 []; case list 1 [ 1 ] ], "branch");
        (var "s" (Datatype lexeme.declared), [ case lexeme 0 []; case lexeme 2 [ 1 ] ], "tag after null, 2 scratch");
        (var "s" (Datatype maybe.declared), [ case maybe 0 []; case maybe 1 [ 0 ] ], "branch");
        (var "s" (Datatype maybe.declared), [ case maybe 1 [ 0 ] ], "branch");
      ])

(* The tests of a switch's keys, and a comparison and its branch, one
   instruction: which row, on which operands, and on which outcome it
   branches. *)

let second_text (second : Select.second) =
  match second with
  | Value { var; word = 0 } -> base_name (Core_name.var_text var)
  | Scratch word -> "s" ^ string_of_int word
  | Immediate number -> string_of_int number
  | Value _ | Result_word _ | Bit_window _ | Value_and_constant _ | Element_at _ -> "?"

let branch_text operation at left right =
  if not (Select.fuses layout operation at) then "none"
  else
    let branch = Select.branch layout { operation; at; left; right; place } in
    Printf.sprintf "%s %s,%s%s %s" (Isa.opcode_info branch.opcode).mnemonic
      (second_text branch.a) (second_text branch.second)
      (match branch.scratch with
      | [] -> ""
      | loaded -> " [" ^ String.concat " " (List.map operand_text loaded) ^ "]")
      (if branch.taken_when_holds then "holds" else "fails")

let branches () =
  let less : Infix.operation = Ordering Less_than in
  let at_most : Infix.operation = Ordering Less_or_equal in
  let above : Infix.operation = Ordering Greater_than in
  let at_least : Infix.operation = Ordering Greater_or_equal in
  let equal : Infix.operation = Equality Equal_to in
  let unequal : Infix.operation = Equality Not_equal_to in
  let gives (operation, at, left, right, expected) =
    Alcotest.(check string) expected expected (branch_text operation at left right)
  in
  let word = leaf_of I32 in
  let x = var "x" word and y = var "y" word in
  let k = integer I32 in
  List.iter gives
    [
      (less, word, x, y, "JLT x,y holds");
      (at_least, word, x, y, "JLT x,y fails");
      (above, word, x, y, "JLT y,x holds");
      (at_most, word, x, y, "JLT y,x fails");
      (equal, word, x, y, "JEQ x,y holds");
      (unequal, word, x, y, "JEQ x,y fails");
      (less, word, x, k 5, "JLTI x,5 holds");
      (at_least, word, x, k 5, "JLTI x,5 fails");
      (above, word, x, k 5, "JLTI x,6 fails");
      (at_most, word, x, k 5, "JLTI x,6 holds");
      (equal, word, x, k 5, "JEQI x,5 holds");
      (unequal, word, x, k 5, "JEQI x,5 fails");
      (less, word, k 5, x, "JLTI x,6 fails");
      (at_least, word, k 5, x, "JLTI x,6 holds");
      (above, word, k 5, x, "JLTI x,5 holds");
      (at_most, word, k 5, x, "JLTI x,5 fails");
      (equal, word, k 5, x, "JEQI x,5 holds");
      (* the edges of the field, and of the constant plus one in it *)
      (less, word, x, k 0, "JLTI x,0 holds");
      (less, word, x, k 255, "JLTI x,255 holds");
      (above, word, x, k (-1), "JLTI x,0 fails");
      (at_most, word, x, k 254, "JLTI x,255 holds");
      (equal, word, x, k 255, "JEQI x,255 holds");
    ];
  (* a constant the field does not hold is loaded, never taken modulo *)
  List.iter
    (fun (operation, constant, expected) ->
      let text = branch_text operation word x (k constant) in
      if not (String.starts_with ~prefix:expected text) then
        Alcotest.failf "%d: %s, expected %s" constant text expected)
    [
      (less, -1, "JLT x,s0 [");
      (less, 256, "JLT x,s0 [");
      (above, 255, "JLT s0,x [");
      (above, -2, "JLT s0,x [");
      (above, 2147483647, "JLT s0,x [");
      (at_most, -2147483648, "JLT s0,x [");
      (equal, -1, "JEQ x,s0 [");
      (equal, 256, "JEQ x,s0 [");
    ];
  (* two constants, as a value known at one call gives: held or loaded *)
  Alcotest.(check bool) "one of two held" true
    (String.starts_with ~prefix:"JLTI s0,8" (branch_text less word (k 5000) (k 8)));
  Alcotest.(check bool) "neither of two held" true
    (String.starts_with ~prefix:"JLT s0,s1" (branch_text less word (k 5000) (k 1000)));
  (* the types whose words give the comparison *)
  List.iter
    (fun (operation, at, expected) ->
      gives (operation, at, var "x" at, var "y" at, expected))
    [
      (less, leaf_of I8, "JLT x,y holds");
      (less, leaf_of U16, "JLT x,y holds");
      (less, Char, "JLT x,y holds");
      (less, leaf_of U32, "none");
      (less, leaf_of I64, "none");
      (less, leaf_of U64, "none");
      (less, Float F32, "none");
      (equal, leaf_of U32, "JEQ x,y holds");
      (equal, Bool, "JEQ x,y holds");
      (equal, Datatype colour.declared, "JEQ x,y holds");
      (equal, leaf_of I64, "none");
      (equal, Float F32, "none");
      (equal, Float F64, "none");
      (Arithmetic Add, word, "none");
    ]

let key_tests () =
  let text (branches : Slots_ir.branches) subject relation key =
    match Select.switch layout subject with
    | Compare comparison -> (
        match Select.key_test branches comparison relation key with
        | Apart opcode -> "apart " ^ (Isa.opcode_info opcode).mnemonic
        | Fused opcode -> "fused " ^ (Isa.opcode_info opcode).mnemonic
        | Held { opcode; number } ->
            Printf.sprintf "held %s %d" (Isa.opcode_info opcode).mnemonic number)
    | Static | Branch | Tag _ -> "none"
  in
  List.iter
    (fun (leaf, relation, key, expected) ->
      Alcotest.(check string) expected expected
        (text Compare_and_branch (var "s" leaf) relation key);
      match text Compare_then_branch (var "s" leaf) relation key with
      | "apart EQ" | "apart LT" | "apart LTU" | "apart EQ64" | "apart LT64" | "apart LTU64" -> ()
      | off -> Alcotest.failf "off, a test is %s" off)
    [
      (leaf_of I32, Select.Equal, [ 0 ], "held JEQI 0");
      (leaf_of I32, Equal, [ 255 ], "held JEQI 255");
      (leaf_of I32, Equal, [ 256 ], "fused JEQ");
      (leaf_of I32, Equal, [ 0xFFFF_FFFF ], "fused JEQ");
      (leaf_of I32, Above, [ 0xFFFF_FFFF ], "held JLTI 0");
      (leaf_of I32, Above, [ 254 ], "held JLTI 255");
      (leaf_of I32, Above, [ 255 ], "fused JLT");
      (leaf_of I32, Above, [ 0x7FFF_FFFF ], "fused JLT");
      (leaf_of U32, Equal, [ 3 ], "held JEQI 3");
      (leaf_of U32, Above, [ 3 ], "apart LTU");
      (Char, Above, [ 97 ], "held JLTI 98");
      (Datatype colour.declared, Above, [ 1 ], "held JLTI 2");
      (leaf_of I64, Equal, [ 0; 0 ], "apart EQ64");
      (leaf_of I64, Above, [ 0; 0 ], "apart LT64");
      (leaf_of U64, Above, [ 0; 0 ], "apart LTU64");
    ];
  let case integer value : Ssa_ir.case =
    Value_case { value = Integer { integer; value = Exact.of_int value }; target = 1 }
  in
  List.iter
    (fun (integer, keys, off, on) ->
      let subject = Select.switch layout (var "s" (leaf_of integer)) in
      let taken branches =
        Select.switch_words branches layout subject (List.map (case integer) keys)
      in
      Alcotest.check Alcotest.int "scratch words, off" off (taken Compare_then_branch);
      Alcotest.check Alcotest.int "scratch words, on" on (taken Compare_and_branch))
    [
      (Types.I32, [ 0; 1; 2; 255 ], 1, 0);
      (I32, [ 0; 1; 2; 256 ], 1, 1);
      (I32, [ -1; 0 ], 1, 1);
      (U32, [ 0; 1; 2 ], 1, 0);
      (U32, [ 0; 1; 2; 3 ], 1, 1);
      (I64, [ 0 ], 2, 2);
    ]

(* The one-step addition: its source, its constant, and the width step of a
   narrow type after it, which alone finds a sum outside the type. *)
let additions () =
  let text (arithmetic : Infix.arithmetic) integer left right =
    let operation : Ssa_ir.operation =
      Compute (Operation { operation = Arithmetic arithmetic; at = leaf_of integer; left; right })
    in
    match Select.added_constant operation with
    | None -> "none"
    | Some _ -> (
        match Select.computation ~form:Constant_added layout operation with
        | Selected { parts = []; scratch = []; steps; _ } ->
            String.concat ", " (List.map step_text steps)
        | Selected _ | By_convention -> "a part or a scratch word")
  in
  List.iter
    (fun ((arithmetic : Infix.arithmetic), integer_type, value, expected) ->
      let x = var "x" (leaf_of integer_type) in
      Alcotest.(check string) expected expected
        (text arithmetic integer_type x (integer integer_type value)))
    [
      (Add, Types.I32, 1, "ADDOI x 1");
      (Add, I32, -1, "ADDOI x -1");
      (Add, I32, 32767, "ADDOI x 32767");
      (Add, I32, -32768, "ADDOI x -32768");
      (Add, I32, 32768, "none");
      (Add, I32, -32769, "none");
      (Subtract, I32, 1, "ADDOI x -1");
      (Subtract, I32, 32768, "ADDOI x -32768");
      (Subtract, I32, -32767, "ADDOI x 32767");
      (Subtract, I32, -32768, "none");
      (Subtract, I32, 32769, "none");
      (Add, I8, 1, "ADDOI x 1, FITS 8");
      (Subtract, I16, 1, "ADDOI x -1, FITS 16");
      (Multiply, I32, 2, "none");
      (Add, U8, 1, "none");
      (Add, U32, 1, "none");
      (Add, I64, 1, "none");
    ];
  let x = var "x" (leaf_of I32) in
  Alcotest.(check string) "a constant first" "ADDOI x 7" (text Add I32 (integer I32 7) x);
  Alcotest.(check string) "a value from a constant" "none" (text Subtract I32 (integer I32 7) x)

(* A field's check is one fit of its value where the value lies.  A build
   reads its length and its constants, equal ones once, from scratch words
   and any other field from its value's own slots. *)
let build_fields : Core_ir.build_field list =
  [
    Integer_bits { value = var "x" (Integer U8); width = 4 };
    Integer_bits { value = integer U8 5; width = 4 };
    Integer_bits { value = var "w" (Integer U64); width = 40 };
    Integer_bits { value = integer U8 5; width = 8 };
  ]

let build ?(length = integer I32 56) ?(fields = build_fields) placement string :
    Core_ir.computation =
  Core_ir.build authority ~place:(Made { placement; string }) ~length ~fields

(* A build with a copy of a view, made twice, between zeros and an
   integer, of a computed length. *)
let build_of_runs placement =
  let view : Core_ir.build_field =
    Copied { owner = var "o" Owner; offset = integer I32 0; length = var "l" (Integer I32) }
  in
  build ~length:(var "n" (Integer I32))
    ~fields:
      [
        Integer_bits { value = integer U8 5; width = 8 }; view; Zeros (var "z" (Integer I32)); view;
        Zeros (integer I32 128); Zeros (integer I32 3);
      ]
    placement Bytes_view

let builds () =
  let check at field operand : Core_ir.computation = Check_field { at; field; operand } in
  let unsigned bits : Types.integer_form = { bits; signed = false } in
  let signed bits : Types.integer_form = { bits; signed = true } in
  let x integer = var "x" (Integer integer) in
  let steps = "PUT@x.0 3, PUT@s1 3, PUT64@w.0 39, PUT@s1 7, SEAL 0" in
  let region = Core_name.region authority names (Block "r") span in
  check_rows "build"
    [
      (check U8 (unsigned 4) (x U8), " /  / FITU@x.0 4");
      (check I16 (signed 13) (x I16), " /  / FITS@x.0 13");
      (check U64 (unsigned 40) (x U64), " /  / FITU64@x.0 40");
      (check I64 (signed 40) (x I64), " /  / FITS64@x.0 40");
      (check U8 (unsigned 8) (x U8), " /  / ");
      (check U8 (unsigned 4) (integer U8 16), " / 16:1 / FITU@s0 4");
      (build (Core_ir.heap authority) Bytes_view, " / 56:1 5:1 / BUILD@s0 0, " ^ steps);
      (build (Core_ir.in_region authority region) Bits_view, " / 56:1 5:1 / BUILDR@s0 1, " ^ steps);
      ( build_of_runs (Core_ir.heap authority),
        " / o:1 0:1 l:1 5:1 128:1 0:1 / BUILD@n.0 0, PUT@s3 7, PUTV@s0 0, PUTZ@z.0 0, PUTV@s0 0, \
         PUTZ@s4 0, PUT@s5 2, SEAL 0" );
      (* An append: a step for each field and two more, its length where its
         outcome comes, its writer in its own slots. *)
      ( Core_ir.build authority ~place:(Appended_to (var "to" Writer))
          ~length:(integer I32 56) ~fields:build_fields,
        "56:1 / 5:1 / BUILDW to.0, PUT@x.0 3, PUT@s0 3, PUT64@w.0 39, PUT@s0 7, SEAL 0" );
    ]

(* Only a selection's first step may collect; the references among its
   scratch words, the owners of the views a build copies, are listed. *)
let offsets = Alcotest.list Alcotest.int

let collecting () =
  match Select.computation layout (Compute (build (Core_ir.heap authority) Bytes_view)) with
  | By_convention -> Alcotest.fail "a build has no selection"
  | Selected t ->
      let first name expected t =
        Alcotest.(check bool) name expected (Select.collects_first t)
      in
      first "a build" true t;
      first "a step before the reserve" false { t with steps = List.hd (List.tl t.steps) :: t.steps };
      Alcotest.check offsets "no owner" [] (Select.scratch_references layout t);
      match Select.computation layout (Compute (build_of_runs (Core_ir.heap authority))) with
      | By_convention -> Alcotest.fail "a build has no selection"
      | Selected t ->
          first "a build of runs" true t;
          Alcotest.check offsets "a view's owner" [ 0 ] (Select.scratch_references layout t)

let () =
  Alcotest.run "select"
    [
      ( "table",
        [
          Alcotest.test_case "conversions" `Quick conversions;
          Alcotest.test_case "constructors" `Quick constructions;
          Alcotest.test_case "operations" `Quick operations;
          Alcotest.test_case "float operations" `Quick float_operations;
          Alcotest.test_case "float conversions" `Quick float_conversions;
          Alcotest.test_case "switches" `Quick switches;
          Alcotest.test_case "a test and its branch in one step" `Quick branches;
          Alcotest.test_case "a switch's tests in one step" `Quick key_tests;
          Alcotest.test_case "a constant added in one step" `Quick additions;
          Alcotest.test_case "object accesses" `Quick object_accesses;
          Alcotest.test_case "bit data" `Quick bit_data;
          Alcotest.test_case "builds" `Quick builds;
          Alcotest.test_case "the step that collects" `Quick collecting;
        ] );
    ]
