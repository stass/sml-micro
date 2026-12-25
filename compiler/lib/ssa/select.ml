(* Select: the steps of a leaf computation and the comparison of a switch
   (the contract is in select.mli).  Each computation picks its opcodes by
   its type, as the VM's instruction set gives them; [second] then gives each
   step its B from the opcode's role in spec/isa, so whether an operand is
   read from a slot, held as an immediate, or loaded into scratch words is
   decided there alone.  A conversion's steps act on the result's own
   words and a constructor that allocates nothing is parts alone, so
   neither reads through [second]. *)

type second =
  | Value of { var : Core_name.var; word : int }
  | Scratch of int
  | Result_word of int
  | Immediate of int
  | Value_and_constant of { var : Core_name.var; constant : int }
  | Bit_window of { base : int; width : int; displacement : int }
  | Element_at of { indexed : second; index : second; addend : int }

type step = { opcode : Isa.opcode; a : second; second : second }
type part = { operand : Core_ir.operand; words : int }
type access = Load of { word : int } | Store of { from : second }
type field = { cell : Layout.subject; ref : Core_name.var; index : int; access : access }

type shape = Allocated of Layout.subject | Named of Layout.subject

type message = { descriptor : int; taken : int }
type operation = { need : int; number : int }

type t = {
  parts : part list;
  scratch : Core_ir.operand list;
  steps : step list;
  shape : shape option;
  fields : field list;
  exchange : Core_ir.operand option;
  message : message option;
  operation : operation option;
}

type selection = Selected of t | By_convention

let constant_leaf (constant : Core_ir.constant) : Core_type.leaf =
  match constant with
  | Bool _ -> Bool
  | Char _ -> Char
  | Integer { integer; _ } -> Integer integer
  | Float pattern -> Float (Float_pattern.format pattern)
  | Constructed { constructor; _ } -> Datatype constructor.datatype
  | Object { object_type; _ } -> object_type

let operand_leaf (operand : Core_ir.operand) =
  match operand with
  | Var var -> Core_name.var_type var
  | Constant constant -> constant_leaf constant

let b_role opcode = Isa.operand_info (Isa.opcode_info opcode).b

(* The opcodes whose result is the same with A and B exchanged.  Selection
   puts a constant operand of one in A, where it is loaded into the
   result's place, instead of in B, where it would take a scratch word.  A
   float sum, product or equality is one of them: its result depends on
   the operand patterns alone, every NaN result canonical. *)
let commutative (opcode : Isa.opcode) =
  match opcode with
  | Opcode_add | Opcode_mul | Opcode_addo | Opcode_mulo | Opcode_and | Opcode_or
  | Opcode_xor | Opcode_eq | Opcode_add64 | Opcode_mul64 | Opcode_addo64
  | Opcode_mulo64 | Opcode_eq64 | Opcode_fadd | Opcode_fmul | Opcode_feq
  | Opcode_fadd64 | Opcode_fmul64 | Opcode_feq64 ->
      true
  | Opcode_fsub | Opcode_fdiv | Opcode_fsqrt | Opcode_flt | Opcode_fle
  | Opcode_fsub64 | Opcode_fdiv64 | Opcode_fsqrt64 | Opcode_flt64 | Opcode_fle64
  | Opcode_f2d | Opcode_d2f | Opcode_i2f | Opcode_i2d | Opcode_l2f | Opcode_l2d
  | Opcode_ul2f | Opcode_ul2d | Opcode_f2im | Opcode_f2ip | Opcode_f2iz | Opcode_f2in
  | Opcode_d2im | Opcode_d2ip | Opcode_d2iz | Opcode_d2in | Opcode_f2lm | Opcode_f2lp
  | Opcode_f2lz | Opcode_f2ln | Opcode_d2lm | Opcode_d2lp | Opcode_d2lz | Opcode_d2ln
  | Opcode_frim | Opcode_frip | Opcode_friz | Opcode_frin | Opcode_frim64
  | Opcode_frip64 | Opcode_friz64 | Opcode_frin64
  | Opcode_nop | Opcode_li | Opcode_mov | Opcode_sub | Opcode_jnz | Opcode_jmp
  | Opcode_halt | Opcode_yield | Opcode_enter | Opcode_leave | Opcode_ldw | Opcode_rev | Opcode_rev64
  | Opcode_jeq | Opcode_jlt | Opcode_jeqi | Opcode_jlti | Opcode_addoi
  | Opcode_build | Opcode_buildr | Opcode_put | Opcode_put64 | Opcode_seal
  | Opcode_putv | Opcode_putz
  | Opcode_shr | Opcode_subo | Opcode_quot | Opcode_rem | Opcode_div | Opcode_mod
  | Opcode_divu | Opcode_remu | Opcode_shl | Opcode_sar | Opcode_shlv | Opcode_shrv
  | Opcode_sarv | Opcode_call | Opcode_tailcall | Opcode_ret | Opcode_lt | Opcode_ltu
  | Opcode_sext | Opcode_zext | Opcode_fits | Opcode_fitu | Opcode_lih | Opcode_sub64
  | Opcode_subo64 | Opcode_quot64 | Opcode_rem64 | Opcode_div64 | Opcode_mod64
  | Opcode_divu64 | Opcode_remu64 | Opcode_shl64 | Opcode_shr64 | Opcode_sar64
  | Opcode_shlv64 | Opcode_shrv64 | Opcode_sarv64 | Opcode_lt64 | Opcode_ltu64
  | Opcode_fits64 | Opcode_fitu64 | Opcode_fault | Opcode_tag | Opcode_ldf
  | Opcode_stf | Opcode_ldf2 | Opcode_stf2 | Opcode_ldf3 | Opcode_stf3 | Opcode_addof
  | Opcode_len | Opcode_reserve | Opcode_alloc | Opcode_allocn
  | Opcode_allocrn | Opcode_allocr | Opcode_tryallocrn
  | Opcode_lde | Opcode_ste | Opcode_ldew | Opcode_stew | Opcode_lded | Opcode_sted | Opcode_ldeb
  | Opcode_steb | Opcode_freeze | Opcode_callc | Opcode_tailcallc
  | Opcode_send | Opcode_sends | Opcode_recv | Opcode_recvr | Opcode_self
  | Opcode_whereis | Opcode_recvby | Opcode_due | Opcode_timer | Opcode_cancel | Opcode_expect
  | Opcode_reply | Opcode_device | Opcode_open | Opcode_close | Opcode_sleep | Opcode_watch
  | Opcode_buildw | Opcode_truncw | Opcode_ldeh | Opcode_ldehs | Opcode_steh | Opcode_ldby ->
      false

(* The integer types *)

let signed (integer : Types.integer) =
  match integer with
  | I8 | I16 | I32 | I64 -> true
  | U8 | U16 | U32 | U64 -> false

let wide (integer : Types.integer) =
  match integer with
  | I64 | U64 -> true
  | I8 | I16 | I32 | U8 | U16 | U32 -> false

let bits (integer : Types.integer) =
  match integer with
  | I8 | U8 -> 8
  | I16 | U16 -> 16
  | I32 | U32 -> 32
  | I64 | U64 -> 64

let narrow integer = bits integer < 32

(* A step with an immediate B, which reads no slot. *)
let immediate opcode number = { opcode; a = Result_word 0; second = Immediate number }

