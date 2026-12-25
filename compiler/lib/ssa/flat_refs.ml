(* Flat_refs: the refs that live only in the object that holds them, as fields
   of it (see the interface).

   One walk over the program finds the ref fields that a use keeps as refs, and
   what is left is flat.  A second writes each function again: a variable that
   held a flat ref is gone, and each access through it names the holder. *)

type switch = Store_flat | Keep_objects

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

let compare_field (a : Ssa_ir.flat_ref) (b : Ssa_ir.flat_ref) =
  match Core_tree.compare_constructor a.constructor b.constructor with
  | 0 -> Int.compare a.field b.field
  | order -> order

module Label_set = Set.Make (Int)

module Field_set = Set.Make (struct
  type t = Ssa_ir.flat_ref

  let compare = compare_field
end)

(* A variable that holds the ref of a field, and the object it is reached
   through. *)
type held = { field : Ssa_ir.flat_ref; holder : Core_name.var }

type access =
  | Reads of { ref : Core_name.var; into : Core_name.var }
  | Writes of { ref : Core_name.var; value : Core_ir.operand }
  | Makes of { ref : Core_name.var; contents : Core_ir.operand }
      (** in the heap, a ref of one leaf *)
  | Constructs of {
      constructor : Core_ir.constructor;
      placement : Core_ir.placement;
      payload : Core_ir.operand list;
      into : Core_name.var;
    }
  | Other

let access (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> Other
  | Compute computation -> (
      match (computation, instruction.defined) with
      | Read_ref { ref = Var ref; leaf = _ }, [ into ] -> Reads { ref; into }
      | Write_ref { ref = Var ref; leaf = _; value }, [] -> Writes { ref; value }
      | New_ref { contents = [ contents ]; placement = Heap }, [ ref ] -> Makes { ref; contents }
      | Construct { constructor; placement; payload }, [ into ] ->
          Constructs { constructor; placement; payload; into }
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _
          | New_ref { placement = Heap | In _; _ }
          | Read_ref { ref = Var _ | Constant _; _ }
          | Write_ref { ref = Var _ | Constant _; _ }
          | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
          | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
          | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ),
          _ ) ->
          Other)

(* The ref fields that may be flat: those of one leaf in the payload of the
   only constructor of its datatype with an object. *)
let candidates layout =
  let of_declaration found (declaration : Core_ir.datatype_declaration) =
    let datatype = declaration.declared in
    let with_shape =
      List.filteri
        (fun index _ -> Layout.placement layout datatype index <> In_slots)
        (List.mapi (fun index constructor -> (index, constructor)) declaration.constructors)
    in
    match with_shape with
    | [ (index, (constructor : Core_ir.constructor_declaration)) ] ->
        let constructor_named : Core_ir.constructor = { datatype; index } in
        List.fold_left
          (fun (found, field) (leaf : Core_type.leaf) ->
            match leaf with
            | Ref [ contents ] when Layout.words layout contents <> [] ->
                (Field_set.add { constructor = constructor_named; field } found, field + 1)
            | Ref _ | Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _
            | Owner | Writer | Function _ ->
                (found, field + 1))
          (found, 0) constructor.payload_types
        |> fst
    | [] | _ :: _ :: _ -> found
  in
  List.fold_left of_declaration Field_set.empty (Layout.declarations layout)

(* The edges into each block. *)
let edge_counts (blocks : Ssa_ir.block array) =
  let counts = Array.make (Array.length blocks) 0 in
  Array.iter
    (fun (block : Ssa_ir.block) ->
      List.iter
        (fun target -> counts.(target) <- counts.(target) + 1)
        (Liveness.successors block.terminator))
    blocks;
  counts

(* Whether block [label] can run again before [first], which dominates it, does:
   whether a path leads from [label] back to it past [first]. *)
let runs_again (blocks : Ssa_ir.block array) ~first label =
  let rec reached seen = function
    | [] -> seen
    | target :: rest when target = first || Label_set.mem target seen -> reached seen rest
    | target :: rest ->
        reached (Label_set.add target seen)
          (Liveness.successors blocks.(target).terminator @ rest)
  in
  label <> first
  && Label_set.mem label
       (reached Label_set.empty (Liveness.successors blocks.(label).terminator))

(* The variables of a function that hold the ref of a field in [fields]: those
   that a match takes from an object, and those made for one that
   the function constructs, with the place of that construction. *)
type function_refs = {
  taken : held Var_map.t;
  given : (held * (Ssa_ir.label * int)) Var_map.t;
  spoiled : Field_set.t;  (** a use in the function keeps these refs *)
}

(* [each_instruction blocks f acc] folds over the instructions, each with its
   block and its place in it. *)
