(* Lower: the core program from the typed tree, one function instance at a
   time.

   Data flow.  Which variables of enclosing functions each code must take as
   parameters is settled before (Mono.captures).  [program] lowers each
   instance in Mono's order ([lower_function]): an expression
   lowers into the bindings of the block being built and answers the
   operands of its leaves ([lower_exp]); a pattern lowers to one core
   pattern for each leaf and the variables it binds ([lower_pat]).
   Every capture leaves lowering not known and every application of a
   function value a call through it; last, Known_closures marks the
   captures and makes direct the calls it derives from the whole program,
   so no instance's lowering decides what another's sites pass.

   Invariants.  The environment maps each source variable in scope to the
   operands of its leaves, or, for a parameter given code and wherever nested
   code captures it, to that code and the operands it holds, so a variable
   bound to a variable or a constant costs no binding. Every type is spread by
   Mono's lookup at the instance being lowered. A [while] becomes a function
   lowered inside the same instance, its variables taken as parameters as a
   nested function's are. A region is a name with no leaf: every operation
   that names one names the innermost region open where it is lowered, a call
   passes it exactly where its callee's type passes one, and code takes a
   region parameter exactly where its type passes one, a loop function where
   its body names the region open around it.

   Failure.  A refusal of the program raises [Refused], which [program]
   answers as an error; a state Mono or the match check already excluded
   stops with Internal_error. *)

type reason =
  | Constant_too_large
  | Kind_not_handed of Device_kind.call
  | Ref_pattern
  | Function_constant
  | Placement_without_object of { constructor : string; datatype : string }

type error = { reason : reason; span : Span.t }

exception Refused of error

let max_constant_nodes = Mono.max_constant_nodes

let refuse reason span = raise (Refused { reason; span })

let describe_error error =
  match error.reason with
  | Constant_too_large ->
      Printf.sprintf
        "the top-level values used up to this one hold more than %d \
         constants, more than a program's top-level values may hold"
        max_constant_nodes
  | Ref_pattern -> "a ref pattern is not compiled yet"
  | Kind_not_handed call ->
      Printf.sprintf
        "%s can never run: no process class of the app is handed a device of the kind \
         %s, which an entry takes in a record, as in fun main ({device : %s}, self) = ..."
        (Device_kind.spelled call) call.kind call.kind
  | Function_constant ->
      "this top-level value holds a function that 0.1 cannot write as a \
       constant: a partial application, a fun declared inside a let or a \
       function, a fn that reads a binder of a let or of a function around \
       it, or a fn that a function's body made; a function in a top-level \
       value compiles only as a top-level fun, a constructor, a primitive or \
       a fn that reads no binder but top-level ones, so write a top-level fun \
       instead"
  | Placement_without_object { constructor; datatype } ->
      Printf.sprintf
        "`%s` of the datatype instance %s builds no object: its values fill \
         slots or are one object of the image, so they have no storage of \
         their own and need no placement; write the expression without `at`"
        constructor datatype

