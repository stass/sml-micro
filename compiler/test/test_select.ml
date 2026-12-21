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
    exempt = false;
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
let list_type = Core_type.datatype types "list" span ~enumeration:false

let list : Core_ir.datatype_declaration =
  {
    declared = list_type;
    exempt = false;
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
    | Value _ | Immediate _ | Bit_window _ -> "@?"
  in
  let b =
    match second with
    | Value { var; word } -> Printf.sprintf "%s.%d" (base_name (Core_name.var_text var)) word
    | Scratch offset -> Printf.sprintf "s%d" offset
    | Result_word offset -> Printf.sprintf "r%d" offset
    | Immediate number -> string_of_int number
    | Bit_window { base; width; displacement } ->
        Printf.sprintf "s%d w%d+%d" base width displacement
  in
  Printf.sprintf "%s%s %s" (Isa.opcode_info opcode).mnemonic a b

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
  check_rows "object accesses"
    [
      (Core_ir.Length table, " / object:1 / LEN s0");
      (Length held, " /  / LEN v.0");
      (Read_element { indexed = table; index = integer I32 2 }, " / object:1 2:1 / LDE s0");
      (Read_element { indexed = held; index = integer I32 2 }, " / v:1 2:1 / LDE s0");
    ]

(* A window load copies its base, the owner and then the offset, into two
   consecutive scratch words, a value's from its slot as a constant
   object's image reference, and LDW names the window; a byte reversal
   is its operand at the result's place and REV or REV64 by the count. *)
let bit_data () =
  let owner = var "o" Owner and offset = var "p" (Integer I32) in
  let image_owner : Core_ir.operand = Constant (Object { object_id = 0; object_type = Owner }) in
  let window ~owner ~offset width displacement : Core_ir.computation =
    Load_window { owner; offset; width; displacement }
  in
  let reverse at count operand : Core_ir.computation = Reverse_bytes { at; count; operand } in
  check_rows "bit data"
    [
      (window ~owner ~offset 1 0, " / o:1 p:1 / LDW s0 w1+0");
      (window ~owner ~offset 16 8, " / o:1 p:1 / LDW s0 w16+8");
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
  | Compare { equal; below } ->
      Printf.sprintf "%s %s, %d scratch" (Isa.opcode_info equal).mnemonic
        (Isa.opcode_info below).mnemonic (Select.switch_words switch)
  | Tag { null } ->
      Printf.sprintf "tag%s, %d scratch" (if null then " after null" else "")
        (Select.switch_words switch)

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
          Alcotest.test_case "object accesses" `Quick object_accesses;
          Alcotest.test_case "bit data" `Quick bit_data;
        ] );
    ]
