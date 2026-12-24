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

type switch = Use_ranges | Ignore_ranges

type comparison = {
  operation : Infix.operation;
  at : Types.integer;
  left : Core_ir.operand;
  right : Core_ir.operand;
}

(* An addition of a constant that cannot overflow. *)
type sum = { at : Types.integer; base : Core_ir.operand; added : Exact.t }

(* What the walk has found of a function's values, each by the value it
   defines.  [same], [comparisons] and [sums] serve the walk itself:

   - [same]: the value that this one is another type's name of, itself no
     such name;
   - [comparisons]: those that can give either answer;
   - [sums]: the additions of constants that cannot overflow.

   The others serve the steps after it:

   - [constants]: the results that are always one constant, each of an
     instruction that is [harmless];
   - [copies]: the conversions back to the type of the value that the operand
     was widened from, each with that value;
   - [widened], [narrow]: Narrowing.able's;
   - [harmless]: what an instruction gives that cannot fault and has no
     effect but its result. *)
type facts = {
  read_once : Core_name.var -> bool;
  mutable same : Core_ir.operand Var_map.t;
  mutable comparisons : comparison Var_map.t;
  mutable constants : Core_ir.constant Var_map.t;
  mutable copies : Core_ir.operand Var_map.t;
  mutable sums : sum Var_map.t;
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

(* The exponent of a power of two above 1. *)
let exponent value =
  let bits = Exact.bit_length value in
  let power = Exact.shift_left (Exact.of_int 1) (Int.max 0 (bits - 1)) in
  if bits > 1 && Exact.equal value power then Some (bits - 1)
  else None

let never_overflows integer range = Interval.within range (of_type integer)

(* The operation of [left] and [right], or a cheaper one that ranges show to
   give the same: a shift for a product, one sum for two. *)
let cheaper facts ranges operation at left right =
  let shifted operand factor =
    match (constant operand, Option.bind (constant factor) exponent) with
    | None, Some count
      when Option.fold ~none:false ~some:(never_overflows at)
             (Interval.arithmetic Multiply (range facts ranges at operand)
                (range facts ranges at factor)) ->
        Some (Bitwise Shift_left, operand, integer_constant U32 (Exact.of_int count))
    | (Some _ | None), (Some _ | None) -> None
  in
  let one_sum (sum : Core_ir.operand) more =
    let sum =
      match sum with
      | Var sum when facts.read_once sum -> Var_map.find_opt sum facts.sums
      | Var _ | Constant _ -> None
    in
    match (sum, constant more) with
    | Some { at = summed_at; base; added }, Some more
      when summed_at = at && Integer_arithmetic.fits at (Exact.add added more) ->
        Some (operation, base, integer_constant at (Exact.add added more))
    | (Some _ | None), (Some _ | None) -> None
  in
  let found =
    match operation with
    | Checked Multiply -> (
        match shifted left right with Some shift -> Some shift | None -> shifted right left)
    | Checked Add -> one_sum left right
    | Checked (Subtract | Floor_divide | Floor_modulo | Float_divide) | Bitwise _ -> None
  in
  Option.value found ~default:(operation, left, right)

(* [ranges] after [result] is computed.  A checked result outside its type
   is a fault, a modular one any value of the type. *)
let calculated facts ranges result operation at left right =
  let whole = of_type at in
  let left_range = range facts ranges at left
  and right_range = range facts ranges (if counts operation then U32 else at) right in
  let exact =
    match operation with
    | Checked arithmetic -> Interval.arithmetic arithmetic left_range right_range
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
  if operation = Checked Add && sure then
    Option.iter
      (fun added ->
        let sum = { at; base = left; added } in
        facts.sums <- Var_map.add result sum facts.sums)
      (constant right);
  with_range facts ranges (Var result) given

let compared facts ranges var (operation : Infix.operation) integer left right =
  let left_range = range facts ranges integer left
  and right_range = range facts ranges integer right in
  facts.harmless <- Var_set.add var facts.harmless;
  match Interval.decided operation left_range right_range with
  | Some holds -> facts.constants <- Var_map.add var (Core_ir.Bool holds) facts.constants
  | None ->
      let comparison = { operation; at = integer; left; right } in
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
      let bits integer = (Types.integer_form integer).bits in
      match Core_name.var_type var with
      | Integer integer as leaf when bits integer < bits source -> ((leaf, integer), narrower)
      | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
      | Writer | Function _ ->
          ((from, source), operand))

