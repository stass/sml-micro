(* Known_ranges: the work on integers that their ranges show to change
   nothing, left out (see the interface).

   Per function, four steps.  [walk] goes over the blocks in reverse
   postorder, each after its immediate dominator, whose ranges it starts
   from: it rewrites what one instruction's ranges decide and notes in
   [facts] what the later steps need, which only read it.  [renamed] puts
   known values in place of their names, and [live] drops what nothing
   reads any more.  Narrowing then makes the [i64] values that an [int]
   serves for [int]s, and the two run again on what it leaves.  Entry
   point: [program]. *)

open Number_work

type addresses = Constants_in_steps | Constants_apart
type switch = Use_ranges | Ranges_without_counters | Ignore_ranges

type comparison = {
  test : Infix.operation;
  at : Types.integer;
  left : Core_ir.operand;
  right : Core_ir.operand;
}

(* A calculation whose exact result its type holds. *)
type exact = {
  operation : operation;
  at : Types.integer;
  left : Core_ir.operand;
  right : Core_ir.operand;
}

(* What the walk has found of a function's values, each by the value it
   defines.  [same], [comparisons] and [exact] serve the walk itself:

   - [same]: the value that this one is another type's name of, itself no
     such name;
   - [comparisons]: those that can give either answer;
   - [exact]: the calculations that cannot overflow;
   - [bounded]: the parameters that never pass a bound, each with the bounds
     and the sides it comes from.

   The others serve the steps after it:

   - [constants]: the results that are always one constant, each of an
     instruction that is [harmless];
   - [copies]: the results that are always another operand, each with it, and
     of an instruction that is [harmless];
   - [widened], [narrow]: Narrowing.able's;
   - [harmless]: what an instruction gives that cannot fault and has no
     effect but its result. *)
type facts = {
  addresses : addresses;
  read_once : Core_name.var -> bool;
  counters : Counters.t option;
  mutable bounded : (Core_ir.operand * Counters.side) list Var_map.t;
  mutable same : Core_ir.operand Var_map.t;
  mutable comparisons : comparison Var_map.t;
  mutable constants : Core_ir.constant Var_map.t;
  mutable copies : Core_ir.operand Var_map.t;
  mutable exact : exact Var_map.t;
  mutable widened : Var_set.t;
  mutable narrow : Var_set.t;
  mutable harmless : Var_set.t;
}

(* Ranges *)

let of_type integer = Interval.of_form (Types.integer_form integer)
let int_range = of_type I32

(* The value [operand] names, by the name its range is kept under. *)
let origin facts (operand : Core_ir.operand) =
  match operand with
  | Constant _ -> operand
  | Var var -> Option.value (Var_map.find_opt var facts.same) ~default:operand

(* The range of [operand], a number of the type [integer], where [ranges]
   holds. *)
let range facts ranges integer operand =
  match origin facts operand with
  | Constant (Integer { value; integer = _ }) -> Interval.point value
  | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) -> of_type integer
  | Var var -> (
      match Var_map.find_opt var ranges with
      | Some range -> range
      | None ->
          of_type (Option.value (integer_of (Core_name.var_type var)) ~default:integer))

