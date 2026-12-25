(* Separate_objects: which refs, arrays and records can never be one object
   (see the interface).

   Each value of a type that refers to objects has a class, and a class one for
   each place its objects have.  Where a value goes from one name to another the
   two classes become one, and with them those of their places, so a walk over
   the program in any order gives the same classes. *)

module Var_map = Number_work.Var_map

module Type_map = Map.Make (struct
  type t = Core_type.leaf

  let compare = Core_type.compare
end)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* A place of an object: a field of a constructor's, by the constructor's index
   and its own, or a leaf of what a ref or an array holds. *)
type place = Field of int * int | Leaf of int

module Place_map = Map.Make (struct
  type t = place

  let compare : t -> t -> int = Stdlib.compare
end)

type class_ = { number : int; mutable state : state }

and state =
  | Itself of class_ Place_map.t  (* and the classes of its places *)
  | Joined_to of class_

type switch = Tell_apart | By_type_alone

type t = {
  switch : switch;
  mutable count : int;
  mutable of_var : class_ Var_map.t;
  mutable of_type : class_ Type_map.t;
      (* what function values are called with and give, by type: which function a
         call through a value runs is not asked *)
}

let new_class t =
  t.count <- t.count + 1;
  { number = t.count; state = Itself Place_map.empty }

(* The class that stands for [class_], and those of its places. *)
let rec standing class_ =
  match class_.state with
  | Itself places -> (class_, places)
  | Joined_to other ->
      let standing, places = standing other in
      class_.state <- Joined_to standing;
      (standing, places)

let rec unite a b =
  let a, _ = standing a and b, places = standing b in
  if a != b then begin
    b.state <- Joined_to a;
    Place_map.iter
      (fun place below ->
        (* What an earlier place united may have joined [a] to another. *)
        let a, places = standing a in
        match Place_map.find_opt place places with
        | Some other -> unite other below
        | None -> a.state <- Itself (Place_map.add place below places))
      places
  end

let refers (leaf : Core_type.leaf) =
  match leaf with
  | Datatype _ | Ref _ | Array _ | Vector _ | Function _ -> true
  | Integer _ | Float _ | Bool | Char | Owner | Writer -> false

let of_var t var =
  match Var_map.find_opt var t.of_var with
  | Some class_ -> class_
  | None ->
      let class_ = new_class t in
      t.of_var <- Var_map.add var class_ t.of_var;
      class_

let of_type t leaf =
  match Type_map.find_opt leaf t.of_type with
  | Some class_ -> class_
  | None ->
      let class_ = new_class t in
      t.of_type <- Type_map.add leaf class_ t.of_type;
      class_

let of_place t class_ place =
  let class_, places = standing class_ in
  match Place_map.find_opt place places with
  | Some below -> below
  | None ->
      let below = new_class t in
      class_.state <- Itself (Place_map.add place below places);
      below

(* [class_] takes [value] in.  A constant refers to nothing a program writes,
   itself or through what it holds, so it has no class. *)
let takes t class_ (value : Core_ir.operand) =
  match value with
  | Var var when refers (Core_name.var_type var) -> unite (Lazy.force class_) (of_var t var)
  | Var _ | Constant _ -> ()

let given t var value = takes t (lazy (of_var t var)) value

(* The place of [object_] and [value] are one: [value] is stored in it or read
   from it. *)
let holds t (object_ : Core_ir.operand) place value =
  match object_ with
  | Var object_ -> takes t (lazy (of_place t (of_var t object_) place)) value
  | Constant _ -> ()

let goes_anywhere t (value : Core_ir.operand) =
  match value with
  | Var var -> takes t (lazy (of_type t (Core_name.var_type var))) value
  | Constant _ -> ()

(* The functions that something calls by name: any other is entered from
   outside the program or through a value. *)