(* [ranges] after [instruction], and the instruction from now on: none
   where it is a check that always passes. *)
let instruction facts ranges (instruction : Ssa_ir.instruction) =
  let compute computation : Ssa_ir.instruction option =
    Some { instruction with operation = Compute computation }
  in
  match work instruction with
  | Calculation { result; operation; at; left; right } ->
      let operation, left, right = cheaper facts ranges operation at left right in
      ( calculated facts ranges result operation at left right,
        compute (calculation operation at left right) )
  | Comparison { result; operation; at; left; right } ->
      compared facts ranges result operation at left right;
      (ranges, Some instruction)
  | Conversion { result; from; into = into, target; misfit; operand } ->
      let (narrower, source), value = before_widening facts from operand in
      let ranges, misfit = converted facts ranges result ~source ~target misfit value in
      if Core_type.equal narrower into then begin
        facts.copies <- Var_map.add result value facts.copies;
        (ranges, Some instruction)
      end
      else (ranges, compute (Convert { from = narrower; into; misfit; operand = value }))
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
      | Some { operation; at; left; right } -> (
          let holds = Branch_fusion.target_of true cases default = Some target in
          let range operand = range facts ranges at operand in
          match Interval.refined operation holds (range left) (range right) with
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

(* [ranges] with that of each parameter of a block that [edges] enter: what
   they pass, where each leaves a block whose ranges are [at_end]. *)
let entered facts at_end ranges (block : Ssa_ir.block) edges =
  let integers = List.map (fun var -> integer_of (Core_name.var_type var)) block.parameters in
  (* The range of what an edge passes for each parameter, where it is
     known. *)
  let passed { from; passed } =
    match (at_end.(from), passed) with
    | Some ranges, Some arguments ->
        List.map2
          (fun integer argument ->
            Option.map (fun integer -> range facts ranges integer argument) integer)
          integers arguments
    | (Some _ | None), (Some _ | None) -> List.map (fun _ -> None) integers
  in
  let both a b =
    match (a, b) with
    | Some a, Some b -> Some (Interval.join a b)
    | (Some _ | None), (Some _ | None) -> None
  in
  let add ranges var given =
    Option.fold ~none:ranges ~some:(with_range facts ranges (Core_ir.Var var)) given
  in
  match List.map passed edges with
  | [] -> ranges
  | first :: rest ->
      List.fold_left2 add ranges block.parameters
        (List.fold_left (List.map2 both) first rest)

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
let walk facts (blocks : Ssa_ir.block array) =
  let successors (block : Ssa_ir.block) = Switch_folding.successors block.terminator in
  let { Dominators.order; idom } = Dominators.of_successors (Array.map successors blocks) in
  let into = edges blocks in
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
      | edges -> entered facts at_end (above label) block edges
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

let func names (func : Ssa_ir.func) =
  let facts =
    {
      read_once = Switch_folding.read_once func;
      same = Var_map.empty;
      comparisons = Var_map.empty;
      constants = Var_map.empty;
      copies = Var_map.empty;
      sums = Var_map.empty;
      widened = Var_set.empty;
      narrow = Var_set.empty;
      harmless = Var_set.empty;
    }
  in
  let walked =
    Switch_folding.reachable_only
      { func with blocks = Array.to_list (walk facts (Array.of_list func.blocks)) }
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

let program switch names checked =
  match switch with
  | Ignore_ranges -> Ok checked
  | Use_ranges ->
      let program = Ssa_check.program checked in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func names) program.functions }