(* [ranges] with [range] as that of [operand]'s value. *)
let with_range facts ranges operand range =
  match origin facts operand with
  | Constant _ -> ranges
  | Var var -> Var_map.add var range ranges

(* One instruction *)

let bits integer = (Types.integer_form integer).bits

(* The exponent of a power of two above 1. *)
let exponent value =
  let bits = Exact.bit_length value in
  let power = Exact.shift_left (Exact.of_int 1) (Int.max 0 (bits - 1)) in
  if bits > 1 && Exact.equal value power then Some (bits - 1)
  else None

let never_overflows integer range = Interval.within range (of_type integer)

(* The one number that [operand] is, once it is computed: what gives it can
   still fault. *)
let known_number facts ranges at operand =
  let { Interval.least; greatest } = range facts ranges at operand in
  if Exact.equal least greatest then Some least else None

(* The exact calculation that gives [operand], where nothing else reads it. *)
let read_here facts (operand : Core_ir.operand) =
  match operand with
  | Var var when facts.read_once var -> Var_map.find_opt var facts.exact
  | Var _ | Constant _ -> None

(* What [operand] is a multiple of, and the factor. *)
let multiple facts ranges operand =
  match read_here facts operand with
  | Some { operation; at; left; right } -> (
      let right_at = if counts operation then Types.U32 else at in
      match (operation, known_number facts ranges right_at right) with
      | Checked Multiply, Some factor -> Some (left, factor)
      | Bitwise Shift_left, Some count ->
          Option.map
            (fun count -> (left, Exact.shift_left (Exact.of_int 1) count))
            (Exact.to_small_int count)
      | ( ( Checked (Add | Subtract | Multiply | Floor_divide | Floor_modulo | Float_divide)
          | Bitwise
              ( Quotient | Remainder | And | Or | Xor | Shift_left | Shift_right_logical
              | Shift_right_arithmetic | Low_product ) ),
          (Some _ | None) ) ->
          None)
  | None -> None

(* [number] over [divisor], where that is a whole number. *)
let whole_quotient number divisor =
  Option.bind (Exact.floor_divide number divisor) (fun quotient ->
      if Exact.equal (Exact.multiply quotient divisor) number then Some quotient else None)

type cheapest =
  | Operand of Core_ir.operand
  | Operation of operation * Core_ir.operand * Core_ir.operand

let one = Exact.of_int 1

let shift kind left count =
  Operation (Bitwise kind, left, integer_constant U32 (Exact.of_int count))

(* The steps below give the operation of [left] and the constant [number] in
   a cheaper form that ranges show to give the same, a fault where it
   faults. *)

(* A product as a shift, where no overflow is a fault or none can be, or as
   a sum. *)
let product facts ranges at left number =
  let whole =
    Interval.arithmetic Multiply (range facts ranges at left)
      (Interval.point number)
  in
  let shifts =
    (not (faults (Checked Multiply) at))
    || Option.fold ~none:false ~some:(never_overflows at) whole
  in
  match exponent number with
  | Some count when shifts -> Some (shift Shift_left left count)
  | Some 1 -> Some (Operation (Checked Add, left, left))
  | Some _ | None -> if Exact.equal number one then Some (Operand left) else None

(* A quotient rounded down: that of a product by one product or one
   quotient, else a shift, which rounds down too. *)
let rec quotient facts ranges at left number =
  let scaled =
    Option.bind (multiple facts ranges left) (fun (base, factor) ->
        match (whole_quotient factor number, whole_quotient number factor) with
        | Some factor, _ when Integer_arithmetic.fits at factor ->
            let cheaper = product facts ranges at base factor in
            Some (Checked Multiply, cheaper, base, factor)
        | None, Some number when Integer_arithmetic.fits at number ->
            let cheaper = quotient facts ranges at base number in
            Some (Checked Floor_divide, cheaper, base, number)
        | (Some _ | None), (Some _ | None) -> None)
  in
  match (scaled, exponent number) with
  | Some (operation, cheaper, base, number), _ ->
      Some
        (Option.value cheaper
           ~default:(Operation (operation, base, integer_constant at number)))
  | None, Some count ->
      let kind : Core_ir.integer_operation =
        if (Types.integer_form at).signed then Shift_right_arithmetic else Shift_right_logical
      in
      Some (shift kind left count)
  | None, None -> if Exact.equal number one then Some (Operand left) else None

(* What a quotient rounded down leaves, never negative: the low bits. *)
let remainder at left number =
  Option.map
    (fun _ -> Operation (Bitwise And, left, integer_constant at (Exact.subtract number one)))
    (exponent number)

(* One sum for two. *)
let sum facts at left number =
  match read_here facts left with
  | Some { operation; at = summed_at; left = base; right }
    when operation = Checked Add && summed_at = at ->
      Option.bind (constant right) (fun added ->
          let number = Exact.add added number in
          if Integer_arithmetic.fits at number then
            Some (Operation (operation, base, integer_constant at number))
          else None)
  | Some _ | None -> None

(* The operation of [left] and [right], or a cheaper one that gives the
   same. *)
let cheaper facts ranges operation at left right =
  let by_constant step = Option.bind (known_number facts ranges at right) step in
  (* The quotient toward zero is the one down where nothing is negative. *)
  let rounds_down =
    List.for_all
      (fun operand -> Interval.never_negative (range facts ranges at operand))
      [ left; right ]
  in
  let found =
    match operation with
    | Checked Multiply -> (
        match by_constant (product facts ranges at left) with
        | Some _ as found -> found
        | None -> Option.bind (known_number facts ranges at left) (product facts ranges at right))
    | Checked Floor_divide -> by_constant (quotient facts ranges at left)
    | Checked Floor_modulo -> by_constant (remainder at left)
    | Bitwise Quotient when rounds_down -> by_constant (quotient facts ranges at left)
    | Bitwise Remainder when rounds_down -> by_constant (remainder at left)
    | Checked Add ->
        let zero operand =
          Option.fold ~none:false ~some:(Exact.equal (Exact.of_int 0))
            (known_number facts ranges at operand)
        in
        if zero right then Some (Operand left)
        else if zero left then Some (Operand right)
        else by_constant (sum facts at left)
    | Checked (Subtract | Float_divide)
    | Bitwise
        ( Quotient | Remainder | And | Or | Xor | Shift_left | Shift_right_logical
        | Shift_right_arithmetic | Low_product ) ->
        None
  in
  Option.value found ~default:(Operation (operation, left, right))

let is_square facts left right =
  match (origin facts left, origin facts right) with
  | Var left, Var right -> Core_name.compare_var left right = 0
  | (Constant _ | Var _), (Constant _ | Var _) -> false

(* [ranges] after [result] is computed.  A checked result outside its type
   is a fault, a modular one any value of the type. *)
let calculated facts ranges result operation at left right =
  let whole = of_type at in
  let left_range = range facts ranges at left
  and right_range = range facts ranges (if counts operation then U32 else at) right in
  let exact =
    match operation with
    | Checked arithmetic ->
        let exact = Interval.arithmetic arithmetic left_range right_range in
        if arithmetic = Multiply && is_square facts left right then
          Option.map Interval.not_negative exact
        else exact
    | Bitwise operation ->
        Interval.bitwise operation (Types.integer_form at) left_range right_range
  in
  let sure = Option.fold ~none:false ~some:(never_overflows at) exact in
  let given =
    match exact with
    | Some exact when sure -> exact
    | Some exact when faults operation at ->
        Option.value (Interval.meet exact whole) ~default:whole
    | Some _ | None -> whole
  in
  let harmless =
    if divides operation then sure && not (Interval.holds_zero right_range)
    else sure || not (faults operation at)
  in
  (* A shift's count is a [u32] at both types, and an [int]'s is below
     32. *)
  let right_limit =
    if counts operation then Interval.of_bits 5 else int_range
  in
  let same_at_int =
    at = I64 && sure
    && Interval.within left_range int_range
    && Interval.within right_range right_limit
    && Interval.within given int_range
  in
  if harmless then begin
    facts.harmless <- Var_set.add result facts.harmless;
    if Exact.equal given.least given.greatest then
      let only = Core_ir.Integer { integer = at; value = given.least } in
      facts.constants <- Var_map.add result only facts.constants
  end;
  if same_at_int then facts.narrow <- Var_set.add result facts.narrow;
  if sure then
    facts.exact <- Var_map.add result { operation; at; left; right } facts.exact;
  with_range facts ranges (Var result) given

(* [operation] of [left] and [right], a test for equality as one of their
   order where one of them counts to the other and never passes it. *)
let ordered facts (operation : Infix.operation) left right : Infix.operation =
  let known operand =
    Option.fold ~none:operand ~some:(fun counters -> Counters.known counters operand) facts.counters
  in
  let side (counter : Core_ir.operand) bound =
    match counter with
    | Constant _ -> None
    | Var var ->
        Option.bind (Var_map.find_opt var facts.bounded) (fun bounds ->
            Option.map snd
              (List.find_opt (fun (of_test, _) -> Counters.same_operand of_test (known bound)) bounds))
  in
  let left_side =
    match (side left right, side right left) with
    | (Some _ as found), _ -> found
    | None, Some Counters.Up_to -> Some Counters.Down_to
    | None, Some Down_to -> Some Up_to
    | None, None -> None
  in
  match operation with
  | Ordering _ | Arithmetic _ -> operation
  | Equality equality -> (
      let equal = equality = Equal_to in
      match left_side with
      | Some Up_to -> Ordering (if equal then Greater_or_equal else Less_than)
      | Some Down_to -> Ordering (if equal then Less_or_equal else Greater_than)
      | None -> operation)

let compared facts ranges var (operation : Infix.operation) integer left right =
  let left_range = range facts ranges integer left
  and right_range = range facts ranges integer right in
  facts.harmless <- Var_set.add var facts.harmless;
  match Interval.decided operation left_range right_range with
  | Some holds -> facts.constants <- Var_map.add var (Core_ir.Bool holds) facts.constants
  | None ->
      let comparison = { test = operation; at = integer; left; right } in
      facts.comparisons <- Var_map.add var comparison facts.comparisons;
      if
        integer = Types.I64
        && Interval.within left_range int_range
        && Interval.within right_range int_range
      then facts.narrow <- Var_set.add var facts.narrow

(* [ranges] after a conversion of [operand] between two types of numbers,
   and the misfit it has from now on. *)
let converted facts ranges var ~source ~target (misfit : Core_ir.misfit) operand =
  let given = range facts ranges source operand and whole = of_type target in
  let fits = Interval.within given whole in
  if source = I64 && target <> U64 && Interval.within given int_range then
    facts.narrow <- Var_set.add var facts.narrow;
  if fits || misfit <> Fault_overflow then facts.harmless <- Var_set.add var facts.harmless;
  if fits then (
    facts.same <- Var_map.add var (origin facts operand) facts.same;
    if target = I64 && source <> U64 && Interval.within given int_range then
      facts.widened <- Var_set.add var facts.widened;
    let holds_every = Interval.within (of_type source) whole in
    (ranges, if holds_every then misfit else Core_ir.Always_fits))
  else
    let result =
      if misfit = Fault_overflow then Option.value (Interval.meet given whole) ~default:whole
      else whole
    in
    (with_range facts ranges (Var var) result, misfit)

(* What a conversion from the type [from] reads, at its type: the value that
   [operand] was widened from, where it is one of a narrower integer type, and
   else [operand] itself.  The two are one number, so a conversion gives the
   same of either, and the widened form may then have no reader. *)
let before_widening facts (from, source) (operand : Core_ir.operand) =
  match origin facts operand with
  | Constant _ -> ((from, source), operand)
  | Var var as narrower -> (
      match Core_name.var_type var with
      | Integer integer as leaf when bits integer < bits source -> ((leaf, integer), narrower)
      | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
      | Writer | Function _ ->
          ((from, source), operand))

(* The calculation at [int] that gives what an [i64] one does once it is
   converted to [int], a fault where the number is none: one of [int]s that
   cannot overflow at [i64], a shift as the product it is. *)
let at_int facts ranges operand =
  let as_int operand : Core_ir.operand option =
    let origin = origin facts operand in
    match (known_number facts ranges I64 operand, origin) with
    | Some value, _ when Integer_arithmetic.fits I32 value ->
        Some (integer_constant I32 value)
    | None, Var var when Core_type.equal (Core_name.var_type var) (Integer I32)
      ->
        Some origin
    | (Some _ | None), (Constant _ | Var _) -> None
  in
  let both operation left right =
    match (as_int left, as_int right) with
    | Some left, Some right -> Some (operation, left, right)
    | (Some _ | None), (Some _ | None) -> None
  in
  match (read_here facts operand, multiple facts ranges operand) with
  | Some _, Some (base, factor) ->
      both (Checked Multiply) base (integer_constant I64 factor)
  | Some { at; operation; left; right }, None
    when faults operation at && not (divides operation) ->
      both operation left right
  | (Some _ | None), (Some _ | None) -> None

(* The number whose high word a conversion of [operand] takes: the low word of
   that number shifted right by 32, unless it is one known number. *)
let high_word facts ranges (source, target) operand =
  match read_here facts operand with
  | Some { operation; left; right; at = _ }
    when bits source = 64 && bits target = 32
         && Option.is_none (known_number facts ranges source operand)
         && List.mem operation
              [ Bitwise Shift_right_arithmetic; Bitwise Shift_right_logical ]
         && Option.equal Exact.equal
              (known_number facts ranges U32 right)
              (Some (Exact.of_int 32)) ->
      Some left
  | Some _ | None -> None

(* [index] and the constant [addend] as one that a signed byte holds and what
   it is added to, where the sum they are cannot overflow.  Another reader
   keeps the sum, which then costs what it did. *)
let displaced facts ranges index addend =
  let split base at (number : Exact.t) =
    match Exact.to_small_int number with
    | Some number when at = Types.I32 && Core_check.signed_byte (addend + number) ->
        Some (base, addend + number)
    | Some _ | None -> None
  in
  let calculated =
    match origin facts index with
    | Var var -> Var_map.find_opt var facts.exact
    | Constant _ -> None
  in
  let found =
    match calculated with
    | None -> None
    | Some { operation; at; left; right } -> (
        match operation with
        | Checked Add -> (
            match (known_number facts ranges at left, known_number facts ranges at right) with
            | _, Some number -> split left at number
            | Some number, None -> split right at number
            | None, None -> None)
        | Checked Subtract ->
            Option.bind (known_number facts ranges at right) (fun number ->
                split left at (Exact.subtract (Exact.of_int 0) number))
        | Checked (Multiply | Floor_divide | Floor_modulo | Float_divide) | Bitwise _ -> None)
  in
  Option.value found ~default:(index, addend)

(* Whether the elements of [indexed] are integers of two bytes, whose loads
   and stores add a constant to the index. *)
let of_halves (indexed : Core_ir.operand) =
  match Select.operand_leaf indexed with
  | Array [ Integer integer ] | Vector [ Integer integer ] -> bits integer = 16
  | Array _ | Vector _ | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Owner | Writer
  | Function _ ->
      false

(* A computation that reads or writes memory, with the constant in its index
   in its step and a byte of a byte string by the byte's index. *)
let addressed facts ranges (computation : Core_ir.computation) : Core_ir.computation =
  match computation with
  | Read_element { indexed; index; addend } when of_halves indexed ->
      let index, addend = displaced facts ranges index addend in
      Read_element { indexed; index; addend }
  | Write_element { array; index; addend; value } when of_halves array ->
      let index, addend = displaced facts ranges index addend in
      Write_element { array; index; addend; value }
  | Load_window { owner; offset; counted; width; displacement } -> (
      let position = origin facts offset in
      (* The product may be one of a wider or a narrower type, converted. *)
      let product_of_ints =
        Option.fold ~none:false
          ~some:(fun ({ at; _ } : exact) -> at = Types.I32)
          (read_here facts position)
      in
      match multiple facts ranges position with
      | Some (byte, factor)
        when product_of_ints && counted = In_bits && width = 8 && displacement = 0
             && Exact.equal factor (Exact.of_int 8) ->
          let offset, displacement = displaced facts ranges byte 0 in
          Load_window { owner; offset; counted = In_bytes; width = 8; displacement }
      | Some _ | None -> computation)
  | Read_element _ | Write_element _ | Operation _ | Integer_operation _ | Convert _
  | Reverse_bytes _ | Length _ | Check_field _ | Fault _ | Call _ | Call_with_environment _ | Fn _
  | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _
  | Region_block _ | Scoped_call _ ->
      computation

(* [ranges] after [instruction], and the instruction from now on: none
   where it is a check that always passes. *)
let instruction facts ranges (instruction : Ssa_ir.instruction) =
  let instruction =
    match (facts.addresses, instruction.operation) with
    | Constants_in_steps, Compute computation ->
        { instruction with operation = Compute (addressed facts ranges computation) }
    | Constants_in_steps, (Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _)
    | Constants_apart, _ ->
        instruction
  in
  let compute computation : Ssa_ir.instruction option =
    Some { instruction with operation = Compute computation }
  in
  let copied ranges result value =
    facts.copies <- Var_map.add result value facts.copies;
    facts.harmless <- Var_set.add result facts.harmless;
    (ranges, Some instruction)
  in
  let calculate result operation at left right =
    match cheaper facts ranges operation at left right with
    | Operand value ->
        facts.same <- Var_map.add result (origin facts value) facts.same;
        copied ranges result value
    | Operation (operation, left, right) ->
        let ranges = calculated facts ranges result operation at left right in
        (* A test for overflow that would always pass costs the most in a
           product. *)
        let untested =
          if
            operation = Checked Multiply && faults operation at
            && bits at >= 32
            && Var_map.mem result facts.exact
          then Bitwise Low_product
          else operation
        in
        (ranges, compute (calculation untested at left right))
  in
  (* The conversion as a constant where it cannot fault and gives one
     number that one place reads, or as the value it goes back to. *)
  let convert result (from, source) (into, target) misfit operand =
    let ranges, misfit =
      converted facts ranges result ~source ~target misfit operand
    in
    let number =
      if
        Var_set.mem result facts.harmless
        && facts.read_once result
        && Core_type.equal into (Integer target)
      then known_number facts ranges target (Var result)
      else None
    in
    match number with
    | Some number -> copied ranges result (integer_constant target number)
    | None ->
        if Core_type.equal from into then copied ranges result operand
        else (ranges, compute (Convert { from; into; misfit; operand }))
  in
  let conversion result from into misfit operand =
    let ((_, source) as from), value = before_widening facts from operand
    and _, target = into in
    let given = range facts ranges source value in
    let fits = Interval.within given (of_type target) in
    let as_int =
      if target = I32 && misfit = Core_ir.Fault_overflow && not fits then
        at_int facts ranges value
      else None
    and wide =
      if misfit = Core_ir.Fault_overflow && not fits then None
      else high_word facts ranges (source, target) value
    in
    match (as_int, wide) with
    | Some (operation, left, right), _ ->
        calculate result operation I32 left right
    | None, Some wide ->
        let given = if fits then given else of_type target in
        facts.harmless <- Var_set.add result facts.harmless;
        ( with_range facts ranges (Var result) given,
          compute
            (Convert
               {
                 from = fst from;
                 into = fst into;
                 misfit = Keep_high_word;
                 operand = wide;
               }) )
    | None, None -> convert result from into misfit value
  in
  match work instruction with
  | Calculation { result; operation; at; left; right } ->
      calculate result operation at left right
  | Comparison { result; operation; at; left; right } ->
      let test = ordered facts operation left right in
      compared facts ranges result test at left right;
      ( ranges,
        if test = operation then Some instruction
        else compute (Operation { operation = test; at = Integer at; left; right }) )
  | Conversion { result; from; into; misfit; operand } ->
      conversion result from into misfit operand
  | Bits { result; count } ->
      (with_range facts ranges (Var result) (Interval.of_bits count), Some instruction)
  | Field_check { at; field; operand } ->
      let passes =
        Interval.within (range facts ranges at operand) (Interval.of_form field)
      in
      (ranges, if passes then None else Some instruction)
  | Other -> (ranges, Some instruction)

(* Blocks *)

(* An edge into a block: the block it leaves and, for a jump or an exit,
   what it passes. *)
type edge = { from : Ssa_ir.label; passed : Core_ir.operand list option }

let edges (blocks : Ssa_ir.block array) =
  let into = Array.make (Array.length blocks) [] in
  Array.iteri
    (fun from (block : Ssa_ir.block) ->
      let passed =
        match block.terminator with
        | Jump { arguments; target = _ } | Exit { arguments; target = _ } -> Some arguments
        | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
        | Tail_call_value _ | Fault _ ->
            None
      in
      List.iter
        (fun target -> into.(target) <- { from; passed } :: into.(target))
        (Switch_folding.successors block.terminator))
    blocks;
  into

(* [ranges] at the end of a block that ends in [terminator], as they are on
   the one edge to [target]. *)
let on_edge facts ranges (terminator : Ssa_ir.terminator) target =
  match terminator with
  | Switch { subject = Var subject; cases; default } -> (
      match Var_map.find_opt subject facts.comparisons with
      | Some { test; at; left; right } -> (
          let holds = Branch_fusion.target_of true cases default = Some target in
          let range operand = range facts ranges at operand in
          match Interval.refined test holds (range left) (range right) with
          | Some (left_range, right_range) ->
              with_range facts (with_range facts ranges left left_range) right right_range
          | None -> ranges)
      | None ->
          let value (case : Ssa_ir.case) =
            match case with
            | Value_case { value; target = named } when named = target -> constant (Constant value)
            | Value_case _ | Constructor_case _ -> None
          in
          Option.fold ~none:ranges
            ~some:(fun value -> with_range facts ranges (Var subject) (Interval.point value))
            (List.find_map value cases))
  | Switch { subject = Constant _; _ }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      ranges

(* What [edge], whose block's ranges are [at_end], passes for the parameter
   numbered [index]: with the ranges where they are known, else what it does
   to the parameter. *)
let passed_for facts at_end parameter index { from; passed } =
  match (Option.map (fun passed -> List.nth passed index) passed, at_end.(from), facts.counters) with
  | None, _, _ -> Error Counters.Unknown
  | Some operand, Some ranges, _ -> Ok (ranges, operand)
  | Some operand, None, Some counters -> Error (Counters.passed counters parameter operand)
  | Some _, None, None -> Error Unknown

(* The range of a parameter of the block [label], a number of the type
   [integer], from what [edges] pass, and the bounds it never passes noted.  A bound is
   compared where the edge leaves; in [ranges], above the block, it has the
   same range. *)
let parameter_range facts at_end ranges integer label parameter index edges =
  let passed = List.map (passed_for facts at_end parameter index) edges in
  let given ranges operand = range facts ranges integer operand in
  let walked, back =
    List.partition_map
      (function Ok (ranges, operand) -> Left (given ranges operand) | Error back -> Right back)
      passed
  in
  let whole = of_type integer in
  match walked with
  | [] -> whole
  | first :: rest ->
      let entry = List.fold_left Interval.join first rest in
      if back = [] then entry
      else
        let on_side (side : Counters.side) (number : Interval.t) bound =
          let bound = given ranges bound in
          match side with
          | Up_to -> Exact.compare number.greatest bound.least <= 0
          | Down_to -> Exact.compare number.least bound.greatest >= 0
        in
        let edge { from; passed = _ } : _ -> _ * Counters.edge = function
          | Ok (at_edge, operand) ->
              ( from,
                Walked
                  (fun side bound ->
                    Counters.same_operand operand bound
                    || on_side side (given at_edge operand) bound) )
          | Error back -> (from, Back back)
        in
        let bounds =
          match facts.counters with
          | None -> []
          | Some counters ->
              Counters.bounds counters parameter ~block:label
                ~within:(fun side number -> on_side side (Interval.point number))
                (List.map2 edge edges passed)
        in
        if bounds <> [] then facts.bounded <- Var_map.add parameter bounds facts.bounded;
        let within_bound range (bound, (side : Counters.side)) =
          let { Interval.least; greatest } = given ranges bound in
          let limit =
            match side with
            | Up_to -> Interval.join (Interval.point whole.least) (Interval.point greatest)
            | Down_to -> Interval.join (Interval.point least) (Interval.point whole.greatest)
          in
          Option.value (Interval.meet range limit) ~default:range
        in
        List.fold_left within_bound (Counters.range ~whole ~entry back) bounds

(* [ranges] with that of each parameter of a block that [edges] enter. *)
let entered facts at_end ranges label (block : Ssa_ir.block) edges =
  let add (ranges, index) parameter =
    ( (match integer_of (Core_name.var_type parameter) with
      | Some integer ->
          with_range facts ranges (Core_ir.Var parameter)
            (parameter_range facts at_end ranges integer label parameter index edges)
      | None -> ranges),
      index + 1 )
  in
  fst (List.fold_left add (ranges, 0) block.parameters)

(* The switch [terminator] a jump where its subject is known. *)
let settled facts (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Switch { subject = Var subject; cases; default } -> (
      match Var_map.find_opt subject facts.constants with
      | None -> terminator
      | Some value -> (
          match Switch_folding.scalar_target value cases default with
          | Some target -> Jump { target; arguments = [] }
          | None -> Internal_error.unlocated "a switch with no case for a value of its type"))
  | Switch { subject = Constant _; _ }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      terminator

(* The blocks the entry reaches, rewritten one instruction at a time, the
   others as they are. *)
let walk facts { Dominators.order; idom } into (blocks : Ssa_ir.block array) =
  let at_end = Array.make (Array.length blocks) None in
  let above label =
    if label = 0 then Var_map.empty
    else
      match at_end.(idom.(label)) with
      | Some ranges -> ranges
      | None -> Internal_error.unlocated "a block walked before its dominator"
  in
  let visit label =
    let block = blocks.(label) in
    let ranges =
      match into.(label) with
      | _ when label = 0 -> Var_map.empty
      | [ { from; passed = None } ] ->
          on_edge facts (above label) blocks.(from).terminator label
      | edges -> entered facts at_end (above label) label block edges
    in
    let ranges, instructions = List.fold_left_map (instruction facts) ranges block.instructions in
    at_end.(label) <- Some ranges;
    blocks.(label) <- { block with instructions = List.filter_map Fun.id instructions }
  in
  List.iter visit order;
  Array.map
    (fun (block : Ssa_ir.block) -> { block with terminator = settled facts block.terminator })
    blocks

(* [blocks] with [same] read in place of each value it names. *)
let renamed same (blocks : Ssa_ir.block list) =
  let rec resolved (operand : Core_ir.operand) =
    match operand with
    | Constant _ -> operand
    | Var var ->
        Option.fold ~none:operand ~some:resolved (Var_map.find_opt var same)
  in
  let block (block : Ssa_ir.block) =
    {
      block with
      instructions =
        List.map (Ssa_operands.instruction resolved) block.instructions;
      terminator = Ssa_operands.terminator resolved block.terminator;
    }
  in
  List.map block blocks

(* [blocks] without the harmless instructions whose results nothing reads
   that is not itself such an instruction. *)
let live harmless (blocks : Ssa_ir.block list) =
  let unless_read (instruction : Ssa_ir.instruction) =
    match instruction.defined with
    | [ var ] when Var_set.mem var harmless -> Some var
    | _ -> None
  in
  let instructions = List.concat_map (fun (block : Ssa_ir.block) -> block.instructions) blocks in
  let reads =
    List.fold_left
      (fun reads (instruction : Ssa_ir.instruction) ->
        match unless_read instruction with
        | Some var -> Var_map.add var (operands instruction.operation) reads
        | None -> reads)
      Var_map.empty instructions
  in
  let rec read needed operands = List.fold_left need needed (variables operands)
  and need needed var =
    if Var_set.mem var needed then needed
    else
      read (Var_set.add var needed)
        (Option.value (Var_map.find_opt var reads) ~default:[])
  in
  let needed =
    List.fold_left
      (fun needed (instruction : Ssa_ir.instruction) ->
        match unless_read instruction with
        | Some _ -> needed
        | None -> read needed (operands instruction.operation))
      (List.fold_left
         (fun needed (block : Ssa_ir.block) ->
           read needed (Ssa_operands.of_terminator block.terminator))
         Var_set.empty blocks)
      instructions
  in
  let kept instruction =
    Option.fold ~none:true ~some:(fun var -> Var_set.mem var needed) (unless_read instruction)
  in
  List.map
    (fun (block : Ssa_ir.block) ->
      { block with instructions = List.filter kept block.instructions })
    blocks

let func switch addresses names (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let successors (block : Ssa_ir.block) = Switch_folding.successors block.terminator in
  let dominators = Dominators.of_successors (Array.map successors blocks) in
  let into = edges blocks in
  let counters =
    match switch with
    | Use_ranges ->
        Some
          (Counters.of_blocks blocks dominators
             (Array.map (List.map (fun { from; passed = _ } -> from)) into))
    | Ranges_without_counters | Ignore_ranges -> None
  in
  let facts =
    {
      addresses;
      read_once = Switch_folding.read_once func;
      counters;
      bounded = Var_map.empty;
      same = Var_map.empty;
      comparisons = Var_map.empty;
      constants = Var_map.empty;
      copies = Var_map.empty;
      exact = Var_map.empty;
      widened = Var_set.empty;
      narrow = Var_set.empty;
      harmless = Var_set.empty;
    }
  in
  let walked =
    Switch_folding.reachable_only
      { func with blocks = Array.to_list (walk facts dominators into blocks) }
  in
  let constant value = Core_ir.Constant value in
  let known =
    Var_map.union
      (fun _ constant _ -> Some constant)
      (Var_map.map constant facts.constants) facts.copies
  in
  (* What nothing reads would else keep the values it reads wide. *)
  let read = live facts.harmless (renamed known walked.blocks) in
  let { Narrowing.blocks; same; made } =
    Narrowing.blocks names
      { widened = facts.widened; narrow = facts.narrow }
      (Array.of_list read)
  in
  let harmless =
    List.fold_left
      (fun harmless (made, var) ->
        if Var_set.mem var facts.harmless then Var_set.add made harmless else harmless)
      facts.harmless made
  in
  let blocks = live harmless (renamed same (Array.to_list blocks)) in
  Switch_folding.tidied { walked with blocks }

let program switch addresses names checked =
  match switch with
  | Ignore_ranges -> Ok checked
  | Use_ranges | Ranges_without_counters ->
      let program = Ssa_check.program checked in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func switch addresses names) program.functions }