let called_by_name (program : Ssa_ir.program) =
  let add called callee = Func_map.add callee () called in
  let instruction called (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Compute (Call { callee; _ } | Call_with_environment { callee; _ }) -> add called callee
    | Compute
        ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Call_value _
        | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
        | Freeze _ | Read_element _ | Write_element _ | Length _ | Load_window _
        | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
        | Decide _ | Region_block _ | Scoped_call _ )
    | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
        called
  in
  let block called (block : Ssa_ir.block) =
    let called = List.fold_left instruction called block.instructions in
    match block.terminator with
    | Tail_call { callee; _ } | Tail_call_with_environment { callee; _ } -> add called callee
    | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call_value _ | Fault _ ->
        called
  in
  List.fold_left
    (fun called (func : Ssa_ir.func) -> List.fold_left block called func.blocks)
    Func_map.empty program.functions

(* A function as its callers see it. *)
type callee = {
  parameters : Core_name.var list;
  captures : Core_name.var list;
  results : (Core_type.leaf * class_) list;
}

(* The new array [made] by a placement that is checked is in an option, which is what
   the instruction defines: the classes of the arrays in it. *)
let arrays_in_option t (program : Ssa_ir.program) made =
  let of_constructor index ({ payload_types; _ } : Core_ir.constructor_declaration) =
    List.concat
      (List.mapi
         (fun field (leaf : Core_type.leaf) ->
           match leaf with
           | Array _ -> [ of_place t (of_var t made) (Field (index, field)) ]
           | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Vector _ | Owner | Writer
           | Function _ ->
               [])
         payload_types)
  in
  match Core_name.var_type made with
  | Datatype datatype ->
      List.concat_map
        (fun (declared : Core_ir.datatype_declaration) ->
          if Core_type.same_datatype declared.declared datatype then
            List.concat (List.mapi of_constructor declared.constructors)
          else [])
        program.datatypes
  | Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer | Function _ ->
      Internal_error.unlocated "a checked new array is in no option"

