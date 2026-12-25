(* Locality_facts: the validated core program as the locality rules'
   facts.

   Data flow.  [print] names every function first, so a call can name a
   callee printed later, then reads each function once: its parameters,
   its body block by block, its results.  Each binding is read by
   [computation], which matches every form, and the blocks a form holds
   are reached through Core_tree.sub_blocks alone, with the place they
   lie in: the function, the innermost region block, and whether the
   block's end is the last thing its region block or function does
   (One_continuation.passes_position is the one statement of that).
   Function types are interned by their rows and printed first, then the
   native functions the program calls, then the rows of the functions in
   program order.  Nothing here decides a verdict; the rows only restate
   the program. *)

(* One row of the schema, with its columns in the schema's order. *)
module Row = struct
  type t =
    | Fn of string
    | Native of { fn : string; type_ : string }
    | Ascribed of { fn : string; code : string; type_ : string }
    | Fntype of string
    | Type_param of { type_ : string; index : int; mark : Core_type.mark }
    | Type_result of { type_ : string; index : int; mark : Core_type.mark }
    | Type_region of string
    | Scoped of string
    | Type_param_function of { type_ : string; index : int; of_ : string }
    | Type_result_function of { type_ : string; index : int; of_ : string }
    | Value of { id : string; fn : string }
    | Function of { value : string; type_ : string }
    | Region_param of { fn : string; id : string }
    | Block of { id : string; fn : string }
    | Within of { site : string; block : string }
    | Tail of string
    | Param of { fn : string; index : int; value : string; mark : Core_type.mark }
    | Env of { fn : string; index : int; value : string }
    | Heap_alloc of string
    | Region_alloc of { value : string; region : string }
    | Standalone of string
    | Flow of { from : string; to_ : string }
    | Call_result of { call : string; index : int; value : string }
    | Block_result of { block : string; index : int; value : string; out : string }
    | Part of { whole : string; part : string }
    | Store of { id : string; fn : string; target : string; value : string }
    | Closure of { value : string; code : string; type_ : string }
    | Capture of { closure : string; index : int; value : string }
    | Call of { id : string; fn : string }
    | Direct of { call : string; callee : string }
    | Indirect of { call : string; target : string }
    | Call_arg of { call : string; index : int; value : string }
    | Call_env of { call : string; value : string }
    | Call_region of { call : string; region : string }
    | Known_code of { value : string; code : string }
    | Return of { fn : string; index : int; value : string }

  let symbol name = ":" ^ name

  let mark : Core_type.mark -> string = function
    | Local -> ":local"
    | Plain -> ":plain"

  let fact relation columns =
    relation ^ "("
    ^ String.concat ", " (List.map (fun (column, cell) -> column ^ ": " ^ cell) columns)
    ^ ")."

  let text row =
    let s = symbol and i = string_of_int in
    match row with
    | Fn id -> fact "fn" [ ("id", s id) ]
    | Native { fn; type_ } -> fact "native" [ ("fn", s fn); ("type", s type_) ]
    | Ascribed { fn; code; type_ } ->
        fact "ascribed" [ ("fn", s fn); ("code", s code); ("type", s type_) ]
    | Fntype id -> fact "fntype" [ ("id", s id) ]
    | Type_param { type_; index; mark = m } ->
        fact "type_param" [ ("type", s type_); ("index", i index); ("mark", mark m) ]
    | Type_result { type_; index; mark = m } ->
        fact "type_result" [ ("type", s type_); ("index", i index); ("mark", mark m) ]
    | Type_region type_ -> fact "type_region" [ ("type", s type_) ]
    | Scoped type_ -> fact "scoped" [ ("type", s type_) ]
    | Type_param_function { type_; index; of_ } ->
        fact "type_param_function" [ ("type", s type_); ("index", i index); ("of", s of_) ]
    | Type_result_function { type_; index; of_ } ->
        fact "type_result_function" [ ("type", s type_); ("index", i index); ("of", s of_) ]
    | Value { id; fn } -> fact "value" [ ("id", s id); ("fn", s fn) ]
    | Function { value; type_ } -> fact "function" [ ("value", s value); ("type", s type_) ]
    | Region_param { fn; id } -> fact "region_param" [ ("fn", s fn); ("id", s id) ]
    | Block { id; fn } -> fact "block" [ ("id", s id); ("fn", s fn) ]
    | Within { site; block } -> fact "within" [ ("site", s site); ("block", s block) ]
    | Tail site -> fact "tail" [ ("site", s site) ]
    | Param { fn; index; value; mark = m } ->
        fact "param" [ ("fn", s fn); ("index", i index); ("value", s value); ("mark", mark m) ]
    | Env { fn; index; value } ->
        fact "env" [ ("fn", s fn); ("index", i index); ("value", s value) ]
    | Heap_alloc value -> fact "heap_alloc" [ ("value", s value) ]
    | Region_alloc { value; region } ->
        fact "region_alloc" [ ("value", s value); ("region", s region) ]
    | Standalone value -> fact "standalone" [ ("value", s value) ]
    | Flow { from; to_ } -> fact "flow" [ ("from", s from); ("to", s to_) ]
    | Call_result { call; index; value } ->
        fact "call_result" [ ("call", s call); ("index", i index); ("value", s value) ]
    | Block_result { block; index; value; out } ->
        fact "block_result"
          [ ("block", s block); ("index", i index); ("value", s value); ("out", s out) ]
    | Part { whole; part } -> fact "part" [ ("whole", s whole); ("part", s part) ]
    | Store { id; fn; target; value } ->
        fact "store" [ ("id", s id); ("fn", s fn); ("target", s target); ("value", s value) ]
    | Closure { value; code; type_ } ->
        fact "closure" [ ("value", s value); ("code", s code); ("type", s type_) ]
    | Capture { closure; index; value } ->
        fact "capture" [ ("closure", s closure); ("index", i index); ("value", s value) ]
    | Call { id; fn } -> fact "call" [ ("id", s id); ("fn", s fn) ]
    | Direct { call; callee } -> fact "direct" [ ("call", s call); ("callee", s callee) ]
    | Indirect { call; target } -> fact "indirect" [ ("call", s call); ("target", s target) ]
    | Call_arg { call; index; value } ->
        fact "call_arg" [ ("call", s call); ("index", i index); ("value", s value) ]
    | Call_env { call; value } -> fact "call_env" [ ("call", s call); ("value", s value) ]
    | Call_region { call; region } ->
        fact "call_region" [ ("call", s call); ("region", s region) ]
    | Known_code { value; code } -> fact "known_code" [ ("value", s value); ("code", s code) ]
    | Return { fn; index; value } ->
        fact "return" [ ("fn", s fn); ("index", i index); ("value", s value) ]
end

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

module Region_map = Map.Make (struct
  type t = Core_name.region

  let compare = Core_name.compare_region
end)

module String_map = Map.Make (String)
module String_set = Set.Make (String)

module Source = struct
  type t =
    | Var of Core_name.var
    | Func of Core_name.func
    | Region of Core_name.region
    | Site of Span.t
end

(* Symbols of one kind, [prefix] and a count from 0. *)
type namer = { prefix : string; mutable next : int }

let fresh namer =
  let k = namer.next in
  namer.next <- k + 1;
  namer.prefix ^ string_of_int k

(* What one print has named so far, and its rows, each list newest
   first. *)
type state = {
  layout : Layout.t;
  checked : Core_check.t;
  objects : Core_ir.constant_object list;
  value_names : namer;
  func_names : namer;
  region_names : namer;
  call_names : namer;
  store_names : namer;
  type_names : namer;
  mutable vars : string Var_map.t;
  mutable funcs : string Func_map.t;
  mutable regions : string Region_map.t;
  mutable types : string String_map.t;  (** by the text of the type's rows *)
  mutable natives : String_set.t;
  mutable sources : Source.t String_map.t;  (** what each symbol but a type's stands for *)
  mutable type_rows : Row.t list;
  mutable scoped : String_set.t;  (** the types of callbacks, each with its [scoped] row *)
  mutable native_rows : Row.t list;
  mutable rows : Row.t list;
  mutable related : String_set.t;  (** the texts of the rows [relate] has printed *)
}

(* Where a site lies: its function, the innermost region block open
   there, whether the end of the block it is in is the last thing that
   region block, or the function, does, and the span of the binding it
   belongs to. *)
type place = { fn : string; block : string option; tail : bool; site : Span.t }

let emit st row = st.rows <- row :: st.rows

(* [emit] of a [flow] or a [part], once: two rules of a match can give one
   value to one result, and an object can hold one value twice. *)
let relate st row =
  let text = Row.text row in
  if not (String_set.mem text st.related) then begin
    st.related <- String_set.add text st.related;
    emit st row
  end

(* A new symbol of [namer] for what [source] names in the program: the one
   way a symbol other than a type's is made, so each has its source. *)
let mint st namer source =
  let name = fresh namer in
  st.sources <- String_map.add name source st.sources;
  name

let named st find add namer key source st_map set =
  match find key st_map with
  | Some name -> name
  | None ->
      let name = mint st namer source in
      set (add key name st_map);
      name

let var_name st v =
  named st Var_map.find_opt Var_map.add st.value_names v (Source.Var v) st.vars (fun m ->
      st.vars <- m)

let func_name st f =
  named st Func_map.find_opt Func_map.add st.func_names f (Source.Func f) st.funcs (fun m ->
      st.funcs <- m)

let region_name st r =
  named st Region_map.find_opt Region_map.add st.region_names r (Source.Region r) st.regions
    (fun m -> st.regions <- m)

let borrows v = Core_type.borrows (Core_name.var_type v)

(* The leaf type of a constant that can borrow; [None] for a scalar. *)
let constant_leaf (c : Core_ir.constant) : Core_type.leaf option =
  match c with
  | Integer _ | Float _ | Bool _ | Char _ -> None
  | Constructed { constructor; payload = _ } -> Some (Datatype constructor.datatype)
  | Object { object_id = _; object_type } -> Some object_type

let operand_leaf (o : Core_ir.operand) =
  match o with Var v -> Some (Core_name.var_type v) | Constant c -> constant_leaf c

(* A borrowing position of a type: its number, its mark, and the type of
   the function value it holds, if it holds one. *)
type position = { index : int; mark : Core_type.mark; holds : string option }

let rec positions st marked =
  List.concat
    (List.mapi
       (fun i (leaf, mark) ->
         match leaf with
         | Some leaf when Core_type.borrows leaf ->
             let holds =
               match leaf with
               | Core_type.Function f -> Some (function_type st f)
               | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
               | Owner | Writer ->
                   None
             in
             [ { index = i + 1; mark; holds } ]
         | Some _ | None -> [])
       marked)

(* The rows of a function type named [id]. *)
and type_rows id ~region ~parameters ~results =
  let rows position ~mark ~holds =
    mark position.index position.mark
    :: Option.to_list (Option.map (holds position.index) position.holds)
  in
  (Row.Fntype id :: (if region then [ Row.Type_region id ] else []))
  @ List.concat_map
      (rows
         ~mark:(fun index mark -> Row.Type_param { type_ = id; index; mark })
         ~holds:(fun index of_ -> Row.Type_param_function { type_ = id; index; of_ }))
      parameters
  @ List.concat_map
      (rows
         ~mark:(fun index mark -> Row.Type_result { type_ = id; index; mark })
         ~holds:(fun index of_ -> Row.Type_result_function { type_ = id; index; of_ }))
      results

(* The symbol of the type with these positions: one for each distinct
   set of rows, printed when first named. *)
and intern st ~region ~parameters ~results =
  let key =
    String.concat "\n" (List.map Row.text (type_rows "" ~region ~parameters ~results))
  in
  match String_map.find_opt key st.types with
  | Some id -> id
  | None ->
      let id = fresh st.type_names in
      st.types <- String_map.add key id st.types;
      st.type_rows <-
        List.rev_append (type_rows id ~region ~parameters ~results) st.type_rows;
      id

and function_type st (f : Core_type.function_type) =
  let marked leaves marks = List.map2 (fun leaf mark -> (Some leaf, mark)) leaves marks in
  let parameters = positions st (marked f.parameters f.marks.parameter_marks) in
  let results = positions st (marked f.results f.marks.result_marks) in
  intern st ~region:f.passes_region ~parameters ~results

let within st place site =
  Option.iter (fun block -> emit st (Within { site; block })) place.block

(* The value [v] of the function of [place], with its [function] row where
   it is a function value that is no closure; [lies] where its definition
   is a site of its own, which a call's result and a block's [out] are
   not. *)
let value_row st place v ~lies ~closure =
  let id = var_name st v in
  emit st (Value { id; fn = place.fn });
  if lies then within st place id;
  (match Core_name.var_type v with
  | Function f when not closure -> emit st (Function { value = id; type_ = function_type st f })
  | Function _ | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
  | Owner | Writer ->
      ());
  id

let closure_object st (c : Core_ir.constant) =
  match c with
  | Object { object_id; object_type = _ } -> (
      match
        List.find_opt
          (fun (o : Core_ir.constant_object) -> o.object_id = object_id)
          st.objects
      with
      | Some { contents = Closure code; _ } -> Some code
      | Some { contents = Elements _ | Construction _ | Singleton _ | Byte_string _; _ } | None ->
          None)
  | Integer _ | Float _ | Bool _ | Char _ | Constructed _ -> None

(* The value an operand stands for, or [None] for a data leaf.  A
   borrowing constant is a value of its own at each use, made from
   nothing ([standalone]); a closure object also has its [closure] row,
   so a direct call may take its environment from it. *)
let operand_value st place (o : Core_ir.operand) =
  match o with
  | Var v -> if borrows v then Some (var_name st v) else None
  | Constant c -> (
      match constant_leaf c with
      | Some leaf when Core_type.borrows leaf ->
          let id = mint st st.value_names (Source.Site place.site) in
          emit st (Value { id; fn = place.fn });
          within st place id;
          emit st (Standalone id);
          (match (closure_object st c, leaf) with
          | Some code, Function f ->
              emit st (Closure { value = id; code = func_name st code; type_ = function_type st f })
          | None, Function f -> emit st (Function { value = id; type_ = function_type st f })
          | _, (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
                | Vector _ | Owner | Writer)
            ->
              ());
          Some id
      | Some _ | None -> None)

(* The type of the callback of a scoped call, said to be one, once. *)
let scoped_type st (callback : Core_ir.operand) =
  match operand_leaf callback with
  | Some (Function f) ->
      let type_ = function_type st f in
      if not (String_set.mem type_ st.scoped) then begin
        st.scoped <- String_set.add type_ st.scoped;
        st.type_rows <- Scoped type_ :: st.type_rows
      end
  | Some (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner
         | Writer) | None ->
      invalid_arg "Locality_facts: a callback is a function value"

let borrowing_value st place operand =
  match operand_value st place operand with
  | Some value -> value
  | None -> invalid_arg "Locality_facts: an operand of a borrowing type"

let region_allocation st id region = emit st (Region_alloc { value = id; region = region_name st region })

let allocation st id (placement : Core_ir.placement) =
  match placement with
  | Heap -> emit st (Heap_alloc id)
  | In region -> region_allocation st id region

let store st place ~target value =
  let id = mint st st.store_names (Source.Site place.site) in
  emit st (Store { id; fn = place.fn; target; value });
  within st place id

(* A call of [target] with its operands, at [place], defining [defined]. *)
let call st place ~tail ~target ~environment ~region ~arguments ~defined =
  let id = mint st st.call_names (Source.Site place.site) in
  emit st (Call { id; fn = place.fn });
  emit st (target id);
  Option.iter (fun value -> emit st (Call_env { call = id; value })) environment;
  Option.iter
    (fun r -> emit st (Call_region { call = id; region = region_name st r }))
    region;
  List.iteri
    (fun i operand ->
      Option.iter
        (fun value -> emit st (Call_arg { call = id; index = i + 1; value }))
        (operand_value st place operand))
    arguments;
  within st place id;
  if tail then emit st (Tail id);
  List.iteri
    (fun i v ->
      if borrows v then
        let value = value_row st place v ~lies:false ~closure:false in
        emit st (Call_result { call = id; index = i + 1; value }))
    defined

(* The type a call's operands and defined leaves give, with these marks
   on its arguments and on each of its results. *)
let call_type st ~region ~marks ~arguments ~results ~defined =
  let parameters =
    positions st (List.map2 (fun operand mark -> (operand_leaf operand, mark)) arguments marks)
  in
  let results =
    positions st (List.map2 (fun v mark -> (Some (Core_name.var_type v), mark)) defined results)
  in
  intern st ~region ~parameters ~results

(* A function read through a type, named [fn], with its rows [rows fn]
   printed once. *)
let through_type st fn rows =
  if not (String_set.mem fn st.natives) then begin
    st.natives <- String_set.add fn st.natives;
    st.native_rows <- rows fn @ (Row.Fn fn :: st.native_rows)
  end

(* Whether the primitive [named] takes a region, and the marks typing
   states on its type: one for each component of its parameter that is
   no region, or one for a parameter of any other type, and one for its
   result.  A primitive marks each such position as a whole. *)
let primitive_marks named =
  let refuse () = invalid_arg ("Locality_facts: the marks of " ^ Primitive.name named) in
  let type_ = (Initial.primitive_scheme named).body in
  let whole marks =
    match Types.marks_view marks with Whole mark -> mark | Per_component _ -> refuse ()
  in
  match (Types.revealed_view type_, Types.function_marks type_) with
  | Function { domain; range = _ }, Some (parameter, result) ->
      let components =
        match Types.revealed_view domain with
        | Tuple components -> components
        | Variable _ | Record _ | Function _ | Constructed _ -> [ domain ]
      in
      let marks =
        match Types.marks_view parameter with
        | Whole mark -> List.map (fun _ -> mark) components
        | Per_component parts -> List.map whole parts
      in
      let operand_marks =
        List.filter_map
          (fun (component, mark) -> if Types.is_region component then None else Some mark)
          (List.combine components marks)
      in
      (List.exists Types.is_region components, operand_marks, whole result)
  | (Variable _ | Tuple _ | Record _ | Constructed _ | Function _), _ -> refuse ()

(* The name of a primitive as a symbol: that of an operation of a device is
   written with dots. *)
let symbol_of name = String.map (function '.' -> '_' | c -> c) name

(* A direct call of the primitive [named], a native function read
   through the marks of its type: [operands] holds the operands of each
   component of its parameter that is no region, in order, each marked
   as its component is, and [region] the region it is passed, exactly
   when its type takes one.  One native function for each primitive and
   type. *)
let native st place ~tail ~defined ?region named operands =
  let takes_region, operand_marks, result = primitive_marks named in
  if takes_region <> Option.is_some region then
    invalid_arg ("Locality_facts: the region of " ^ Primitive.name named);
  let marks =
    List.concat
      (List.map2 (fun mark group -> List.map (fun _ -> mark) group) operand_marks operands)
  in
  let arguments = List.concat operands in
  let results = List.map (fun _ -> result) defined in
  let type_ = call_type st ~region:(Option.is_some region) ~marks ~arguments ~results ~defined in
  let fn = symbol_of (Primitive.name named) ^ "_" ^ type_ in
  through_type st fn (fun fn -> [ Row.Native { fn; type_ } ]);
  call st place ~tail
    ~target:(fun call -> Row.Direct { call; callee = fn })
    ~environment:None ~region ~arguments ~defined

(* Of the primitives on arrays and vectors, the one at the type of the
   object [operand]. *)
let on_object operand ~array ~vector : Primitive.named =
  match operand_leaf operand with
  | Some (Array _) -> array
  | Some (Vector _) -> vector
  | Some (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Owner | Writer
          | Function _) | None ->
      invalid_arg "Locality_facts: an element operation on no array or vector"

let rec block st place (b : Core_ir.block) =
  let rec bindings = function
    | [] -> ()
    | binding :: rest ->
        let tail =
          place.tail && One_continuation.passes_position ~rest binding ~result:b.result
        in
        computation st place ~tail binding;
        bindings rest
  in
  bindings b.bindings

(* The blocks [c] holds, each at its place: a guard is never the last
   thing done, a rule's body is where the match is, and a region body is
   the last thing of its region block. *)
and nested st place ~tail (c : Core_ir.computation) =
  let inside =
    match c with
    | Region_block { region; limit = _; body = _ } -> Some (region_name st region)
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
    | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _
    | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
    | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ ->
        place.block
  in
  List.iter
    (fun ((role : Core_tree.role), sub) ->
      let place =
        match role with
        | Guard | Tree_block -> { place with tail = false }
        | Body -> { place with tail }
        | Region_body -> { place with block = inside; tail = true }
      in
      block st place sub)
    (Core_tree.sub_blocks c)

and computation st place ~tail ({ defined; computation = c; span } : Core_ir.binding) =
  let place = { place with site = span } in
  let native_giving defined = native st place ~tail ~defined in
  let native ?region named operands = native_giving defined ?region named operands in
  match c with
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Load_window _
  | Reverse_bytes _ | Check_field _ | Build { place = Appended_to _; _ }
  | Build_step (Reserve _ | Copy _ | Put _) | Message_step (Device_call _) ->
      List.iter
        (fun v ->
          if borrows v then
            emit st (Standalone (value_row st place v ~lies:true ~closure:false)))
        defined
  | Call { callee; region; arguments; contract = None } ->
      call st place ~tail
        ~target:(fun call -> Row.Direct { call; callee = func_name st callee })
        ~environment:None ~region ~arguments ~defined
  (* What a client of an opaque signature calls: one function for each
     code and contract, read through the contract's type, with the code
     held to that type. *)
  | Call { callee; region; arguments; contract = Some marks } ->
      let type_ =
        call_type st ~region:(Option.is_some region) ~marks:marks.parameter_marks ~arguments
          ~results:marks.result_marks ~defined
      in
      let code = func_name st callee in
      let fn = code ^ "_" ^ type_ in
      through_type st fn (fun fn -> [ Row.Ascribed { fn; code; type_ } ]);
      call st place ~tail
        ~target:(fun call -> Row.Direct { call; callee = fn })
        ~environment:None ~region ~arguments ~defined
  | Call_with_environment { callee; region; environment; arguments } ->
      let environment = Some (borrowing_value st place environment) in
      call st place ~tail
        ~target:(fun call -> Row.Direct { call; callee = func_name st callee })
        ~environment ~region ~arguments ~defined
  | Call_value { callee; applied = _; region; arguments } ->
      let target = borrowing_value st place callee in
      call st place ~tail
        ~target:(fun call -> Row.Indirect { call; target })
        ~environment:None ~region ~arguments ~defined
  | Scoped_call { operation; need = _; device; arguments; callback } ->
      scoped_type st callback;
      native (Device_operation operation)
        ([ device ] :: List.map (fun argument -> [ argument ]) arguments @ [ [ callback ] ])
  | Fn { code; placement; captures } ->
      List.iter
        (fun v ->
          let id = value_row st place v ~lies:true ~closure:true in
          (match Core_name.var_type v with
          | Function f ->
              emit st
                (Closure { value = id; code = func_name st code; type_ = function_type st f })
          | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
          | Vector _ | Owner | Writer ->
              invalid_arg "Locality_facts: a closure is a function value");
          (match (placement, captures) with
          | Heap, [] -> emit st (Standalone id)
          | Heap, _ :: _ | In _, _ -> allocation st id placement);
          List.iteri
            (fun i operand ->
              Option.iter
                (fun value -> emit st (Capture { closure = id; index = i + 1; value }))
                (operand_value st place operand))
            captures)
        defined
  | Construct { constructor; placement; payload } ->
      List.iter
        (fun v ->
          if borrows v then begin
            let id = value_row st place v ~lies:true ~closure:false in
            let fields = List.filter_map (operand_value st place) payload in
            (* A value that is no object has nowhere to be placed: a
               region named on it would vanish from the print. *)
            match
              (Layout.placement st.layout constructor.datatype constructor.index, placement)
            with
            | Object_built, _ ->
                allocation st id placement;
                List.iter (fun part -> relate st (Part { whole = id; part })) fields
            | (Image_singleton | In_slots), In _ ->
                invalid_arg "Locality_facts: a value that is no object placed in a region"
            | Image_singleton, Heap -> emit st (Standalone id)
            | In_slots, Heap -> (
                match fields with
                | [] -> emit st (Standalone id)
                | _ :: _ -> List.iter (fun from -> relate st (Flow { from; to_ = id })) fields)
          end)
        defined
  | Build { place = Made { placement; string = _ }; length = _; fields = _ }
  | Build_step (Seal { placement }) ->
      (* The object holds bits alone, and only its owner leaf borrows. *)
      List.iter
        (fun v ->
          if borrows v then
            allocation st (value_row st place v ~lies:true ~closure:false) placement)
        defined
  | New_ref { placement; contents } ->
      List.iter
        (fun v ->
          let target = value_row st place v ~lies:true ~closure:false in
          allocation st target placement;
          List.iter
            (fun operand -> Option.iter (store st place ~target) (operand_value st place operand))
            contents)
        defined
  | Write_ref { ref; leaf = _; value } ->
      Option.iter
        (fun value -> store st place ~target:(borrowing_value st place ref) value)
        (operand_value st place value)
  | Read_ref { ref; leaf = _ } -> native Deref [ [ ref ] ]
  | New_array { placement = Placed Heap; length; initial } ->
      native Array_make [ [ length ]; initial ]
  | New_array { placement = Placed (In region) | Checked region; length = _; initial } ->
      (* An array in a region holds its initial element as a ref placed
         there holds its contents, and the option a checked one gives
         has the array's origin. *)
      List.iter
        (fun v ->
          let target = value_row st place v ~lies:true ~closure:false in
          region_allocation st target region;
          List.iter
            (fun operand -> Option.iter (store st place ~target) (operand_value st place operand))
            initial)
        defined
  | New_zeroed_array { placement = Heap; length; element = _ } -> native Array_zeroed [ [ length ] ]
  | New_zeroed_array { placement = In region; length; element = _ } ->
      native ~region Array_zeroed_in [ [ length ] ]
  | Freeze operand -> native Freeze [ [ operand ] ]
  | Message_step (Send { destination = To_process { slot; generation }; message = _; value }) ->
      native Process_send [ [ slot; generation ]; value ]
  | Message_step (Send { destination = To_service service; message = _; value }) ->
      native Service_send [ [ service ]; value ]
  | Message_step (Receive { placement; message; origin }) -> (
      (* The mailbox has no leaf, and where the message came from is part of
         what the primitive gives where the program reads it. *)
      let count = List.length message.leaves + Option.fold ~none:0 ~some:(fun _ -> 1) origin in
      let received = List.filteri (fun index _ -> index < count) defined in
      let receive form : Primitive.named =
        Process_receive { form; origin = Option.is_some origin }
      in
      match placement with
      | Heap -> native_giving received (receive Waiting) [ [] ]
      | In region -> native_giving received ~region (receive Into_region) [ [] ])
  | Message_step (Receive_by { deadline; closes; message; origin; given }) ->
      (* As for a receive; what says that a message came borrows nothing. *)
      let count =
        match given with
        | Whole_option -> 1
        | Beside_message ->
            1 + List.length message.leaves + Option.fold ~none:0 ~some:(fun _ -> 1) origin
      in
      let received = List.filteri (fun index _ -> index < count) defined in
      let (form : Primitive.receive_form), named =
        match closes with
        | None -> (Until_instant, [])
        | Some token -> (Closing_target, [ [ token ] ])
      in
      native_giving received
        (Process_receive { form; origin = Option.is_some origin })
        (([] :: named) @ [ [ deadline ] ])
  | Message_step (Instant_after duration) -> native Time_due [ [ duration ] ]
  | Message_step (Sleep instant) -> native Process_sleep [ [ instant ] ]
  | Message_step (Timer { duration; repeats; message = _; value }) ->
      native
        (if repeats then Process_send_every else Process_send_after)
        [ []; [ duration ]; value ]
  | Message_step (Watch { device; message = _; value }) ->
      native Process_watch [ [ device ]; []; value ]
  | Message_step (Cancel token) -> native Process_cancel [ [ token ] ]
  | Message_step Expect -> native Reply_expect [ [] ]
  | Message_step (Reply { target; serial; message = _; value }) ->
      native Reply_send [ [ target; serial ]; value ]
  | Message_step Own_address -> native Process_self [ [] ]
  | Message_step (Service_address service) -> native Service_whereis [ [ service ] ]
  | Read_element { indexed; index; addend = _ } ->
      native (on_object indexed ~array:Array_sub ~vector:Vector_sub) [ [ indexed ]; [ index ] ]
  | Write_element { array; index; addend = _; value } -> native Array_update [ [ array ]; [ index ]; value ]
  | Length operand ->
      native (on_object operand ~array:Array_length ~vector:Vector_length) [ [ operand ] ]
  | Match { subjects; rules } ->
      let subjects = List.map (operand_value st place) subjects in
      let joined =
        List.map
          (fun v -> if borrows v then Some (value_row st place v ~lies:true ~closure:false) else None)
          defined
      in
      List.iter
        (fun ({ patterns; guard = _; body = _ } : Core_ir.rule) ->
          List.iter2 (bound st place) subjects patterns)
        rules;
      nested st place ~tail c;
      (* The results of the rules' bodies, which [nested] does not read:
         each joins the leaf the match defines at its position. *)
      List.iter
        (fun ({ patterns = _; guard = _; body } : Core_ir.rule) -> joining st place joined body)
        rules
  | Region_block { region; limit = _; body } ->
      let r = region_name st region in
      emit st (Block { id = r; fn = place.fn });
      within st place r;
      if tail then emit st (Tail r);
      nested st place ~tail c;
      (* The body's result, which [nested] does not read: each leaf is
         the inner value of a block result. *)
      let inside = { place with block = Some r; tail = true } in
      List.iteri
        (fun i (v, operand) ->
          if borrows v then
            match operand_value st inside operand with
            | Some value ->
                let out = value_row st place v ~lies:false ~closure:false in
                emit st (Block_result { block = r; index = i + 1; value; out })
            | None -> invalid_arg "Locality_facts: a block result of a borrowing type")
        (List.combine defined body.result)
  | Decide { joins; tree } ->
      let joins = Array.of_list joins in
      let joined =
        List.map
          (fun v -> if borrows v then Some (value_row st place v ~lies:true ~closure:false) else None)
          defined
      in
      let rec jumps (tree : Core_ir.tree) =
        match tree with
        | Jump { join; arguments } ->
            List.iter2
              (fun var argument ->
                bound st place (operand_value st place argument)
                  (Core_ir.Pat_bind { var; pattern = Pat_wildcard }))
              joins.(join).join_parameters arguments
        | Test { test = _; pass; fail } -> jumps pass; jumps fail
        | Step { step = _; gives = _; next } -> jumps next
        | Switch _ | Guard _ ->
            invalid_arg "Locality_facts: a match compiled before the locality rules"
      in
      jumps tree;
      nested st place ~tail c;
      Array.iter (fun (join : Core_ir.join) -> joining st place joined join.join_body) joins

(* The results of [body], each flowing to the value of [joined] at its
   position, where that is one the rules follow. *)
and joining st place joined (body : Core_ir.block) =
  List.iter2
    (fun join operand ->
      match (join, operand_value st place operand) with
      | Some to_, Some from -> relate st (Flow { from; to_ })
      | Some _, None | None, _ -> ())
    joined body.result

(* A [flow] from the subject to each borrowing variable the pattern binds,
   at any depth: a field has the provenance of the whole. *)
and bound st place subject (pattern : Core_ir.pattern) =
  match pattern with
  (* A bit pattern binds integers alone. *)
  | Pat_wildcard | Pat_constant _ | Pat_length _ | Pat_bits _ -> ()
  | Pat_constructor { constructor = _; payload } -> List.iter (bound st place subject) payload
  | Pat_bind { var; pattern } ->
      (match subject with
      | Some from when borrows var ->
          let to_ = value_row st place var ~lies:true ~closure:false in
          relate st (Flow { from; to_ })
      | Some _ | None -> ());
      bound st place subject pattern

(* A function's rows: its parameters (its own with their marks; a captured
   one as an unmarked parameter of direct code, or an environment slot of
   closure code, with its known code), its body, its results. *)
let func st (f : Core_ir.func) =
  let fn = func_name st f.name in
  emit st (Fn fn);
  Option.iter (fun r -> emit st (Region_param { fn; id = region_name st r })) f.region;
  let place = { fn; block = None; tail = true; site = Core_name.func_span f.name } in
  let own, captured =
    match Core_check.split_by_capture f f.parameters with
    | Some split -> split
    | None -> invalid_arg "Locality_facts: a function of the validated program"
  in
  List.iteri
    (fun i (v, mark) ->
      if borrows v then
        let value = value_row st place v ~lies:false ~closure:false in
        emit st (Param { fn; index = i + 1; value; mark }))
    (List.combine own f.marks.parameter_marks);
  let role = Core_check.role st.checked f.name in
  List.concat_map
    (fun ((capture : Core_ir.capture), vars) -> List.map (fun v -> (capture, v)) vars)
    (List.combine f.captured captured)
  |> List.iteri (fun k ((capture : Core_ir.capture), v) ->
         if borrows v then begin
           let value = value_row st place v ~lies:false ~closure:false in
           (match role with
           | Direct ->
               emit st (Param { fn; index = List.length own + k + 1; value; mark = Plain })
           | Closure -> emit st (Env { fn; index = k + 1; value }));
           Option.iter
             (fun code -> emit st (Known_code { value; code = func_name st code }))
             capture.known
         end);
  block st place f.body;
  List.iteri
    (fun i operand ->
      Option.iter
        (fun value -> emit st (Return { fn; index = i + 1; value }))
        (operand_value st place operand))
    f.body.result

type t = {
  rows : Row.t list;
  source : string -> Source.t option;
  holds_writer : Core_type.leaf -> bool;
}

(* Whether a value of [leaf] holds a writer.  [read] are the instances already
   met, each read once however many constructors hold it. *)
let holds_writer layout leaf =
  let declared datatype =
    List.find
      (fun (d : Core_ir.datatype_declaration) -> Core_type.same_datatype d.declared datatype)
      (Layout.declarations layout)
  in
  let read = ref [] in
  let rec holds (leaf : Core_type.leaf) =
    match leaf with
    | Writer -> true
    | Integer _ | Float _ | Bool | Char | Owner | Function _ -> false
    | Ref held | Array held | Vector held -> List.exists holds held
    | Datatype datatype ->
        (not (List.exists (Core_type.same_datatype datatype) !read))
        && begin
             read := datatype :: !read;
             List.exists
               (fun (c : Core_ir.constructor_declaration) -> List.exists holds c.payload_types)
               (declared datatype).constructors
           end
  in
  holds leaf

let facts layout checked : t =
  let program = Core_check.program checked in
  let namer prefix = { prefix; next = 0 } in
  let st =
    {
      layout;
      checked;
      objects = program.objects;
      value_names = namer "v";
      func_names = namer "f";
      region_names = namer "r";
      call_names = namer "c";
      store_names = namer "s";
      type_names = namer "t";
      vars = Var_map.empty;
      funcs = Func_map.empty;
      regions = Region_map.empty;
      types = String_map.empty;
      natives = String_set.empty;
      sources = String_map.empty;
      type_rows = [];
      scoped = String_set.empty;
      native_rows = [];
      rows = [];
      related = String_set.empty;
    }
  in
  List.iter (fun (f : Core_ir.func) -> ignore (func_name st f.name)) program.functions;
  List.iter (func st) program.functions;
  let sources = st.sources in
  {
    rows = List.rev st.type_rows @ List.rev st.native_rows @ List.rev st.rows;
    source = (fun symbol -> String_map.find_opt symbol sources);
    holds_writer = holds_writer layout;
  }

let rows layout checked = (facts layout checked).rows

let text rows = List.map (fun row -> Row.text row ^ "\n") rows |> String.concat ""
let print layout checked = text (rows layout checked)