(* Maps over the core program's variables, beside [Var_map] over the
   source's. *)
module Core_var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_map = Map.Make (Value_var)
module Var_set = Set.Make (Value_var)

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

(* Lowering *)

(* What a constant object is written for: a vector, a constructed value
   or a function value of the evaluator, by its stamp (Value), which is
   its identity, or an image singleton, by its
   constructor's number.  One vector or constructed value, however many
   paths reach it, is one object at each type it is written at, and two
   equal ones the program built apart stay two; a singleton is one object
   at each type, however the program built it; a closure that captures
   nothing is one object for its code.  Where a top-level value holds
   function values (Mono.constant), a closure of a known function is one
   object for the instance it calls, one of a constructor or a primitive
   one for the evaluator's function value (its stamp) at each type, and a
   construction or a vector holding them one for the [number] Mono gave
   it, one for each split of its type among type variables. *)
type source =
  | Evaluated of int
  | Singleton of int
  | Closure_code of Core_name.func
  | Function_code of Core_name.func
  | Holding of int
  | Owner_bytes of Bit_string.owner

module Object_table = Hashtbl.Make (struct
  type t = Core_type.leaf * source

  let equal (leaf, source) (leaf', source') =
    (match (source, source') with
    (* Every view cut from one owner names one object; owners built apart
       are apart, and the literals of one text are one. *)
    | Owner_bytes owner, Owner_bytes owner' -> Bit_string.same_owner owner owner'
    | Evaluated stamp, Evaluated stamp' -> Int.equal stamp stamp'
    | Singleton index, Singleton index' -> Int.equal index index'
    | Closure_code code, Closure_code code' -> Core_name.same_func code code'
    | Function_code callee, Function_code callee' ->
        Core_name.same_func callee callee'
    | Holding number, Holding number' -> Int.equal number number'
    | ( ( Evaluated _ | Singleton _ | Closure_code _ | Function_code _
        | Holding _ | Owner_bytes _ ),
        _ ) ->
        false)
    && Core_type.equal leaf leaf'

  (* The leaf and a number the source holds, never a value's structure,
     so the objects of a large value, and one object at many types,
     spread over the buckets. *)
  let hash (leaf, source) =
    Hashtbl.hash
      ( Core_type.hash leaf,
        match source with
        | Evaluated stamp -> stamp
        | Singleton index -> index
        | Closure_code code -> Hashtbl.hash (Core_name.func_text code)
        | Function_code callee -> Hashtbl.hash (Core_name.func_text callee)
        | Holding number -> number
        | Owner_bytes owner -> Bit_string.hash_owner owner )
end)

(* The constant objects written so far: the number each got, and the
   objects, last first, so that each object follows the ones its
   contents reference. *)
type objects = {
  ids : int Object_table.t;
  mutable written : Core_ir.constant_object list;
}

type processes = {
  messages : App_messages.t option;
  services : string list;
  needs : string list;
}

let no_processes = { messages = None; services = []; needs = [] }

type state = {
  processes : processes;
  names : Core_name.supply;
  authority : Core_name.authority;
  mono : Mono.t;
  captures : Captures.t;
  values : Value.t Var_map.t;
  constant_nodes : int ref;
      (* the constant nodes the uses of top-level values may still make,
         all uses of the program together *)
  objects : objects;
  declarations : Core_ir.datatype_declaration Datatype_map.t;
  mutable inner_functions : Core_ir.func list;
      (* the functions of the [while] loops and the codes of the [fn]s of
         the instance being lowered, last first *)
  mutable held_by_codes : (Core_name.func * Core_ir.operand list) list;
      (* what each code lowered as an argument holds, until the call that
         gives it passes that, the last lowered first *)
}

(* A variable of a polymorphic local [val] at one of its value
   instances. *)
module Instance_var_map = Map.Make (struct
  type t = Value_var.t * int

  let compare (a, i) (b, j) =
    match Value_var.compare a b with 0 -> Int.compare i j | order -> order
end)

(* What a source variable in scope is bound to: the operands of its leaves,
   or, for a parameter its function is given code for, that code, with the
   operands of what the code holds; nested code that captures the variable
   binds it alike.  A variable that holds code has no operand of its own: it is
   applied, passed on by its function to itself, or taken by nested code as what
   the code holds, and any other use of it stops the build ([read_operands]). *)
type bound =
  | Operands of Core_ir.operand list
  | Code of { code : Mono.given_code; held : Core_ir.operand list }

(* [place]: where the code being lowered stands, the body of the function
   instance being lowered or a value instance's definition in it, the one
   input to every question asked of Mono about its types and uses; [env]:
   what each source variable in scope is bound to;
   [instance_env]: the operands of each variable of a polymorphic local [val] in
   scope, at each of its value instances (by Mono.value_number);
   [innermost]: the innermost region open, the nearest enclosing region
   block of the code being lowered or else the region it takes (a loop's
   own region inside a loop), if any. *)
type cx = {
  state : state;
  place : Mono.place;
  env : bound Var_map.t;
  instance_env : bound Instance_var_map.t;
  innermost : open_region option;
}

(* An open region, and whether an operation lowered inside it has named
   it, which decides whether a loop function standing in it takes it. *)
and open_region = { region : Core_name.region; mutable named : bool }

(* The bindings of the block being built, last first. *)
type builder = { mutable rev_bindings : Core_ir.binding list }

let block build : Core_ir.block =
  let builder = { rev_bindings = [] } in
  let result = build builder in
  { bindings = List.rev builder.rev_bindings; result }

let emit builder binding =
  builder.rev_bindings <- binding :: builder.rev_bindings

let leaves cx span ty = Mono.leaves cx.state.mono cx.place span ty

let signature cx span ty ~arguments =
  Mono.signature cx.state.mono cx.place span ty ~arguments

let fresh cx name span leaf = Core_name.var cx.state.names name leaf span

let opening region = { region; named = false }

(* The region an operation at [span] names: the innermost open, as typing
   requires of every region name written. *)
let innermost cx span =
  match cx.innermost with
  | Some opened ->
      opened.named <- true;
      opened.region
  | None -> Internal_error.at span "a region named where none is open"

(* The region a call at [span] passes: the innermost open where the
   callee's type passes one, and none elsewhere. *)
let passed_region cx span (callee : Core_type.function_type) =
  if callee.passes_region then Some (innermost cx span) else None

(* The function type of the function value [callee]. *)
let value_type span (callee : Core_ir.operand) : Core_type.function_type =
  let leaf : Core_type.leaf =
    match callee with
    | Var var -> Core_name.var_type var
    | Constant (Object { object_type; object_id = _ }) -> object_type
    | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
        Internal_error.at span "a call through a scalar"
  in
  match leaf with
  | Function function_type -> function_type
  | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
  | Vector _ | Owner | Writer ->
      Internal_error.at span "a call through what is no function value"

(* The region parameter of code whose closures or calls have type
   [signature]: a fresh region exactly where that type passes one. *)
let region_parameter cx span (signature : Core_type.function_type) =
  if signature.passes_region then Some (Core_name.region cx.state.authority cx.state.names Parameter span)
  else None

(* [cx] entering the body of code of its own: [env] the operands of the
   variables it sees and [innermost] the region it may take.  No value
   instance and no region of the code around it is in scope, so a [fn],
   a [fun] or a loop names no region but the one it takes. *)
let entered cx ~env ~innermost =
  { cx with env; instance_env = Instance_var_map.empty; innermost }

let operands vars = List.map (fun var -> Core_ir.Var var) vars

(* Fresh variables for [leaves], defined by [computation]. *)
let define cx builder name span leaves computation =
  let defined = List.map (fresh cx name span) leaves in
  emit builder { Core_ir.defined; computation; span };
  operands defined

(* The array of zeros of [length] elements at [placement], whose element
   is that of the array type [result] gives. *)
let zeroed_array cx builder ~name (exp : Typed_tree.exp) result placement length =
  match (result : Core_type.leaf list) with
  | [ Array element ] ->
      define cx builder name exp.span result
        (Core_ir.new_zeroed_array cx.state.authority
          ~placement ~length ~element)
  | []
  | [ (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Vector _ | Owner
       | Writer | Function _) ]
  | _ :: _ :: _ ->
      Internal_error.at exp.span "an array of zeros of no array type"

let declaration state span datatype =
  match Datatype_map.find_opt datatype state.declarations with
  | Some declaration -> declaration
  | None -> Internal_error.at span "a datatype instance Mono did not declare"

(* What a function takes beside its own parameters: a captured variable, or a
   code it is given.  [names] is what its text calls it, the variable or the
   names its clauses give the one parameter, [bound] what they are bound to,
   and [parameters] each value passed for it with the parameters of its
   leaves: the variable, or what the code holds. *)
type taken = {
  names : Value_var.t list;
  bound : bound;
  parameters : (string * Core_name.var list) list;
}

(* Fresh parameters for what [code] holds. *)
let held_parameters cx (code : Mono.given_code) =
  List.map
    (fun ({ held_name; held_as; held_at; held_leaves } : Mono.held_value) ->
      (held_name, List.map (fresh cx held_as held_at) held_leaves))
    code.holds

let parameters_of taken =
  List.concat_map snd (List.concat_map (fun taken -> taken.parameters) taken)

(* [names] bound to [code], with fresh parameters for what it holds. *)
let code_taken cx names code =
  let parameters = held_parameters cx code in
  let held = operands (List.concat_map snd parameters) in
  { names; bound = Code { code; held }; parameters }

(* The captured variables [captured] as parameters: fresh variables for each
   one's leaves at the instance, named after it. *)
let capture_parameters cx captured =
  List.map
    (fun variable ->
      match Mono.code_in cx.place variable with
      | Some code -> code_taken cx [ variable ] code
      | None ->
          let span = Value_var.span variable in
          let ty =
            match Captures.binder_type cx.state.captures variable with
            | Some ty -> ty
            | None ->
                Internal_error.at span "a captured variable with no binder"
          in
          let name = Value_var.name variable in
          let vars = List.map (fresh cx name span) (leaves cx span ty) in
          {
            names = [ variable ];
            bound = Operands (operands vars);
            parameters = [ (name, vars) ];
          })
    captured

(* [env] with what [taken] binds. *)
let with_taken env taken =
  List.fold_left
    (fun env { names; bound; parameters = _ } ->
      List.fold_left (fun env name -> Var_map.add name bound env) env names)
    env taken

(* The captures a function records of [captured], each a captured value's
   name with the parameters that stand for its leaves.  A value of no
   leaf (a unit, a tuple of units) passes nothing and gets no record, so
   a function records no capture exactly when its closures capture no
   operand: every pass that asks whether a closure captures nothing gets
   the same answer whether it looks at the records or at the operands.
   A datatype leaf is one leaf, however few
   words it occupies, and always gets its record.  None is known to hold
   a closure here: Known_closures, run on the finished program, marks the
   ones every site passes a closure of one code. *)
let captures captured =
  List.filter_map
    (fun (variable, vars) ->
      match vars with
      | [] -> None
      | _ :: _ ->
          Some { Core_ir.variable; leaves = List.length vars; known = None })
    captured

(* [captures] of the variables of enclosing functions, as
   [capture_parameters] made them. *)
let enclosing_captures taken =
  captures (List.concat_map (fun taken -> taken.parameters) taken)

let lookup cx span var =
  match Var_map.find_opt var cx.env with
  | Some found -> found
  | None -> Internal_error.at span "a local variable out of scope"

(* The operands that code taking the variables [captured] is passed for them
   from [cx], in the order of the parameters [capture_parameters] makes of the
   same list, which is the order in which a code holds what it captures. *)
let pass_captures cx span captured =
  List.concat_map
    (fun var ->
      match lookup cx span var with
      | Operands found -> found
      | Code { code = _; held } -> held)
    captured

(* The operands of the leaves of a variable whose value is read. *)
let read_operands span = function
  | Operands found -> found
  | Code _ ->
      Internal_error.at span
        "a variable that holds code read other than by applying it"

(* Constants *)

let is_bool (con : Constructor.t) =
  match con.owner with
  | Builtin Bool -> true
  | Builtin
      ( Integer _ | Float _ | Char | String | List | Option | Result | Ref
      | Array | Vector | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ )
  | Declared _ ->
      false

let constructor_at cx span ty (con : Constructor.t) : Core_ir.constructor =
  match leaves cx span ty with
  | [ Datatype datatype ] -> { datatype; index = con.index }
  (* [ref] is the one constructor of an object: applied, it is a new ref
     (lowered before this is asked); matched, it is not compiled yet. *)
  | [ Ref _ ] -> refuse Ref_pattern span
  | []
  | [ (Integer _ | Float _ | Bool | Char | Array _ | Vector _ | Owner | Writer
       | Function _) ]
  | _ :: _ :: _ ->
      Internal_error.at span "a constructor not of a datatype instance"

(* The number of the constant object of type [leaf] written for [source],
   its [contents] made and the object written at its first use, after the
   objects the contents reference, so each object follows them. *)
let object_for state span leaf source contents =
  match Object_table.find_opt state.objects.ids (leaf, source) with
  | Some object_id -> object_id
  | None ->
      let contents = contents () in
      let object_id = Object_table.length state.objects.ids in
      Object_table.add state.objects.ids (leaf, source) object_id;
      state.objects.written <-
        { object_id; object_type = leaf; contents; span }
        :: state.objects.written;
      object_id

(* The stamp of the function value of a constructor or a primitive that
   Mono's walk found a top-level value holding. *)
let applied_stamp span (applied : Value.t) =
  match applied with
  | Function { stamp; _ } -> stamp
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
  | Array _ | Vector _ | Region _ | Writer _ | Process _ | Bit_string _ ->
      Internal_error.at span "an applied constant that is no function value"

(* Where the values of [constructor] lie, as layout places them. *)
let placement (state : state) (constructor : Core_ir.constructor) =
  Layout.placement (Mono.layout state.mono) constructor.datatype
    constructor.index

(* Whether a value of [datatype] has its constructor's number in its own slots,
   before the payload. *)
let numbered_in_slots (state : state) datatype =
  match Layout.representation (Mono.layout state.mono) datatype with
  | Enumeration -> true
  | Flat { tagged; payload = _ } -> tagged
  | Nullable _ | Boxed _ -> false

(* The image singleton of [constructor], an object of its datatype for
   which the constructor alone stands: its payload has no word, so the one
   value of its payload's types is never spelled out, however deep those
   types nest. *)
let singleton_object state span (constructor : Core_ir.constructor) :
    Core_ir.constant =
  let object_type : Core_type.leaf = Datatype constructor.datatype in
  Object
    {
      object_id =
        object_for state span object_type (Singleton constructor.index)
          (fun () -> Core_ir.Singleton constructor);
      object_type;
    }

(* The constant of [constructor] applied to the constants [payload ()]
   standing for [value], a value of the evaluator, placed where layout
   places the constructor's values:
   - in slots: its words;
   - an image singleton: that one object, however the program built it;
   - a built object: the constant object of [value], so that one value
     however many paths reach it is one object.
   With [nullary_construction] the only maker of a constant
   construction, and with [singleton_object] the only maker of a
   singleton. *)
let rec constructed_constant state span ~source
    (constructor : Core_ir.constructor) payload : Core_ir.constant =
  match placement state constructor with
  | In_slots -> Constructed { constructor; payload = payload () }
  | Image_singleton -> singleton_object state span constructor
  | Object_built ->
      let object_type : Core_type.leaf = Datatype constructor.datatype in
      Object
        {
          object_id =
            object_for state span object_type source
              (fun () -> Construction { constructor; payload = payload () });
          object_type;
        }

(* The constant of [constructor], which takes no payload: its words or its
   image singleton.  Layout builds an object only for a payload with
   words. *)
and nullary_construction state span (constructor : Core_ir.constructor) :
    Core_ir.constant =
  if not (List.is_empty (payload_types state span constructor)) then
    Internal_error.at span "a constructor with a payload as a nullary constant";
  match placement state constructor with
  | In_slots -> Constructed { constructor; payload = [] }
  | Image_singleton -> singleton_object state span constructor
  | Object_built ->
      Internal_error.at span "an object for a constructor of no payload"

(* The leaves of [constructor]'s payload. *)
and payload_types state span (constructor : Core_ir.constructor) =
  match
    List.nth_opt (declaration state span constructor.datatype).constructors
      constructor.index
  with
  | Some declared -> declared.payload_types
  | None -> Internal_error.at span "a constructor its datatype does not have"

(* A constructor of no payload as a constant: [true] and [false] are
   scalars, any other a construction. *)
let nullary_constant cx span ty (con : Constructor.t) : Core_ir.constant =
  if is_bool con then Bool (Constructor.equal con Constructor.bool_true)
  else nullary_construction cx.state span (constructor_at cx span ty con)

(* A value of the evaluator as the constants of its leaves: a tuple or a
   record is its fields in label order, which is the order of the leaves
   (Value). *)
let rec atoms (value : Value.t) =
  match value with
  | Record fields ->
      List.concat_map atoms (Iarray.to_list fields)
  | Integer _ | Float _ | Char _ | String _ | Constructed _ | Ref _ | Array _
  | Vector _ | Function _ | Region _ | Writer _ | Process _ | Bit_string _ ->
      [ value ]

(* The view an atom of a top-level value is, with where it was placed;
   none for any other atom. *)
let view_of (atom : Value.t) =
  match atom with
  | Bit_string { bits; home } | String { bits; home } -> Some (bits, home)
  | Integer _ | Float _ | Char _ | Record _ | Constructed _ | Ref _
  | Array _ | Vector _ | Function _ | Region _ | Writer _ | Process _ ->
      None

let held_view (constant : Mono.constant) =
  match constant with
  | Data atom -> view_of atom
  | Function _ | Construction _ | Elements _ -> None

(* Each of [atoms] with its leaves, cut in order from [leaves]: three for
   an atom [is_view] says is a view (Core_ir.view_leaves), one for any
   other. *)
let rec with_leaves span leaves atoms ~is_view =
  match atoms with
  | [] ->
      if List.is_empty leaves then []
      else Internal_error.at span "a top-level value of other leaves than its type"
  | atom :: atoms ->
      let count = if is_view atom then List.length Core_ir.view_leaves else 1 in
      if List.length leaves < count then
        Internal_error.at span "a top-level value of other leaves than its type";
      let own = List.filteri (fun index _ -> index < count) leaves in
      let rest = List.filteri (fun index _ -> index >= count) leaves in
      (own, atom) :: with_leaves span rest atoms ~is_view

(* One constant node more of [nodes], refused past them. *)
let charge_constant span nodes =
  decr nodes;
  if !nodes < 0 then refuse Constant_too_large span

(* The service of the class [class_name]: its number among the services. *)
let service_constant state span class_name : Core_ir.constant =
  match List.find_index (String.equal class_name) state.processes.services with
  | Some number -> Integer { integer = U32; value = Exact.of_int number }
  | None -> Internal_error.at span "a service of a class that the app has none for"

(* [nodes]: the constant nodes the program's uses of top-level values may
   still make, so values that make, over all their uses together, more
   than [max_constant_nodes] are refused as they are built.  A constant
   object's contents count once, and each reference to it one more, so a
   short source cannot multiply one large value by its uses. *)
let rec value_constant state span nodes (leaf : Core_type.leaf)
    (value : Value.t) : Core_ir.constant =
  charge_constant span nodes;
  match (leaf, value) with
  | Integer integer, Integer value -> Integer { integer; value }
  | Bool, Constructed { con; arg = None; _ } when is_bool con ->
      Bool (Constructor.equal con Constructor.bool_true)
  | Char, Char character -> Char character
  | Float format, Float pattern when Float_pattern.format pattern = format -> Float pattern
  | Datatype datatype, Constructed { con; arg; stamp; origin = _ } ->
      let constructor : Core_ir.constructor = { datatype; index = con.index } in
      constructed_constant state span ~source:(Evaluated stamp)
        constructor (fun () ->
          value_constants state span nodes
            (payload_types state span constructor)
            (match arg with None -> [] | Some arg -> atoms arg))
  | Vector element_leaves, Vector { elements; stamp; home } ->
      (match home with
      | Global -> ()
      | Local _ -> Internal_error.at span "a top-level vector placed in a region");
      Object
        {
          object_id =
            object_for state span leaf (Evaluated stamp) (fun () ->
                Elements
                  (List.map
                     (fun element ->
                       value_constants state span nodes element_leaves
                         (atoms element))
                     (Iarray.to_list elements :> Value.t list)));
          object_type = leaf;
        }
  | (Ref _ | Array _), _ ->
      (* Build-time evaluation stops at the creation of a ref or an array,
         so no top-level value holds one. *)
      Internal_error.at span "a top-level value holding a ref or an array"
  | _, (Bit_string _ | String _) ->
      (* [value_constants] gives a view its three leaves. *)
      Internal_error.at span "a view as one leaf"
  | _, Process (Class { class_name }) -> service_constant state span class_name
  | _, Process (Address _ | Mailbox _ | Device _ | Reply_target _) ->
      Internal_error.at span "a top-level value holding what only a process has"
  | _, Region _ ->
      (* Build-time evaluation stops at a region block. *)
      Internal_error.at span "a top-level value holding a region"
  | _, Writer _ ->
      (* A writer is lent to a program that runs. *)
      Internal_error.at span "a top-level value holding a writer"
  | Vector _, _ -> Internal_error.at span "a top-level value not of its type"
  | Function _, _ ->
      (* Mono's walk gives every function value apart (Mono.constant). *)
      Internal_error.at span "a function value among a top-level value's data"
  | ( (Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer),
      ( Integer _ | Float _ | Char _ | Record _ | Constructed _
      | Ref _ | Array _ | Vector _ | Function _ ) ) ->
      Internal_error.at span "a top-level value not of its type"

(* The constants of [atoms], one atom of a value for each of [leaves], a
   view for three. *)
and value_constants state span nodes leaves atoms =
  List.concat_map
    (fun (leaves, (atom : Value.t)) ->
      match (view_of atom, leaves) with
      | Some (bits, home), _ -> view_constants state span nodes bits home
      | None, [ leaf ] -> [ value_constant state span nodes leaf atom ]
      | None, ([] | _ :: _ :: _) ->
          Internal_error.at span "a top-level value of other leaves than its type")
    (with_leaves span leaves atoms ~is_view:(fun atom ->
         Option.is_some (view_of atom)))

(* A view a top-level value holds, as the constants of its three leaves
   (Core_ir.view_leaves): its owner, the one byte string object that every
   view cut from the same owner names, and its bit offset and bit length
   in it.  The owner counts one constant node, as each reference to an
   object does. *)
and view_constants state span nodes bits (home : Value.origin) :
    Core_ir.constant list =
  (match home with
  | Global -> ()
  | Local _ -> Internal_error.at span "a top-level bytes value placed in a region");
  charge_constant span nodes;
  owned_view state span bits

(* The constants of the three leaves of [bits], a view of the byte string
   object that holds its whole owner. *)
and owned_view state span bits : Core_ir.constant list =
  let owner = Bit_string.owner bits in
  (* every bit position of the owner fits the [int] of an offset *)
  if Bit_string.owner_size owner > Int32.to_int Int32.max_int / 8 then
    refuse Constant_too_large span;
  let int value : Core_ir.constant =
    Integer { integer = I32; value = Exact.of_int value }
  in
  [
    Object
      {
        object_id =
          object_for state span Owner (Owner_bytes owner) (fun () ->
              Byte_string (Bit_string.owner_bytes owner));
        object_type = Owner;
      };
    int (Bit_string.at bits);
    int (Bit_string.length bits);
  ]

(* A literal as the constants of its leaves: a scalar, or a text's view of
   the one object of its bytes, so evaluating a literal builds nothing. *)
let literal_constants state span (literal : Typed_tree.literal) :
    Core_ir.constant list =
  match literal with
  | Integer_value { at; value } -> [ Integer { integer = at; value } ]
  | Char_value character -> [ Char character ]
  | Float_value pattern -> [ Float pattern ]
  | String_value text -> owned_view state span (Bit_string.of_text text)

(* Records and tuples *)

(* The types of the fields of a record or tuple type, by position
   (Typed_tree.position), which is the order of its leaves. *)
let field_types span ty =
  match Types.revealed_view ty with
  | Record fields ->
      List.map (fun (field : Types.field) -> field.field_ty) fields
  | Tuple components -> components
  | Variable _ | Constructed _ | Function _ ->
      Internal_error.at span "a field of a type with no fields"

(* [items] cut into consecutive runs of [counts]. *)
let rec split counts items =
  match counts with
  | [] -> []
  | count :: counts ->
      let run = List.filteri (fun index _ -> index < count) items in
      let rest = List.filteri (fun index _ -> index >= count) items in
      run :: split counts rest

(* Patterns *)

(* A pattern that binds and never fails: lowering binds it to the leaves
   without a match. *)
let rec simple (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_bind _ -> true
  | Pat_as { pat; _ } -> simple pat
  | Pat_tuple parts -> List.for_all simple parts
  | Pat_record fields ->
      List.for_all (fun { Typed_tree.value; _ } -> simple value) fields
  | Pat_literal _ | Pat_con _ | Pat_list _ | Pat_bits _ -> false

(* The pattern a record pattern gives the field at [position], if any:
   one with [...] leaves some out. *)
let field_pattern fields position =
  List.find_map
    (fun ({ label; value } : (Typed_tree.position, _) Typed_tree.field) ->
      if label = position then Some value else None)
    fields

(* [simple pat] bound to [found], the operands of its leaves. *)
let rec bind_simple cx env (pat : Typed_tree.pat) found =
  match pat.desc with
  | Pat_wildcard -> env
  | Pat_bind var -> Var_map.add var (Operands found) env
  | Pat_as { var; pat = inner } ->
      bind_simple cx (Var_map.add var (Operands found) env) inner found
  | Pat_tuple parts ->
      let counts =
        List.map
          (fun (part : Typed_tree.pat) ->
            List.length (leaves cx part.span part.ty))
          parts
      in
      List.fold_left2 (bind_simple cx) env parts (split counts found)
  | Pat_record fields ->
      let types = field_types pat.span pat.ty in
      let counts =
        List.map (fun ty -> List.length (leaves cx pat.span ty)) types
      in
      List.fold_left
        (fun env (position, run) ->
          match field_pattern fields position with
          | Some field -> bind_simple cx env field run
          | None -> env)
        env
        (List.mapi (fun position run -> (position, run)) (split counts found))
  | Pat_literal _ | Pat_con _ | Pat_list _ | Pat_bits _ ->
      Internal_error.at pat.span "a pattern that can fail bound without a match"

(* Fresh variables for the leaves of [simple pat], named after what binds
   them. *)
let rec pattern_vars cx (pat : Typed_tree.pat) =
  let named name ty =
    List.map (fresh cx name pat.span) (leaves cx pat.span ty)
  in
  match pat.desc with
  | Pat_bind var -> named (Value_var.name var) pat.ty
  | Pat_as { var; pat = { desc = Pat_wildcard; _ } } ->
      named (Value_var.name var) pat.ty
  | Pat_as { pat = inner; _ } -> pattern_vars cx inner
  | Pat_wildcard -> named "_" pat.ty
  | Pat_tuple parts -> List.concat_map (pattern_vars cx) parts
  | Pat_record fields ->
      List.concat
        (List.mapi
           (fun position ty ->
             match field_pattern fields position with
             | Some field -> pattern_vars cx field
             | None -> named "_" ty)
           (field_types pat.span pat.ty))
  | Pat_literal _ | Pat_con _ | Pat_list _ | Pat_bits _ ->
      Internal_error.at pat.span "parameters for a pattern that can fail"

let integer_constant integer value : Core_ir.operand =
  Constant (Integer { integer; value })

(* Which view the subject of the bit pattern [pat] is. *)
let view_type (pat : Typed_tree.pat) : Core_ir.view_type =
  match Types.revealed_view pat.ty with
  | Constructed { tycon = Builtin (Bytes | String); args = _ } -> Bytes_view
  | Constructed { tycon = Builtin Bits; args = _ } -> Bits_view
  | Constructed
      {
        tycon =
          Builtin
            ( Float _ | Bool | List | Option | Result | Ref | Array | Vector
            | Char | Integer _ | Pid | Mailbox | Service | Reply_to | Device | Kind _ )
          | Datatype _ | Abstract _;
        args = _;
      }
  | Variable _ | Function _ | Tuple _ | Record _ ->
      Internal_error.at pat.span "a bit pattern over other than a view"

(* The value of each constant, a top-level value of an integer type, that
   the sizes of [layout] name beside its binders, in the order they are
   written. *)
let size_constants cx (layout : Bit_pattern.t) =
  let constants (field : Bit_pattern.field) =
    let value var =
      match Var_map.find_opt var cx.state.values with
      | Some (Integer value) -> value
      | Some
          ( Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _ | Array _
          | Vector _ | Function _ | Region _ | Writer _ | Process _ | Bit_string _ )
      | None ->
          Internal_error.at field.format_span "a name of a bit pattern with no integer value"
    in
    let binder var =
      List.exists
        (fun (field : Bit_pattern.field) ->
          match field.term with
          | Bit_bind { var = bound; ty = _ } -> Value_var.equal bound var
          | Bit_skip | Bit_literal _ | Bit_pin _ -> false)
        layout.fields
    in
    match field.format with
    | Bit_run { size = Some size; run = _; max = _ } ->
        Bit_size.names size
        |> List.filter (fun var -> not (binder var))
        |> List.map (fun var -> (var, value var))
    | Bit_run { size = None; run = _; max = _ } | Bit_integer _ -> []
  in
  List.concat_map constants layout.fields

(* Integers *)

(* The least and the greatest value of [integer]. *)
let integer_bounds integer =
  let { Types.negative_limit; positive_limit } = Types.integer_range integer in
  let exact ~negative magnitude =
    match Integer_arithmetic.literal integer ~negative magnitude with
    | Some value -> value
    | None -> Internal_error.unlocated "an integer type's own bound"
  in
  (exact ~negative:true negative_limit, exact ~negative:false positive_limit)

(* The value of [integer] whose every bit is set: -1, or the greatest. *)
let every_bit integer = Integer_arithmetic.complement integer Exact.zero

(* The greatest count of bytes ENTER reads, the largest a word holds. *)
let greatest_count = Exact.of_unsigned_int64 0xFFFF_FFFFL

(* A region limit's value as the count of bytes ENTER reads, wrapping
   none: a negative value gives 0, which opens an empty region, and one
   above the greatest count gives that count, which opens what is left. *)
let count_of value =
  if Exact.compare value Exact.zero < 0 then Exact.zero
  else if Exact.compare value greatest_count > 0 then greatest_count
  else value

(* [~x] at an integer type: [0 - x], which faults where negation does. *)
let negation integer x : Core_ir.computation =
  Operation
    {
      operation = Arithmetic Subtract;
      at = Integer integer;
      left = integer_constant integer Exact.zero;
      right = x;
    }

(* Expressions *)

let bool_rules ~on_true ~on_false : Core_ir.rule list =
  [
    { guard = None; patterns = [ Pat_constant (Bool true) ]; body = block on_true };
    { guard = None; patterns = [ Pat_constant (Bool false) ]; body = block on_false };
  ]

(* [define] of one leaf. *)
let one_leaf cx builder name span leaf computation =
  match define cx builder name span [ leaf ] computation with
  | [ operand ] -> operand
  | [] | _ :: _ :: _ -> Internal_error.at span "a leaf defined as other than one"

(* Reading a view of whole bytes by the index of a byte.  A view's offset
   and length count bits and fit an [int], so no computation on an index
   inside the view leaves [int]. *)

let shifted cx builder name span operation operand =
  one_leaf cx builder name span (Integer I32)
    (Integer_operation
       { operation; at = I32; left = operand; right = integer_constant U32 (Exact.of_int 3) })

let byte_count cx builder span bits = shifted cx builder "size" span Shift_right_logical bits

let bit_count cx builder span bytes = shifted cx builder "bits" span Shift_left bytes

(* The elements of a view of [bits] bits, and the bits of [count] of them. *)
let element_count cx builder span (view : Core_ir.view_type) bits =
  match view with Bytes_view -> byte_count cx builder span bits | Bits_view -> bits

let element_bits cx builder span (view : Core_ir.view_type) count =
  match view with Bytes_view -> bit_count cx builder span count | Bits_view -> count

(* The reserve of a build of [length] bytes at [placement]. *)
let reserve cx builder span placement length =
  let length = bit_count cx builder span length in
  define cx builder "reserve" span [] (Core_ir.reserve cx.state.authority ~placement ~length)

(* The bit position in its owner of the element at [index] of a [view] that
   starts at bit [offset]. *)
let bit_position cx builder span view ~offset index =
  one_leaf cx builder "position" span (Integer I32)
    (Operation
       {
         operation = Arithmetic Add;
         at = Integer I32;
         left = offset;
         right = element_bits cx builder span view index;
       })

(* The last index at which [count] elements lie inside [size]: negative
   where there is none. *)
let last_index cx builder span size ~count =
  one_leaf cx builder "last" span (Integer I32)
    (Operation
       {
         operation = Arithmetic Subtract;
         at = Integer I32;
         left = size;
         right = integer_constant I32 (Exact.of_int count);
       })

(* [body], where [index] is from 0 to [last]; the fault [Bounds] where it is
   not, before anything of [body]. *)
let within ~name cx builder span result index ~last body =
  let where builder ordering right body =
    let test =
      define cx builder "inside" span [ Bool ]
        (Operation { operation = Ordering ordering; at = Integer I32; left = index; right })
    in
    define cx builder name span result
      (Match
         {
           subjects = test;
           rules =
             bool_rules ~on_true:body ~on_false:(fun builder ->
                 define cx builder name span result (Fault Bounds));
         })
  in
  where builder Greater_or_equal (integer_constant I32 Exact.zero) (fun builder ->
      where builder Less_or_equal last body)

(* [body] of the load of [width] bits from the element at [index] of a
   [view]; [Bounds] where they are not all inside its [length] bits. *)
let read_window ~name cx builder span result (view : Core_ir.view_type) ~owner ~offset ~length
    ~index ~width body =
  let size = element_count cx builder span view length in
  let count = match view with Bytes_view -> width / 8 | Bits_view -> width in
  let last = last_index cx builder span size ~count in
  within ~name cx builder span result index ~last (fun builder ->
      let offset = bit_position cx builder span view ~offset index in
      body builder (Core_ir.Load_window { owner; offset; counted = In_bits; width; displacement = 0 }))

(* The application [exp] taken apart: its head and, in application order, each
   argument with the application node that applies it. *)
let rec spine (exp : Typed_tree.exp) applied =
  match exp.desc with
  | Apply { func; arg } -> spine func ((exp, arg) :: applied)
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _
  | Select _ | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _
  | If _ | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      (exp, applied)

(* Whether [var] is bound in the text of a function lowered here, a local
   value; every binder there is tallied, so any other value is top-level,
   one that lowering receives as its build-time value. *)
let bound_in_code cx var =
  Option.is_some (Captures.binder_type cx.state.captures var)

(* Whether [var] names a [fun], called directly; any other variable holds
   a value, a function value where it is applied. *)
let is_known_function cx var =
  match Mono.classify cx.state.mono var with
  | Known_function -> true
  | Polymorphic_value | Value -> false

(* The code that [var] holds where [cx] stands, with the operands of what the
   code holds, if it holds one. *)
let code_of cx var =
  match Var_map.find_opt var cx.env with
  | Some (Code { code; held }) -> Some (code, held)
  | Some (Operands _) | None -> None

(* The name of a value the source gives none. *)
let unnamed = "t"

(* The operands of [exp], bound in [builder]; [name] is the name the source
   binds its value to, if it does. *)
let rec lower_exp ?name:written cx builder (exp : Typed_tree.exp) :
    Core_ir.operand list =
  let name = Option.value ~default:unnamed written in
  match exp.desc with
  | Literal literal ->
      List.map
        (fun constant -> Core_ir.Constant constant)
        (literal_constants cx.state exp.span literal)
  (* A region name, an argument of a call, stands for no leaf: the call
     passes the region apart from its arguments. *)
  | Var _ when Types.is_region exp.ty -> []
  | Var var when is_known_function cx var ->
      lower_call ~name cx builder exp exp var []
  | Var var -> lower_var cx exp var
  | Con con -> (
      match Types.revealed_view exp.ty with
      | Function { domain; range } ->
          lower_one_argument_value ~name ~code_name:con.name cx builder exp
            ~domain (fun cx builder payload ->
              construct ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span range con
                payload)
      | Variable _ | Tuple _ | Record _ | Constructed _ ->
          [ Constant (nullary_constant cx exp.span exp.ty con) ])
  | Operation primitive -> (
      match Types.revealed_view exp.ty with
      | Function { domain; range } ->
          lower_one_argument_value ~name ~code_name:name cx builder exp
            ~domain (fun cx builder operand ->
              lower_primitive ~name cx builder
                { exp with ty = range }
                (leaves cx exp.span range) primitive ~arg_ty:domain operand)
      | Variable _ | Tuple _ | Record _ | Constructed _ -> (
          match primitive with
          | Service { class_name } ->
              [ Constant (service_constant cx.state exp.span class_name) ]
          | Overloaded _ | Named _ -> Internal_error.at exp.span "a primitive not of a function type"))
  | Fn rules -> (
      match Mono.code_at cx.state.mono cx.place exp.span with
      | Some code ->
          let name () = code.code_func in
          hold cx
            (fn_code ~name ~captured:code.captured cx exp rules)
            (pass_captures cx exp.span code.captured)
      | None ->
          lower_fn ?name:written ~placed:(Core_ir.heap cx.state.authority) cx
            builder exp rules)
  | Tuple parts -> List.concat (lower_each cx builder parts)
  | Record fields ->
      (* Lowered in source order, the order of evaluation, then laid out
         by position: each position is one field's (Decide). *)
      let lowered =
        List.combine
          (List.map (fun { Typed_tree.label; _ } -> label) fields)
          (lower_each cx builder
             (List.map (fun { Typed_tree.value; _ } -> value) fields))
      in
      List.concat_map snd
        (List.sort (fun (a, _) (b, _) -> Int.compare a b) lowered)
  | Select { label = position; record } ->
      let found = lower_exp cx builder record in
      let counts =
        List.map
          (fun ty -> List.length (leaves cx record.span ty))
          (field_types record.span record.ty)
      in
      List.nth (split counts found) position
  | Sequence parts -> (
      match List.rev (lower_each cx builder parts) with
      | last :: _ -> last
      | [] -> Internal_error.at exp.span "an empty sequence")
  | List elements -> lower_list cx builder exp elements
  | Let { decs; body } ->
      lower_decs cx builder ~whole:exp decs (fun cx builder ->
          lower_exp ?name:written cx builder body)
  | Apply _ -> lower_apply ~name cx builder exp
  | Andalso { left; right } ->
      let subject = lower_exp cx builder left in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match
           {
             subjects = subject;
             rules =
               bool_rules
                 ~on_true:(fun builder -> lower_exp cx builder right)
                 ~on_false:(fun _ -> [ Constant (Bool false) ]);
           })
  | Orelse { left; right } ->
      let subject = lower_exp cx builder left in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match
           {
             subjects = subject;
             rules =
               bool_rules
                 ~on_true:(fun _ -> [ Constant (Bool true) ])
                 ~on_false:(fun builder -> lower_exp cx builder right);
           })
  | If { condition; consequent; alternative } ->
      let subject = lower_exp cx builder condition in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match
           {
             subjects = subject;
             rules =
               bool_rules
                 ~on_true:(fun builder -> lower_exp cx builder consequent)
                 ~on_false:(fun builder -> lower_exp cx builder alternative);
           })
  | While { condition; body } -> lower_while cx builder exp ~condition ~body
  | Region_block { region; limit; body } ->
      let limit = lower_limit cx builder limit in
      let region =
        Core_name.region cx.state.authority cx.state.names (Block (Value_var.name region))
          exp.span
      in
      let inside = { cx with innermost = Some (opening region) } in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Core_ir.region_block cx.state.authority
          ~region ~limit
          ~body:(block (fun builder -> lower_exp inside builder body)))
  | At { exp = placed; region = _ } ->
      lower_placed ?name:written cx builder placed
        (Core_ir.in_region cx.state.authority (innermost cx exp.span))
  | Case { subject; rules; written = _ } ->
      let subjects = lower_exp cx builder subject in
      let rule (rule : Typed_tree.rule) : Core_ir.rule =
        lower_rule cx [ rule.pat ] rule.guard rule.body
      in
      let result = leaves cx exp.span exp.ty in
      define cx builder name exp.span result
        (Match
           {
             subjects;
             rules = List.map rule rules;
           })
  | Build { destination; segments } ->
      lower_build ~name cx builder exp destination segments
  | Parse { subject; layout; used; on_done; need; on_need; reason; offset; on_bad } ->
      let subject = lower_exp cx builder subject in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (lower_parse cx subject layout ~on_done:(used, on_done) ~on_need:(need, on_need)
           ~on_bad:(offset, reason, on_bad))

(* A build.  The destination and then each field's operand and size are
   evaluated in source order; then come the checks and the reversals of
   Build_plan; and last stands the build itself, one computation, which no
   later pass can part. *)
and lower_build ~name cx builder (exp : Typed_tree.exp)
    (destination : _ Build_form.destination) segments =
  let (place : Core_ir.build_place) =
    let placed_in region =
      (* A region has no leaves: the build goes to the innermost region,
         the only one typing lets it name. *)
      ignore (lower_exp cx builder region);
      Core_ir.in_region cx.state.authority (innermost cx exp.span)
    in
    match destination with
    | Bytes_in region -> Made { placement = placed_in region; string = Bytes_view }
    | Bits_in region -> Made { placement = placed_in region; string = Bits_view }
    | Bytes_heap -> Made { placement = Core_ir.heap cx.state.authority; string = Bytes_view }
    | Writer writer -> (
        match lower_exp cx builder writer with
        | [ writer ] -> Appended_to writer
        | [] | _ :: _ :: _ -> Internal_error.at writer.span "a writer that is not one leaf")
  in
  let fields =
    List.rev
      (List.fold_left
         (fun fields segment -> lower_build_field cx builder segment :: fields)
         [] segments)
  in
  let checks, length, fields = Build_plan.plan cx.state.names ~span:exp.span fields in
  List.iter (emit builder) checks;
  let build = Core_ir.build cx.state.authority ~place ~length ~fields in
  match place with
  | Made _ -> define cx builder name exp.span Core_ir.view_leaves build
  | Appended_to _ -> (
      match define cx builder "appended" exp.span Core_ir.append_leaves build with
      | [ outcome ] ->
          let refusal : Isa.append_outcome -> Constructor.t option = function
            | Append_outcome_committed -> None
            | Append_outcome_too_large -> Some (Eval.build_error_constructor exp.span Too_large)
            | Append_outcome_full -> Some (Eval.build_error_constructor exp.span Full)
          in
          outcome_result ~name cx builder exp (leaves cx exp.span exp.ty) outcome
            (List.map
               (fun gave -> ((Isa.append_outcome_info gave).number, refusal gave))
               Isa.append_outcome_list)
      | [] | _ :: _ :: _ -> Internal_error.at exp.span "an append that gives no outcome")

(* The field [segment] of a build, its operand and then its size
   evaluated.  An integer operand is of the type typing gives the field's
   values, and a literal is a value of its field, as typing holds it to. *)
and lower_build_field cx builder (segment : _ Typed_tree.build_segment) : Build_plan.field =
  let term_span = segment.operand_span and format_span = segment.field_format_span in
  let mismatch () =
    Internal_error.at term_span "a field of a build whose operand does not fit its format"
  in
  let term : Build_plan.term =
    match segment.field_format with
    | Bit_integer { signed; width; endian } ->
        let at = Bit_layout_check.field_integer ~signed ~width in
        let value =
          match segment.operand with
          | Build_literal { negative; magnitude } ->
              let unsigned = Exact.of_unsigned_int64 magnitude in
              integer_constant at (if negative then Exact.negate unsigned else unsigned)
          | Build_operand operand -> (
              match lower_exp cx builder operand with
              | [ value ] -> value
              | [] | _ :: _ :: _ -> mismatch ())
          | Build_zeros -> mismatch ()
        in
        Integer { value; at; field = { bits = width; signed }; endian }
    | Bit_run { run; size; max } ->
        let view =
          match segment.operand with
          | Build_operand operand -> (
              match lower_exp cx builder operand with
              | [ owner; offset; length ] -> Some (owner, offset, length)
              | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> mismatch ())
          | Build_zeros -> None
          | Build_literal _ -> mismatch ()
        in
        let size = Option.map (lower_size cx builder format_span) size in
        Run { run; size; max; view }
  in
  { term; term_span; format_span }

(* The value of a size of a build, an [int]: a constant where every name
   it reads is one, or the checked arithmetic of [int], each name's value
   converted to it, in the order they are written. *)
and lower_size cx builder span (size : Bit_pattern.size) : Core_ir.operand =
  let constant var =
    match Var_map.find_opt var cx.state.values with
    | Some (Value.Integer value) -> Some value
    | Some
        ( Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _ | Array _ | Vector _
        | Function _ | Region _ | Writer _ | Process _ | Bit_string _ )
    | None ->
        None
  in
  match Build_plan.constant_size ~constant size with
  | Some value -> integer_constant I32 value
  | None -> (
      let one = function
        | [ operand ] -> operand
        | [] | _ :: _ :: _ -> Internal_error.at span "a size of other than one leaf"
      in
      match size with
      | Literal value -> integer_constant I32 value
      | Name var -> (
          let operand =
            match constant var with
            (* A constant outside [int], whose conversion faults. *)
            | Some value ->
                let negative = Exact.compare value Exact.zero < 0 in
                integer_constant (if negative then I64 else U64) value
            | None -> one (lower_var cx { desc = Var var; ty = Initial.int; span } var)
          in
          let from : Core_type.leaf =
            match operand with
            | Var var -> Core_name.var_type var
            | Constant (Integer { integer; value = _ }) -> Integer integer
            | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) ->
                Internal_error.at span "a size's name of no integer"
          in
          if Core_type.equal from (Integer I32) then operand
          else
            one
              (define cx builder unnamed span [ Integer I32 ]
                 (Convert { from; into = Integer I32; misfit = Fault_overflow; operand })))
      | Operation { operator; left; right } ->
          let left = lower_size cx builder span left in
          let right = lower_size cx builder span right in
          let operation : Infix.arithmetic =
            match operator with
            | Size_add -> Add
            | Size_sub -> Subtract
            | Size_mul -> Multiply
            | Size_div -> Floor_divide
            | Size_mod -> Floor_modulo
          in
          one
            (define cx builder unnamed span [ Integer I32 ]
               (Operation { operation = Arithmetic operation; at = Integer I32; left; right })))

(* Each of [exps] in order, the operands of each. *)
and lower_each cx builder exps =
  List.rev
    (List.fold_left
       (fun found exp -> lower_exp cx builder exp :: found)
       [] exps)

(* A variable in scope, or a top-level value as its constants.  One that holds
   code is read only where a call passes it on. *)
and lower_var cx (exp : Typed_tree.exp) var =
  match Var_map.find_opt var cx.env with
  | Some bound -> (
      match (bound, Mono.code_at cx.state.mono cx.place exp.span) with
      | Code { code; held }, Some _ -> hold cx code.code_func held
      | Code _, None | Operands _, _ -> read_operands exp.span bound)
  | None -> (
      match Mono.classify cx.state.mono var with
      | Known_function ->
          Internal_error.at exp.span "a known function lowered as a variable"
      | Polymorphic_value -> (
          let value =
            Mono.value_used cx.state.mono cx.place exp.span var exp.ty
          in
          match
            Instance_var_map.find_opt
              (var, Mono.value_number value)
              cx.instance_env
          with
          | Some bound -> read_operands exp.span bound
          | None ->
              Internal_error.at exp.span "a value instance out of scope")
      | Value when bound_in_code cx var ->
          Internal_error.at exp.span "a local variable out of scope"
      | Value -> (
          match Var_map.find_opt var cx.state.values with
          | Some value ->
              List.map
                (fun constant -> Core_ir.Constant constant)
                (held_constants cx exp.span
                   (leaves cx exp.span exp.ty)
                   (Mono.constant cx.state.mono cx.place exp.span exp.ty
                      value))
          | None ->
              (* Write_back refuses a program whose evaluation stopped, so
                 every top-level binder, hidden ones included, has a value;
                 every other binder lowering meets is in scope. *)
              Internal_error.at exp.span
                "a top-level value the evaluator did not bind"))

(* The elements in order, then the cells from the last: [[a, b]] is
   [a :: (b :: nil)], two constructions, as the source wrote two cells. *)
and lower_list cx builder (exp : Typed_tree.exp) elements =
  let nil = constructor_at cx exp.span exp.ty Constructor.nil in
  let cons = { nil with index = Constructor.cons.index } in
  let lowered = lower_each cx builder elements in
  let list_leaf = leaves cx exp.span exp.ty in
  let cell element tail =
    construction ~name:"list" ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span list_leaf cons
      (element @ tail)
  in
  List.fold_right cell lowered
    [ Core_ir.Constant (nullary_construction cx.state exp.span nil) ]

and lower_apply ~name cx builder (exp : Typed_tree.exp) =
  let head, applied = spine exp [] in
  let result = leaves cx exp.span exp.ty in
  let through_value () =
    apply_values ~name ~written:(applied_head cx head) cx builder
      (lower_exp cx builder head) applied
  in
  match (head.desc, applied) with
  | Var var, _ when is_known_function cx var ->
      lower_call ~name cx builder exp head var applied
  | Var var, first :: further -> (
      match code_of cx var with
      | None -> through_value ()
      | Some code ->
          apply_values ~name ~written:Core_ir.Function_value cx builder
            (lower_code_call ~name cx builder head code first)
            further)
  | Con con, [ (_, arg) ] ->
      construct ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span exp.ty con
        (lower_exp cx builder arg)
  | Operation primitive, [ (_, arg) ] ->
      lower_primitive ~name cx builder exp result primitive ~arg_ty:arg.ty
        (lower_exp cx builder arg)
  | (Con _ | Operation _), (first, _) :: (_ :: _ as further) ->
      (* A constructor or primitive takes one argument; the rest apply the
         function value it answers. *)
      apply_values ~name ~written:Core_ir.Function_value cx builder
        (lower_apply ~name cx builder first) further
  | (Con _ | Operation _), [] ->
      Internal_error.at exp.span "an application of another arity"
  | ( ( Var _ | Literal _ | Tuple _ | Select _ | Record _
      | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
      | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
        | Parse _ ),
      _ ) ->
      through_value ()

(* [head], a variable that holds [code], which holds the operands [held],
   applied by [node] to [arg]: a direct call of the code, which passes the
   argument's leaves and then what the code holds. *)
and lower_code_call ~name cx builder (head : Typed_tree.exp)
    ((code : Mono.given_code), held) ((node : Typed_tree.exp), arg) =
  let arguments = lower_exp cx builder arg in
  let called = signature cx head.span head.ty ~arguments:1 in
  define cx builder name node.span
    (leaves cx node.span node.ty)
    (Core_ir.call cx.state.authority ~callee:code.code_func
       ~region:(passed_region cx node.span called)
       ~arguments:(arguments @ held) ~contract:None)

(* How the locality rules read an application of [head], which is no
   [fun]: a [fn], placed or not, applied where it stands, or a name bound
   by [val] directly to one, is a call of a known function; anything else,
   an alias bound inside a function among them, is a call through a
   function value. *)
and applied_head cx (head : Typed_tree.exp) : Core_ir.applied =
  match head.desc with
  | Var var when Captures.known_fn cx.state.captures var -> Known_name
  | (Fn _ | At _) when Captures.is_fn head -> Known_name
  | Var _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      Function_value

(* [exp], which typing admits under [at] only as a [fn] or a constructor
   applied, [ref] included, with the object it builds placed at
   [placed]. *)
and lower_placed ?name:written cx builder (exp : Typed_tree.exp) placed =
  let name = Option.value ~default:unnamed written in
  match spine exp [] with
  | { desc = Fn rules; _ }, [] -> lower_fn ?name:written ~placed cx builder exp rules
  | { desc = Con con; _ }, [ (_, arg) ] ->
      construct ~name ~placed cx builder exp.span exp.ty con
        (lower_exp cx builder arg)
  | ( {
        desc =
          ( Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
          | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
          | Orelse _ | If _ | While _ | Case _ | Fn _ | Region_block _ | At _
          | Build _ | Parse _ );
        _;
      },
      _ ) ->
      Internal_error.at exp.span "`at` on what typing admits under none"

(* The constructor [con] applied to [payload], giving a value of [ty]
   placed at [placed]: the constructor [ref] makes a new ref, any other a
   construction. *)
and construct ~name ~placed cx builder span ty con payload =
  let result = leaves cx span ty in
  match result with
  | [ Ref _ ] ->
      define cx builder name span result
        (Core_ir.new_ref cx.state.authority ~placement:placed ~contents:payload)
  | []
  | [ (Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner
       | Writer | Function _) ]
  | _ :: _ :: _ ->
      construction ~name ~placed cx builder span result
        (constructor_at cx span ty con)
        payload

(* [constructor] applied to [payload] at run time, giving [result], its
   object placed at [placed]: the one maker of a [Construct], and so the
   one place that decides where a construction lies.  A constructor
   whose values are an image singleton gives that singleton; its
   payload, already evaluated, has no word to keep.  One whose values
   are an image singleton or fill slots builds no object, so a placement
   in a region is refused, at this instance of its datatype. *)
and construction ~name ~(placed : Core_ir.placement) cx builder span result
    (constructor : Core_ir.constructor) payload =
  match (placement cx.state constructor, placed) with
  | (Image_singleton | In_slots), In _ ->
      let declared = declaration cx.state span constructor.datatype in
      refuse
        (Placement_without_object
           {
             constructor =
               (match List.nth_opt declared.constructors constructor.index with
               | Some declared -> declared.constructor_name
               | None -> Internal_error.at span "a constructor its datatype lacks");
             datatype = Mono.datatype_text cx.state.mono constructor.datatype;
           })
        span
  | Image_singleton, Heap ->
      [ Constant (singleton_object cx.state span constructor) ]
  | (In_slots | Object_built), Heap | Object_built, In _ ->
      define cx builder name span result
        (Core_ir.construct cx.state.authority
          ~constructor ~placement:placed ~payload)

(* A top-level value's atoms at a use, as Mono's walk met them there
   (Mono.constant), as the constants of [leaves]: data at its leaves
   alone ([value_constant]); a function value as the one constant closure
   of its code ([constant_closure]); a construction or a vector that holds
   function values as the one object of its [number], so two uses that
   split its type differently among type variables hold two.  Each node
   is charged as [value_constant] charges it. *)
and held_constants cx span leaves (constants : Mono.constant list) =
  List.concat_map
    (fun (leaves, (constant : Mono.constant)) ->
      match (held_view constant, leaves) with
      | Some (bits, home), _ ->
          view_constants cx.state span cx.state.constant_nodes bits home
      | None, [ leaf ] -> [ held_constant cx span leaf constant ]
      | None, ([] | _ :: _ :: _) ->
          Internal_error.at span "a top-level value of other leaves than its type")
    (with_leaves span leaves constants ~is_view:(fun constant ->
         Option.is_some (held_view constant)))

and held_constant cx span (leaf : Core_type.leaf) (constant : Mono.constant) :
    Core_ir.constant =
  let state = cx.state in
  match (leaf, constant) with
  | _, Data value -> value_constant state span state.constant_nodes leaf value
  | Function _, Function None -> refuse Function_constant span
  | Function _, Function (Some code) ->
      charge_constant span state.constant_nodes;
      constant_closure cx span leaf code
  | Datatype datatype, Construction { con; number; payload } ->
      charge_constant span state.constant_nodes;
      let constructor : Core_ir.constructor = { datatype; index = con.index } in
      constructed_constant state span ~source:(Holding number) constructor
        (fun () ->
          held_constants cx span (payload_types state span constructor) payload)
  | Vector element_leaves, Elements { number; elements } ->
      charge_constant span state.constant_nodes;
      Object
        {
          object_id =
            object_for state span leaf (Holding number) (fun () ->
                Elements
                  (List.map (held_constants cx span element_leaves) elements));
          object_type = leaf;
        }
  | ( ( Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
      | Vector _ | Owner | Writer | Function _ ),
      (Function _ | Construction _ | Elements _) ) ->
      Internal_error.at span "a top-level value not of its type"

(* A function value a top-level value holds, at its function type [leaf]:
   the one constant closure of its code, which captures nothing.  The
   code is built at the place Mono's walk met it at ([at]), whose type
   variables its types name, beside the instance being lowered, when the
   first use writes it; the closure that building defines is dropped,
   since the constant stands for it. *)
and constant_closure cx span (leaf : Core_type.leaf)
    (code : Mono.function_constant) : Core_ir.constant =
  let at place = { (entered cx ~env:Var_map.empty ~innermost:None) with place } in
  let source, build =
    match code with
    | Calls { callee; use; at = place } ->
        ( Function_code (Mono.func callee),
          fun builder ->
            lower_function_value ~name:"constant" ~given_as:None (at place)
              builder use (Mono.binding callee).var callee [] [] )
    | Applies { applied; use; at = place } ->
        ( Evaluated (applied_stamp span applied),
          fun builder -> lower_exp (at place) builder use )
  in
  let not_a_closure () =
    Internal_error.at span
      "a function value with an empty environment that is not one closure \
       capturing nothing"
  in
  let contents () : Core_ir.contents =
    let built = block build in
    match (built.bindings, built.result) with
    | [ binding ], [ Var result ] -> (
        match (binding.computation, binding.defined) with
        | Fn { code; placement = Heap; captures = [] }, [ var ]
          when Core_name.compare_var var result = 0 ->
            Closure code
        | ( ( Fn { placement = Heap | In _; code = _; captures = _ }
            | Operation _ | Integer_operation _ | Convert _ | Fault _
            | Call _ | Call_with_environment _ | Call_value _ | Scoped_call _ | Construct _
            | New_ref _ | Read_ref _ | Write_ref _ | New_array _
            | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
            | Length _
            | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ),
            _ ) ->
            not_a_closure ())
    | [ _ ], ([] | Constant _ :: _ | Var _ :: _ :: _)
    | ([] | _ :: _ :: _), ([] | (Var _ | Constant _) :: _) ->
        not_a_closure ()
  in
  Object
    {
      object_id = object_for cx.state span leaf source contents;
      object_type = leaf;
    }

(* A constructor or primitive [exp] used as a value, of a function type
   from [domain]: the [fn] of its one argument that applies it, closure
   code of its own that captures nothing, whose body [apply] gives from
   the leaves of the argument.  The code is named [code_name] (a
   constructor's own name), the closure [name]. *)
and lower_one_argument_value ~name ~code_name cx builder
    (exp : Typed_tree.exp) ~domain apply =
  let own = List.map (fresh cx "arg" exp.span) (leaves cx exp.span domain) in
  let body innermost =
    let inside = entered cx ~env:Var_map.empty ~innermost in
    block (fun builder -> apply inside builder (operands own))
  in
  let code =
    push_code cx
      ~name:(fun () -> Core_name.func cx.state.names code_name exp.span)
      exp.span ~own ~captured:[]
      ~captures:[]
      ~signature:(signature cx exp.span exp.ty ~arguments:1)
      body
  in
  closure_of ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span exp.ty code []

(* The code of a [fn], beside the other inner code of the instance being
   lowered: [name] gives its name once its body is lowered, [own] its own
   parameters, [captured] the parameters of each capture in order, [captures]
   their records; [signature] the type of the [fn], whose results and marks
   it takes and which decides its region parameter; [body] its body, given
   that parameter as the innermost open region. *)
and push_code cx ~name span ~own ~captured ~captures
    ~(signature : Core_type.function_type) body =
  let region = region_parameter cx span signature in
  let body = body (Option.map opening region) in
  let code = name () in
  cx.state.inner_functions <-
    Core_ir.func cx.state.authority
      ~region
      ~name:code
      ~parameters:(own @ captured)
      ~captured:captures
      ~results:signature.results
      ~marks:signature.marks
      ~annotations:[]
      ~body
    :: cx.state.inner_functions;
  code

(* [code], lowered as an argument of the call that gives it, stands for no
   operand there: that call passes [held], what the code holds, after its
   arguments ([held_for]). *)
and hold cx code held : Core_ir.operand list =
  cx.state.held_by_codes <- (code, held) :: cx.state.held_by_codes;
  []

(* What [code] holds, taken by the call that gives it.  Calls that pass one
   code on can stand in each other's arguments: the last held belongs to the
   innermost. *)
and held_for cx span code =
  let rec take = function
    | (other, held) :: rest when Core_name.same_func other code -> (held, rest)
    | other :: rest ->
        let held, rest = take rest in
        (held, other :: rest)
    | [] ->
        Internal_error.at span
          "a call that gives code not lowered as its argument"
  in
  let held, others = take cx.state.held_by_codes in
  cx.state.held_by_codes <- others;
  held

(* A closure of [code] over [passed], a value of [ty] built here and
   placed at [placed]: the one maker of a [Fn]. *)
and closure_of ~name ~placed cx builder span ty code passed =
  define cx builder name span (leaves cx span ty)
    (Core_ir.fn cx.state.authority ~code ~placement:placed ~captures:passed)

(* The function value [callee], which the source wrote as [written],
   applied to each of [applied] in turn, each argument evaluated after the
   value it is applied to: a call through the value, which Known_closures
   makes a direct call where the value is a closure of known code, before
   the core program is validated only for a known name.  The value each
   application answers is applied as a [Function_value]. *)
and apply_values ~name ~written cx builder callee applied =
  match applied with
  | [] -> callee
  | ((node : Typed_tree.exp), arg) :: rest ->
      let arguments = lower_exp cx builder arg in
      let computation : Core_ir.computation =
        match callee with
        | [ ((Var _ | Constant _) as callee) ] ->
            Core_ir.call_value cx.state.authority
              ~callee ~applied:written
              ~region:(passed_region cx node.span (value_type node.span callee))
              ~arguments
        | [] | _ :: _ :: _ ->
            Internal_error.at node.span "a function value of other than one leaf"
      in
      let result =
        define cx builder name node.span (leaves cx node.span node.ty)
          computation
      in
      apply_values ~name ~written:Function_value cx builder result rest

(* A primitive applied to [found], the leaves of its operand, of type
   [arg_ty]: the computations Primitive_lowering states for it, at the
   operand type typing decided, giving [result], the leaves of [exp]'s
   type; the operand's leaves only give the instance a constructor equality
   compares at, [bool] or a datatype's (typing decided it is an
   enumeration). *)
and lower_primitive ~name cx builder (exp : Typed_tree.exp) result
    (primitive : Primitive.t) ~arg_ty found =
  let compute builder computation =
    define cx builder name exp.span result computation
  in
  match (Primitive_lowering.form primitive, found) with
  | Operation { operation; at }, [ left; right ] ->
      compute builder (Operation { operation; at; left; right })
  | Unit_equality equality, [] -> [ Constant (Bool (equality = Equal_to)) ]
  | Constructor_equality equality, [ left; right ] -> (
      match leaves cx exp.span arg_ty with
      | [ (Bool | Datatype _ as at); _ ] ->
          compute builder
            (Operation { operation = Equality equality; at; left; right })
      | [ (Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Owner | Writer
           | Function _); _ ]
      | [] | [ _ ] | _ :: _ :: _ :: _ ->
          Internal_error.at exp.span "a constructor equality off an enumeration")
  | ( Address_equality equality,
      [ left_slot; left_generation; right_slot; right_generation ] ) ->
      (* One comparison and no branch: the words' differences, joined, are
         zero where both words agree. *)
      let word operation left right =
        one_leaf cx builder name exp.span (Core_type.Integer U32)
          (Core_ir.Integer_operation { operation; at = U32; left; right })
      in
      let slots = word Xor left_slot right_slot in
      let generations = word Xor left_generation right_generation in
      compute builder
        (Operation
           {
             operation = Equality equality;
             at = Integer U32;
             left = word Or slots generations;
             right = Constant (Integer { integer = U32; value = Exact.of_int 0 });
           })
  | Integer_operation { operation; at }, [ left; right ] ->
      compute builder (Integer_operation { operation; at; left; right })
  | Negate at, [ x ] -> compute builder (negation at x)
  | Absolute at, [ x ] ->
      let negative =
        define cx builder "negative" exp.span [ Bool ]
          (Operation
             {
               operation = Ordering Less_than;
               at = Integer at;
               left = x;
               right = integer_constant at Exact.zero;
             })
      in
      compute builder
        (Match
           {
             subjects = negative;
             rules =
               bool_rules
                 ~on_true:(fun builder -> compute builder (negation at x))
                 ~on_false:(fun _ -> [ x ]);
           })
  | Complement at, [ x ] ->
      compute builder
        (Integer_operation
           {
             operation = Xor;
             at;
             left = x;
             right = integer_constant at (every_bit at);
           })
  | Convert { from; into; misfit }, [ operand ] ->
      compute builder (Convert { from; into; misfit; operand })
  | Convert_option { from; into }, [ x ] ->
      lower_convert_option ~name cx builder exp result ~from ~into x
  | Fault fault, _ -> compute builder (Fault fault)
  | Deref, ref :: [] ->
      List.concat
        (List.mapi
           (fun leaf held ->
             define cx builder name exp.span [ held ] (Read_ref { ref; leaf }))
           result)
  | Assign, ref :: values ->
      List.iteri
        (fun leaf value ->
          ignore (define cx builder name exp.span [] (Write_ref { ref; leaf; value })))
        values;
      []
  | New_array, length :: initial ->
      define cx builder name exp.span result
        (Core_ir.new_array cx.state.authority
          ~placement:(Core_ir.placed (Core_ir.heap cx.state.authority)) ~length
          ~initial)
  | New_array_in, length :: initial ->
      (* The region argument has no leaves: the array goes to the
         innermost region, the only one typing lets the call name. *)
      define cx builder name exp.span result
        (Core_ir.new_array cx.state.authority
          ~placement:(Core_ir.placed (Core_ir.in_region cx.state.authority (innermost cx exp.span)))
          ~length ~initial)
  | Try_new_array_in, length :: initial ->
      define cx builder name exp.span result
        (Core_ir.new_array cx.state.authority
          ~placement:(Core_ir.checked cx.state.authority (innermost cx exp.span))
          ~length ~initial)
  | Element_read, [ indexed; index ] ->
      define cx builder name exp.span result (Read_element { indexed; index; addend = 0 })
  | Element_write, array :: index :: value ->
      ignore (define cx builder name exp.span [] (Write_element { array; index; addend = 0; value }));
      []
  | Object_length, [ indexed ] -> define cx builder name exp.span result (Length indexed)
  | New_zeroed_array, [ length ] -> zeroed_array cx builder ~name exp result (Core_ir.heap cx.state.authority) length
  | New_zeroed_array_in, [ length ] ->
      (* As for [New_array_in], the region argument has no leaves. *)
      zeroed_array cx builder ~name exp result
        (Core_ir.in_region cx.state.authority (innermost cx exp.span))
        length
  | Freeze, [ array ] -> define cx builder name exp.span result (Freeze array)
  | Same_leaves, _ -> found
  | Send, to_ ->
      let message = message_of cx exp primitive ~arg_ty in
      let words = List.length to_ - List.length message.leaves in
      let address = List.filteri (fun index _ -> index < words) to_ in
      let value = List.filteri (fun index _ -> index >= words) to_ in
      let destination : Core_ir.destination =
        match address with
        | [ slot; generation ] -> To_process { slot; generation }
        | [ service ] -> To_service service
        | [] | _ :: _ :: _ :: _ ->
            Internal_error.at exp.span "a send to neither an address nor a service"
      in
      let outcome =
        one_leaf cx builder "outcome" exp.span (Integer U32)
          (Core_ir.send cx.state.authority ~destination ~message ~value)
      in
      let refusal : Isa.send_outcome -> Constructor.t option = function
        | Send_outcome_sent -> None
        | Send_outcome_full -> Some (Eval.send_error_constructor exp.span Full)
        | Send_outcome_closed -> Some (Eval.send_error_constructor exp.span Closed)
        | Send_outcome_too_large -> Some (Eval.send_error_constructor exp.span Too_large)
      in
      outcome_result ~name cx builder exp result outcome
        (List.map
           (fun gave -> ((Isa.send_outcome_info gave).number, refusal gave))
           Isa.send_outcome_list)
  | Expect, [] -> compute builder (Core_ir.expect cx.state.authority)
  | Reply, target :: serial :: value ->
      let message = message_of cx exp primitive ~arg_ty in
      let outcome =
        one_leaf cx builder "outcome" exp.span (Integer U32)
          (Core_ir.reply cx.state.authority ~target ~serial ~message ~value)
      in
      let refused refusal = Some (Some (Eval.reply_error_constructor exp.span refusal)) in
      (* The target holds the room of its answer, so no reply finds it full. *)
      let outcome_of : Isa.send_outcome -> Constructor.t option option = function
        | Send_outcome_sent -> Some None
        | Send_outcome_full -> None
        | Send_outcome_closed -> refused Closed
        | Send_outcome_too_large -> refused Too_large
      in
      outcome_result ~name cx builder exp result outcome
        (List.filter_map
           (fun gave ->
             Option.map
               (fun refusal -> ((Isa.send_outcome_info gave).number, refusal))
               (outcome_of gave))
           Isa.send_outcome_list)
  | Receive { form = Waiting; origin }, [] ->
      lower_receive ~name cx builder exp result primitive ~arg_ty ~origin
        (Core_ir.heap cx.state.authority)
  | Receive { form = Into_region; origin }, [] ->
      (* As for [New_array_in], the region argument has no leaves. *)
      lower_receive ~name cx builder exp result primitive ~arg_ty ~origin
        (Core_ir.in_region cx.state.authority (innermost cx exp.span))
  | Receive { form = Until_instant; origin }, [ deadline ] ->
      lower_receive_by ~name cx builder exp result primitive ~arg_ty ~origin ~closes:None deadline
  | Receive { form = Closing_target; origin }, [ token; deadline ] ->
      lower_receive_by ~name cx builder exp result primitive ~arg_ty ~origin ~closes:(Some token)
        deadline
  | Device_operation ({ called; kind; number } as call), device :: arguments -> (
      match (List.find_index (String.equal kind) cx.state.processes.needs, called.form) with
      | None, _ -> refuse (Kind_not_handed call) exp.span
      | Some need, Call ->
          let takes = Core_ir.device_arguments called in
          let answers =
            List.map
              (fun integer : Core_type.leaf -> Integer integer)
              (Device_kind.answers called)
          in
          (* The arguments of a step stand where it writes its answer, so an
             answer of several parts has a word for each of theirs.  One of a
             single part needs none: its place is as wide as what is written
             there. *)
          let kept : Core_type.leaf list =
            if List.length answers < 2 then []
            else
              List.init
                (max 0 (Device_kind.argument_words called - Device_kind.answer_words called))
                (fun _ : Core_type.leaf -> Integer U32)
          in
          let count = List.length answers in
          define cx builder name exp.span (result @ kept)
            (Core_ir.device_call cx.state.authority ~device ~need ~operation:number ~arguments
               ~takes ~answers:(answers @ kept))
          |> List.filteri (fun index _ -> index < count)
      | Some need, (Take | Take_prefix | Fill) ->
          let count = List.length called.arguments in
          let callback =
            match List.filteri (fun index _ -> index >= count) arguments with
            | [ callback ] -> callback
            | [] | _ :: _ :: _ ->
                Internal_error.at exp.span "a scoped operation without its one callback"
          in
          compute builder
            (Core_ir.scoped_call cx.state.authority ~operation:call ~need ~device
               ~arguments:(List.filteri (fun index _ -> index < count) arguments)
               ~callback))
  | Device_watch, device :: value ->
      let message = message_of cx exp primitive ~arg_ty in
      define cx builder name exp.span result
        (Core_ir.watch cx.state.authority ~device ~message ~value)
  | Instant_after, [ duration ] ->
      compute builder (Core_ir.instant_after cx.state.authority ~duration)
  | Sleep, [ instant ] -> compute builder (Core_ir.sleep cx.state.authority ~instant)
  | Timer { repeats }, duration :: value ->
      let message = message_of cx exp primitive ~arg_ty in
      define cx builder name exp.span result
        (Core_ir.timer cx.state.authority ~duration ~repeats ~message ~value)
  | Cancel, [ token ] ->
      ignore (define cx builder name exp.span [] (Core_ir.cancel cx.state.authority ~token));
      []
  | Own_address, [] -> compute builder (Core_ir.own_address cx.state.authority)
  | Service_address, [ service ] ->
      compute builder (Core_ir.service_address cx.state.authority ~service)
  | Same_place, [ owner; offset; _; other_owner; other_offset; _ ] ->
      let equal at left right : Core_ir.computation =
        Operation { operation = Equality Equal_to; at; left; right }
      in
      let one_owner = define cx builder name exp.span [ Bool ] (equal Owner owner other_owner) in
      compute builder
        (Match
           {
             subjects = one_owner;
             rules =
               bool_rules
                 ~on_true:(fun builder ->
                   define cx builder name exp.span [ Bool ]
                     (equal (Integer I32) offset other_offset))
                 ~on_false:(fun _ -> [ Constant (Bool false) ]);
           })
  | View_length view, [ _; _; length ] -> [ element_count cx builder exp.span view length ]
  | View_read { view; into }, [ owner; offset; length; index ] ->
      let width = (Types.integer_form into).bits in
      read_window ~name cx builder exp.span result view ~owner ~offset ~length ~index ~width
        (fun builder window ->
          let loaded = Core_type.Integer (Core_ir.window_integer width) in
          if Core_type.equal loaded (Integer into) then compute builder window
          else
            let operand = one_leaf cx builder "window" exp.span loaded window in
            compute builder
              (Convert { from = loaded; into = Integer into; misfit = Keep_low_bits; operand }))
  | Bit_read, [ owner; offset; length; index ] ->
      read_window ~name cx builder exp.span result Bits_view ~owner ~offset ~length ~index
        ~width:1 (fun builder window ->
          let at = Core_ir.window_integer 1 in
          let bit = one_leaf cx builder "bit" exp.span (Integer at) window in
          compute builder
            (Operation
               {
                 operation = Equality Not_equal_to;
                 at = Integer at;
                 left = bit;
                 right = integer_constant at Exact.zero;
               }))
  | View_slice view, [ owner; offset; length; start; count ] ->
      let span = exp.span in
      let size = element_count cx builder span view length in
      let cut = [ Core_type.Integer I32; Integer I32 ] in
      owner
      :: within ~name cx builder span cut start ~last:size (fun builder ->
             let left =
               one_leaf cx builder "left" span (Integer I32)
                 (Operation
                    { operation = Arithmetic Subtract; at = Integer I32; left = size; right = start })
             in
             within ~name cx builder span cut count ~last:left (fun builder ->
                 let from = bit_position cx builder span view ~offset start in
                 [ from; element_bits cx builder span view count ]))
  | Append_views, [ owner; offset; length; owner'; offset'; length' ] ->
      let field view : Build_plan.field =
        { term = Run { run = Bytes_run; size = None; max = None; view = Some view };
          term_span = exp.span;
          format_span = exp.span }
      in
      let checks, length, fields =
        Build_plan.plan cx.state.names ~span:exp.span
          [ field (owner, offset, length); field (owner', offset', length') ]
      in
      List.iter (emit builder) checks;
      define cx builder name exp.span result
        (Core_ir.build cx.state.authority
           ~place:(Made { placement = Core_ir.heap cx.state.authority; string = Bytes_view })
           ~length ~fields)
  | Bytes_limit, [] -> [ integer_constant I32 (Exact.of_int (Core_ir.string_bits_max / 8)) ]
  | Bytes_reserve, [ length ] ->
      reserve cx builder exp.span (Core_ir.heap cx.state.authority) length
  | Bytes_reserve_in, [ length ] ->
      (* As for [New_array_in], the region argument has no leaves. *)
      reserve cx builder exp.span
        (Core_ir.in_region cx.state.authority (innermost cx exp.span))
        length
  | Bytes_copy, [ owner; offset; length ] ->
      define cx builder name exp.span []
        (Core_ir.copy_view cx.state.authority ~owner ~offset ~length)
  | Bytes_put { width }, [ value ] ->
      define cx builder name exp.span [] (Core_ir.put cx.state.authority ~value ~width)
  | Bytes_seal, [] ->
      compute builder
        (Core_ir.seal cx.state.authority ~placement:(Core_ir.heap cx.state.authority))
  | Bytes_seal_in, [] ->
      compute builder
        (Core_ir.seal cx.state.authority
           ~placement:(Core_ir.in_region cx.state.authority (innermost cx exp.span)))
  | Body _, _ ->
      Internal_error.at exp.span
        "a primitive with a body, which Write_back writes back as its body"
  | Float_sign { format; operation; mask }, [ x ] ->
      let bits = Primitive.bits_type format in
      let reinterpret ~from ~into operand =
        Core_ir.Convert { from; into; misfit = Same_bits; operand }
      in
      let one name = one_leaf cx builder name exp.span (Integer bits) in
      let pattern = one "bits" (reinterpret ~from:(Float format) ~into:(Integer bits) x) in
      let masked =
        one "masked"
          (Integer_operation
             { operation; at = bits; left = pattern; right = integer_constant bits mask })
      in
      compute builder (reinterpret ~from:(Integer bits) ~into:(Float format) masked)
  | ( ( Operation _ | Unit_equality _ | Constructor_equality _ | Address_equality _
      | Integer_operation _ | Negate _ | Absolute _ | Complement _ | Convert _
      | Convert_option _ | Float_sign _ | Deref | Assign | New_array
      | New_array_in | Try_new_array_in | Element_read
      | Element_write | Object_length | New_zeroed_array | New_zeroed_array_in | Freeze
      | Same_place | View_length _ | View_read _ | View_slice _ | Bit_read | Append_views
      | Bytes_limit | Bytes_reserve | Bytes_reserve_in | Bytes_copy | Bytes_put _
      | Bytes_seal | Bytes_seal_in
      | Expect | Reply
      | Receive { form = Waiting | Into_region | Until_instant | Closing_target; origin = _ }
      | Instant_after | Sleep | Timer _ | Device_operation _ | Device_watch | Cancel | Own_address | Service_address
      | Service_number _ ),
      _ ) ->
      Internal_error.at exp.span "a primitive's operand of another shape"

(* The message of [primitive], applied to an operand of type [arg_ty], as its
   step names it. *)
and message_of cx (exp : Typed_tree.exp) primitive ~arg_ty : Core_ir.message =
  match Primitive.message_type primitive (Types.arrow ~domain:arg_ty ~range:exp.ty) with
  | None -> Internal_error.at exp.span "a message step of a primitive with no message"
  | Some ty ->
      let messages =
        match cx.state.processes.messages with
        | Some messages -> messages
        | None -> Internal_error.at exp.span "a message in a program lowered as one without"
      in
      let { number; figures } : App_messages.numbered =
        App_messages.descriptor_at messages cx.place exp.span ty
      in
      { descriptor = number; leaves = leaves cx exp.span ty; words = figures.words }

(* Where a message came from, for a receive whose primitive gives it if
   [origin]: the leaf that the program reads, or else the words that nothing
   does. *)
and origin_of_message cx span ~origin : Core_type.leaf option * Core_type.leaf list =
  if not origin then (None, Core_ir.origin_words)
  else
    match leaves cx span Types.origin with
    | [ leaf ] -> (Some leaf, [])
    | [] | _ :: _ :: _ -> Internal_error.at span "an origin that is not one datatype"

(* A receive at [placement]: the leaves of [result], which are the message's and
   those of an [origin] that the program reads. *)
and lower_receive ~name cx builder (exp : Typed_tree.exp) result primitive ~arg_ty ~origin
    placement =
  let message = message_of cx exp primitive ~arg_ty in
  let origin, unread = origin_of_message cx exp.span ~origin in
  let received = List.map (fresh cx name exp.span) result in
  emit builder
    { Core_ir.defined = received @ List.map (fresh cx "origin" exp.span) unread;
      computation = Core_ir.receive cx.state.authority ~placement ~message ~origin;
      span = exp.span };
  operands received

(* A receive that gives up at [deadline]: the option of its message, or of its
   message and origin, whose leaves are [result].  Its step writes the
   constructor's number and then the message, which is the option itself where
   that lies in slots with its number.  An option that is one reference is made
   from the message, on the arm that the code goes on to, where its object can
   lie in the room reserved before the receive. *)
and lower_receive_by ~name cx builder (exp : Typed_tree.exp) result primitive ~arg_ty ~origin
    ~closes deadline =
  let span = exp.span in
  let message = message_of cx exp primitive ~arg_ty in
  let origin, unread = origin_of_message cx span ~origin in
  let received given leaves =
    let defined = List.map (fresh cx name span) leaves in
    emit builder
      { Core_ir.defined = defined @ List.map (fresh cx "origin" span) unread;
        computation = Core_ir.receive_by cx.state.authority ~deadline ~closes ~message ~origin ~given;
        span };
    operands defined
  in
  let some = constructor_at cx span exp.ty Constructor.some in
  let none = constructor_at cx span exp.ty Constructor.none in
  match numbered_in_slots cx.state some.datatype with
  | true -> received Whole_option result
  | false -> (
      match received Beside_message
          ((Core_type.Integer U32 :: message.leaves) @ Option.to_list origin)
      with
      | [] -> Internal_error.at span "a receive that says nothing of an arrival"
      | arrived :: payload ->
          let nothing_came =
            define cx builder "timedOut" span [ Bool ]
              (Operation
                 { operation = Equality Equal_to; at = Integer U32; left = arrived;
                   right = integer_constant U32 Exact.zero })
          in
          let rule pattern body : Core_ir.rule =
            { guard = None; patterns = [ pattern ]; body = block body }
          in
          define cx builder name span result
            (Match
               { subjects = nothing_came;
                 rules =
                   [ rule (Pat_constant (Bool true)) (fun _ ->
                         [ Constant (nullary_construction cx.state span none) ]);
                     rule Pat_wildcard (fun builder ->
                         construction ~name ~placed:(Core_ir.heap cx.state.authority) cx builder
                           span result some payload) ] }))

(* The [result] of a send or an append, of type [exp.ty], from the number of its
   [outcome]: [outcomes] gives each number its step writes the constructor of
   the error it stands for, or none for a success. *)
and outcome_result ~name cx builder (exp : Typed_tree.exp) result outcome outcomes =
  let error_ty =
    match Types.revealed_view exp.ty with
    | Constructed { args = [ _; error ]; _ } -> error
    | Constructed _ | Variable _ | Tuple _ | Record _ | Function _ ->
        Internal_error.at exp.span "an outcome that is no result"
  in
  let given refusal builder =
    let con, payload =
      match refusal with
      | None -> (Constructor.ok, [])
      | Some con ->
          (Constructor.err, [ Core_ir.Constant (nullary_constant cx exp.span error_ty con) ])
    in
    construct ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span exp.ty con payload
  in
  (* The step writes one of the outcomes, so the last needs no test. *)
  let rec rules : _ -> Core_ir.rule list = function
    | [] -> []
    | [ (_, last) ] ->
        [ { guard = None; patterns = [ Pat_wildcard ]; body = block (given last) } ]
    | (number, one) :: rest ->
        let value = Exact.of_int number in
        { guard = None;
          patterns = [ Pat_constant (Integer { integer = U32; value }) ];
          body = block (given one) }
        :: rules rest
  in
  define cx builder name exp.span result
    (Match { subjects = [ outcome ]; rules = rules outcomes })

(* [x] at the option of [into] (SMLMicro's conversion naming rule): the
   bounds of [into] that a value of [from] can pass, tested, then [SOME]
   of the conversion, which cannot fault, when every test passes, and
   [NONE] when one does not. *)
and lower_convert_option ~name cx builder (exp : Typed_tree.exp) result ~from
    ~into x =
  let some = constructor_at cx exp.span exp.ty Constructor.some in
  let none = constructor_at cx exp.span exp.ty Constructor.none in
  let converted builder =
    let value =
      define cx builder "converted" exp.span [ Integer into ]
        (Convert
           {
             from = Integer from;
             into = Integer into;
             misfit = Fault_overflow;
             operand = x;
           })
    in
    construction ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span result some value
  in
  let test ordering bound =
    define cx builder "fits" exp.span [ Bool ]
      (Operation
         {
           operation = Ordering ordering;
           at = Integer from;
           left = x;
           right = integer_constant from bound;
         })
  in
  let lowest, highest = integer_bounds into in
  let from_lowest, from_highest = integer_bounds from in
  (* The lower bound's test first: the order of the bindings is the
     order of the tests. *)
  let low =
    if Exact.compare from_lowest lowest < 0 then test Greater_or_equal lowest
    else []
  in
  let high =
    if Exact.compare from_highest highest > 0 then test Less_or_equal highest
    else []
  in
  let tests = low @ high in
  match tests with
  | [] -> converted builder
  | _ :: _ ->
      define cx builder name exp.span result
        (Match
           {
             subjects = tests;
             rules =
               [
                 {
                   guard = None;
                   patterns =
                     List.map (fun _ -> Core_ir.Pat_constant (Bool true)) tests;
                   body = block converted;
                 };
                 {
                   guard = None; patterns = List.map (fun _ -> Core_ir.Pat_wildcard) tests;
                   body =
                     {
                       bindings = [];
                       result =
                         [
                           Constant
                             (nullary_construction cx.state exp.span none);
                         ];
                     };
                 };
               ];
           })

(* A region's limit, evaluated where the block stands, before its region
   opens.  A constant limit, an integer literal or the name of a top-level
   [val], reaches lowering as a constant and is stated; any other is
   computed, its count brought to a [u32] here. *)
and lower_limit cx builder (limit : Typed_tree.exp) : Core_ir.limit =
  let stated =
    match limit.desc with
    | Literal _ -> true
    | Var var -> not (bound_in_code cx var)
    | Con _ | Operation _ | Tuple _ | Select _ | Record _ | Sequence _ | List _
    | Let _ | Apply _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _
    | Region_block _ | At _ | Build _
  | Parse _ ->
        false
  in
  match lower_exp ~name:"limit" cx builder limit with
  | [ Constant (Integer { value; integer = _ }) ] when stated ->
      Stated (count_of value)
  | [ Constant (Integer { value; integer = _ }) ] ->
      Computed (integer_constant U32 (count_of value))
  | [ (Var var as value) ] -> (
      match Core_name.var_type var with
      | Integer from -> Computed (counted cx builder limit.span ~from value)
      | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
      | Owner | Writer | Function _ ->
          Internal_error.at limit.span "a region limit of no integer type")
  | [ Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) ]
  | [] | _ :: _ :: _ ->
      Internal_error.at limit.span "a region limit of no integer type"

(* [value], of the integer type [from], as the [u32] count [count_of]
   gives: the bounds [from] can pass are tested first, and a value
   within both converts unchanged. *)
and counted cx builder span ~from value =
  let one = function
    | [ leaf ] -> leaf
    | [] | _ :: _ :: _ -> Internal_error.at span "a count of no one leaf"
  in
  let lowest, highest = integer_bounds from in
  let test ordering bound =
    one @@ define cx builder "beyond" span [ Bool ]
      (Operation
         {
           operation = Ordering ordering;
           at = Integer from;
           left = value;
           right = integer_constant from bound;
         })
  in
  let converted builder =
    define cx builder "count" span [ Integer U32 ]
      (Convert
         { from = Integer from; into = Integer U32; misfit = Fault_overflow; operand = value })
  in
  (* Each test is true where [value] is beyond its bound, and gives the
     count that bound stands for; the lower bound's test is bound first. *)
  let below =
    if Exact.compare lowest Exact.zero < 0 then
      [ (test Less_than Exact.zero, Exact.zero) ]
    else []
  in
  let above =
    if Exact.compare highest greatest_count > 0 then
      [ (test Greater_than greatest_count, greatest_count) ]
    else []
  in
  let bounds = below @ above in
  let tests = List.map fst bounds in
  let wildcards = List.map (fun _ -> Core_ir.Pat_wildcard) tests in
  let beyond index count : Core_ir.rule =
    {
      guard = None;
      patterns =
        List.mapi
          (fun i wildcard -> if i = index then Core_ir.Pat_constant (Bool true) else wildcard)
          wildcards;
      body = { bindings = []; result = [ integer_constant U32 count ] };
    }
  in
  match bounds with
  | [] -> (
      match from with
      | U32 -> value
      | I8 | I16 | I32 | I64 | U8 | U16 | U64 -> one (converted builder))
  | _ :: _ ->
      one
        (define cx builder "count" span [ Integer U32 ]
           (Match
              {
                subjects = tests;
                rules =
                  List.mapi (fun index (_, count) -> beyond index count) bounds
                  @ [ { guard = None; patterns = wildcards; body = block converted } ];
              }))

(* The contract of a direct call of the known function [var], of
   [arguments] arguments, named at [used], the type of the name where the
   source wrote it: where the name is one an opaque signature exports, the
   marks of its specification at that instance.  The marks of [used] are
   those the type expected of the name gave it, which its wrapper is held
   to; the call inside keeps the specification's. *)
and contract cx span var used ~arguments =
  match Value_var.specification var with
  | None -> None
  | Some from ->
      let specified = Types.with_spine_marks ~from used ~arguments in
      Some (signature cx span specified ~arguments).marks

(* A known function applied to [applied]: with all its arguments, a direct
   call that passes its own arguments, less the functions it gives as code,
   then the variables of enclosing functions it uses, then what each code it
   gives holds, and applies the value it answers to the rest; with fewer, a
   use of it as a value or as code. *)
and lower_call ~name cx builder (exp : Typed_tree.exp)
    (head : Typed_tree.exp) var applied =
  let callee =
    Mono.callee cx.state.mono cx.place head.span var head.ty
      (List.map snd applied)
  in
  let arity = Mono.arity (Mono.binding callee) in
  let captured = Captures.of_function cx.state.captures var in
  if List.length applied < arity then
    let given_as = Mono.code_at cx.state.mono cx.place exp.span in
    lower_function_value ~name ~given_as cx builder head var callee captured
      applied
  else
    let call_args = List.filteri (fun i _ -> i < arity) applied in
    let further = List.filteri (fun i _ -> i >= arity) applied in
    let call_node =
      match List.rev call_args with
      | (node, _) :: _ -> node
      | [] -> Internal_error.at exp.span "a call of no argument"
    in
    let own = List.concat (lower_each cx builder (List.map snd call_args)) in
    let held =
      List.concat_map
        (fun ({ given_code; _ } : Mono.given) ->
          match given_code with
          | None -> []
          | Some code -> held_for cx head.span code.code_func)
        (Mono.given callee)
    in
    let passed = pass_captures cx head.span captured @ held in
    let called = signature cx head.span head.ty ~arguments:arity in
    let result =
      define cx builder name call_node.span
        (leaves cx call_node.span call_node.ty)
        (Core_ir.call cx.state.authority
          ~callee:(Mono.func callee)
          ~region:(passed_region cx call_node.span called)
          ~arguments:(own @ passed)
          ~contract:(contract cx head.span var head.ty ~arguments:arity))
    in
    apply_values ~name ~written:Function_value cx builder result further

(* The known function [callee] used as a value, [head] applied to [applied],
   fewer arguments than it takes, [captured] the variables of enclosing
   functions it uses: the [fn] of each missing argument, as Standard ML defines
   them.  The arguments given are evaluated here, and one closure is built over
   them and the captured variables, that of the first missing argument's [fn];
   or none, where [given_as] is the code of that [fn], which the call this use
   is an argument of gives with what it holds.  The code of each [fn] but the
   last builds the next closure over what it holds itself and its argument; the
   last calls [callee] with all of them, in a tail call.  Each [fn] is code of
   its own, so a function also called directly stays direct code. *)
and lower_function_value ~name ~given_as cx builder
    (head : Typed_tree.exp) var callee captured applied =
  let arity = Mono.arity (Mono.binding callee) in
  let given = List.concat (lower_each cx builder (List.map snd applied)) in
  (* The domain and range of each of the [arity] arguments in turn. *)
  let rec split ty count =
    if count = 0 then []
    else
      match Types.revealed_view ty with
      | Function { domain; range } -> (domain, range) :: split range (count - 1)
      | Variable _ | Tuple _ | Record _ | Constructed _ ->
          Internal_error.at head.span "a function of fewer arguments than it takes"
  in
  let steps = Array.of_list (split head.ty arity) in
  let span = head.span in
  let called = signature cx span head.ty ~arguments:arity in
  let fresh_leaves ty = List.map (fresh cx "arg" span) (leaves cx span ty) in
  let function_name = Value_var.name var in
  let given_count = List.length applied in
  (* The code of the [fn] of argument [j], counted from 0. *)
  let rec code_of j =
    let domain, range = steps.(j) in
    let own = fresh_leaves domain in
    let earlier =
      List.init j (fun i ->
          ( Mono.argument_name i function_name,
            fresh_leaves (fst steps.(i)) ))
    in
    let enclosing = capture_parameters cx captured in
    (* The captures in the order their values were bound: the variables
       of enclosing functions, then the arguments given before. *)
    let records = enclosing_captures enclosing @ captures earlier in
    let earlier = List.concat_map snd earlier in
    let passed = parameters_of enclosing in
    let arrow = if j = 0 then head.ty else snd steps.(j - 1) in
    let signature = signature cx span arrow ~arguments:1 in
    let results = signature.results in
    let body innermost =
      let inside = entered cx ~env:Var_map.empty ~innermost in
      block (fun builder ->
          if j + 1 < arity then
            closure_of ~name:function_name ~placed:(Core_ir.heap inside.state.authority) inside builder span
              range (code_of (j + 1))
              (operands (passed @ earlier @ own))
          else
            define inside builder function_name span results
              (Core_ir.call cx.state.authority
                ~callee:(Mono.func callee)
                ~region:(passed_region inside span called)
                ~arguments:(operands (earlier @ own @ passed))
                ~contract:(contract cx span var head.ty ~arguments:arity)))
    in
    (* The last [fn] of a function used as a value passes its arguments on. *)
    let name () =
      match given_as with
      | Some code when j = given_count -> code.code_func
      | Some _ | None ->
          if j + 1 = arity then
            Core_name.wrapper cx.state.names function_name span
              ~wraps:(Mono.func callee)
          else Core_name.func cx.state.names function_name span
    in
    push_code cx ~name span ~own
      ~captured:(passed @ earlier)
      ~captures:records ~signature body
  in
  let first = code_of given_count in
  let passed = pass_captures cx span captured @ given in
  match given_as with
  | Some _ -> hold cx first passed
  | None ->
      let ty = if given_count = 0 then head.ty else snd steps.(given_count - 1) in
      closure_of ~name ~placed:(Core_ir.heap cx.state.authority) cx builder span ty first passed

(* [pat] as one core pattern for each leaf, and [env] with what it binds.
   [read] is the variables that what follows the pattern reads, its rule's
   guard and block, which a bit pattern takes from its subject for. *)
and lower_pat cx env ~read (pat : Typed_tree.pat) : Core_ir.pattern list * _ =
  match pat.desc with
  | Pat_wildcard -> (List.map (fun _ -> Core_ir.Pat_wildcard) (leaves cx pat.span pat.ty), env)
  | Pat_bind var ->
      let vars =
        List.map
          (fresh cx (Value_var.name var) pat.span)
          (leaves cx pat.span pat.ty)
      in
      ( List.map
          (fun var -> Core_ir.Pat_bind { var; pattern = Pat_wildcard })
          vars,
        Var_map.add var (Operands (operands vars)) env )
  | Pat_as { var; pat = inner } ->
      let inner_patterns, env = lower_pat cx env ~read inner in
      let bound =
        List.map2
          (fun leaf pattern ->
            let bound = fresh cx (Value_var.name var) pat.span leaf in
            (bound, Core_ir.Pat_bind { var = bound; pattern }))
          (leaves cx pat.span pat.ty) inner_patterns
      in
      ( List.map snd bound,
        Var_map.add var (Operands (operands (List.map fst bound))) env )
  | Pat_literal (String_value text) ->
      lower_view_pattern cx env ~read:Var_set.empty pat (Text_pattern.layout text pat.span)
  | Pat_literal ((Integer_value _ | Char_value _ | Float_value _) as literal) ->
      ( List.map
          (fun constant -> Core_ir.Pat_constant constant)
          (literal_constants cx.state pat.span literal),
        env )
  | Pat_con { con; arg = _ } when is_bool con ->
      ( [ Pat_constant (Bool (Constructor.equal con Constructor.bool_true)) ],
        env )
  | Pat_con { con; arg } ->
      let constructor = constructor_at cx pat.span pat.ty con in
      let payload, env =
        match arg with
        | None -> ([], env)
        | Some arg -> lower_pat cx env ~read arg
      in
      ([ Pat_constructor { constructor; payload } ], env)
  | Pat_tuple parts -> lower_pats cx env ~read parts
  | Pat_record fields ->
      List.fold_left
          (fun (found, env) (position, ty) ->
            match field_pattern fields position with
            | Some field ->
                let patterns, env = lower_pat cx env ~read field in
                (found @ patterns, env)
            | None ->
                ( found
                  @ List.map
                      (fun _ -> Core_ir.Pat_wildcard)
                      (leaves cx pat.span ty),
                  env ))
          ([], env)
          (List.mapi
             (fun position ty -> (position, ty))
             (field_types pat.span pat.ty))
  | Pat_list elements ->
      let datatype = constructor_at cx pat.span pat.ty Constructor.nil in
      let lowered, env =
        List.fold_left
          (fun (found, env) element ->
            let patterns, env = lower_pat cx env ~read element in
            (found @ [ patterns ], env))
          ([], env) elements
      in
      let nil =
        Core_ir.Pat_constructor { constructor = datatype; payload = [] }
      in
      let cons element tail =
        Core_ir.Pat_constructor
          { constructor = { datatype with index = Constructor.cons.index };
            payload = element @ [ tail ] }
      in
      ([ List.fold_right cons lowered nil ], env)
  | Pat_bits layout -> lower_view_pattern cx env ~read:(Lazy.force read) pat layout

(* The patterns of the three leaves of a view that [pat], of layout
   [layout], matches: each leaf bound, and the bit pattern on the length. *)
and lower_view_pattern cx env ~read pat layout =
  let subject = List.map (fun (name, leaf) -> fresh cx name pat.span leaf)
      (List.combine [ "owner"; "offset"; "length" ] Core_ir.view_leaves)
  in
  let bits, env = lower_bits cx env ~read pat layout (operands subject) in
  let last = List.length subject - 1 in
  ( List.mapi
      (fun position var ->
        let pattern : Core_ir.pattern =
          if position = last then Pat_bits bits else Pat_wildcard
        in
        Core_ir.Pat_bind { var; pattern })
      subject,
    env )

and lower_pats cx env ~read pats =
  List.fold_left
    (fun (found, env) pat ->
      let patterns, env = lower_pat cx env ~read pat in
      (found @ patterns, env))
    ([], env) pats

(* The bit pattern [layout] of [pat] over the view whose leaves are
   [subject], and [env] with the leaves of each binder that [read] holds:
   an integer field's value; of a view, whose owner is its subject's, the
   offset the pattern binds unless the field starts the subject, and the
   length it binds unless its width is static or it is the whole
   subject. *)
and lower_bits cx env ~read (pat : Typed_tree.pat) (layout : Bit_pattern.t) subject =
  let owner, offset, length =
    match subject with
    | [ owner; offset; length ] -> (owner, offset, length)
    | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ ->
        Internal_error.at pat.span "a view of other than three leaves"
  in
  (* [start]: the static start of the field in the subject, where it has
     one. *)
  let named (field : Bit_pattern.field) ~start ~width : Core_ir.bit_field * _ =
    match (field.term, field.format) with
    | Bit_pin var, Bit_integer { signed; width; endian = _ } ->
        let ty =
          Types.constructed (Builtin (Integer (Bit_layout_check.field_integer ~signed ~width))) []
        in
        let pin = lower_var cx { desc = Var var; ty; span = field.term_span } var in
        (match pin with
        | [ pin ] -> (Pinned pin, None)
        | [] | _ :: _ :: _ -> Internal_error.at field.term_span "a pin of other than one leaf")
    | Bit_pin _, Bit_run _ -> Internal_error.at field.term_span "a pin on a run"
    | Bit_bind { var; ty = _ }, Bit_integer { signed; width; endian = _ } when Var_set.mem var read ->
        let value =
          fresh cx (Value_var.name var) field.term_span
            (Integer (Bit_layout_check.field_integer ~signed ~width))
        in
        (Value value, Some (var, [ Core_ir.Var value ]))
    | Bit_bind { var; ty = _ }, Bit_run { size; run = _; max = _ } when Var_set.mem var read ->
        let bind known =
          match known with
          | Some operand -> (None, operand)
          | None ->
              let bound = fresh cx (Value_var.name var) field.term_span (Integer I32) in
              (Some bound, Core_ir.Var bound)
        in
        let at_start = start = Some 0 in
        let bound_offset, offset = bind (if at_start then Some offset else None) in
        let bound_length, length =
          bind
            (match width with
            | Some width -> Some (integer_constant I32 (Exact.of_int width))
            | None -> if Option.is_none size && at_start then Some length else None)
        in
        ( View { offset = bound_offset; length = bound_length },
          Some (var, [ owner; offset; length ]) )
    | (Bit_bind _ | Bit_skip | Bit_literal _), (Bit_integer _ | Bit_run _) -> (No_leaf, None)
  in
  let _, _, env, fields =
    List.fold_left
      (fun (j, start, env, fields) field ->
        let width = Bit_layout_check.static_width layout.schedule j in
        let field, bound = named field ~start ~width in
        let env =
          Option.fold ~none:env
            ~some:(fun (var, leaves) -> Var_map.add var (Operands leaves) env)
            bound
        in
        let after = Option.bind start (fun start -> Option.map (Int.add start) width) in
        (j + 1, after, env, field :: fields))
      (0, Some 0, env, []) layout.fields
  in
  ( {
      Core_ir.subject = view_type pat;
      owner;
      offset;
      length;
      layout;
      fields = List.rev fields;
      constants = size_constants cx layout;
      span = pat.span;
    },
    env )

(* The parse of [subject] by [layout] as a decision whose join points are
   the arms, each with the variables it names of the outcome. *)
and lower_parse cx subject (layout : Typed_tree.pat) ~on_done:(used, on_done)
    ~on_need:(need, on_need) ~on_bad:(offset, reason, on_bad) =
  let written =
    match layout.desc with
    | Pat_bits written -> written
    | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con _ | Pat_tuple _ | Pat_record _
    | Pat_list _ | Pat_as _ ->
        Internal_error.at layout.span "the layout of a parse is no bit pattern"
  in
  let bits, env = lower_bits cx cx.env ~read:(uses_in cx [ on_done ]) layout written subject in
  (* The join point of [body], whose parameters are the leaves of each of
     [named], a variable with its type, then those [given] picks. *)
  let arm env named body given : Core_ir.join =
    let name (parameters, env) (var, ty) =
      match var with
      | None -> (parameters, env)
      | Some var ->
          let pat : Typed_tree.pat = { desc = Pat_bind var; ty; span = layout.span } in
          let own = pattern_vars cx pat in
          (parameters @ own, bind_simple cx env pat (operands own))
    in
    let parameters, env = List.fold_left name ([], env) named in
    let join_body = block (fun builder -> lower_exp { cx with env } builder body) in
    { join_parameters = parameters @ given join_body; join_body }
  in
  let given body = Bit_fields.read_by body [ bits ] in
  let nothing _ = [] in
  let when_done = arm env [ (used, Initial.int) ] on_done given in
  let when_need = arm cx.env [ (need, Initial.int) ] on_need nothing in
  let when_bad =
    arm cx.env [ (offset, Initial.int); (reason, Types.parse_failure) ] on_bad nothing
  in
  let constant reason : Core_ir.constant =
    let written = Constructor.of_parse_reason reason in
    let constructor = constructor_at cx layout.span Types.parse_failure written in
    Constructed { constructor; payload = [] }
  in
  let tree =
    Bit_parse.tree cx.state.names bits
      {
        used = Option.is_some used;
        missing = Option.is_some need;
        offset = Option.is_some offset;
        reason = Option.map (fun _ -> constant) reason;
        given = given when_done.join_body;
      }
  in
  Core_ir.Decide { joins = [ when_done; when_need; when_bad ]; tree }

(* The rule of a match in [cx] whose patterns are [pats], one for each
   value matched: its guard and its body are each a block of its own. *)
and lower_rule cx pats guard (body : Typed_tree.exp) : Core_ir.rule =
  let patterns, env = rule_patterns cx pats guard body in
  rule_of { cx with env } patterns guard body

(* The patterns [pats] of a rule, and the environment of its guard and body. *)
and rule_patterns cx pats guard body =
  let read = lazy (uses_in cx (Option.to_list guard @ [ body ])) in
  lower_pats cx cx.env ~read pats

(* The rule of [patterns], whose guard and body are lowered in [cx]. *)
and rule_of cx patterns guard (body : Typed_tree.exp) : Core_ir.rule =
  let lowered exp = block (fun builder -> lower_exp cx builder exp) in
  let guard =
    Option.map (fun guard -> { Core_ir.test = lowered guard; gives = [] }) guard
  in
  { patterns; guard; body = lowered body }

(* The values [exps] name. *)
and uses_in cx exps = Captures.named cx.state.captures exps

(* [fn rules] as a function value: a closure of its code, which passes the
   variables the code captures from where the [fn] stands. *)
and lower_fn ?name:written ~placed cx builder (exp : Typed_tree.exp) rules =
  let name = Option.value ~default:unnamed written in
  let code_name = Option.value ~default:Mono.literal_name written in
  let captured = Captures.of_fn cx.state.captures rules in
  let code =
    fn_code
      ~name:(fun () -> Core_name.func cx.state.names code_name exp.span)
      ~captured cx exp rules
  in
  closure_of ~name ~placed cx builder exp.span exp.ty code
    (pass_captures cx exp.span captured)

(* The code of [fn rules], a function of its own that [name] names: its own
   parameters are the leaves of the argument and its captured ones those of
   [captured], the variables of enclosing code it uses, in the order they were
   bound.
   One rule of a simple pattern binds the argument directly; otherwise the
   body matches it against each rule in turn. *)
and fn_code ~name ~captured cx (exp : Typed_tree.exp) rules =
  let domain =
    match Types.revealed_view exp.ty with
    | Function { domain; _ } -> domain
    | Variable _ | Tuple _ | Record _ | Constructed _ ->
        Internal_error.at exp.span "a fn not of a function type"
  in
  let taken = capture_parameters cx captured in
  let records = enclosing_captures taken in
  let env = with_taken Var_map.empty taken in
  let signature = signature cx exp.span exp.ty ~arguments:1 in
  let results = signature.results in
  let one_simple =
    match rules with
    | [ (rule : Typed_tree.rule) ] when simple rule.pat && Option.is_none rule.guard ->
        Some rule
    | _ :: _ | [] -> None
  in
  let own =
    match one_simple with
    | Some rule -> pattern_vars cx rule.pat
    | None -> List.map (fresh cx "arg" exp.span) (leaves cx exp.span domain)
  in
  let body innermost =
    let inside = entered cx ~env ~innermost in
    match one_simple with
    | Some rule ->
        let env = bind_simple inside inside.env rule.pat (operands own) in
        block (fun builder -> lower_exp { inside with env } builder rule.body)
    | None ->
        let rule (rule : Typed_tree.rule) : Core_ir.rule =
          lower_rule inside [ rule.pat ] rule.guard rule.body
        in
        block (fun builder ->
            define inside builder "t" exp.span results
              (Match
                 {
                   subjects = operands own;
                   rules = List.map rule rules;
                 }))
  in
  push_code cx ~name exp.span ~own ~captured:(parameters_of taken)
    ~captures:records ~signature body

(* [decs] in order, then [continue] in their scope; [whole] is the [let]
   whose value [continue] answers. *)
and lower_decs cx builder ~whole decs continue =
  match decs with
  | [] -> continue cx builder
  | (dec : Typed_tree.dec) :: rest -> (
      let next cx builder = lower_decs cx builder ~whole rest continue in
      match dec.desc with
      | Val bindings ->
          bind_patterns cx builder ~whole
            (List.concat_map (lower_definition cx builder) bindings)
            next
      | Fun _ | Datatype _ -> next cx builder
      | Local { hidden; visible } ->
          lower_decs cx builder ~whole (hidden @ visible) next)

(* The definition of one [val] binding, lowered where the [val] stands:
   once, or for a polymorphic one once at each of its value instances, in
   the order made, and not at all if no use reads it.  Each answers the
   pattern, its operands and the value instance it binds at, if any. *)
and lower_definition cx builder (binding : Typed_tree.val_binding) =
  let name =
    match binding.pattern.desc with
    | Pat_bind var | Pat_as { var; _ } -> Some (Value_var.name var)
    | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _ | Pat_record _
    | Pat_list _ | Pat_bits _ ->
        None
  in
  match binding.generalized with
  | [] ->
      [ (binding.pattern, lower_exp ?name cx builder binding.definition, None) ]
  | _ :: _ ->
      List.map
        (fun value ->
          let at = { cx with place = Mono.value_place value } in
          ( binding.pattern,
            lower_exp ?name at builder binding.definition,
            Some value ))
        (Mono.value_instances cx.state.mono cx.place binding)

(* Each pattern bound to its operands: a simple one in the environment, any
   other by a match of one rule whose block holds the rest of [whole].  A
   pattern bound at a value instance is spread there, and what it binds
   goes to [instance_env] under that instance. *)
and bind_patterns cx builder ~whole bound continue =
  match bound with
  | [] -> continue cx builder
  | ((pat : Typed_tree.pat), found, value) :: rest ->
      let at, start =
        match value with
        | None -> (cx, cx.env)
        | Some value ->
            ({ cx with place = Mono.value_place value }, Var_map.empty)
      in
      let scope env =
        match value with
        | None -> { cx with env }
        | Some value ->
            let number = Mono.value_number value in
            {
              cx with
              instance_env =
                Var_map.fold
                  (fun var found instance_env ->
                    Instance_var_map.add (var, number) found instance_env)
                  env cx.instance_env;
            }
      in
      if simple pat then
        bind_patterns
          (scope (bind_simple at start pat found))
          builder ~whole rest continue
      else
        let read = lazy (uses_in at [ whole ]) in
        let patterns, env = lower_pat at start ~read pat in
        let result = leaves cx (whole : Typed_tree.exp).span whole.ty in
        let rule : Core_ir.rule =
          {
            patterns;
            guard = None;
            body = block (fun builder -> bind_patterns (scope env) builder ~whole rest continue);
          }
        in
        define cx builder "t" pat.span result
          (Match
             {
               subjects = found;
               rules = [ rule ];
             })

(* [while condition do body] as a loop function that takes the variables
   of the function it stands in, as a nested function does, tests
   [condition] and calls itself after [body].  Where a region is open
   around the loop, the loop has a region of its own, which is the
   innermost open inside it; it is the loop's region parameter, passed
   by the call that enters the loop and by the self call, exactly when
   the condition or the body names it.  [innermost] is the only function
   that names a region, and the self call and the loop's [region] field
   read the flag after the condition and the body are lowered. *)
and lower_while cx builder (exp : Typed_tree.exp) ~condition ~body =
  let captured = Captures.of_loop cx.state.captures ~condition ~body in
  let taken = capture_parameters cx captured in
  let records = enclosing_captures taken in
  let loop = Core_name.loop cx.state.names exp.span in
  let parameters = parameters_of taken in
  let loop_region =
    Option.map
      (fun _ -> opening (Core_name.region cx.state.authority cx.state.names Loop exp.span))
      cx.innermost
  in
  let region_taken () =
    match loop_region with
    | Some opened when opened.named -> Some opened.region
    | Some _ | None -> None
  in
  let inside =
    entered cx
      ~env:(with_taken Var_map.empty taken)
      ~innermost:loop_region
  in
  let again builder =
    ignore (lower_exp inside builder body);
    emit builder
      {
        defined = [];
        computation =
          Core_ir.call cx.state.authority
            ~callee:loop ~region:(region_taken ())
            ~arguments:(operands parameters)
            ~contract:None;
        span = exp.span;
      };
    []
  in
  let loop_body =
    block (fun builder ->
        let subject = lower_exp inside builder condition in
        define inside builder "while" exp.span []
          (Match
             {
               subjects = subject;
               rules = bool_rules ~on_true:again ~on_false:(fun _ -> []);
             }))
  in
  let region = region_taken () in
  cx.state.inner_functions <-
    Core_ir.func cx.state.authority
      ~region
      ~name:loop
      ~parameters
      ~captured:records
      ~results:[]
      (* Every parameter of a loop is captured: it has no position to mark. *)
      ~marks:(Core_type.unmarked ~parameters:[] ~results:[])
      ~annotations:[]
      ~body:loop_body
    :: cx.state.inner_functions;
  let passed = pass_captures cx exp.span captured in
  emit builder
    {
      defined = [];
      computation =
        Core_ir.call cx.state.authority
          ~callee:loop
          ~region:(Option.map (fun _ -> innermost cx exp.span) region)
          ~arguments:passed ~contract:None;
      span = exp.span;
    };
  []

(* Functions *)

(* The parameters that an instance given [given] is given code for. *)
let codes_taken cx (given : Mono.given list) =
  List.filter_map
    (fun ({ parameter; leaf = _; given_code } : Mono.given) ->
      Option.map (code_taken cx parameter.names) given_code)
    given

(* [each], one element for each leaf of the declared parameters of an instance
   given [given], without those of the parameters given code. *)
let value_leaves (given : Mono.given list) each =
  let is_code leaf =
    List.exists
      (fun ({ parameter = _; leaf = at; given_code } : Mono.given) ->
        Int.equal at leaf && Option.is_some given_code)
      given
  in
  List.filteri (fun leaf _ -> not (is_code leaf)) each

(* One instance's function: the leaves of its curried arguments that are
   values, then those of the variables of enclosing functions it uses, then
   what each code it is given holds.  One clause of simple patterns binds
   its parameters directly; otherwise the body matches the parameters
   against each clause in turn. *)
let lower_function state instance : Core_ir.func =
  let binding = Mono.binding instance in
  let declared_at = Value_var.span binding.var in
  let cx =
    {
      state;
      place = Mono.function_place instance;
      env = Var_map.empty;
      instance_env = Instance_var_map.empty;
      innermost = None;
    }
  in
  let captured =
    capture_parameters cx (Captures.of_function state.captures binding.var)
  in
  let given = Mono.given instance in
  let codes = codes_taken cx given in
  let taken = captured @ codes in
  let records = enclosing_captures taken in
  let cx = { cx with env = with_taken Var_map.empty captured } in
  let first =
    match binding.clauses with
    | first :: _ -> first
    | [] -> Internal_error.at declared_at "a function with no clause"
  in
  let signature =
    signature cx declared_at binding.function_ty
      ~arguments:(Mono.arity binding)
  in
  let region = region_parameter cx declared_at signature in
  let cx = { cx with innermost = Option.map opening region } in
  let results = signature.results in
  let own, body =
    match binding.clauses with
    | [ clause ]
      when List.for_all simple clause.desc.params
           && Option.is_none clause.desc.clause_guard ->
        let own = List.map (pattern_vars cx) clause.desc.params in
        let env =
          List.fold_left2
            (fun env pat vars -> bind_simple cx env pat (operands vars))
            cx.env clause.desc.params own
        in
        let env = with_taken env codes in
        ( value_leaves given (List.concat own),
          block (fun builder ->
              lower_exp { cx with env } builder clause.desc.clause_body) )
    | clauses ->
        let own =
          value_leaves given
            (List.concat_map
               (fun (pat : Typed_tree.pat) ->
                 List.map (fresh cx "arg" pat.span) (leaves cx pat.span pat.ty))
               first.desc.params)
        in
        let rule (clause : Typed_tree.clause Ast.node) : Core_ir.rule =
          let { Typed_tree.params; clause_guard; clause_body; _ } =
            clause.desc
          in
          let patterns, env =
            rule_patterns cx params clause_guard clause_body
          in
          rule_of
            { cx with env = with_taken env codes }
            (value_leaves given patterns)
            clause_guard clause_body
        in
        ( own,
          block (fun builder ->
              define cx builder "t" first.span results
                (Match
                   {
                     subjects = operands own;
                     rules = List.map rule clauses;
                   })) )
  in
  Core_ir.func cx.state.authority
    ~region
    ~name:(Mono.func instance)
    ~parameters:(own @ parameters_of taken)
    ~captured:records
    ~results
    ~marks:
      {
        signature.marks with
        parameter_marks = value_leaves given signature.marks.parameter_marks;
      }
    ~annotations:
      (List.map
         (fun ({ desc; span } : Annotation.t Ast.node) : Core_ir.effect_annotation ->
           { annotation = desc; span })
         binding.annotations)
    ~body

(* The program with every [Fn] whose code captures nothing replaced by the
   one constant closure of that code: the variable the [Fn] defined reads
   that constant wherever it is used, so no such closure is built at run
   time.  Run after Known_closures has judged the captures, which it does
   with each closure still the variable a [Fn] defines; a call left
   through such a variable becomes a call through the constant, made
   direct once the core program is validated. *)
let constant_closures state (program : Core_ir.program) : Core_ir.program =
  let closures =
    List.fold_left
      (fun closures (binding : Core_ir.binding) ->
        match (binding.computation, binding.defined) with
        | Fn { code; placement = Heap; captures = [] }, [ var ] ->
            let object_type = Core_name.var_type var in
            let object_id =
              object_for state binding.span object_type (Closure_code code)
                (fun () -> Closure code)
            in
            Core_var_map.add var (Core_ir.Object { object_id; object_type })
              closures
        | ( ( Fn { placement = Heap | In _; code = _; captures = _ }
            | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
            | Call_with_environment _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _
            | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
            | Freeze _ | Read_element _ | Write_element _ | Length _
            | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
            | Decide _ | Region_block _ ),
            _ ) ->
            closures)
      Core_var_map.empty
      (List.concat_map
         (fun (func : Core_ir.func) -> Core_tree.bindings func.body)
         program.functions)
  in
  let keep (binding : Core_ir.binding) =
    not
      (List.exists
         (fun var -> Core_var_map.mem var closures)
         binding.defined)
  in
  let read (operand : Core_ir.operand) : Core_ir.operand =
    match operand with
    | Var var -> (
        match Core_var_map.find_opt var closures with
        | Some closure -> Constant closure
        | None -> operand)
    | Constant _ -> operand
  in
  (* Every block at any depth without the bindings [keep] refuses, and
     every operand it reads, its result included, through [read]: a
     result may name a removed closure, so this rewrite writes results,
     which lowering alone does. *)
  let rec rewrite (block : Core_ir.block) : Core_ir.block =
    {
      bindings =
        List.filter_map
          (fun (b : Core_ir.binding) ->
            if keep b then
              Some
                {
                  b with
                  computation =
                    Core_ir.rewrite_sub_blocks state.authority rewrite
                      (Core_ir.map_operands read b.computation);
                }
            else None)
          block.bindings;
      result = List.map read block.result;
    }
  in
  {
    program with
    functions =
      List.map
        (fun (func : Core_ir.func) -> Core_ir.with_body state.authority func (rewrite func.body))
        program.functions;
    objects = List.rev state.objects.written;
  }

(* [unreachable_value_calls state program] makes each call through a
   function value whose type is over the limits of a call the [Unreachable]
   fault: only a [fn] or a constant closure makes a function value, and
   Call_limits refuses the code of each one of that type at its
   declaration, so no such value exists and the call never runs.  Run
   last, after Combinator_expansion, which copies a combinator's body into
   its caller and drops the [fn] it was given: a fault made before would
   be copied into a path that runs. *)
let unreachable_value_calls (state : state) (program : Core_ir.program) :
    Core_ir.program =
  let layout = Mono.layout state.mono in
  let callee_type (callee : Core_ir.operand) : Core_type.leaf =
    match callee with
    | Var var -> Core_name.var_type var
    | Constant (Object { object_id = _; object_type }) -> object_type
    | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
        Internal_error.unlocated "Lower: a call through a scalar"
  in
  let rec bindings bindings = List.map binding bindings
  and binding (binding : Core_ir.binding) =
    match binding.computation with
    | Call_value { callee; applied = _; region = _; arguments = _ }
      when not (Call_limits.value_call_fits layout (callee_type callee)) ->
        { binding with computation = Fault Unreachable }
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
    | Call_with_environment _ | Call_value _ | Scoped_call _ | Fn _ | Construct _ | New_ref _
    | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
    | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
        { binding with computation = Core_ir.map_sub_blocks bindings binding.computation }
  in
  {
    program with
    functions =
      List.map
        (fun (func : Core_ir.func) -> Core_ir.updated func ~bindings:(bindings func.body.bindings))
        program.functions;
  }

let program ?(processes = no_processes) authority expansion mono =
  let state =
    {
      processes;
      names = Mono.supply mono;
      authority;
      mono;
      captures = Mono.captures mono;
      values =
        List.fold_left
          (fun values (binding : Eval.binding) ->
            Var_map.add binding.var binding.value values)
          Var_map.empty (Mono.values mono);
      declarations =
        List.fold_left
          (fun declarations (declaration : Core_ir.datatype_declaration) ->
            Datatype_map.add declaration.declared declaration declarations)
          Datatype_map.empty (Mono.datatypes mono);
      constant_nodes = ref max_constant_nodes;
      objects = { ids = Object_table.create 16; written = [] };
      inner_functions = [];
      held_by_codes = [];
    }
  in
  let lower instance =
    state.inner_functions <- [];
    let func = lower_function state instance in
    if state.held_by_codes <> [] then
      Internal_error.unlocated "a code lowered that no call gives";
    func :: List.rev state.inner_functions
  in
  let combinators =
    List.filter_map
      (fun instance ->
        if Combinator_expansion.expands expansion (Mono.binding instance).var
        then Some (Mono.func instance)
        else None)
      (Mono.functions mono)
  in
  match List.concat_map lower (Mono.functions mono) with
  | functions ->
      Ok
        (unreachable_value_calls state
           (constant_closures state
              (Known_closures.program
                 (Combinator_expansion.program state.authority state.names combinators
                    {
                      Core_ir.datatypes = Mono.datatypes mono;
                      functions;
                      entries = List.map Mono.func (Mono.entries mono);
                      objects = List.rev state.objects.written;
                    }))))
  | exception Refused error -> Error error