let read_program t (program : Ssa_ir.program) =
  let callees =
    List.fold_left
      (fun callees (func : Ssa_ir.func) ->
        let captures =
          match func.role with Direct -> [] | Closure { captures } -> captures
        in
        let results = List.map (fun leaf -> (leaf, new_class t)) func.results in
        Func_map.add func.name
          { parameters = (List.hd func.blocks).parameters; captures; results }
          callees)
      Func_map.empty program.functions
  in
  let named = called_by_name program in
  let result (leaf, class_) other = if refers leaf then unite class_ other in
  let call callee arguments =
    let { parameters; results; captures = _ } = Func_map.find callee callees in
    List.iter2 (given t) parameters arguments;
    results
  in
  let gives results defined =
    List.iter2 (fun (_, class_) var -> takes t (lazy class_) (Core_ir.Var var)) results defined
  in
  let computation defined (computation : Core_ir.computation) =
    let made each values =
      List.iter
        (fun made -> List.iteri (fun number value -> holds t (Var made) (each number) value) values)
        defined
    in
    let leaf number = Leaf number in
    match computation with
    | Construct { constructor; payload; placement = _ } ->
        made (fun field -> Field (constructor.index, field)) payload
    | New_ref { contents; placement = _ } -> made leaf contents
    | New_array { initial; placement = Placed _; length = _ } -> made leaf initial
    | New_array { initial; placement = Checked _; length = _ } ->
        List.iter
          (fun array ->
            List.iteri (fun number -> takes t (lazy (of_place t array (leaf number)))) initial)
          (List.concat_map (arrays_in_option t program) defined)
    | Read_ref { ref; leaf } ->
        List.iter (fun var -> holds t ref (Leaf leaf) (Var var)) defined
    | Write_ref { ref; leaf; value } -> holds t ref (Leaf leaf) value
    | Read_element { indexed; index = _; addend = _ } ->
        List.iteri (fun number var -> holds t indexed (leaf number) (Var var)) defined
    | Write_element { array; index = _; addend = _; value } ->
        List.iteri (fun number value -> holds t array (leaf number) value) value
    | Freeze array ->
        (* One object under two types. *)
        List.iter (fun vector -> given t vector array) defined
    | Call { callee; arguments; _ } | Call_with_environment { callee; arguments; _ } ->
        gives (call callee arguments) defined
    | Fn { code; captures; placement = _ } ->
        List.iter2 (given t) (Func_map.find code callees).captures captures
    | Call_value { arguments; _ } ->
        List.iter (goes_anywhere t) arguments;
        List.iter (fun var -> goes_anywhere t (Var var)) defined
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | New_zeroed_array _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ->
        (* What refers to no ref or array, or is new. *)
        ()
    | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
        Internal_error.unlocated "a computation of the core program in the SSA form"
  in
  let func (func : Ssa_ir.func) =
    let blocks = Array.of_list func.blocks in
    let { parameters; results; captures = _ } = Func_map.find func.name callees in
    let instruction parameters ({ defined; operation; place = _ } : Ssa_ir.instruction) =
      match operation with
      | Load_field { subject; constructor; field } | Read_flat { subject; constructor; field } ->
          List.iter
            (fun var -> holds t (Var subject) (Field (constructor.index, field)) (Var var))
            defined
      | Write_flat { subject; constructor; field; value } ->
          holds t (Var subject) (Field (constructor.index, field)) value
      | Enter_region _ -> ()
      | Leave_region _ ->
          List.iter2 (fun var parameter -> given t var (Core_ir.Var parameter)) defined parameters
      | Compute computed -> computation defined computed
    in
    let ends (terminator : Ssa_ir.terminator) =
      let enter label = List.iter2 (given t) blocks.(label).parameters in
      match terminator with
      | Jump { target; arguments } -> enter target arguments
      | Exit { target; arguments; _ } -> enter target arguments
      | Switch { subject; cases; default = _ } ->
          List.iter
            (fun (case : Ssa_ir.case) ->
              match case with
              | Value_case _ -> ()
              | Constructor_case { constructor; fields; target } ->
                  List.iter2
                    (fun field parameter ->
                      holds t subject (Field (constructor.index, field)) (Var parameter))
                    fields blocks.(target).parameters)
            cases
      | Return values -> List.iter2 (fun (_, class_) -> takes t (lazy class_)) results values
      | Tail_call { callee; arguments }
      | Tail_call_with_environment { callee; arguments; environment = _ } ->
          List.iter2 (fun own (_, other) -> result own other) results (call callee arguments)
      | Tail_call_value { callee = _; arguments } ->
          List.iter (goes_anywhere t) arguments;
          List.iter (fun ((leaf, _) as own) -> result own (of_type t leaf)) results
      | Compare_branch _ | Fault _ -> ()
    in
    let entered_otherwise =
      match func.role with
      | Closure _ -> true
      | Direct -> not (Func_map.mem func.name named)
    in
    if entered_otherwise then begin
      List.iter (fun var -> goes_anywhere t (Core_ir.Var var)) parameters;
      List.iter (fun ((leaf, _) as own) -> result own (of_type t leaf)) results
    end;
    Array.iter
      (fun (block : Ssa_ir.block) ->
        List.iter (instruction block.parameters) block.instructions;
        ends block.terminator)
      blocks
  in
  List.iter func program.functions

let of_program switch program =
  let t = { switch; count = 0; of_var = Var_map.empty; of_type = Type_map.empty } in
  (match switch with By_type_alone -> () | Tell_apart -> read_program t program);
  t

let class_of t (operand : Core_ir.operand) =
  match (t.switch, operand) with
  | By_type_alone, _ | Tell_apart, Constant _ -> 0
  | Tell_apart, Var var -> (fst (standing (of_var t var))).number

let like t ~model var = unite (of_var t model) (of_var t var)