(* The type's own extension, and the other one. *)
let extension integer : Isa.opcode = if signed integer then Opcode_sext else Opcode_zext
let other_extension integer : Isa.opcode = if signed integer then Opcode_zext else Opcode_sext

(* The width step that brings a narrow type's 32-bit result back to the
   type: the fit for a checked (signed) type, the extension for a modular
   one. *)
let width_step integer =
  if not (narrow integer) then []
  else if signed integer then [ immediate Opcode_fits (bits integer) ]
  else [ immediate Opcode_zext (bits integer) ]

(* The selection of no step, which every selection is made from. *)
let nothing =
  { parts = []; scratch = []; steps = []; shape = None; fields = []; exchange = None; message = None;
    operation = None }

(* The operands loaded into the scratch words, latest first, gathered as
   the steps are made, and the words they take. *)
type scratch = {
  layout : Layout.t;
  exchanged : bool;
  mutable loaded : Core_ir.operand list;
  mutable words : int;
}

(* Loads [operand] into the next scratch words; the offset of its first. *)
let load (scratch : scratch) operand =
  let base = scratch.words in
  scratch.loaded <- operand :: scratch.loaded;
  scratch.words <- base + Layout.count scratch.layout [ operand_leaf operand ];
  base

let loaded scratch = List.rev scratch.loaded

let is_constant (operand : Core_ir.operand) =
  match operand with Constant _ -> true | Var _ -> false

(* The slots [operand]'s words are read from, as a function of the word:
   a value's own slots, or the scratch words a constant is loaded into
   (gathered here, once for all the steps and field stores that read it). *)
let from_slot (scratch : scratch) (operand : Core_ir.operand) =
  match operand with
  | Var var -> fun word -> Value { var; word }
  | Constant _ ->
      let base = load scratch operand in
      fun word -> Scratch (base + word)

(* Where an element's array or vector and its index are read from: each
   from its own slot, a constant from a scratch word; [copied], both from
   scratch words. *)
let element_at ~copied scratch indexed index addend =
  let read operand =
    if copied then Scratch (load scratch operand) else from_slot scratch operand 0
  in
  let indexed = read indexed in
  Element_at { indexed; index = read index; addend }

(* B of [opcode] for [operand], as a function of the operand's word, by
   the opcode's B role: the slots it is read from, or an immediate. *)
let second (scratch : scratch) opcode (operand : Core_ir.operand) =
  let role = b_role opcode in
  if role.reads > 0 then from_slot scratch operand
  else if role.immediate then
    match operand with
    | Constant (Integer { value; _ }) -> (
        match Exact.to_small_int value with
        | Some number -> fun _ -> Immediate number
        | None -> Internal_error.unlocated "selection gave an immediate it cannot hold")
    | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) | Var _ ->
        Internal_error.unlocated "selection gave an immediate that is no integer constant"
  else Internal_error.unlocated "selection gave an operand to an opcode whose B takes none"

(* Every word of [operand]. *)
let whole layout operand = { operand; words = Layout.count layout [ operand_leaf operand ] }

let selection scratch ~first steps =
  {
    nothing with
    parts = [ whole scratch.layout first ];
    scratch = loaded scratch;
    steps;
  }

(* [opcode] on [left] and [right] at [words] words, one step for each word
   when [per_word] (a bitwise operation on a pair), then [after].  The
   operands of a commutative opcode are in the order that puts a constant
   in A instead of in a slot B reads, or in the other one when
   [scratch.exchanged]. *)
let binary scratch ?(per_word = 1) opcode ~left ~right ~after =
  let commutes = commutative opcode && (b_role opcode).reads > 0 in
  let constant_second = commutes && is_constant right && not (is_constant left) in
  let first, other =
    if constant_second <> (commutes && scratch.exchanged) then (right, left) else (left, right)
  in
  let second_word = second scratch opcode other in
  let steps =
    List.init per_word (fun word -> { opcode; a = Result_word word; second = second_word word })
  in
  { (selection scratch ~first (steps @ after scratch)) with
    exchange = (if commutes then Some other else None)
  }

let no_after _ = []

(* The negation of a comparison where a value is needed: an exclusive or
   with 1. *)
let negation scratch =
  [ { opcode = Opcode_xor; a = Result_word 0; second = second scratch Opcode_xor (Constant (Bool true)) 0 } ]

let zero integer : Core_ir.operand = Constant (Integer { integer; value = Exact.zero })

(* Arithmetic: checked on a signed type, modular on an unsigned one, then the
   width step of a narrow type. *)
let arithmetic_opcode (arithmetic : Infix.arithmetic) integer : Isa.opcode =
  match (arithmetic, signed integer, wide integer) with
  | Add, true, false -> Opcode_addo
  | Add, true, true -> Opcode_addo64
  | Add, false, false -> Opcode_add
  | Add, false, true -> Opcode_add64
  | Subtract, true, false -> Opcode_subo
  | Subtract, true, true -> Opcode_subo64
  | Subtract, false, false -> Opcode_sub
  | Subtract, false, true -> Opcode_sub64
  | Multiply, true, false -> Opcode_mulo
  | Multiply, true, true -> Opcode_mulo64
  | Multiply, false, false -> Opcode_mul
  | Multiply, false, true -> Opcode_mul64
  | Floor_divide, true, false -> Opcode_div
  | Floor_divide, true, true -> Opcode_div64
  | Floor_divide, false, false -> Opcode_divu
  | Floor_divide, false, true -> Opcode_divu64
  | Floor_modulo, true, false -> Opcode_mod
  | Floor_modulo, true, true -> Opcode_mod64
  | Floor_modulo, false, false -> Opcode_remu
  | Floor_modulo, false, true -> Opcode_remu64
  | Float_divide, _, _ -> Internal_error.unlocated "selection met a float division at an integer"

let comparison_opcode (leaf : Core_type.leaf) : Isa.opcode =
  match leaf with
  | Integer integer -> (
      match (signed integer, wide integer) with
      | true, false -> Opcode_lt
      | true, true -> Opcode_lt64
      | false, false -> Opcode_ltu
      | false, true -> Opcode_ltu64)
  | Char -> Opcode_ltu
  | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
  | Function _ ->
      Internal_error.unlocated "selection met an ordering of no integer"

(* A float operation: each operation in each format is an opcode of its own.
   An ordering never negates another, which a NaN operand would make wrong: a
   greater-than is a less-than and a greater-or-equal a less-or-equal, with
   the operands exchanged, and an inequality, which only Basis code makes from
   [==], never reaches selection. *)
let float_opcode (operation : Infix.operation) (format : Types.float_format) : Isa.opcode =
  match (operation, format) with
  | Arithmetic Add, F32 -> Opcode_fadd
  | Arithmetic Add, F64 -> Opcode_fadd64
  | Arithmetic Subtract, F32 -> Opcode_fsub
  | Arithmetic Subtract, F64 -> Opcode_fsub64
  | Arithmetic Multiply, F32 -> Opcode_fmul
  | Arithmetic Multiply, F64 -> Opcode_fmul64
  | Arithmetic Float_divide, F32 -> Opcode_fdiv
  | Arithmetic Float_divide, F64 -> Opcode_fdiv64
  | Equality Equal_to, F32 -> Opcode_feq
  | Equality Equal_to, F64 -> Opcode_feq64
  | Ordering (Less_than | Greater_than), F32 -> Opcode_flt
  | Ordering (Less_than | Greater_than), F64 -> Opcode_flt64
  | Ordering (Less_or_equal | Greater_or_equal), F32 -> Opcode_fle
  | Ordering (Less_or_equal | Greater_or_equal), F64 -> Opcode_fle64
  | Arithmetic (Floor_divide | Floor_modulo), _ | Equality Not_equal_to, _ ->
      Internal_error.unlocated "selection met a float operation that typing refuses"

let float_operation scratch (operation : Infix.operation) format ~left ~right =
  let left, right =
    match operation with
    | Ordering (Greater_than | Greater_or_equal) -> (right, left)
    | Ordering (Less_than | Less_or_equal) | Arithmetic _ | Equality _ -> (left, right)
  in
  binary scratch (float_opcode operation format) ~left ~right ~after:no_after

let operation scratch (operation : Infix.operation) (at : Core_type.leaf) ~left ~right =
  match (operation, at) with
  | _, Float format -> float_operation scratch operation format ~left ~right
  | Arithmetic arithmetic, Integer integer ->
      binary scratch (arithmetic_opcode arithmetic integer) ~left ~right ~after:(fun _ ->
          width_step integer)
  | Arithmetic _, (Bool | Char | Datatype _ | Ref _ | Array _ | Vector _) ->
      Internal_error.unlocated "selection met arithmetic on no integer"
  | _, Function _ ->
      Internal_error.unlocated "selection met an operation on a function value, which typing refuses"
  | (Arithmetic _ | Ordering _), Owner | _, Writer ->
      Internal_error.unlocated
        "selection met arithmetic or an ordering of a view's owner, or an operation on a \
         writer, which typing refuses"
  | Equality equality, _ -> (
      let equal = match equality with Equal_to -> true | Not_equal_to -> false in
      let after = if equal then no_after else negation in
      match Layout.count scratch.layout [ at ] with
      | 0 -> selection scratch ~first:(Constant (Bool equal)) []
      | 1 -> binary scratch Opcode_eq ~left ~right ~after
      | 2 -> binary scratch Opcode_eq64 ~left ~right ~after
      | _ -> Internal_error.unlocated "selection met an equality of more than two words")
  | Ordering ordering, _ ->
      (* A greater-than is a less-than with its operands exchanged, and
         the other two are those negated. *)
      let opcode = comparison_opcode at in
      let left, right, after =
        match ordering with
        | Less_than -> (left, right, no_after)
        | Greater_than -> (right, left, no_after)
        | Less_or_equal -> (right, left, negation)
        | Greater_or_equal -> (left, right, negation)
      in
      binary scratch opcode ~left ~right ~after

(* A shift: by an immediate when the count is a constant below the type's
   width, by a slot otherwise; a constant count at or above the width gives 0,
   or the arithmetic shift by the width less 1.  On a narrow type a left shift
   is followed by the type's extension, and a right shift that does not match
   the type's extension is preceded by the other extension and followed by the
   type's. *)
type shift = Left | Right_logical | Right_arithmetic

let shift scratch kind integer ~left ~(count : Core_ir.operand) =
  let width = bits integer in
  let by_immediate, by_slot =
    match (kind, wide integer) with
    | Left, false -> ((Opcode_shl : Isa.opcode), (Opcode_shlv : Isa.opcode))
    | Left, true -> (Opcode_shl64, Opcode_shlv64)
    | Right_logical, false -> (Opcode_shr, Opcode_shrv)
    | Right_logical, true -> (Opcode_shr64, Opcode_shrv64)
    | Right_arithmetic, false -> (Opcode_sar, Opcode_sarv)
    | Right_arithmetic, true -> (Opcode_sar64, Opcode_sarv64)
  in
  let constant_count =
    match count with
    | Constant (Integer { value; _ }) -> (
        match Exact.to_small_int value with Some number -> Some (min number width) | None -> Some width)
    | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) ->
        Internal_error.unlocated "selection met a shift count of no integer"
    | Var _ -> None
  in
  let shift_step =
    match constant_count with
    | Some number when number >= width -> (
        match kind with
        | Left | Right_logical -> None
        | Right_arithmetic -> Some (immediate by_immediate (width - 1)))
    | Some number -> Some (immediate by_immediate number)
    | None -> Some { opcode = by_slot; a = Result_word 0; second = second scratch by_slot count 0 }
  in
  match shift_step with
  | None -> selection scratch ~first:(zero integer) []
  | Some step ->
      let matches =
        match kind with
        | Left -> false
        | Right_logical -> not (signed integer)
        | Right_arithmetic -> signed integer
      in
      let steps =
        if not (narrow integer) || matches then [ step ]
        else
          match kind with
          | Left -> [ step; immediate (extension integer) width ]
          | Right_logical | Right_arithmetic ->
              [
                immediate (other_extension integer) width;
                step;
                immediate (extension integer) width;
              ]
      in
      selection scratch ~first:left steps

(* The words of an integer constant as its value occupies them in slots: the low
   word first, as many as the layout gives its type. *)
let integer_words layout integer value =
  let bits = Exact.low_bits value in
  let low = Int64.to_int (Int64.logand bits 0xFFFF_FFFFL) in
  let high = Int64.to_int (Int64.shift_right_logical bits 32) in
  if Layout.count layout [ Integer integer ] = 2 then [ low; high ] else [ low ]

(* What a bitwise operation does to one word of the other operand with
   one word of a constant: nothing where the word is the operation's
   identity (every bit for an and, none for an or or an exclusive or);
   for an and, a load of 0 where the word is 0 and ZEXT n where it is the
   low n bits (2^n - 1); else the operation itself. *)
type word_step = Identity | Zero | Low_bits of int | Operation of int

let word_step (opcode : Isa.opcode) word =
  let identity = if opcode = Opcode_and then 0xFFFF_FFFF else 0 in
  let low_bits = word land (word + 1) = 0 in
  if word = identity then Identity
  else if opcode = Opcode_and && word = 0 then Zero
  else if opcode = Opcode_and && low_bits then Low_bits (Exact.bit_length (Exact.of_int word))
  else Operation word

(* A bitwise operation, one step on each word.  A constant operand none of
   whose words is cheaper than the operation is A, as for any commutative
   opcode.  Otherwise the other operand is A and each word costs its
   [word_step]: an identity word none, a zero or low-bits word one load or
   extension in place, any other the operation with the constant's word loaded
   alone into a scratch word, so a real's sign operation is one step on the
   word that holds the sign. *)
let bitwise scratch opcode integer ~(left : Core_ir.operand) ~(right : Core_ir.operand) =
  let integer_value (operand : Core_ir.operand) =
    match operand with
    | Constant (Integer { value; _ }) -> Some value
    | Constant (Bool _ | Char _ | Float _ | Constructed _ | Object _) | Var _ -> None
  in
  let with_constant =
    match (integer_value right, integer_value left) with
    | Some value, _ -> Some (value, left)
    | None, Some value -> Some (value, right)
    | None, None -> None
  in
  let cheap = function Identity | Zero | Low_bits _ -> true | Operation _ -> false in
  let word_steps value =
    List.map (word_step opcode) (integer_words scratch.layout integer value)
  in
  match with_constant with
  | Some (value, other) when List.exists cheap (word_steps value) ->
      let step word = function
        | Identity -> []
        | Zero -> [ { opcode = Opcode_li; a = Result_word word; second = Immediate 0 } ]
        | Low_bits count -> [ { opcode = Opcode_zext; a = Result_word word; second = Immediate count } ]
        | Operation constant_word ->
            let loaded = Core_ir.Constant (Integer { integer = U32; value = Exact.of_int constant_word }) in
            [ { opcode; a = Result_word word; second = second scratch opcode loaded 0 } ]
      in
      selection scratch ~first:other (List.concat (List.mapi step (word_steps value)))
  | Some _ | None ->
      binary scratch ~per_word:(if wide integer then 2 else 1) opcode ~left ~right ~after:no_after

let integer_operation scratch (operation : Core_ir.integer_operation) integer ~left ~right =
  let divides opcode = binary scratch opcode ~left ~right ~after:(fun _ -> width_step integer) in
  let bitwise_step opcode = bitwise scratch opcode integer ~left ~right in
  match (operation, signed integer, wide integer) with
  | Quotient, true, false -> divides Opcode_quot
  | Quotient, true, true -> divides Opcode_quot64
  | Quotient, false, false -> divides Opcode_divu
  | Quotient, false, true -> divides Opcode_divu64
  | Remainder, true, false -> divides Opcode_rem
  | Remainder, true, true -> divides Opcode_rem64
  | Remainder, false, false -> divides Opcode_remu
  | Remainder, false, true -> divides Opcode_remu64
  | Low_product, _, wide ->
      if narrow integer then
        Internal_error.unlocated "selection met the low bits of a product at a narrow type";
      binary scratch (if wide then Opcode_mul64 else Opcode_mul) ~left ~right ~after:no_after
  | And, _, _ -> bitwise_step Opcode_and
  | Or, _, _ -> bitwise_step Opcode_or
  | Xor, _, _ -> bitwise_step Opcode_xor
  | Shift_left, _, _ -> shift scratch Left integer ~left ~count:right
  | Shift_right_logical, _, _ -> shift scratch Right_logical integer ~left ~count:right
  | Shift_right_arithmetic, _, _ -> shift scratch Right_arithmetic integer ~left ~count:right

(* Conversions.  A char is a u8.  A conversion that every value survives is
   nothing, or a widening into the result's high word; any other is a fit,
   which tests the whole source in the result's place, or for [Keep_low_bits]
   the low word and the target's extension. *)

let integer_of (leaf : Core_type.leaf) : Types.integer =
  match leaf with
  | Integer integer -> integer
  | Char -> U8
  | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
  | Function _ ->
      Internal_error.unlocated "selection met a conversion of no integer"

let words_of integer = if wide integer then 2 else 1

(* The fit that tests the [source] value in the slot [a], read with the
   source's signedness, against [target]'s range: the signed fit to the target's
   bits between signed types; otherwise the unsigned fit, below a signed
   target's sign bit, and below a signed source's, which refuses every
   negative value. *)
let fit ~source ~(target : Types.integer_form) a =
  let both_signed = signed source && target.signed in
  let opcode : Isa.opcode =
    match (both_signed, wide source) with
    | true, false -> Opcode_fits
    | true, true -> Opcode_fits64
    | false, false -> Opcode_fitu
    | false, true -> Opcode_fitu64
  in
  let width =
    match (signed source, target.signed) with
    | true, true | false, false -> target.bits
    | false, true -> target.bits - 1
    | true, false -> min target.bits (bits source - 1)
  in
  { opcode; a; second = Immediate width }

(* The high word of a 32-bit value widened to 64 bits: its sign, the low
   word moved and shifted right by 31, or zero. *)
let high_word ~negative =
  if negative then
    [
      { opcode = Opcode_mov; a = Result_word 1; second = Result_word 0 };
      { opcode = Opcode_sar; a = Result_word 1; second = Immediate 31 };
    ]
  else [ { opcode = Opcode_li; a = Result_word 1; second = Immediate 0 } ]

let conversion ~from ~into (misfit : Core_ir.misfit) operand =
  let source = integer_of from and target = integer_of into in
  let target_form = Types.integer_form target in
  let widening ~negative = if wide target && not (wide source) then high_word ~negative else [] in
  (* Every value survives; the fit tests the whole source; the low bits
     are the low words both types have, extended to a narrow target. *)
  let words, steps =
    if Integer_arithmetic.form_holds ~source:(Types.integer_form source) ~target:target_form
    then (words_of source, widening ~negative:(signed source))
    else
      match misfit with
      | Fault_overflow ->
          ( words_of source,
            fit ~source ~target:target_form (Result_word 0) :: widening ~negative:false )
      | Keep_low_bits ->
          let extension =
            if narrow target then [ immediate (extension target) (bits target) ] else []
          in
          ( min (words_of source) (words_of target),
            extension @ widening ~negative:(signed source) )
      | Always_fits ->
          (min (words_of source) (words_of target), widening ~negative:(signed source))
      | Same_bits | Nearest_float | Rounded _ ->
          Internal_error.unlocated "selection met a float conversion between integers"
      | Keep_high_word -> Internal_error.unlocated "selection met the high word as a fit"
  in
  {
    nothing with
    parts = [ { operand; words } ];
    steps;
  }

(* The high word of [operand], a value of 64 bits, copied out of its slots. *)
let high_word_of scratch operand =
  let word = from_slot scratch operand 1 in
  { nothing with
    scratch = loaded scratch;
    steps = [ { opcode = Opcode_mov; a = Result_word 0; second = word } ]
  }

let no_float_opcode () = Internal_error.unlocated "selection met a float conversion with no opcode"

(* A conversion of the VM's float family, [A <- op B], one opcode for
   each source, target and rounding (spec/isa's float_conversion and
   integer_conversion): A is the result's place at the target's width, B
   the operand at the source's, so the step needs no part.  A conversion
   to an integer faults with Overflow in the step itself. *)
let into_float (source : Core_type.leaf) (target : Types.float_format) : Isa.opcode =
  match (source, target) with
  | Float F32, F64 -> Opcode_f2d
  | Float F64, F32 -> Opcode_d2f
  | Integer I32, F32 -> Opcode_i2f
  | Integer I32, F64 -> Opcode_i2d
  | Integer I64, F32 -> Opcode_l2f
  | Integer I64, F64 -> Opcode_l2d
  | Integer U64, F32 -> Opcode_ul2f
  | Integer U64, F64 -> Opcode_ul2d
  | (Float F32, F32 | Float F64, F64)
  | Integer (I8 | I16 | U8 | U16 | U32), (F32 | F64)
  | (Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
     | Function _), (F32 | F64) ->
      no_float_opcode ()

let into_integer (source : Types.float_format) (target : Types.integer)
    (rounding : Float_rounding.rounding) : Isa.opcode =
  match (source, target, rounding) with
  | F32, I32, Floor -> Opcode_f2im
  | F32, I32, Ceiling -> Opcode_f2ip
  | F32, I32, Truncate -> Opcode_f2iz
  | F32, I32, Nearest -> Opcode_f2in
  | F64, I32, Floor -> Opcode_d2im
  | F64, I32, Ceiling -> Opcode_d2ip
  | F64, I32, Truncate -> Opcode_d2iz
  | F64, I32, Nearest -> Opcode_d2in
  | F32, I64, Floor -> Opcode_f2lm
  | F32, I64, Ceiling -> Opcode_f2lp
  | F32, I64, Truncate -> Opcode_f2lz
  | F32, I64, Nearest -> Opcode_f2ln
  | F64, I64, Floor -> Opcode_d2lm
  | F64, I64, Ceiling -> Opcode_d2lp
  | F64, I64, Truncate -> Opcode_d2lz
  | F64, I64, Nearest -> Opcode_d2ln
  | (F32 | F64), (I8 | I16 | U8 | U16 | U32 | U64), (Floor | Ceiling | Truncate | Nearest) ->
      no_float_opcode ()

let float_conversion_opcode ~(from : Core_type.leaf) ~(into : Core_type.leaf)
    (misfit : Core_ir.misfit) =
  match (misfit, from, into) with
  | Nearest_float, _, Float target -> into_float from target
  | Rounded rounding, Float source, Integer target -> into_integer source target rounding
  | (Nearest_float | Rounded _ | Fault_overflow | Keep_low_bits | Always_fits | Keep_high_word
    | Same_bits),
    (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
     | Owner | Writer | Function _),
    (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
     | Owner | Writer | Function _)
    ->
      no_float_opcode ()

(* Whether [constructor] is its datatype's null constructor, as layout
   names it: never inferred from its payload's leaves. *)
let is_null layout (constructor : Core_ir.constructor) =
  Option.equal Int.equal
    (Layout.null_constructor layout constructor.datatype)
    (Some constructor.index)

(* Constructors that allocate nothing: the tag or an enumeration's word, the
   constructor's number; the payload's words; then a zero, null for a reference,
   in every word the constructor does not use.  The null constructor of a
   boxed datatype is one such: its payload has no word, so its value is
   the null word alone. *)

(* The instruction that allocates an object of a computation's at
   [placement]: ALLOCN in the heap, ALLOCRN in the innermost region. *)
let allocation_opcode : Core_ir.placement -> Isa.opcode = function
  | Heap -> Opcode_allocn
  | In _ -> Opcode_allocrn

let word_constant value : part =
  { operand = Constant (Integer { integer = U32; value }); words = 1 }

(* A boxed constructor with a payload creates its object from the payload
   placed at the result's place: ALLOC reads it there (B) and writes the
   reference over its first word (A), the payload read whole before A is
   written. *)
let allocation layout (constructor : Core_ir.constructor) payload =
  Selected
    {
      nothing with
      parts = List.map (whole layout) payload;
      steps = [ { opcode = Opcode_alloc; a = Result_word 0; second = Result_word 0 } ];
      shape = Some (Allocated (Constructor (constructor.datatype, constructor.index)));
    }

let construction layout (constructor : Core_ir.constructor) payload =
  let filled tag =
    let parts = tag @ List.map (whole layout) payload in
    let used = List.fold_left (fun used (part : part) -> used + part.words) 0 parts in
    let unused = Layout.count layout [ Datatype constructor.datatype ] - used in
    if unused < 0 then Internal_error.unlocated "selection met a payload wider than its datatype"
    else
      Selected
        {
          nothing with
          parts = parts @ List.init unused (fun _ -> word_constant Exact.zero);
        }
  in
  match
    ( Layout.placement layout constructor.datatype constructor.index,
      Layout.representation layout constructor.datatype )
  with
  | In_slots, (Enumeration | Flat { tagged = true; _ }) ->
      filled [ word_constant (Exact.of_int constructor.index) ]
  | In_slots, (Nullable _ | Flat { tagged = false; _ } | Boxed _) -> filled []
  | Object_built, _ -> allocation layout constructor payload
  | Image_singleton, _ ->
      Internal_error.unlocated
        "selection met an image singleton built at run time, which lowering \
         makes a constant"

let placed_words parts = List.fold_left (fun placed (part : part) -> placed + part.words) 0 parts

(* Where one leaf of what a ref holds lies in its cell: the cell's
   [shape], the ref's variable [var], the leaf's [words], and the payload
   word [start] it begins at, after the words of the leaves before it. *)
type held_leaf = { shape : Layout.subject; var : Core_name.var; words : int; start : int }

(* The leaf at [leaf] of what the ref [ref] holds.  A ref is never a
   constant: no constant of the core IR is an object. *)
let cell_words layout (ref : Core_ir.operand) leaf =
  match ref with
  | Var var -> (
      match Core_name.var_type var with
      | Ref held as cell ->
          let before = List.filteri (fun index _ -> index < leaf) held in
          let words =
            match List.nth_opt held leaf with
            | Some held -> Layout.count layout [ held ]
            | None -> Internal_error.unlocated "selection met a ref holding no such leaf"
          in
          { shape = Layout.Object cell; var; words; start = Layout.count layout before }
      | Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner
      | Writer | Function _
        ->
          Internal_error.unlocated "selection met a ref operation on no ref")
  | Constant _ -> Internal_error.unlocated "selection met a ref that is a constant"

(* One field access for each word of the leaf at [leaf] of what [ref]
   holds, in word order, [access] given the word's offset in the leaf. *)
let held_fields layout ref leaf access =
  let held = cell_words layout ref leaf in
  List.init held.words (fun word ->
      { cell = held.shape; ref = held.var; index = held.start + word; access = access word })

(* The leaves of an element of the array or vector [indexed], which is
   never a constant: no constant of the core IR is an object. *)
let element_leaves (indexed : Core_ir.operand) =
  match operand_leaf indexed with
  | Array element | Vector element -> element
  | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Owner | Writer
  | Function _ ->
      Internal_error.unlocated "selection met an element operation on no array or vector"

let element_words layout indexed = Layout.count layout (element_leaves indexed)

let signed_leaf (leaf : Core_type.leaf) =
  match leaf with
  | Integer integer -> signed integer
  | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer | Function _ ->
      false

let indexes opcode = (Isa.opcode_info opcode).trailing = Trailing_indexed

(* Whether the row adds a constant to the index that it reads. *)
let adds_to_index opcode = (Isa.opcode_info opcode).trailing = Trailing_indexed_addend

(* [row] of an access whose operands are copied: the row that reads the form
   from the shape, but where [row] may add a constant to the index. *)
let copied_row ~copied row ~by_shape = if copied && not (adds_to_index row) then by_shape else row

(* The load and the store of an element: those whose row states its form,
   where there are such rows, or else those that read it from the shape. *)
let element_rows layout indexed : Isa_types.opcode * Isa_types.opcode =
  match Layout.element layout (element_leaves indexed) with
  | Run [ _ ] -> (Opcode_ldew, Opcode_stew)
  | Run [ _; _ ] -> (Opcode_lded, Opcode_sted)
  | Packed One_byte -> (Opcode_ldeb, Opcode_steb)
  | Packed Two_bytes ->
      ((if List.exists signed_leaf (element_leaves indexed) then Opcode_ldehs else Opcode_ldeh), Opcode_steh)
  | Run _ -> (Opcode_lde, Opcode_ste)

(* A packed load gives the element's bytes zero-extended to the word; a
   signed element is then sign-extended from its width, the canonical
   word of its type. *)
let packed_extension layout indexed =
  let leaves = element_leaves indexed in
  match Layout.element layout leaves with
  | Run _ -> []
  | Packed _ ->
      List.concat_map
        (fun (leaf : Core_type.leaf) ->
          match leaf with
          | Integer integer when signed integer -> [ immediate Opcode_sext (bits integer) ]
          | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
          | Vector _ | Owner | Writer
          | Function _ ->
              [])
        leaves

(* An allocation at [placement]: on the heap, the heap's selection; in a
   region, the same parts and step with ALLOCR for ALLOC, which takes the
   innermost region's room and tests it against the region's ceiling, so
   no reservation goes before it and its shape is named, not allocated.
   The type checker refuses a placement on what allocates no object. *)
let at_placement (placement : Core_ir.placement) selection =
  let refuse () =
    Internal_error.unlocated
      "selection met a placement in a region of what allocates no object"
  in
  match placement with
  | Heap -> selection
  | In _ -> (
      match selection with
      | Selected
          ({ steps = [ step ]; shape = Some (Allocated subject); _ } as t) ->
          (* An allocated shape is ALLOC's alone. *)
          Selected
            {
              t with
              steps = [ { step with opcode = Opcode_allocr } ];
              shape = Some (Named subject);
            }
      | Selected { steps = [] | _ :: _ :: _; _ }
      | Selected { shape = Some (Named _) | None; _ }
      | By_convention ->
          refuse ())

(* An object of a fixed payload, a ref's cell or a closure, created from
   [contents] placed at the result's place, as a boxed constructor's is.
   An object of no payload word: ALLOC reads none, and admission wants
   the B it does not use to be 0. *)
let created layout subject contents =
  let parts = List.map (whole layout) contents in
  let payload = if placed_words parts = 0 then Immediate 0 else Result_word 0 in
  Selected
    {
      nothing with
      parts;
      steps = [ { opcode = Opcode_alloc; a = Result_word 0; second = payload } ];
      shape = Some (Allocated subject);
    }

(* The step that opens a build of [string] at [placement], of the bits that
   [length] counts, the one that writes the bits of the view whose three
   words start at [view], the one that writes the low [width] bits of the
   integer whose words start at [value], and the one that ends it, its view
   at the result. *)
let reserve_step (placement : Core_ir.placement) (string : Core_ir.view_type) length =
  let opcode : Isa.opcode =
    match placement with Heap -> Opcode_build | In _ -> Opcode_buildr
  in
  let shape : Image.builtin_shape =
    match string with Bytes_view -> Byte_string | Bits_view -> Bit_string
  in
  { opcode; a = length; second = Immediate (Image.builtin_shape_info shape).id }

let copy_step view = { opcode = Opcode_putv; a = view; second = Immediate 0 }

let put_step value width =
  let opcode : Isa.opcode = if width <= Isa.slot_bits then Opcode_put else Opcode_put64 in
  { opcode; a = value; second = Immediate (width - 1) }

let seal_step = { opcode = Opcode_seal; a = Result_word 0; second = Immediate 0 }

(* A build: its reserve, one write a field and its seal, in one sequence.  An
   append counts its bits in the result's own slot, the first of the seal's
   three: there the reserve writes why it refuses, going on past the seal, and
   the seal the zero of an append that is committed.
   What a step reads is in slots before the reserve, so nothing loads or
   moves a word while the build is open: the three words of a copied view
   in adjacent scratch words, a constant in scratch words too, equal ones
   once, and any other operand in its value's own.  The views come first,
   whose words the values before them often lie next to, so that the
   scratch words can lie on them.  As many zeros as an integer field has
   bits are one, whose step costs less than a zero fill's.  A field of at most a slot's bits is the
   low word of its value, whatever its type. *)
let build (scratch : scratch) (build : Core_ir.build) =
  let layout = scratch.layout in
  let placed = ref [] in
  let same (left : Core_ir.operand) (right : Core_ir.operand) =
    match (left, right) with
    | Var left, Var right -> Core_name.same_var left right
    | Constant left, Constant right -> Core_tree.same_constant left right
    | Var _, Constant _ | Constant _, Var _ -> false
  in
  (* The first of the scratch words that hold [operands] side by side. *)
  let in_scratch operands =
    match List.find_opt (fun (held, _) -> List.equal same operands held) !placed with
    | Some (_, slot) -> slot
    | None ->
        let slot = Scratch scratch.words in
        List.iter (fun operand -> ignore (load scratch operand)) operands;
        placed := (operands, slot) :: !placed;
        slot
  in
  let first_slot (value : Core_ir.operand) =
    match value with Var var -> Value { var; word = 0 } | Constant _ -> in_scratch [ value ]
  in
  let view (field : Core_ir.build_field) =
    match field with
    | Copied { owner; offset; length } -> ignore (in_scratch [ owner; offset; length ])
    | Integer_bits _ | Zeros _ -> ()
  in
  List.iter view build.fields;
  let parts, reserve =
    match build.place with
    | Made { placement; string } -> ([], reserve_step placement string (first_slot build.length))
    | Appended_to writer ->
        ( [ whole layout build.length ],
          { opcode = Isa_types.Opcode_buildw; a = Result_word 0; second = first_slot writer } )
  in
  let integer value width = put_step (first_slot value) width in
  let write (field : Core_ir.build_field) =
    match field with
    | Integer_bits { value; width } -> integer value width
    | Copied { owner; offset; length } ->
        copy_step (in_scratch [ owner; offset; length ])
    | Zeros count -> (
        match Core_ir.constant_integer count with
        | Some width when width >= 1 && width <= 2 * Isa.slot_bits ->
            let at = Core_ir.window_integer width in
            integer (Constant (Integer { integer = at; value = Exact.zero })) width
        | Some _ | None -> { opcode = Opcode_putz; a = first_slot count; second = Immediate 0 })
  in
  let writes = List.map write build.fields in
  { nothing with parts; scratch = loaded scratch; steps = (reserve :: writes) @ [ seal_step ] }

(* A step on mailboxes or addresses.  A send's address, a timer's duration
   and whether it repeats, or a watch's device, and then the message are placed from
   the result's place on, where the outcome or the token replaces their first word;
   a message of no word is read from nowhere, and admission wants the B that the step then does not use
   to be 0.  A cancellation reads its token and writes nothing.  The other steps
   write the run of what they define, or the one option, at the result's place. *)
let message_step (scratch : scratch) (step : Core_ir.message_step) =
  let at_result opcode second = { opcode; a = Result_word 0; second } in
  let layout = scratch.layout in
  let u32 value : Core_ir.operand = Constant (Integer { integer = U32; value }) in
  let with_message opcode before (message : Core_ir.message) value =
    let before = List.map (whole layout) before and value = List.map (whole layout) value in
    let first = if placed_words value = 0 then Immediate 0 else Result_word (placed_words before) in
    { nothing with
      parts = before @ value;
      steps = [ at_result opcode first ];
      message = Some { descriptor = message.descriptor; taken = 0 };
    }
  in
  match step with
  | Send { destination; message; value } ->
      let opcode, address =
        match destination with
        | To_process { slot; generation } -> (Isa_types.Opcode_send, [ slot; generation ])
        | To_service service -> (Isa_types.Opcode_sends, [ service ])
      in
      with_message opcode address message value
  | Timer { duration; repeats; message; value } ->
      let repeats = u32 (Exact.of_int (Bool.to_int repeats)) in
      with_message Isa_types.Opcode_timer [ duration; repeats ] message value
  | Watch { device; message; value } ->
      with_message Isa_types.Opcode_watch [ device ] message value
  | Device_call { device; need; operation; arguments; takes = _; answers } ->
      (* The arguments are placed from the result's place on, where the answer
         takes theirs.  Without an answer they are read where they stand, or in
         scratch words where there are several; an operation of neither names no
         slot. *)
      let a, parts =
        match (arguments, answers) with
        | [], [] -> (Immediate 0, [])
        | [ argument ], [] -> (from_slot scratch argument 0, [])
        | _ :: _ :: _, [] ->
            let first = Scratch scratch.words in
            List.iter (fun argument -> ignore (load scratch argument)) arguments;
            (first, [])
        | _, _ :: _ -> (Result_word 0, List.map (whole layout) arguments)
      in
      let device = second scratch Opcode_device device 0 in
      { nothing with
        scratch = loaded scratch;
        parts;
        steps = [ { opcode = Opcode_device; a; second = device } ];
        operation = Some { need; number = operation } }
  | Expect -> { nothing with steps = [ at_result Opcode_expect (Immediate 0) ] }
  | Reply { target; serial; message; value } ->
      with_message Isa_types.Opcode_reply [ target; serial ] message value
  | Cancel token ->
      let token = from_slot scratch token 0 in
      { nothing with
        scratch = loaded scratch;
        steps = [ { opcode = Opcode_cancel; a = token; second = Immediate 0 } ] }
  | Receive { placement; message; origin = _ } ->
      let opcode, taken =
        match placement with
        | Heap -> (Isa_types.Opcode_recv, message.words)
        | In _ -> (Isa_types.Opcode_recvr, 0)
      in
      { nothing with
        steps = [ at_result opcode (Immediate 0) ];
        message = Some { descriptor = message.descriptor; taken };
      }
  | Receive_by { deadline; closes; message; origin = _; given = _ } ->
      (* The deadline and the token stand where the step writes what it gives.
         Where no reply target closes with the wait, the token 0 says so. *)
      let token = Option.value closes ~default:(u32 Exact.zero) in
      { nothing with
        parts = [ whole layout deadline; whole layout token ];
        steps = [ at_result Isa_types.Opcode_recvby (Immediate 0) ];
        message = Some { descriptor = message.descriptor; taken = message.words };
      }
  | Instant_after duration ->
      let duration = second scratch Opcode_due duration 0 in
      { nothing with scratch = loaded scratch; steps = [ at_result Opcode_due duration ] }
  | Sleep instant ->
      let instant = from_slot scratch instant 0 in
      { nothing with
        scratch = loaded scratch;
        steps = [ { opcode = Opcode_sleep; a = instant; second = Immediate 0 } ] }
  | Own_address -> { nothing with steps = [ at_result Opcode_self (Immediate 0) ] }
  | Service_address service ->
      let service = second scratch Opcode_whereis service 0 in
      { nothing with scratch = loaded scratch; steps = [ at_result Opcode_whereis service ] }

(* The message of a receive, and whether it gives up at a deadline. *)
type awaited = { message : Core_ir.message; by_deadline : bool }

let awaited : Ssa_ir.operation -> awaited option = function
  | Compute
      (Message_step (Receive_by { message; deadline = _; closes = _; origin = _; given = _ })) ->
      Some { message; by_deadline = true }
  | Compute (Message_step (Receive { message; placement = _; origin = _ })) ->
      Some { message; by_deadline = false }
  | Compute
      ( Message_step
          ( Send _ | Instant_after _ | Sleep _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect | Reply _ | Own_address
          | Service_address _ )
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _
      | Build_step _ | Fn _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      None

let gives_up operation =
  match awaited operation with
  | Some { by_deadline; message = _ } -> by_deadline
  | None -> false

let results_fill_span layout (instruction : Ssa_ir.instruction) =
  match awaited instruction.operation with
  | None -> true
  | Some { message = { leaves; descriptor = _; words = _ }; by_deadline } ->
      let arrival = Bool.to_int by_deadline in
      Layout.count layout (List.map Core_name.var_type instruction.defined)
      = arrival + Layout.count layout leaves + Isa.origin_words

let leaf ~exchanged ~copied layout (computation : Core_ir.computation) =
  let scratch = { layout; exchanged; loaded = []; words = 0 } in
  match computation with
  | Operation { operation = infix; at; left; right } ->
      Selected (operation scratch infix at ~left ~right)
  | Integer_operation { operation; at; left; right } ->
      Selected (integer_operation scratch operation at ~left ~right)
  | Convert { from; into; misfit; operand } -> (
      match misfit with
      | Same_bits ->
          (* [toBits] and [fromBits] keep every word: they compile to
             nothing. *)
          Selected
            {
              nothing with
              parts = [ whole layout operand ];
            }
      | Nearest_float | Rounded _ ->
          let opcode = float_conversion_opcode ~from ~into misfit in
          let step = { opcode; a = Result_word 0; second = second scratch opcode operand 0 } in
          Selected
            {
              nothing with
              scratch = loaded scratch;
              steps = [ step ];
            }
      | Keep_high_word -> Selected (high_word_of scratch operand)
      | Fault_overflow | Keep_low_bits | Always_fits -> Selected (conversion ~from ~into misfit operand))
  | Construct { constructor; placement; payload } ->
      at_placement placement (construction layout constructor payload)
  | New_ref { placement; contents } ->
      at_placement placement
        (created layout
           (Object (Ref (List.map operand_leaf contents)))
           contents)
  | Fn { code; placement; captures } ->
      at_placement placement (created layout (Closure code) captures)
  | Read_ref { ref; leaf } ->
      let fields = held_fields layout ref leaf (fun word -> Load { word }) in
      Selected { nothing with fields }
  | Write_ref { ref; leaf; value } ->
      let from = from_slot scratch value in
      let fields = held_fields layout ref leaf (fun word -> Store { from = from word }) in
      Selected
        { nothing with scratch = loaded scratch; fields }
  | New_array { placement; length; initial } ->
      (* In a region, ALLOCRN takes the innermost region's room and tests
         it against the region's ceiling, faulting where it is short;
         TRYALLOCRN writes null there instead, the NONE of the array's
         option, whose SOME is the array's reference itself. *)
      let opcode : Isa.opcode =
        match placement with
        | Placed placed -> allocation_opcode placed
        | Checked _ -> Opcode_tryallocrn
      in
      Selected
        {
          nothing with
          parts = List.map (whole layout) (length :: initial);
          steps = [ { opcode; a = Result_word 0; second = Result_word 0 } ];
          shape = Some (Named (Object (Array (List.map operand_leaf initial))));
        }
  | New_zeroed_array { placement; length; element } ->
      (* ALLOCN or ALLOCRN as for a new array, its initial element a zero
         in each of the element's words: every element starts as zero, or
         null in a reference word.  The zeros are scalar constants, so the
         allocation's root map lists none of their slots. *)
      let zeros =
        List.init (Layout.count layout element) (fun _ -> word_constant Exact.zero)
      in
      Selected
        {
          nothing with
          parts = whole layout length :: zeros;
          steps =
            [ { opcode = allocation_opcode placement; a = Result_word 0;
                second = Result_word 0 } ];
          shape = Some (Named (Object (Array element)));
        }
  | Freeze array ->
      (* FREEZE changes the shape of the array its slot A names to the
         vector's, in place, and writes no slot: the array's reference,
         copied to the result's place, is the vector's.  It is safe: a later
         access through the array's slot names the array shape, which the
         frozen object no longer has, so it faults with Bounds.  It costs
         the FREEZE alone: the result shares the array's slot when the
         array dies there, so the copy is no move. *)
      Selected
        {
          nothing with
          parts = [ whole layout array ];
          steps =
            [ { opcode = Opcode_freeze; a = Result_word 0;
                second = Immediate 0 } ];
          shape = Some (Named (Object (Vector (element_leaves array))));
        }
  | Read_element { indexed; index; addend } ->
      let at = element_at ~copied scratch indexed index addend in
      let load =
        copied_row ~copied (fst (element_rows layout indexed)) ~by_shape:Isa_types.Opcode_lde
      in
      (* An element of no word is written nowhere, and admission wants
         the A that LDE then does not use to be 0. *)
      let a = if element_words layout indexed = 0 then Immediate 0 else Result_word 0 in
      Selected
        {
          nothing with
          scratch = loaded scratch;
          steps = { opcode = load; a; second = at } :: (if load = Opcode_ldehs then [] else packed_extension layout indexed);
          shape = Some (Named (Object (operand_leaf indexed)));
        }
  | Write_element { array; index; addend; value } ->
      (* An element of one leaf is read from its value's own slots; the
         leaves of any other are loaded side by side. *)
      let at = element_at ~copied scratch array index addend in
      let store =
        copied_row ~copied (snd (element_rows layout array)) ~by_shape:Isa_types.Opcode_ste
      in
      let element =
        match value with
        | [ leaf ] -> from_slot scratch leaf 0
        | [] | _ :: _ :: _ ->
            let first = scratch.words in
            List.iter (fun leaf -> ignore (load scratch leaf)) value;
            Scratch first
      in
      (* An element of no word is read from nowhere, and admission wants
         the A that STE then does not use to be 0. *)
      let a = if element_words layout array = 0 then Immediate 0 else element in
      Selected
        {
          nothing with
          scratch = loaded scratch;
          steps = [ { opcode = store; a; second = at } ];
          shape = Some (Named (Object (operand_leaf array)));
        }
  | Length indexed ->
      (* LEN reads the reference from a slot: a constant object's image
         reference is loaded into a scratch word first. *)
      let step = { opcode = Opcode_len; a = Result_word 0; second = second scratch Opcode_len indexed 0 } in
      Selected
        {
          nothing with
          scratch = loaded scratch;
          steps = [ step ];
          shape = Some (Named (Object (operand_leaf indexed)));
        }
  | Load_window { owner; offset; counted = In_bytes; width = _; displacement } ->
      (* LDBY reads the owner word and the index from any slots. *)
      let at = element_at ~copied:false scratch owner offset displacement in
      Selected
        {
          nothing with
          scratch = loaded scratch;
          steps = [ { opcode = Opcode_ldby; a = Result_word 0; second = at } ];
        }
  | Load_window { owner; offset; counted = In_bits; width; displacement } ->
      (* LDW reads its base from two consecutive slots, the owner word and
         then the bit offset, so both are loaded into the scratch words in
         that order; it writes the window's one or two words at the
         result's place. *)
      let base = load scratch owner in
      ignore (load scratch offset);
      Selected
        {
          nothing with
          scratch = loaded scratch;
          steps =
            [ { opcode = Opcode_ldw; a = Result_word 0;
                second = Bit_window { base; width; displacement } } ];
        }
  | Reverse_bytes { at; count; operand } ->
      (* REV and REV64 reverse the low bytes of their A in place, the
         count in B. *)
      let opcode : Isa.opcode = if wide at then Opcode_rev64 else Opcode_rev in
      Selected (selection scratch ~first:operand [ immediate opcode count ])
  | Check_field { at; field; operand } ->
      (* The fit alone, on the operand's own slots: it writes nothing. *)
      let source = Types.integer_form at in
      let steps =
        if Integer_arithmetic.form_holds ~source ~target:field then []
        else [ fit ~source:at ~target:field (from_slot scratch operand 0) ]
      in
      Selected { nothing with scratch = loaded scratch; steps }
  | Build fields -> Selected (build scratch fields)
  | Build_step (Reserve { placement; length }) ->
      let length = from_slot scratch length 0 in
      let steps = [ reserve_step placement Bytes_view length ] in
      Selected { nothing with scratch = loaded scratch; steps }
  | Build_step (Copy { owner; offset; length }) ->
      let view = load scratch owner in
      List.iter (fun leaf -> ignore (load scratch leaf)) [ offset; length ];
      Selected { nothing with scratch = loaded scratch; steps = [ copy_step (Scratch view) ] }
  | Build_step (Put { value; width }) ->
      let value = from_slot scratch value 0 in
      Selected { nothing with scratch = loaded scratch; steps = [ put_step value width ] }
  | Build_step (Seal { placement = _ }) -> Selected { nothing with steps = [ seal_step ] }
  | Message_step step -> Selected (message_step scratch step)
  | Call _ | Call_value _ | Call_with_environment _ -> By_convention
  | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      Internal_error.unlocated "selection met a computation that is not a leaf"

(* A region's entry is ENTER, which reads the region's limit, a 32-bit
   unsigned count of bytes, from the scratch word the limit is loaded
   into, a stated count or the [u32] the program computed; its leave is
   LEAVE, which reads no slot. *)
let entered (limit : Core_ir.limit) =
  let word : Core_ir.operand =
    match limit with
    | Stated count -> Constant (Integer { integer = U32; value = count })
    | Computed count -> count
  in
  Selected
    {
      nothing with
      scratch = [ word ];
      steps = [ { opcode = Opcode_enter; a = Scratch 0; second = Immediate 0 } ];
    }

let left =
  Selected
    {
      nothing with
      steps =
        [ { opcode = Opcode_leave; a = Immediate 0; second = Immediate 0 } ];
    }

type payload_source = Subject_words | Fields of Layout.subject

let payload_source layout (constructor : Core_ir.constructor) =
  match Layout.placement layout constructor.datatype constructor.index with
  | Object_built | Image_singleton ->
      Fields (Constructor (constructor.datatype, constructor.index))
  | In_slots -> Subject_words

let tag_words layout (constructor : Core_ir.constructor) =
  match (payload_source layout constructor, Layout.representation layout constructor.datatype) with
  | Subject_words, (Enumeration | Flat { tagged = true; _ }) -> 1
  | Subject_words, (Nullable _ | Flat { tagged = false; _ } | Boxed _) -> 0
  | Fields _, _ ->
      Internal_error.unlocated
        "selection read the slots of a constructor's payload, which is in its object"

let payload_words_before layout (constructor : Core_ir.constructor) field =
  let same (declaration : Core_ir.datatype_declaration) =
    Core_type.same_datatype declaration.declared constructor.datatype
  in
  match List.find_opt same (Layout.declarations layout) with
  | None -> Internal_error.unlocated "selection met a datatype the program does not declare"
  | Some declaration -> (
      match List.nth_opt declaration.constructors constructor.index with
      | None -> Internal_error.unlocated "selection met a constructor its datatype does not declare"
      | Some declared ->
          Layout.count layout (List.filteri (fun index _ -> index < field) declared.payload_types))

(* The words of a payload leaf that is in its object, each with the [access]
   that it has. *)
let payload_fields layout subject constructor field access =
  match payload_source layout constructor with
  | Fields cell ->
      let before = payload_words_before layout constructor in
      let start = before field in
      List.init (before (field + 1) - start) (fun word ->
          { cell; ref = subject; index = start + word; access = access word })
  | Subject_words ->
      Internal_error.unlocated "selection met a field load from a value that is no object"

(* The range of the constant ADDOI holds, a signed 16-bit unit. *)
let addable constant = constant >= -0x8000 && constant < 0x8000

type addition = { source : Core_name.var; constant : int; integer : Types.integer }

let infix (operation : Ssa_ir.operation) =
  match operation with
  | Compute computation -> (
      match computation with
      | Operation { operation; at; left; right } -> Some (operation, at, left, right)
      | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
      | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
          None)
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> None

(* The type of the checked 32-bit arithmetic at [at], if it is that. *)
let checked_word (at : Core_type.leaf) =
  match at with
  | Integer integer when signed integer && not (wide integer) -> Some integer
  | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
  | Owner | Writer
  | Function _ ->
      None

let small_integer (constant : Core_ir.constant) =
  match constant with
  | Integer { value; _ } -> Exact.to_small_int value
  | Bool _ | Char _ | Float _ | Constructed _ | Object _ -> None

let added_constant operation =
  let sum integer source constant =
    if addable constant then Some { source; constant; integer } else None
  in
  let addition (arithmetic : Infix.arithmetic) integer (left : Core_ir.operand)
      (right : Core_ir.operand) =
    match (arithmetic, left, right) with
    | Add, Var source, Constant constant | Add, Constant constant, Var source ->
        Option.bind (small_integer constant) (sum integer source)
    | Subtract, Var source, Constant constant ->
        Option.bind (small_integer constant) (fun value -> sum integer source (-value))
    | Add, Var _, Var _
    | Add, Constant _, Constant _
    | Subtract, (Var _ | Constant _), Var _
    | Subtract, Constant _, Constant _
    | (Multiply | Floor_divide | Floor_modulo | Float_divide), (Var _
    | Constant _), (Var _ | Constant _)
      ->
        None
  in
  match infix operation with
  | Some (Arithmetic arithmetic, at, left, right) ->
      Option.bind (checked_word at) (fun integer -> addition arithmetic integer left right)
  | Some ((Equality _ | Ordering _), _, _, _) | None -> None

(* A checked addition of a constant in one step, then the width step of a
   narrow type: the sum of a narrow value and the constant is within the
   word, so the fit alone finds what the type does not hold. *)
let adding_constant operation =
  match added_constant operation with
  | Some { source; constant; integer } ->
      Selected
        {
          nothing with
          steps =
            {
              opcode = Opcode_addoi;
              a = Result_word 0;
              second = Value_and_constant { var = source; constant };
            }
            :: width_step integer;
        }
  | None -> Internal_error.unlocated "selection added a constant in an operation that adds none"

let accesses_element t =
  List.exists
    (fun step -> indexes step.opcode || adds_to_index step.opcode)
    t.steps

let computation ?(form = Slots_ir.Chosen) layout (operation : Ssa_ir.operation) =
  match (form, operation) with
  | Constant_added, _ -> adding_constant operation
  | (Chosen | Exchanged | Element_copied), Compute computation ->
      leaf ~exchanged:(form = Exchanged) ~copied:(form = Element_copied) layout computation
  | (Chosen | Exchanged | Element_copied), (Load_field { subject; constructor; field } | Read_flat { subject; constructor; field }) ->
      let load word = Load { word } in
      Selected { nothing with fields = payload_fields layout subject constructor field load }
  | (Chosen | Exchanged | Element_copied), Write_flat { subject; constructor; field; value } ->
      let scratch = { layout; exchanged = false; loaded = []; words = 0 } in
      let from = from_slot scratch value in
      let store word = Store { from = from word } in
      let fields = payload_fields layout subject constructor field store in
      Selected { nothing with scratch = loaded scratch; fields }
  | (Chosen | Exchanged | Element_copied), Enter_region { region = _; limit } -> entered limit
  | (Chosen | Exchanged | Element_copied), Leave_region _ -> left

let assigned layout operation (slots : Slots_ir.instruction) =
  match slots with
  | Compute { form; _ } -> computation ~form layout operation
  | Call _ -> computation layout operation

type window = { closure : Core_ir.operand option; arguments : Core_ir.operand list }

let leaf_window (computation : Core_ir.computation) =
  match computation with
  | Call { arguments; _ } -> Some { closure = None; arguments }
  | Call_value { callee; applied = _; region = _; arguments } ->
      Some { closure = Some callee; arguments }
  | Call_with_environment { environment; arguments; _ } ->
      Some { closure = Some environment; arguments }
  | Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _
  | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
  | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fn _ | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      None

let call_window (operation : Ssa_ir.operation) =
  match operation with
  | Compute computation -> leaf_window computation
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> None

let tail_call_window (terminator : Ssa_ir.terminator) =
  match terminator with
  | Tail_call { arguments; _ } -> Some { closure = None; arguments }
  | Tail_call_value { callee; arguments } -> Some { closure = Some callee; arguments }
  | Tail_call_with_environment { environment; arguments; _ } ->
      Some { closure = Some environment; arguments }
  | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Fault _ -> None

let window_operands window = Option.to_list window.closure @ window.arguments

(* A load of one word reads its object's reference before it writes its
   result, so the word may replace the reference. *)
let first t =
  let loaded_from field =
    match (field.access, field.cell) with
    | Load _, Constructor _ -> Some field.ref
    | Load _, (Object _ | Closure _) | Store _, (Object _ | Closure _ | Constructor _) -> None
  in
  let added_to step =
    match step.second with
    | Value_and_constant { var; constant = _ } -> Some var
    | Value _ | Scratch _ | Result_word _ | Immediate _ | Bit_window _ | Element_at _ -> None
  in
  match (t.parts, t.fields) with
  | { operand = Var var; _ } :: _, _ -> Some var
  | [], [ field ] -> loaded_from field
  | { operand = Constant _; _ } :: _, _ -> None
  | [], ([] | _ :: _ :: _) -> List.find_map added_to t.steps

let placed t = placed_words t.parts

let written t =
  let ends step =
    match step.a with
    | Result_word word -> word + (Isa.operand_info (Isa.opcode_info step.opcode).a).writes
    | Value _ | Scratch _ | Immediate _ | Value_and_constant _ | Bit_window _ | Element_at _ -> 0
  in
  List.fold_left (fun words step -> max words (ends step)) (placed t) t.steps

let reserved (t : t) =
  match (t.shape, t.message) with
  | Some (Allocated _), _ -> Some (Image.object_header_words + placed t)
  | (Some (Named _) | None), Some { taken; descriptor = _ } when taken > 0 -> Some taken
  | (Some (Named _) | None), (Some _ | None) -> None

let collects t =
  List.exists (fun step -> (Isa.opcode_info step.opcode).collection_point) t.steps

let collects_first t =
  match t.steps with [] -> false | _ :: later -> not (collects { t with steps = later })

let scratch_references layout t =
  let is_reference (word : Layout.word) =
    match word with Reference | Nullable_reference -> true | Scalar -> false
  in
  List.concat_map (fun operand -> Layout.words layout (operand_leaf operand)) t.scratch
  |> List.mapi (fun offset word -> (offset, word))
  |> List.filter_map (fun (offset, word) -> if is_reference word then Some offset else None)

let placed_references layout t =
  let part_references (offset, references) part =
    let leaf_words = Layout.words layout (operand_leaf part.operand) in
    let references =
      List.concat
        (List.mapi
           (fun word (kind : Layout.word) ->
             match kind with
             | (Reference | Nullable_reference) when word < part.words -> [ offset + word ]
             | Reference | Nullable_reference | Scalar -> [])
           leaf_words)
      @ references
    in
    (offset + part.words, references)
  in
  List.sort Int.compare (snd (List.fold_left part_references (0, []) t.parts))

let scratch_words layout t = Layout.count layout (List.map operand_leaf t.scratch)

let keeps_scratch t =
  List.for_all
    (fun step ->
      match step.a with
      | Scratch _ -> (Isa.operand_info (Isa.opcode_info step.opcode).a).writes = 0
      | Value _ | Result_word _ | Immediate _ | Bit_window _ | Value_and_constant _ | Element_at _ -> true)
    t.steps

let step_values t =
  let value = function
    | Value { var; _ } | Value_and_constant { var; _ } -> Some var
    | Scratch _ | Result_word _ | Immediate _ | Bit_window _ | Element_at _ -> None
  in
  let read = function
    | Element_at { indexed; index; addend = _ } -> [ indexed; index ]
    | (Value _ | Scratch _ | Result_word _ | Immediate _ | Value_and_constant _ | Bit_window _) as one ->
        [ one ]
  in
  List.concat_map (fun step -> List.filter_map value (step.a :: read step.second)) t.steps
  @ List.concat_map
      (fun field ->
        field.ref
        :: (match field.access with
           | Load _ -> []
           | Store { from } -> Option.to_list (value from)))
      t.fields

type comparison = { equal : Isa.opcode; below : Isa.opcode; orders_signed : bool }

type switch =
  | Static
  | Branch
  | Compare of comparison
  | Tag of { null : bool }

(* Constants *)

type constant_word = Number of int | Object_reference of int

let rec constant_words layout (constant : Core_ir.constant) =
  match constant with
  | Integer { integer; value } ->
      List.map (fun word -> Number word) (integer_words layout integer value)
  | Float pattern ->
      (* A float is its pattern, an integer of its width. *)
      let integer : Types.integer =
        match Float_pattern.format pattern with F32 -> U32 | F64 -> U64
      in
      let pattern = Exact.of_unsigned_int64 (Float_pattern.bits pattern) in
      List.map (fun word -> Number word) (integer_words layout integer pattern)
  | Bool value -> [ Number (if value then 1 else 0) ]
  | Char character -> [ Number (Source_text.ordinal character) ]
  | Constructed { constructor; payload } ->
      (match Layout.placement layout constructor.datatype constructor.index with
      | In_slots -> ()
      | Object_built | Image_singleton ->
          Internal_error.unlocated
            "selection met a constant of a constructor whose values are objects, which \
             lowering makes a constant object");
      let tag =
        if tag_words layout constructor = 1 then [ Number constructor.index ] else []
      in
      let used = tag @ List.concat_map (constant_words layout) payload in
      let unused = Layout.count layout [ Datatype constructor.datatype ] - List.length used in
      if unused < 0 then
        Internal_error.unlocated "selection met a constant wider than its datatype";
      used @ List.init unused (fun _ -> Number 0)
  | Object { object_id; _ } -> [ Object_reference object_id ]

let number_word = function
  | Number word -> word
  | Object_reference _ ->
      Internal_error.unlocated "selection compared with a constant object's reference"

(* A word read as a signed number. *)
let signed_word word = if word >= 0x8000_0000 then word - 0x1_0000_0000 else word

(* Whether a compare-and-branch instruction holds the constant: its
   immediate is 0 to 255, never a sign-extended number. *)
let held number = number >= 0 && number <= 255

(* Whether the values of a type are one word each and in the same order
   when their words are read signed: every one-word integer but a u32,
   whose upper half reads negative, and a character. *)
let orders_signed (leaf : Core_type.leaf) =
  match leaf with
  | Integer integer -> (not (wide integer)) && (signed integer || narrow integer)
  | Char -> true
  | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
  | Function _ -> false

(* A constructor's number, a character's ordinal and an unsigned
   integer's words compare unsigned; a signed integer's, signed.  A
   number of either of the first two is never as large as a word's sign
   bit, so it orders alike read signed. *)
let number_comparison = { equal = Opcode_eq; below = Opcode_ltu; orders_signed = true }

(* A datatype is compared by its representation: an enumeration's word
   and a flat datatype's tag, its first word, as a word.  One with a null
   constructor branches on its slot, null taking that constructor's case,
   which decides when one other constructor is left: always for a nullable
   reference, whose payload is the reference itself.  A boxed datatype of
   one constructor needs no test, and one with more constructors than null
   and one other reads its object's tag.  A case's payload is no concern
   of the decision: its edge obtains it ([payload_source]). *)
let datatype_switch layout datatype =
  match Layout.representation layout datatype with
  | Enumeration | Flat { tagged = true; _ } -> Compare number_comparison
  | Flat { tagged = false; _ } | Boxed { constructor_count = 1; _ } -> Static
  | Nullable _ | Boxed { null = Some _; constructor_count = 2 } -> Branch
  | Boxed { null; _ } -> Tag { null = Option.is_some null }

(* A constant subject's case is known: a constant object's is its
   constructor's, and its payload is the object's. *)
let switch layout (subject : Core_ir.operand) =
  match subject with
  | Constant _ -> Static
  | Var var -> (
      match Core_name.var_type var with
      | Bool -> Branch
      | Datatype datatype -> datatype_switch layout datatype
      | Integer integer ->
          let equal : Isa.opcode = if wide integer then Opcode_eq64 else Opcode_eq in
          Compare
            {
              equal;
              below = comparison_opcode (Integer integer);
              orders_signed = orders_signed (Integer integer);
            }
      | Char -> Compare number_comparison
      | Float _ -> Internal_error.unlocated "selection met a switch on a float, which typing refuses"
      | Ref _ | Array _ | Vector _ | Owner | Writer | Function _ ->
          Internal_error.unlocated "selection met a switch on an object, which typing refuses")

let case_key layout (case : Ssa_ir.case) =
  match case with
  | Value_case { value; _ } -> List.map number_word (constant_words layout value)
  | Constructor_case { constructor; _ } -> [ constructor.index ]

type relation = Equal | Above

type key_test =
  | Apart of Isa.opcode
  | Fused of Isa.opcode
  | Held of { opcode : Isa.opcode; number : int }

let key_words comparison = (Isa.operand_info (Isa.opcode_info comparison.equal).a).reads

let key_test (branches : Slots_ir.branches) comparison relation key =
  match (branches, relation, key) with
  | Compare_and_branch, Equal, [ word ] when key_words comparison = 1 ->
      if held word then Held { opcode = Opcode_jeqi; number = word } else Fused Opcode_jeq
  | Compare_and_branch, Above, [ word ] when comparison.orders_signed ->
      let next = signed_word word + 1 in
      if held next then Held { opcode = Opcode_jlti; number = next } else Fused Opcode_jlt
  | (Compare_and_branch | Compare_then_branch), Equal, _ -> Apart comparison.equal
  | (Compare_and_branch | Compare_then_branch), Above, _ -> Apart comparison.below

let longest_run = 3

(* An ordering test is of a key below another of the switch's, so where
   every key is held so is that key plus one. *)
let comparison_words branches layout comparison cases =
  let equality_held case =
    match key_test branches comparison Equal (case_key layout case) with
    | Held _ -> true
    | Apart _ | Fused _ -> false
  in
  let orders_held =
    comparison.orders_signed || List.compare_length_with cases longest_run <= 0
  in
  if branches = Slots_ir.Compare_and_branch && orders_held && List.for_all equality_held cases
  then 0
  else key_words comparison

let switch_words branches layout switch cases =
  match switch with
  | Compare comparison -> comparison_words branches layout comparison cases
  | Tag _ -> 1 + comparison_words branches layout number_comparison cases
  | Static | Branch -> 0

type branch = {
  opcode : Isa.opcode;
  a : second;
  second : second;
  scratch : Core_ir.operand list;
  taken_when_holds : bool;
}

let fuses layout (operation : Infix.operation) (at : Core_type.leaf) =
  match operation with
  | Arithmetic _ -> false
  | Ordering _ -> orders_signed at
  | Equality _ -> (
      match at with
      | Float _ -> false
      | Integer _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
      | Function _ ->
          Layout.count layout [ at ] = 1)

(* The word of a scalar constant, read signed, if it is one word. *)
let signed_constant layout (operand : Core_ir.operand) =
  match operand with
  | Var _ -> None
  | Constant constant -> (
      match constant_words layout constant with
      | [ Number word ] -> Some (signed_word word)
      | [ Object_reference _ ] | [] | _ :: _ :: _ -> None)

(* An ordering is one word below another, or not below it: that word below
   a constant, a constant below it, which is it not below the constant's
   successor, or a slot below a slot. *)
let branch layout ({ operation; at; left; right; place } : Ssa_ir.comparison) =
  if not (fuses layout operation at) then
    Internal_error.at (Place.span place) "selection met a branch on a comparison no instruction branches on";
  let scratch : scratch = { layout; exchanged = false; loaded = []; words = 0 } in
  let to_slot opcode a b ~taken_when_holds =
    let a = from_slot scratch a 0 in
    let second = from_slot scratch b 0 in
    { opcode; a; second; scratch = loaded scratch; taken_when_holds }
  in
  let to_number opcode a number ~taken_when_holds =
    let a = from_slot scratch a 0 in
    { opcode; a; second = Immediate number; scratch = loaded scratch; taken_when_holds }
  in
  let below low high ~taken_when_holds =
    match (signed_constant layout low, signed_constant layout high) with
    | _, Some number when held number -> to_number Opcode_jlti low number ~taken_when_holds
    | Some number, _ when held (number + 1) ->
        to_number Opcode_jlti high (number + 1) ~taken_when_holds:(not taken_when_holds)
    | _ -> to_slot Opcode_jlt low high ~taken_when_holds
  in
  match operation with
  | Equality equality -> (
      let taken_when_holds = match equality with Equal_to -> true | Not_equal_to -> false in
      match (signed_constant layout left, signed_constant layout right) with
      | _, Some number when held number -> to_number Opcode_jeqi left number ~taken_when_holds
      | Some number, _ when held number -> to_number Opcode_jeqi right number ~taken_when_holds
      | _ -> to_slot Opcode_jeq left right ~taken_when_holds)
  | Ordering Less_than -> below left right ~taken_when_holds:true
  | Ordering Greater_or_equal -> below left right ~taken_when_holds:false
  | Ordering Greater_than -> below right left ~taken_when_holds:true
  | Ordering Less_or_equal -> below right left ~taken_when_holds:false
  | Arithmetic _ -> Internal_error.at (Place.span place) "selection met a branch on arithmetic"

(* Whether a value case of [value] names the scalar constant [subject].
   The checked program puts every case of a switch at its subject's type,
   and typing refuses a switch on a float. *)
let names_scalar (value : Core_ir.constant) (subject : Core_ir.constant) =
  match (value, subject) with
  | Integer a, Integer b -> Exact.compare a.value b.value = 0
  | Bool a, Bool b -> Bool.equal a b
  | Char a, Char b -> Source_text.compare_character a b = 0
  | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ ->
      Internal_error.unlocated
        "selection met a known switch on a float or of a case of another kind"

let known_case ~constructor_of (subject : Core_ir.operand) (cases : Ssa_ir.case list) =
  let constructor_case (subject : Core_ir.constructor) =
    List.find_opt
      (fun (case : Ssa_ir.case) ->
        match case with
        | Constructor_case { constructor; _ } -> constructor.index = subject.index
        | Value_case _ -> false)
      cases
  in
  let value_case subject =
    List.find_opt
      (fun (case : Ssa_ir.case) ->
        match case with
        | Value_case { value; _ } -> names_scalar value subject
        | Constructor_case _ -> false)
      cases
  in
  match subject with
  | Var _ -> List.nth_opt cases 0
  | Constant (Constructed { constructor; _ }) -> constructor_case constructor
  | Constant (Object { object_id; object_type = Datatype _ }) ->
      constructor_case (constructor_of object_id)
  | Constant
      (Object
         {
           object_type =
             Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner
             | Writer | Function _;
           _;
         }) ->
      Internal_error.unlocated "selection met a switch on a constant object of no datatype"
  | Constant ((Integer _ | Float _ | Bool _ | Char _) as subject) -> value_case subject

module Object_map = Map.Make (Int)

(* The table is built once, when [objects] is given, so that each switch
   looks its object up in it. *)
let object_constructor (objects : Core_ir.constant_object list) =
  let constructors =
    List.fold_left
      (fun constructors (o : Core_ir.constant_object) ->
        match o.contents with
        | Construction { constructor; _ } | Singleton constructor ->
            Object_map.add o.object_id constructor constructors
        | Elements _ | Closure _ | Byte_string _ -> constructors)
      Object_map.empty objects
  in
  fun object_id ->
    match Object_map.find_opt object_id constructors with
    | Some constructor -> constructor
    | None ->
        Internal_error.unlocated "selection met a switch on a constant object of no constructor"

type way = Case of Ssa_ir.case | Default of Ssa_ir.label

let case_or_default case default =
  match (case, default) with
  | Some case, _ -> Some (Case case)
  | None, Some target -> Some (Default target)
  | None, None -> None

let known_way ~constructor_of subject cases default =
  case_or_default (known_case ~constructor_of subject cases) default

let case_target (case : Ssa_ir.case) =
  match case with
  | Value_case { target; _ } | Constructor_case { target; _ } -> target

let way_target way =
  match way with
  | Case case -> case_target case
  | Default target -> target

type flow = { targets : Ssa_ir.label list; reads : Core_ir.operand list }

(* Whether going along [way] reads the switch's subject: a constructor
   case does where its target takes a payload leaf of at least one word,
   which emission moves or loads from the subject; a value case and a
   default read nothing of it. *)
let way_reads layout ~parameters way =
  match way with
  | Case (Constructor_case { target; _ }) ->
      List.exists
        (fun parameter -> Layout.count layout [ Core_name.var_type parameter ] > 0)
        (parameters target)
  | Case (Value_case _) | Default _ -> false

let flow layout ~constructor_of ~parameters (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; arguments } | Exit { target; arguments } ->
      { targets = [ target ]; reads = arguments }
  | Switch { subject; cases; default } -> (
      match switch layout subject with
      | Static -> (
          match known_way ~constructor_of subject cases default with
          | Some way ->
              {
                targets = [ way_target way ];
                reads = (if way_reads layout ~parameters way then [ subject ] else []);
              }
          | None -> { targets = []; reads = [] })
      | Branch | Compare _ | Tag _ ->
          { targets = List.map case_target cases @ Option.to_list default; reads = [ subject ] })
  | Compare_branch { comparison = { left; right; _ }; holds; fails } ->
      { targets = [ holds; fails ]; reads = [ left; right ] }
  | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ ->
      { targets = []; reads = window_operands (Option.get (tail_call_window terminator)) }
  | Return operands -> { targets = []; reads = operands }
  | Fault _ -> { targets = []; reads = [] }