let each_instruction (blocks : Ssa_ir.block array) f acc =
  let label = ref (-1) in
  Array.fold_left
    (fun acc (block : Ssa_ir.block) ->
      incr label;
      fst
        (List.fold_left
           (fun (acc, index) instruction -> (f acc (!label, index) block instruction, index + 1))
           (acc, 0) block.instructions))
    acc blocks

let refs_of fields (blocks : Ssa_ir.block array) =
  let edges = edge_counts blocks in
  (* The block that makes each ref. *)
  let made =
    each_instruction blocks
      (fun made (label, _) _ instruction ->
        match access instruction with
        | Makes { ref; contents = _ } -> Var_map.add ref label made
        | Reads _ | Writes _ | Constructs _ | Other -> made)
      Var_map.empty
  in
  let spoil refs field = { refs with spoiled = Field_set.add field refs.spoiled } in
  (* Whether [ref] is made again each time the construction in block [label]
     runs, so that no two objects hold it. *)
  let made_for label ref =
    match Var_map.find_opt ref made with
    | Some first -> not (runs_again blocks ~first label)
    | None -> false
  in
  (* The payload [payload] goes to an object at [place]. *)
  let construct refs constructor ~into ~placement ~place payload =
    List.fold_left
      (fun (refs, index) (operand : Core_ir.operand) ->
        let field : Ssa_ir.flat_ref = { constructor; field = index } in
        let refs =
          if not (Field_set.mem field fields) then refs
          else
            match (placement, operand) with
            | Core_ir.Heap, Var ref
              when made_for (fst place) ref && not (Var_map.mem ref refs.given) ->
                { refs with given = Var_map.add ref ({ field; holder = into }, place) refs.given }
            | Heap, (Var _ | Constant _) | In _, _ -> spoil refs field
        in
        (refs, index + 1))
      (refs, 0) payload
    |> fst
  in
  let refs =
    each_instruction blocks
      (fun refs place _ instruction ->
        match access instruction with
        | Constructs { constructor; placement; payload; into } ->
            construct refs constructor ~into ~placement ~place payload
        | Makes _ | Reads _ | Writes _ | Other -> refs)
      { taken = Var_map.empty; given = Var_map.empty; spoiled = Field_set.empty }
  in
  let edge subject refs = function
    | Ssa_ir.Value_case _ -> refs
    | Constructor_case { constructor; fields = read; target } ->
        List.fold_left2
          (fun refs index parameter ->
            let field : Ssa_ir.flat_ref = { constructor; field = index } in
            if not (Field_set.mem field fields) then refs
            else
              match (subject : Core_ir.operand) with
              | Var holder when edges.(target) = 1 ->
                  { refs with taken = Var_map.add parameter { field; holder } refs.taken }
              | Var _ | Constant _ -> spoil refs field)
          refs read blocks.(target).parameters
  in
  Array.fold_left
    (fun refs (block : Ssa_ir.block) ->
      match block.terminator with
      | Switch { subject; cases; default = _ } -> List.fold_left (edge subject) refs cases
      | Jump _ | Exit _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
      | Tail_call_value _ | Fault _ ->
          refs)
    refs blocks

(* [dominates idom a b]: every path to block [b] passes block [a]. *)
let rec dominates idom a b = a = b || (idom.(b) <> b && idom.(b) >= 0 && dominates idom a idom.(b))

(* The fields in [fields] that a use in [func] keeps as refs. *)
let kept fields (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let refs = refs_of fields blocks in
  let idom =
    lazy
      (Dominators.of_successors
         (Array.map (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator) blocks))
        .idom
  in
  let used kept (operand : Core_ir.operand) =
    match operand with
    | Constant _ -> kept
    | Var var -> (
        match (Var_map.find_opt var refs.taken, Var_map.find_opt var refs.given) with
        | Some { field; _ }, _ | None, Some ({ field; _ }, _) -> Field_set.add field kept
        | None, None -> kept)
  in
  (* What is made while a region is open has no name once it is left, so a ref
     is reached through an object made there only where no region opens. *)
  let opens_region =
    each_instruction blocks
      (fun opens _ _ (instruction : Ssa_ir.instruction) ->
        match instruction.operation with
        | Enter_region _ -> true
        | Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Leave_region _ -> opens)
      false
  in
  (* Whether [operand] is the ref that was made for [field] of the object that
     [place] constructs.  In any other field it is used as a ref. *)
  let is_home place field (operand : Core_ir.operand) =
    match operand with
    | Constant _ -> false
    | Var ref -> (
        match Var_map.find_opt ref refs.given with
        | Some (held, home) -> home = place && compare_field held.field field = 0
        | None -> false)
  in
  (* A ref read or written before its object is there is one of its own. *)
  let accessed (label, index) kept ref =
    match Var_map.find_opt ref refs.given with
    | Some ({ field; _ }, (built_in, at))
      when opens_region
           || not
                (if built_in = label then at < index
                 else dominates (Lazy.force idom) built_in label) ->
        Field_set.add field kept
    | Some _ | None -> kept
  in
  let kept =
    each_instruction blocks
      (fun kept place block instruction ->
        match access instruction with
        | Reads { ref; into = _ } -> accessed place kept ref
        | Writes { ref; value } -> used (accessed place kept ref) value
        | Constructs { constructor; payload; _ } ->
            List.fold_left
              (fun (kept, index) operand ->
                ( (if is_home place { constructor; field = index } operand then kept
                   else used kept operand),
                  index + 1 ))
              (kept, 0) payload
            |> fst
        | Makes _ | Other ->
            List.fold_left used kept
              (Liveness.operands
                 (Place.span instruction.place)
                 ~parameters:block.parameters instruction.operation))
      refs.spoiled
  in
  Array.fold_left
    (fun kept (block : Ssa_ir.block) ->
      List.fold_left used kept (Ssa_operands.of_terminator block.terminator))
    kept blocks

(* [func] with the refs of [flat] as fields. *)
let rewritten flat (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let refs = refs_of flat blocks in
  let held var =
    match Var_map.find_opt var refs.taken with
    | Some held -> Some held
    | None -> Option.map fst (Var_map.find_opt var refs.given)
  in
  let contents =
    each_instruction blocks
      (fun contents _ _ instruction ->
        match access instruction with
        | Makes { ref; contents = given } when Option.is_some (held ref) ->
            Var_map.add ref given contents
        | Makes _ | Reads _ | Writes _ | Constructs _ | Other -> contents)
      Var_map.empty
  in
  let with_contents (operand : Core_ir.operand) =
    match operand with
    | Constant _ -> operand
    | Var var -> Option.value (Var_map.find_opt var contents) ~default:operand
  in
  let instruction (given : Ssa_ir.instruction) =
    match access given with
    | Makes { ref; contents = _ } when Option.is_some (held ref) -> None
    | Reads { ref; into = _ } -> (
        match held ref with
        | Some { field = { constructor; field }; holder } ->
            let operation = Ssa_ir.Read_flat { subject = holder; constructor; field } in
            Some { given with operation }
        | None -> Some given)
    | Writes { ref; value } -> (
        match held ref with
        | Some { field = { constructor; field }; holder } ->
            let operation = Ssa_ir.Write_flat { subject = holder; constructor; field; value } in
            Some { given with operation }
        | None -> Some given)
    | Constructs _ -> Some (Ssa_operands.instruction with_contents given)
    | Makes _ | Other -> Some given
  in
  let case : Ssa_ir.case -> Ssa_ir.case = function
    | Value_case _ as case -> case
    | Constructor_case { constructor; fields; target } ->
        let passed field = not (Field_set.mem { constructor; field } flat) in
        Constructor_case { constructor; fields = List.filter passed fields; target }
  in
  let terminator (given : Ssa_ir.terminator) =
    match given with
    | Switch { subject; cases; default } ->
        Ssa_ir.Switch { subject; cases = List.map case cases; default }
    | Jump _ | Exit _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        given
  in
  let block (given : Ssa_ir.block) =
    { given with
      parameters = List.filter (fun var -> not (Var_map.mem var refs.taken)) given.parameters;
      instructions = List.filter_map instruction given.instructions;
      terminator = terminator given.terminator }
  in
  { func with blocks = List.map block func.blocks }

(* The most fields of [flat] whose contents their objects have room for. *)
let with_room layout flat =
  Field_set.fold
    (fun field (layout, flat) ->
      match Layout.with_flat_ref layout field.constructor field.field with
      | Some layout -> (layout, Field_set.add field flat)
      | None -> (layout, flat))
    flat (layout, Field_set.empty)

let program switch layout checked =
  match switch with
  | Keep_objects -> Ok (checked, layout)
  | Store_flat ->
      let program = Ssa_check.program checked in
      let fields = candidates layout in
      let kept =
        List.fold_left
          (fun found func -> Field_set.union found (kept fields func))
          Field_set.empty program.functions
      in
      let layout, flat = with_room layout (Field_set.diff fields kept) in
      if Field_set.is_empty flat then Ok (checked, layout)
      else
        Ssa_check.check (Ssa_check.captures_held checked)
          { program with
            functions = List.map (rewritten flat) program.functions;
            flat_refs = Field_set.elements flat }
        |> Result.map (fun checked -> (checked, layout))
