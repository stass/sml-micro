(* Lower: the core program from the typed tree, one function instance at a
   time.

   Data flow.  [program] first reads, from the text of every function
   instance's binding, which values each function uses and binds
   ([scope_of]), and from that which variables of enclosing functions
   each function must take as parameters ([captures]).  Then it lowers
   each instance in Mono's order ([lower_function]): an expression
   lowers into the bindings of the block being built and answers the
   operands of its leaves ([lower_exp]); a pattern lowers to one core
   pattern for each leaf and the variables it binds ([lower_pat]).
   Every capture leaves lowering not known and every application of a
   function value a call through it; last, Known_closures marks the
   captures and makes direct the calls it derives from the whole program,
   so no instance's lowering decides what another's sites pass.

   Invariants.  The environment maps each source variable in scope to the
   operands of its leaves, so a variable bound to a variable or a
   constant costs no binding.  Every type is spread by Mono's lookup at
   the instance being lowered.  A [while] becomes a function lowered
   inside the same instance, its variables taken as parameters as a
   nested function's are.  A region is a name with no leaf: every
   operation that names one names the innermost region open where it is
   lowered, a call passes it exactly where its callee's type passes one,
   and code takes a region parameter exactly where its type passes one,
   a loop function where its body names the region open around it.

   Failure.  A refusal of the program raises [Refused], which [program]
   answers as an error; a state Mono or the match check already excluded
   stops with Internal_error. *)

type reason =
  | Constant_too_large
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

(* What a piece of a function's text uses and binds *)

(* [uses]: the values it names; [calls]: the known functions it names;
   [binds]: the values its patterns bind, nested functions' included;
   [nested]: the functions of the [fun] groups inside it;
   [known_names]: the values bound by [val] directly to a [fn]. *)
type tally = {
  mono : Mono.t;
  mutable uses : Var_set.t;
  mutable calls : Var_set.t;
  mutable binds : Var_set.t;
  mutable nested : Typed_tree.function_binding list;
  binder_types : Types.t Var_map.t ref;
  known_names : Var_set.t ref;
}

let rec tally_exp tally (exp : Typed_tree.exp) =
  let each = List.iter (tally_exp tally) in
  match exp.desc with
  (* A region is a name, never a value, so no function captures it. *)
  | Var _ when Types.is_region exp.ty -> ()
  | Var var -> (
      match Mono.classify tally.mono var with
      | Known_function -> tally.calls <- Var_set.add var tally.calls
      | Value -> tally.uses <- Var_set.add var tally.uses
      (* Never a capture: Mono refuses a reached use from nested code, and
         an unreached nested function must not add one to its parent. *)
      | Polymorphic_value -> ())
  | Literal _ | Con _ | Operation _ -> ()
  | Tuple parts | Sequence parts | List parts -> each parts
  | Select { record; _ } -> each [ record ]
  | Record fields ->
      each (List.map (fun { Typed_tree.value; _ } -> value) fields)
  | Let { decs; body } ->
      List.iter (tally_dec tally) decs;
      each [ body ]
  | Apply { func; arg } -> each [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
  | If { condition; consequent; alternative } ->
      each [ condition; consequent; alternative ]
  | While { condition; body } -> each [ condition; body ]
  | Case { subject; rules; written = _ } ->
      each [ subject ];
      List.iter (tally_rule tally) rules
  | Fn rules -> List.iter (tally_rule tally) rules
  | Region_block { limit; body; region = _ } -> each [ limit; body ]
  | At { exp = placed; region = _ } -> each [ placed ]
  | Build _ -> Internal_error.at exp.span "a build, which monomorphization refuses"
  | Parse _ ->
      Internal_error.at exp.span "a parse form, which monomorphization refuses"

and tally_rule tally (rule : Typed_tree.rule) =
  tally_pat tally rule.pat;
  Option.iter (tally_exp tally) rule.guard;
  tally_exp tally rule.body

and tally_pat tally (pat : Typed_tree.pat) =
  let bind_at ty var =
    tally.binds <- Var_set.add var tally.binds;
    tally.binder_types := Var_map.add var ty !(tally.binder_types)
  in
  let bind = bind_at pat.ty in
  match pat.desc with
  | Pat_bind var -> bind var
  | Pat_as { var; pat = inner } ->
      bind var;
      tally_pat tally inner
  | Pat_con { arg = Some arg; _ } -> tally_pat tally arg
  | Pat_wildcard | Pat_literal _ | Pat_con { arg = None; _ } -> ()
  | Pat_tuple parts | Pat_list parts -> List.iter (tally_pat tally) parts
  | Pat_record fields ->
      List.iter
        (fun (field : (_, _) Typed_tree.field) -> tally_pat tally field.value)
        fields
  | Pat_bits { fields; _ } ->
      List.iter
        (fun (var, ty) -> bind_at ty var)
        (Typed_tree_walk.bit_binders fields);
      (* A pin reads the variable it names, as a use of it does. *)
      List.iter
        (fun (var, ty) -> tally_exp tally { desc = Var var; ty; span = pat.span })
        (Typed_tree_walk.bit_pins fields)

and tally_dec tally (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.iter
        (fun (binding : Typed_tree.val_binding) ->
          tally_exp tally binding.definition;
          tally_pat tally binding.pattern;
          match binding.pattern.desc with
          | Pat_bind var when is_fn binding.definition ->
              tally.known_names := Var_set.add var !(tally.known_names)
          | Pat_bind _ | Pat_as _ | Pat_con _ | Pat_wildcard | Pat_literal _
          | Pat_tuple _ | Pat_list _ | Pat_record _ | Pat_bits _ ->
              ())
        bindings
  | Fun { functions; _ } ->
      tally.nested <- tally.nested @ functions;
      List.iter (tally_clauses tally) functions
  | Local { hidden; visible } -> List.iter (tally_dec tally) (hidden @ visible)
  | Datatype _ -> ()

and tally_clauses tally (binding : Typed_tree.function_binding) =
  List.iter
    (fun (clause : Typed_tree.clause Ast.node) ->
      List.iter (tally_pat tally) clause.desc.params;
      List.iter (tally_exp tally) (Typed_tree_walk.clause_exps clause.desc))
    binding.clauses

(* Whether [exp] is a [fn], placed or not. *)
and is_fn (exp : Typed_tree.exp) =
  match exp.desc with
  | Fn _ -> true
  | At { exp = placed; region = _ } -> is_fn placed
  | Var _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Region_block _ | Build _ | Parse _ ->
      false

let new_tally mono binder_types known_names =
  {
    mono;
    uses = Var_set.empty;
    calls = Var_set.empty;
    binds = Var_set.empty;
    nested = [];
    binder_types;
    known_names;
  }

(* The variables of enclosing functions that every function uses *)

(* [binder_types]: every value bound in the text of a lowered function,
   with its type; a value used and not among them is a top-level value.
   [captures]: for each function, the values bound outside its text and
   inside an enclosing function that it uses, itself or through the
   nested functions it calls.  [known_names]: every value bound by [val]
   directly to a [fn] in the text of a lowered function, whose
   applications are calls of a known function. *)
type scope = {
  binder_types : Types.t Var_map.t;
  captures : Var_set.t Var_map.t;
  known_names : Var_set.t;
}

(* The captures of a piece of text that [tally] read, given the captures
   of the functions it calls. *)
let captured_by binder_types captures tally =
  let local var = Var_map.mem var binder_types in
  let called =
    Var_set.fold
      (fun callee found ->
        match Var_map.find_opt callee captures with
        | Some captured -> Var_set.union captured found
        | None -> found)
      tally.calls Var_set.empty
  in
  Var_set.diff
    (Var_set.union (Var_set.filter local tally.uses) called)
    tally.binds

(* The tally of every function binding in the text of [bindings], each
   once, nested ones found in the text of the ones that hold them. *)
let rec tally_all mono binder_types known_names tallies = function
  | [] -> tallies
  | (binding : Typed_tree.function_binding) :: rest ->
      if Var_map.mem binding.var tallies then
        tally_all mono binder_types known_names tallies rest
      else
        let tally = new_tally mono binder_types known_names in
        tally_clauses tally binding;
        tally_all mono binder_types known_names
          (Var_map.add binding.var tally tallies)
          (tally.nested @ rest)

(* A function's captures grow with those of the functions it calls, until
   none grows: a fixpoint over the recursive groups. *)
let rec settle_captures binder_types tallies captures =
  let next = Var_map.map (captured_by binder_types captures) tallies in
  if Var_map.equal Var_set.equal next captures then captures
  else settle_captures binder_types tallies next

let scope_of mono =
  let binder_types = ref Var_map.empty in
  let known_names = ref Var_set.empty in
  let tallies =
    tally_all mono binder_types known_names Var_map.empty
      (List.map Mono.binding (Mono.functions mono))
  in
  let binder_types = !binder_types in
  let captures =
    settle_captures binder_types tallies
      (Var_map.map (fun _ -> Var_set.empty) tallies)
  in
  { binder_types; captures; known_names = !known_names }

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
  | Owner_bytes of string

module Object_table = Hashtbl.Make (struct
  type t = Core_type.leaf * source

  let equal (leaf, source) (leaf', source') =
    (match (source, source') with
    (* The evaluator's owner of a view, by identity: every view cut from
       one owner names one object, and owners built apart are apart. *)
    | Owner_bytes owner, Owner_bytes owner' -> owner == owner'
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
        | Owner_bytes owner -> String.length owner )
end)

(* The constant objects written so far: the number each got, and the
   objects, last first, so that each object follows the ones its
   contents reference. *)
type objects = {
  ids : int Object_table.t;
  mutable written : Core_ir.constant_object list;
}

type state = {
  names : Core_name.supply;
  authority : Core_name.authority;
  mono : Mono.t;
  scope : scope;
  values : Value.t Var_map.t;
  constant_nodes : int ref;
      (* the constant nodes the uses of top-level values may still make,
         all uses of the program together *)
  objects : objects;
  declarations : Core_ir.datatype_declaration Datatype_map.t;
  mutable inner_functions : Core_ir.func list;
      (* the functions of the [while] loops and the codes of the [fn]s of
         the instance being lowered, last first *)
}

(* A variable of a polymorphic local [val] at one of its value
   instances. *)
module Instance_var_map = Map.Make (struct
  type t = Value_var.t * int

  let compare (a, i) (b, j) =
    match Value_var.compare a b with 0 -> Int.compare i j | order -> order
end)

(* [place]: where the code being lowered stands, the body of the function
   instance being lowered or a value instance's definition in it, the one
   input to every question asked of Mono about its types and uses; [env]:
   the operands of the leaves of each source variable in scope;
   [instance_env]: those of each variable of a polymorphic local [val] in
   scope, at each of its value instances (by Mono.value_number);
   [innermost]: the innermost region open, the nearest enclosing region
   block of the code being lowered or else the region it takes (a loop's
   own region inside a loop), if any. *)
type cx = {
  state : state;
  place : Mono.place;
  env : Core_ir.operand list Var_map.t;
  instance_env : Core_ir.operand list Instance_var_map.t;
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
  | Vector _ | Owner ->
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
  | [ (Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Vector _ | Owner | Function _) ]
  | _ :: _ :: _ ->
      Internal_error.at exp.span "an array of zeros of no array type"

let declaration state span datatype =
  match Datatype_map.find_opt datatype state.declarations with
  | Some declaration -> declaration
  | None -> Internal_error.at span "a datatype instance Mono did not declare"

(* The captured variables of [captured] as parameters: each one's leaves at
   the instance, as fresh variables named after it. *)
let capture_parameters cx captured =
  List.map
    (fun var ->
      let ty =
        match Var_map.find_opt var cx.state.scope.binder_types with
        | Some ty -> ty
        | None ->
            Internal_error.at (Value_var.span var)
              "a captured variable with no binder"
      in
      let span = Value_var.span var in
      (var, List.map (fresh cx (Value_var.name var) span) (leaves cx span ty)))
    (Var_set.elements captured)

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
let enclosing_captures captured =
  captures (List.map (fun (var, vars) -> (Value_var.name var, vars)) captured)

let lookup cx span var =
  match Var_map.find_opt var cx.env with
  | Some found -> found
  | None -> Internal_error.at span "a local variable out of scope"

(* The operands of the variables [captured] that a nested function takes,
   from [cx]. *)
let pass_captures cx span captured = List.concat_map (lookup cx span) captured

(* Constants *)

let literal_constant span (literal : Typed_tree.literal) : Core_ir.constant =
  match literal with
  | Integer_value { at; value } -> Integer { integer = at; value }
  | Char_value character -> Char character
  | Float_value pattern -> Float pattern
  | String_value _ -> Internal_error.at span "a literal Mono refused"

let is_bool (con : Constructor.t) =
  match con.owner with
  | Builtin Bool -> true
  | Builtin
      ( Integer _ | Float _ | Char | String | List | Option | Result | Ref
      | Array | Vector | Bytes | Bits )
  | Declared _ ->
      false

let constructor_at cx span ty (con : Constructor.t) : Core_ir.constructor =
  match leaves cx span ty with
  | [ Datatype datatype ] -> { datatype; index = con.index }
  (* [ref] is the one constructor of an object: applied, it is a new ref
     (lowered before this is asked); matched, it is not compiled yet. *)
  | [ Ref _ ] -> refuse Ref_pattern span
  | []
  | [ (Integer _ | Float _ | Bool | Char | Array _ | Vector _ | Owner | Function _) ]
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
  | Array _ | Vector _ | Region _ | Bit_string _ ->
      Internal_error.at span "an applied constant that is no function value"

(* Where the values of [constructor] lie, as layout places them. *)
let placement (state : state) (constructor : Core_ir.constructor) =
  Layout.placement (Mono.layout state.mono) constructor.datatype
    constructor.index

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
  | Vector _ | Function _ | Region _ | Bit_string _ ->
      [ value ]

(* The view an atom of a top-level value is, with where it was placed;
   none for any other atom. *)
let view_of (atom : Value.t) =
  match atom with
  | Bit_string { bits; home } -> Some (bits, home)
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
  | Array _ | Vector _ | Function _ | Region _ ->
      None

let held_view (constant : Mono.constant) =
  match constant with
  | Data atom -> view_of atom
  | Function _ | Construction _ | Elements _ -> None

(* Each of [atoms] with its leaves, cut in order from [leaves]: three for
   an atom [is_view] says is a view (Mono.view_leaves), one for any
   other. *)
let rec with_leaves span leaves atoms ~is_view =
  match atoms with
  | [] ->
      if List.is_empty leaves then []
      else Internal_error.at span "a top-level value of other leaves than its type"
  | atom :: atoms ->
      let count = if is_view atom then List.length Mono.view_leaves else 1 in
      if List.length leaves < count then
        Internal_error.at span "a top-level value of other leaves than its type";
      let own = List.filteri (fun index _ -> index < count) leaves in
      let rest = List.filteri (fun index _ -> index >= count) leaves in
      (own, atom) :: with_leaves span rest atoms ~is_view

(* One constant node more of [nodes], refused past them. *)
let charge_constant span nodes =
  decr nodes;
  if !nodes < 0 then refuse Constant_too_large span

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
  | _, Bit_string _ ->
      (* [value_constants] gives a view its three leaves. *)
      Internal_error.at span "a bytes or bits value as one leaf"
  | _, Region _ ->
      (* Build-time evaluation stops at a region block. *)
      Internal_error.at span "a top-level value holding a region"
  | Vector _, _ -> Internal_error.at span "a top-level value not of its type"
  | Function _, _ ->
      (* Mono's walk gives every function value apart (Mono.constant). *)
      Internal_error.at span "a function value among a top-level value's data"
  | ( (Integer _ | Float _ | Bool | Char | Datatype _ | Owner),
      ( Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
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
   (Mono.view_leaves): its owner, the one byte string object that every
   view cut from the same owner names, and its bit offset and bit length
   in it.  The owner counts one constant node, as each reference to an
   object does. *)
and view_constants state span nodes bits (home : Value.origin) :
    Core_ir.constant list =
  (match home with
  | Global -> ()
  | Local _ -> Internal_error.at span "a top-level bytes value placed in a region");
  charge_constant span nodes;
  let owner = Bit_string.owner bits in
  (* every bit position of the owner fits the [int] of an offset *)
  if String.length owner > Int32.to_int Int32.max_int / 8 then
    refuse Constant_too_large span;
  let int value : Core_ir.constant =
    Integer { integer = I32; value = Exact.of_int value }
  in
  [
    Object
      {
        object_id =
          object_for state span Owner (Owner_bytes owner) (fun () ->
              Byte_string owner);
        object_type = Owner;
      };
    int (Bit_string.at bits);
    int (Bit_string.length bits);
  ]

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
  | Pat_bind var -> Var_map.add var found env
  | Pat_as { var; pat = inner } ->
      bind_simple cx (Var_map.add var found env) inner found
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

(* A bit pattern met among a rule's patterns: the variables those patterns
   bind its subject's three leaves to (Mono.view_leaves), and the pattern,
   whose length the length leaf's pattern tests ([length_pattern]) and
   whose fields the rule's guard or body cuts ([rule_of]). *)
type bit_subject = {
  owner : Core_name.var;
  offset : Core_name.var;
  length : Core_name.var;
  pattern : Typed_tree.bit_pattern;
  span : Span.t;
}

(* [pat] as one core pattern for each leaf, [env] with what it binds, and
   the bit patterns inside it, in the order written. *)
let rec lower_pat cx env (pat : Typed_tree.pat) :
    Core_ir.pattern list * _ * bit_subject list =
  match pat.desc with
  | Pat_wildcard ->
      ( List.map (fun _ -> Core_ir.Pat_wildcard) (leaves cx pat.span pat.ty),
        env,
        [] )
  | Pat_bind var ->
      let vars =
        List.map
          (fresh cx (Value_var.name var) pat.span)
          (leaves cx pat.span pat.ty)
      in
      ( List.map
          (fun var -> Core_ir.Pat_bind { var; pattern = Pat_wildcard })
          vars,
        Var_map.add var (operands vars) env,
        [] )
  | Pat_as { var; pat = inner } ->
      let inner_patterns, env, bits = lower_pat cx env inner in
      let bound =
        List.map2
          (fun leaf pattern ->
            let bound = fresh cx (Value_var.name var) pat.span leaf in
            (bound, Core_ir.Pat_bind { var = bound; pattern }))
          (leaves cx pat.span pat.ty) inner_patterns
      in
      ( List.map snd bound,
        Var_map.add var (operands (List.map fst bound)) env,
        bits )
  | Pat_literal literal ->
      ([ Pat_constant (literal_constant pat.span literal) ], env, [])
  | Pat_con { con; arg = _ } when is_bool con ->
      ( [ Pat_constant (Bool (Constructor.equal con Constructor.bool_true)) ],
        env,
        [] )
  | Pat_con { con; arg } ->
      let constructor = constructor_at cx pat.span pat.ty con in
      let payload, env, bits =
        match arg with
        | None -> ([], env, [])
        | Some arg -> lower_pat cx env arg
      in
      ([ Pat_constructor { constructor; payload } ], env, bits)
  | Pat_tuple parts -> lower_pats cx env parts
  | Pat_record fields ->
      List.fold_left
          (fun (found, env, bits) (position, ty) ->
            match field_pattern fields position with
            | Some field ->
                let patterns, env, more = lower_pat cx env field in
                (found @ patterns, env, bits @ more)
            | None ->
                ( found
                  @ List.map
                      (fun _ -> Core_ir.Pat_wildcard)
                      (leaves cx pat.span ty),
                  env,
                  bits ))
          ([], env, [])
          (List.mapi
             (fun position ty -> (position, ty))
             (field_types pat.span pat.ty))
  | Pat_list elements ->
      let datatype = constructor_at cx pat.span pat.ty Constructor.nil in
      let lowered, env, bits =
        List.fold_left
          (fun (found, env, bits) element ->
            let patterns, env, more = lower_pat cx env element in
            (found @ [ patterns ], env, bits @ more))
          ([], env, []) elements
      in
      let nil =
        Core_ir.Pat_constructor { constructor = datatype; payload = [] }
      in
      let cons element tail =
        Core_ir.Pat_constructor
          { constructor = { datatype with index = Constructor.cons.index };
            payload = element @ [ tail ] }
      in
      ([ List.fold_right cons lowered nil ], env, bits)
  | Pat_bits pattern ->
      let leaf name leaf = fresh cx name pat.span leaf in
      let subject =
        match Mono.view_leaves with
        | [ owner; offset; length ] ->
            {
              owner = leaf "owner" owner;
              offset = leaf "offset" offset;
              length = leaf "length" length;
              pattern;
              span = pat.span;
            }
        | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ ->
            Internal_error.at pat.span "a view of other than three leaves"
      in
      let bound var pattern = Core_ir.Pat_bind { var; pattern } in
      ( [
          bound subject.owner Pat_wildcard;
          bound subject.offset Pat_wildcard;
          bound subject.length (length_pattern pat pattern);
        ],
        env,
        [ subject ] )

(* The pattern on the length leaf of [pat]'s subject, a view, that the
   bit pattern [pattern] makes: the lengths the match check reads it as
   admitting (Bit_test.lengths), one length or every length from the end
   of its static prefix up, a wildcard where that end is 0. *)
and length_pattern (pat : Typed_tree.pat) pattern : Core_ir.pattern =
  let subject : Core_ir.view_type =
    match Types.revealed_view pat.ty with
    | Constructed { tycon = Builtin Bytes; args = _ } -> Bytes_view
    | Constructed { tycon = Builtin Bits; args = _ } -> Bits_view
    | Constructed
        {
          tycon =
            Builtin
              ( Float _ | Bool | List | Option | Result | Ref | Array | Vector
              | Char | Integer _ | String )
            | Datatype _ | Abstract _;
          args = _;
        }
    | Variable _ | Function _ | Tuple _ | Record _ ->
        Internal_error.at pat.span "a bit pattern over other than a view"
  in
  match Bit_test.lengths (Bit_test.read pattern) with
  | Exactly length -> Pat_length { bound = Exactly length; subject }
  | At_least 0 -> Pat_wildcard
  | At_least length -> Pat_length { bound = At_least length; subject }

and lower_pats cx env pats =
  List.fold_left
    (fun (found, env, bits) pat ->
      let patterns, env, more = lower_pat cx env pat in
      (found @ patterns, env, bits @ more))
    ([], env, []) pats

(* Integers *)

let integer_constant integer value : Core_ir.operand =
  Constant (Integer { integer; value })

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

(* Bit patterns: the arithmetic of their fields *)

(* The one leaf, of type [leaf], that [computation] defines. *)
let computed cx builder span leaf computation =
  match define cx builder "bits" span [ leaf ] computation with
  | [ operand ] -> operand
  | [] | _ :: _ :: _ -> Internal_error.at span "a computation of other than one leaf"

let arithmetic cx builder span integer operation left right =
  computed cx builder span (Integer integer)
    (Operation { operation = Arithmetic operation; at = Integer integer; left; right })

let ordering cx builder span integer ordering left right =
  computed cx builder span Bool
    (Operation { operation = Ordering ordering; at = Integer integer; left; right })

let equality cx builder span integer equality left right =
  computed cx builder span Bool
    (Operation { operation = Equality equality; at = Integer integer; left; right })

let bitwise cx builder span integer operation left right =
  computed cx builder span (Integer integer)
    (Integer_operation { operation; at = integer; left; right })

(* [operand], of type [from], as an [into]: its low bits, which are the
   same number wherever [into] holds it. *)
let low_bits cx builder span ~from ~into operand =
  if from = into then operand
  else
    computed cx builder span (Integer into)
      (Convert { from = Integer from; into = Integer into; misfit = Keep_low_bits; operand })

let shift cx builder span integer operation operand count =
  if count = 0 then operand
  else bitwise cx builder span integer operation operand (integer_constant U32 (Exact.of_int count))

let bits_of integer = (Types.integer_form integer).bits

(* The signed integer type of a window value's width. *)
let signed_of (integer : Types.integer) : Types.integer =
  match integer with
  | U32 -> I32
  | U64 -> I64
  | I8 | I16 | I32 | I64 | U8 | U16 ->
      Internal_error.unlocated "a window value of other than u32 or u64"

(* The value whose low [width] bits are set. *)
let low_ones width = Exact.subtract (Exact.shift_left (Exact.of_int 1) width) (Exact.of_int 1)

(* [value]'s low [count] bytes in reverse order, as the byte reversal
   gives them. *)
let reversed_bytes value count =
  let byte k =
    match Exact.floor_divide value (Exact.shift_left (Exact.of_int 1) (8 * k)) with
    | Some above -> (
        match Exact.floor_modulo above (Exact.of_int 256) with
        | Some byte -> byte
        | None -> Internal_error.unlocated "a byte of no value")
    | None -> Internal_error.unlocated "a byte of no value"
  in
  List.fold_left
    (fun reversed k -> Exact.add (Exact.shift_left reversed 8) (byte k))
    Exact.zero (List.init count Fun.id)

(* The bits a field of [width] bits holds where its value is [value]:
   its two's-complement pattern, its bytes reversed for a little-endian
   field of more than one byte. *)
let field_bits ~width ~(endian : Ast.endian) value =
  let pattern =
    match Exact.floor_modulo value (Exact.shift_left (Exact.of_int 1) width) with
    | Some pattern -> pattern
    | None -> Internal_error.unlocated "a field's bits of no value"
  in
  match endian with
  | Little_endian when width >= 16 -> reversed_bytes pattern (width / 8)
  | Little_endian | Big_endian -> pattern

(* The least and the greatest [int]. *)
let int_least = Exact.negate (Exact.shift_left (Exact.of_int 1) 31)
let int_greatest = Exact.subtract (Exact.shift_left (Exact.of_int 1) 31) (Exact.of_int 1)

(* What a rule's guard computes for a field of its bit pattern that its
   body reads, and gives the body: the value of an integer field, or the
   offset and the length of a view where they are not already in scope. *)
type given =
  | Given_value of Types.integer
  | Given_view of { offset : bool; length : bool }
      (** whether the guard computes the view's offset and its length *)

(* The value of the top-level value [var] of an integer type, which a
   size names. *)
let top_integer cx span var =
  match Var_map.find_opt var cx.state.values with
  | Some (Integer value) -> value
  | Some
      ( Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _ | Array _
      | Vector _ | Function _ | Region _ | Bit_string _ )
  | None ->
      Internal_error.at span "a name of a bit pattern with no integer value"

(* Where a field of a bit pattern starts in its subject: [delta] bits
   after [anchor], an [i64] computed at run time from a width known only
   then, or after the subject's start where there is none. *)
type bit_place = { anchor : Core_ir.operand option; delta : int }

(* A field's width: known before the match runs, an [i64] computed at run
   time, or the rest of the subject. *)
type bit_width = Static_width of int | Computed_width of Core_ir.operand | Rest

(* What a rule's guard results in where one of its checks fails: its
   leaves, and [false] followed by a value of each of its gives, which
   nothing reads. *)
type bit_exit = { leaves : Core_type.leaf list; failed : Core_ir.operand list }

(* The walk of a bit pattern's fields: the variables with the fields
   taken so far, and the views of the fields to make once every field is
   present, the last first. *)
type bit_walk = {
  walked : Core_ir.operand list Var_map.t;
  views : (Value_var.t * bit_place * bit_width) list;
}

(* The position [place] names, an [i64]. *)
let position cx builder span { anchor; delta } =
  match anchor with
  | None -> integer_constant I64 (Exact.of_int delta)
  | Some anchor when delta = 0 -> anchor
  | Some anchor ->
      arithmetic cx builder span I64 Add anchor (integer_constant I64 (Exact.of_int delta))

(* The bit offset in the subject's owner of [place], an [int], made only
   where the place is present, so it fits.  One checked addition to the
   subject's offset, none at the subject's start. *)
let owner_offset cx builder span ~offset place =
  match place with
  | { anchor = None; delta = 0 } -> Core_ir.Var offset
  | { anchor = None; delta } ->
      arithmetic cx builder span I32 Add (Var offset) (integer_constant I32 (Exact.of_int delta))
  | { anchor = Some _; _ } ->
      arithmetic cx builder span I32 Add (Var offset)
        (low_bits cx builder span ~from:I64 ~into:I32 (position cx builder span place))

(* The field of [width] bits at [distance] bits from the start of the
   window [loaded] of [window_width] bits, as the integer it binds: shifted
   to the bottom, its bytes reversed if it is little endian, then reduced
   to its width, with its sign where it has one. *)
let cut_field cx builder span ~loaded ~window_width ~distance ~width ~signed
    ~(endian : Ast.endian) =
  let window = Core_ir.window_integer window_width in
  let target = Bit_layout_check.field_integer ~signed ~width in
  let bottom =
    shift cx builder span window Shift_right_logical loaded (window_width - distance - width)
  in
  (* A reversal leaves zeros above the field's bytes. *)
  let reversed, clear_above =
    match endian with
    | Little_endian when width >= 16 ->
        ( computed cx builder span (Integer window)
            (Reverse_bytes { at = window; count = width / 8; operand = bottom }),
          true )
    | Little_endian | Big_endian -> (bottom, distance = 0)
  in
  if bits_of target = width then low_bits cx builder span ~from:window ~into:target reversed
  else if not signed then
    let masked =
      if clear_above then reversed
      else
        bitwise cx builder span window And reversed
          (integer_constant window (low_ones width))
    in
    low_bits cx builder span ~from:window ~into:target masked
  else
    let signed_window = signed_of window in
    let spare = bits_of window - width in
    let raised =
      shift cx builder span signed_window Shift_left
        (low_bits cx builder span ~from:window ~into:signed_window reversed)
        spare
    in
    low_bits cx builder span ~from:signed_window ~into:target
      (shift cx builder span signed_window Shift_right_arithmetic raised spare)

(* Expressions *)

let bool_rules ~on_true ~on_false : Core_ir.rule list =
  [
    { guard = None; patterns = [ Pat_constant (Bool true) ]; body = block on_true };
    { guard = None; patterns = [ Pat_constant (Bool false) ]; body = block on_false };
  ]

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
let bound_in_code cx var = Var_map.mem var cx.state.scope.binder_types

(* Whether [var] names a [fun], called directly; any other variable holds
   a value, a function value where it is applied. *)
let is_known_function cx var =
  match Mono.classify cx.state.mono var with
  | Known_function -> true
  | Polymorphic_value | Value -> false

let rec lower_exp ?(name = "t") cx builder (exp : Typed_tree.exp) :
    Core_ir.operand list =
  match exp.desc with
  | Literal literal ->
      [ Constant (literal_constant exp.span literal) ]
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
      | Variable _ | Tuple _ | Record _ | Constructed _ ->
          Internal_error.at exp.span "a primitive not of a function type")
  | Fn rules -> lower_fn ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp rules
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
          lower_exp ~name cx builder body)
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
      lower_placed ~name cx builder placed
        (Core_ir.in_region cx.state.authority (innermost cx exp.span))
  | Case { subject; rules; written = _ } ->
      let subjects = lower_exp cx builder subject in
      let rule (rule : Typed_tree.rule) : Core_ir.rule =
        let patterns, env, bits = lower_pat cx cx.env rule.pat in
        lower_rule { cx with env } patterns bits rule.guard rule.body
      in
      let result = leaves cx exp.span exp.ty in
      define cx builder name exp.span result
        (Match
           {
             subjects;
             rules = List.map rule rules;
           })
  | Build _ -> Internal_error.at exp.span "a build, which monomorphization refuses"
  | Parse _ ->
      Internal_error.at exp.span "a parse form, which monomorphization refuses"

(* Each of [exps] in order, the operands of each. *)
and lower_each cx builder exps =
  List.rev
    (List.fold_left
       (fun found exp -> lower_exp cx builder exp :: found)
       [] exps)

(* A variable in scope, or a top-level value as its constants. *)
and lower_var cx (exp : Typed_tree.exp) var =
  match Var_map.find_opt var cx.env with
  | Some found -> found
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
          | Some found -> found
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
  match (head.desc, applied) with
  | Var var, _ when is_known_function cx var ->
      lower_call ~name cx builder exp head var applied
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
      apply_values ~name ~written:(applied_head cx head) cx builder
        (lower_exp cx builder head) applied

(* How the locality rules read an application of [head], which is no
   [fun]: a [fn], placed or not, applied where it stands, or a name bound
   by [val] directly to one, is a call of a known function; anything else,
   an alias bound inside a function among them, is a call through a
   function value. *)
and applied_head cx (head : Typed_tree.exp) : Core_ir.applied =
  match head.desc with
  | Var var when Var_set.mem var cx.state.scope.known_names -> Known_name
  | (Fn _ | At _) when is_fn head -> Known_name
  | Var _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      Function_value

(* [exp], which typing admits under [at] only as a [fn] or a constructor
   applied, [ref] included, with the object it builds placed at
   [placed]. *)
and lower_placed ~name cx builder (exp : Typed_tree.exp) placed =
  match spine exp [] with
  | { desc = Fn rules; _ }, [] -> lower_fn ~name ~placed cx builder exp rules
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
  | [ (Integer _ | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner | Function _) ]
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
      | Vector _ | Owner | Function _ ),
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
            lower_function_value ~name:"constant" (at place) builder use
              (Mono.binding callee).var callee [] [] )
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
            | Call _ | Call_with_environment _ | Call_value _ | Construct _
            | New_ref _ | Read_ref _ | Write_ref _ | New_array _
            | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
            | Length _
            | Load_window _ | Reverse_bytes _ | Match _ | Decide _ | Region_block _ ),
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
    push_code cx ~name:code_name ~wraps:None exp.span ~own ~captured:[]
      ~captures:[]
      ~signature:(signature cx exp.span exp.ty ~arguments:1)
      body
  in
  closure_of ~name ~placed:(Core_ir.heap cx.state.authority) cx builder exp.span exp.ty code []

(* Closure code of its own, beside the other inner code of the instance
   being lowered: [own] its own parameters, [captured] the parameters of
   each capture in order, [captures] their records; [wraps] the known
   function it passes them on to, where it is the last [fn] of that
   function used as a value; [signature] the type of its closures, whose
   results and marks it takes and which decides its region parameter;
   [body] its body, given that parameter as the innermost open region. *)
and push_code cx ~name ~wraps span ~own ~captured ~captures
    ~(signature : Core_type.function_type) body =
  let region = region_parameter cx span signature in
  let body = body (Option.map opening region) in
  let code =
    match wraps with
    | None -> Core_name.func cx.state.names name span
    | Some wraps -> Core_name.wrapper cx.state.names name span ~wraps
  in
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
      | [ (Integer _ | Float _ | Char | Ref _ | Array _ | Vector _ | Owner | Function _); _ ]
      | [] | [ _ ] | _ :: _ :: _ :: _ ->
          Internal_error.at exp.span "a constructor equality off an enumeration")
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
      define cx builder name exp.span result (Read_element { indexed; index })
  | Element_write, array :: index :: value ->
      ignore (define cx builder name exp.span [] (Write_element { array; index; value }));
      []
  | Object_length, [ indexed ] -> define cx builder name exp.span result (Length indexed)
  | New_zeroed_array, [ length ] -> zeroed_array cx builder ~name exp result (Core_ir.heap cx.state.authority) length
  | New_zeroed_array_in, [ length ] ->
      (* As for [New_array_in], the region argument has no leaves. *)
      zeroed_array cx builder ~name exp result
        (Core_ir.in_region cx.state.authority (innermost cx exp.span))
        length
  | Freeze, [ array ] -> define cx builder name exp.span result (Freeze array)
  | Body _, _ ->
      Internal_error.at exp.span
        "a primitive with a body, which Write_back writes back as its body"
  | Float_sign { format; operation; mask }, [ x ] ->
      let bits = Primitive.bits_type format in
      let reinterpret ~from ~into operand =
        Core_ir.Convert { from; into; misfit = Same_bits; operand }
      in
      let one name computation =
        match define cx builder name exp.span [ Integer bits ] computation with
        | [ operand ] -> operand
        | [] | _ :: _ :: _ ->
            Internal_error.at exp.span "a leaf defined as other than one"
      in
      let pattern = one "bits" (reinterpret ~from:(Float format) ~into:(Integer bits) x) in
      let masked =
        one "masked"
          (Integer_operation
             { operation; at = bits; left = pattern; right = integer_constant bits mask })
      in
      compute builder (reinterpret ~from:(Integer bits) ~into:(Float format) masked)
  | ( ( Operation _ | Unit_equality _ | Constructor_equality _
      | Integer_operation _ | Negate _ | Absolute _ | Complement _ | Convert _
      | Convert_option _ | Float_sign _ | Deref | Assign | New_array
      | New_array_in | Try_new_array_in | Element_read
      | Element_write | Object_length | New_zeroed_array | New_zeroed_array_in | Freeze ),
      _ ) ->
      Internal_error.at exp.span "a primitive's operand of another shape"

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
      | Owner | Function _ ->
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
   call that passes its own arguments, then the variables of enclosing
   functions it uses, and applies the value it answers to the rest; with
   fewer, a use of it as a value. *)
and lower_call ~name cx builder (exp : Typed_tree.exp)
    (head : Typed_tree.exp) var applied =
  let callee = Mono.callee cx.state.mono cx.place head.span var head.ty in
  let arity = Mono.arity (Mono.binding callee) in
  let captured =
    match Var_map.find_opt var cx.state.scope.captures with
    | Some captured -> Var_set.elements captured
    | None -> []
  in
  if List.length applied < arity then
    lower_function_value ~name cx builder head var callee captured applied
  else
    let call_args = List.filteri (fun i _ -> i < arity) applied in
    let further = List.filteri (fun i _ -> i >= arity) applied in
    let call_node =
      match List.rev call_args with
      | (node, _) :: _ -> node
      | [] -> Internal_error.at exp.span "a call of no argument"
    in
    let own = List.concat (lower_each cx builder (List.map snd call_args)) in
    let passed = pass_captures cx head.span captured in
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

(* The known function [callee] used as a value, applied to [applied], fewer
   arguments than it takes, [captured] the variables of enclosing functions
   it uses: the [fn] of each missing argument, as Standard ML defines them.
   The arguments given are evaluated here, and one closure is built over
   them and the captured variables, that of the first missing argument's
   [fn].  The code of each [fn] but the last builds the next closure over
   what its own closure holds and its argument; the last calls [callee]
   with all of them, in a tail call.  Each [fn] is closure code of its own,
   so a function also called directly stays direct code. *)
and lower_function_value ~name cx builder (head : Typed_tree.exp) var callee
    captured applied =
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
  (* The code of the [fn] of argument [j], counted from 0. *)
  let rec code_of j =
    let domain, range = steps.(j) in
    let own = fresh_leaves domain in
    let held =
      List.init j (fun i ->
          ( Printf.sprintf "argument %d of %s" (i + 1) function_name,
            fresh_leaves (fst steps.(i)) ))
    in
    let enclosing = capture_parameters cx (Var_set.of_list captured) in
    (* The captures in the order their values were bound: the variables
       of enclosing functions, then the arguments given before. *)
    let records = enclosing_captures enclosing @ captures held in
    let held = List.concat_map snd held in
    let passed = List.concat_map snd enclosing in
    let arrow = if j = 0 then head.ty else snd steps.(j - 1) in
    let signature = signature cx span arrow ~arguments:1 in
    let results = signature.results in
    let body innermost =
      let inside = entered cx ~env:Var_map.empty ~innermost in
      block (fun builder ->
          if j + 1 < arity then
            closure_of ~name:function_name ~placed:(Core_ir.heap inside.state.authority) inside builder span
              range (code_of (j + 1))
              (operands (passed @ held @ own))
          else
            define inside builder function_name span results
              (Core_ir.call cx.state.authority
                ~callee:(Mono.func callee)
                ~region:(passed_region inside span called)
                ~arguments:(operands (held @ own @ passed))
                ~contract:(contract cx span var head.ty ~arguments:arity)))
    in
    push_code cx ~name:function_name ~wraps:(if j + 1 = arity then Some (Mono.func callee) else None) span ~own
      ~captured:(passed @ held)
      ~captures:records ~signature body
  in
  let given_count = List.length applied in
  let ty = if given_count = 0 then head.ty else snd steps.(given_count - 1) in
  let first = code_of given_count in
  closure_of ~name ~placed:(Core_ir.heap cx.state.authority) cx builder span ty first
    (pass_captures cx span captured @ given)

(* A rule of a match whose [patterns] bound the variables of [cx] and the
   subjects of the bit patterns [bits]: its guard and its body, each a
   block of its own ([rule_of]). *)
and lower_rule cx patterns bits guard (body : Typed_tree.exp) : Core_ir.rule =
  rule_of cx patterns bits guard ~scope:[ body ] (fun cx builder ->
      lower_exp cx builder body)

(* The rule of [patterns], [bits] and [guard] whose body [body] gives in
   [cx] with the fields of [bits] it uses, all of which [scope] holds.
   The length patterns among [patterns] make the checks of [bits] that
   are facts about the length.  A rule whose bit patterns make another
   check, or that has a guard of its own, makes them in its guard, which
   loads and cuts every field the guard or the body reads and gives the
   body those the body reads, so no field is loaded twice for the rule; a
   rule with neither loads its body's fields in its body, where the
   length patterns have established their presence. *)
and rule_of cx patterns bits guard ~scope body : Core_ir.rule =
  let tested =
    List.exists (fun subject -> Bit_test.tested (Bit_test.read subject.pattern)) bits
  in
  match (guard, tested) with
  | None, false ->
      let body builder =
        bit_fields cx builder ~exit:None ~needed:(uses_in cx scope) bits (fun walked builder ->
            body { cx with env = walked } builder)
      in
      { patterns; guard = None; body = block body }
  | Some _, _ | None, true ->
      let given = given_fields bits (uses_in cx scope) in
      let leaves = List.concat_map (fun (_, _, given) -> given_leaves given) given in
      let exit =
        {
          leaves = Bool :: leaves;
          failed =
            Constant (Bool false)
            :: List.map
                 (fun (leaf : Core_type.leaf) : Core_ir.operand ->
                   match leaf with
                   | Integer integer -> integer_constant integer Exact.zero
                   | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
                   | Owner | Function _ ->
                       Internal_error.unlocated "a bit pattern gives other than an integer")
                 leaves;
        }
      in
      let needed = uses_in cx (Option.to_list guard @ scope) in
      (* The fields the body reads as the guard took them, where it
         passed. *)
      let taken = ref None in
      let test =
        block (fun builder ->
            bit_fields cx builder ~exit:(Some exit) ~needed bits (fun walked builder ->
                taken := Some walked;
                let passed =
                  match guard with
                  | Some guard -> lower_exp { cx with env = walked } builder guard
                  | None -> [ Core_ir.Constant (Bool true) ]
                in
                passed
                @ List.concat_map
                    (fun (var, _, given) -> fst (given_split given (Var_map.find var walked)))
                    given))
      in
      let taken =
        match !taken with
        | Some taken -> taken
        | None -> Internal_error.unlocated "a guard whose fields were never all taken"
      in
      (* The body reads each field as the guard took it, a leaf the guard
         computed as the leaf it gives. *)
      let gives =
        List.map
          (fun (var, span, given) ->
            (var, given, List.map (fresh cx (Value_var.name var) span) (given_leaves given)))
          given
      in
      let env =
        List.fold_left
          (fun env (var, given, vars) ->
            Var_map.add var
              (snd (given_split given (Var_map.find var taken)) (operands vars))
              env)
          cx.env gives
      in
      {
        patterns;
        guard = Some { test; gives = List.concat_map (fun (_, _, vars) -> vars) gives };
        body = block (body { cx with env });
      }

(* The fields of [bits] that [used] reads, each with what the guard
   computes for it, and so gives the body: the value of an integer field;
   of a view, whose owner is its subject's, the offset unless the field
   starts the subject and the length unless its width is static or it is
   the whole subject. *)
and given_fields bits used =
  List.concat_map
    (fun { pattern; _ } ->
      let static_start j =
        List.fold_left
          (fun start i ->
            match (start, Bit_layout_check.static_width pattern.schedule i) with
            | Some start, Some width -> Some (start + width)
            | None, _ | _, None -> None)
          (Some 0) (List.init j Fun.id)
      in
      List.filter_map
        (fun (j, (field : Typed_tree.bit_field)) ->
          match (field.term, field.format) with
          | Bit_bind { var; _ }, Bit_integer { signed; width; _ } when Var_set.mem var used ->
              Some (var, field.term_span, Given_value (Bit_layout_check.field_integer ~signed ~width))
          | Bit_bind { var; _ }, Bit_run { size; _ } when Var_set.mem var used ->
              let at_start = static_start j = Some 0 in
              let static = Option.is_some (Bit_layout_check.static_width pattern.schedule j) in
              Some
                ( var,
                  field.term_span,
                  Given_view
                    { offset = not at_start; length = not (static || (size = None && at_start)) } )
          | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Bit_integer _ | Bit_run _) ->
              None)
        (List.mapi (fun j field -> (j, field)) pattern.fields))
    bits

and given_leaves : given -> Core_type.leaf list = function
  | Given_value integer -> [ Integer integer ]
  | Given_view { offset; length } ->
      List.filter_map
        (fun (computed, leaf) -> if computed then Some leaf else None)
        [ (offset, Core_type.Integer I32); (length, Integer I32) ]

(* A field's leaves as the guard took them split into those the guard
   gives and, from the leaves that give them, the field's leaves in the
   body. *)
and given_split given (taken : Core_ir.operand list) =
  match (given, taken) with
  | Given_value _, [ value ] -> ([ value ], fun gives -> gives)
  | Given_view { offset = gives_offset; length = gives_length }, [ owner; offset; length ] ->
      let pick computed operand = if computed then [ operand ] else [] in
      ( pick gives_offset offset @ pick gives_length length,
        fun gives ->
          let from_gives computed operand gives =
            match (computed, gives) with
            | true, give :: rest -> (give, rest)
            | false, _ -> (operand, gives)
            | true, [] -> Internal_error.unlocated "a view given too few leaves"
          in
          let offset, gives = from_gives gives_offset offset gives in
          let length, _ = from_gives gives_length length gives in
          [ owner; offset; length ] )
  | (Given_value _ | Given_view _), _ -> Internal_error.unlocated "a field given of other leaves"

(* [k walked builder] once every field of [subjects] that [needed] reads,
   each in turn, is taken and every check beyond its length has passed,
   with [walked] [cx]'s variables and those fields; the guard's failure
   where a check fails ([exit]). *)
and bit_fields cx builder ~exit ~needed subjects k =
  match subjects with
  | [] -> k cx.env builder
  | subject :: rest ->
      subject_fields cx builder ~exit ~needed subject (fun walked builder ->
          bit_fields { cx with env = walked } builder ~exit ~needed rest k)

(* [k builder] where [condition] holds; where it does not, the guard gives
   [false].  A rule without a guard has no check to make. *)
and passing cx builder ~exit span condition k =
  match exit with
  | None -> Internal_error.at span "a bit check in a rule with no guard"
  | Some { leaves; failed } ->
      define cx builder "checked" span leaves
        (Match
           {
             subjects = [ condition ];
             rules = bool_rules ~on_true:k ~on_false:(fun _ -> failed);
           })

(* The fields of one bit pattern, taken in field order.  A field's width,
   and a start that is not static, are found when the field is reached;
   a width read from the input moves the place of every later field to
   an [i64] computed at run time, compared with the length before
   anything at it is read.  Each window is loaded at its last field, once
   the presence of that field is established: by the length pattern in
   the static prefix, else by a comparison of its end with the length.
   Views are made last, once the leftover input, or the rest's start, is
   compared, when every field is present.  An end check needs no step of
   its own: a field's end not above the length fits [int]. *)
and subject_fields cx builder ~exit ~needed { owner; offset; length; pattern; span } k =
  let fields = Array.of_list pattern.fields in
  let schedule = pattern.schedule in
  let count = Array.length fields in
  let read_by_sizes =
    Var_set.of_list
      (List.concat_map
         (fun (field : Typed_tree.bit_field) ->
           match field.format with
           | Bit_run { size = Some size; _ } -> Bit_size.names size
           | Bit_run { size = None; _ } | Bit_integer _ -> [])
         pattern.fields)
  in
  let has_value j =
    match (fields.(j).term, fields.(j).format) with
    | (Bit_literal _ | Bit_pin _), Bit_integer _ -> true
    | Bit_bind { var; _ }, Bit_integer _ ->
        Var_set.mem var needed || Var_set.mem var read_by_sizes
    | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Bit_run _ | Bit_integer _) ->
        false
  in
  let windows = Bit_windows.divide pattern ~has_value in
  (* A width read from the input, which puts the places after it at run
     time; the rest's is the subject's own length less its start. *)
  let dynamic =
    List.exists
      (fun j ->
        match (Bit_layout_check.static_width schedule j, fields.(j).format) with
        | Some _, _ | None, Bit_run { size = None; _ } -> false
        | None, (Bit_run { size = Some _; _ } | Bit_integer _) -> true)
      (List.init count Fun.id)
  in
  let integer_of var =
    match
      List.find_map
        (fun (field : Typed_tree.bit_field) ->
          match (field.term, field.format) with
          | Bit_bind { var = bound; _ }, Bit_integer { signed; width; _ }
            when Value_var.equal bound var ->
              Some (Bit_layout_check.field_integer ~signed ~width)
          | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Bit_integer _ | Bit_run _) ->
              None)
        pattern.fields
    with
    | Some integer -> integer
    | None -> Internal_error.at span "a size names no integer field"
  in
  let length64 =
    if dynamic then Some (low_bits cx builder span ~from:I32 ~into:I64 (Var length))
    else None
  in
  let length64 () =
    match length64 with
    | Some length -> length
    | None -> Internal_error.at span "a place computed at run time in a static layout"
  in
  let check builder condition k = passing cx builder ~exit span condition k in
  (* [k builder] where [place] lies at or before the end of the subject,
     or with [exactly] at its end; at once in the static prefix, whose
     presence the length pattern establishes. *)
  let reaching ~exactly builder place k =
    match place.anchor with
    | None -> k builder
    | Some _ ->
        let at = position cx builder span place in
        check builder
          (if exactly then equality cx builder span I64 Equal_to at (length64 ())
           else ordering cx builder span I64 Less_or_equal at (length64 ()))
          k
  in
  let present = reaching ~exactly:false in
  let due j wanted =
    List.exists
      (fun (check, (due : Bit_layout_check.due)) ->
        check = wanted && match due with Static -> false | Due_at _ -> true)
      (Bit_layout_check.checks schedule j)
  in
  let finish walk builder =
    let walked =
      List.fold_left
        (fun walked (var, place, width) ->
          let start = owner_offset cx builder span ~offset place in
          let view_length =
            match width with
            | Static_width width -> integer_constant I32 (Exact.of_int width)
            | Computed_width width -> low_bits cx builder span ~from:I64 ~into:I32 width
            | Rest ->
                let from =
                  match place.anchor with
                  | None -> integer_constant I32 (Exact.of_int place.delta)
                  | Some _ ->
                      low_bits cx builder span ~from:I64 ~into:I32
                        (position cx builder span place)
                in
                if from = integer_constant I32 Exact.zero then Var length
                else arithmetic cx builder span I32 Subtract (Var length) from
          in
          Var_map.add var [ Core_ir.Var owner; start; view_length ] walked)
        walk.walked (List.rev walk.views)
    in
    k walked builder
  in
  let rec take j place walk builder =
    if j = count then reaching ~exactly:true builder place (finish walk)
    else
      let field = fields.(j) in
      let aligned builder k =
        if due j Start then
          let phase =
            bitwise cx builder span I64 And (position cx builder span place)
              (integer_constant I64 (Exact.of_int 7))
          in
          check builder
            (equality cx builder span I64 Equal_to phase (integer_constant I64 Exact.zero))
            k
        else k builder
      in
      aligned builder (fun builder ->
          match (Bit_layout_check.static_width schedule j, field.format) with
          | Some width, _ -> taken j place (Static_width width) walk builder
          | None, Bit_run { size = None; _ } ->
              present builder place (fun builder ->
                  finish (viewed field place Rest walk) builder)
          | None, Bit_run { size = Some size; max; run } ->
              size_value cx builder ~check ~walked:walk.walked ~integer_of span size (fun size builder ->
                  let bounded builder k =
                    match max with
                    | None -> k builder
                    | Some max ->
                        check builder
                          (ordering cx builder span I64 Less_or_equal size
                             (integer_constant I64 (Exact.of_int max)))
                          k
                  in
                  check builder
                    (ordering cx builder span I64 Greater_or_equal size
                       (integer_constant I64 Exact.zero))
                    (fun builder ->
                      bounded builder (fun builder ->
                          let width =
                            match run with
                            | Bytes_run ->
                                arithmetic cx builder span I64 Multiply size
                                  (integer_constant I64 (Exact.of_int 8))
                            | Bits_run | Pad_run -> size
                          in
                          taken j place (Computed_width width) walk builder)))
          | None, Bit_integer _ -> Internal_error.at span "an integer field of no static width")
  (* Field [j] at [place], of [width]: the window it ends loaded, its view
     noted, then the next field. *)
  and taken j place width walk builder =
    let next =
      match width with
      | Static_width width -> { place with delta = place.delta + width }
      | Computed_width width ->
          { anchor = Some (arithmetic cx builder span I64 Add (position cx builder span place) width);
            delta = 0 }
      | Rest -> Internal_error.at span "a field after the rest"
    in
    let onward walk builder = take (j + 1) next (viewed fields.(j) place width walk) builder in
    match List.find_opt (fun window -> Bit_windows.last window = j) windows with
    | None -> onward walk builder
    | Some window ->
        let start = { next with delta = next.delta - window.width } in
        present builder next (fun builder ->
            load_window cx builder ~check ~span ~owner ~offset ~fields window start walk onward)
  and viewed (field : Typed_tree.bit_field) place width walk =
    match (field.term, field.format) with
    | Bit_bind { var; _ }, Bit_run _ when Var_set.mem var needed ->
        { walk with views = (var, place, width) :: walk.views }
    | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Bit_run _ | Bit_integer _) -> walk
  in
  take 0 { anchor = None; delta = 0 } { walked = cx.env; views = [] } builder

(* The window [window] at [start] of the subject [owner] and [offset]
   loaded, in one step, then each of its fields bound, and each run of
   adjacent literal and pin fields compared with the value its fields
   require as one value. *)
and load_window cx builder ~check ~span ~owner ~offset ~fields window start walk k =
  let base, displacement =
    match start with
    | { anchor = None; delta } when delta <= Isa.window_displacement_max -> (Core_ir.Var offset, delta)
    | { anchor = Some anchor; delta } when delta <= Isa.window_displacement_max ->
        (owner_offset cx builder span ~offset { anchor = Some anchor; delta = 0 }, delta)
    | { anchor = _; delta = _ } -> (owner_offset cx builder span ~offset start, 0)
  in
  let window_width = window.width in
  let loaded =
    computed cx builder span
      (Integer (Core_ir.window_integer window_width))
      (Load_window { owner = Var owner; offset = base; width = window_width; displacement })
  in
  let content j =
    match (fields.(j) : Typed_tree.bit_field).term with
    | Bit_literal _ | Bit_pin _ -> true
    | Bit_bind _ | Bit_skip -> false
  in
  (* The fields of a run of adjacent content fields at the head of
     [members], and the members after it. *)
  let rec run_of members =
    match members with
    | ((j, _) as first) :: (((next, _) :: _) as rest) when content next && next = j + 1 ->
        let run, after = run_of rest in
        (first :: run, after)
    | first :: rest -> ([ first ], rest)
    | [] -> ([], [])
  in
  let rec each members walk builder =
    match members with
    | [] -> k walk builder
    | (j, distance) :: rest -> (
        let field : Typed_tree.bit_field = fields.(j) in
        match (field.term, field.format) with
        | (Bit_literal _ | Bit_pin _), Bit_integer _ ->
            let run, rest = run_of members in
            compare_run cx builder ~check ~loaded ~window_width ~fields run (fun builder ->
                each rest walk builder)
        | Bit_bind { var; _ }, Bit_integer { signed; width; endian } ->
            let value =
              cut_field cx builder field.term_span ~loaded ~window_width ~distance ~width
                ~signed ~endian
            in
            each rest { walk with walked = Var_map.add var [ value ] walk.walked } builder
        | (Bit_bind _ | Bit_skip | Bit_literal _ | Bit_pin _), (Bit_run _ | Bit_integer _) ->
            Internal_error.at field.term_span "a field of a window with no value")
  in
  each window.fields walk builder

(* [k builder] where the run of adjacent literal and pin fields [run] of
   the window [loaded] holds what they require: one comparison of the
   run's bits with the bits its literals and pins make, after each pin is
   found to fit its field, so that a pin outside its field's range
   matches nothing. *)
and compare_run cx builder ~check ~loaded ~window_width ~fields run k =
  let window = Core_ir.window_integer window_width in
  let span =
    match run with
    | (j, _) :: _ -> (fields.(j) : Typed_tree.bit_field).term_span
    | [] -> Internal_error.unlocated "a run of no field"
  in
  let integer_field j =
    match (fields.(j) : Typed_tree.bit_field).format with
    | Bit_integer { signed; width; endian } -> (signed, width, endian)
    | Bit_run _ -> Internal_error.at span "a literal or pin on a run"
  in
  let first_distance = match run with (_, distance) :: _ -> distance | [] -> 0 in
  let run_end =
    List.fold_left
      (fun _ (j, distance) ->
        let _, width, _ = integer_field j in
        distance + width)
      first_distance run
  in
  let run_width = run_end - first_distance in
  (* The required bits, from the literals, and each pin's bits placed. *)
  let rec expected members literals pins builder =
    match members with
    | [] ->
        let required =
          List.fold_left
            (fun required pin -> bitwise cx builder span window Or required pin)
            (integer_constant window literals) pins
        in
        let bits =
          shift cx builder span window Shift_right_logical loaded (window_width - run_end)
        in
        let bits =
          if first_distance = 0 then bits
          else bitwise cx builder span window And bits (integer_constant window (low_ones run_width))
        in
        check builder (equality cx builder span window Equal_to bits required) k
    | (j, distance) :: rest -> (
        let signed, width, endian = integer_field j in
        let above = run_end - distance - width in
        match (fields.(j) : Typed_tree.bit_field).term with
        | Bit_literal { negative; magnitude } ->
            let value = Exact.of_unsigned_int64 magnitude in
            let value = if negative then Exact.negate value else value in
            let placed = Exact.shift_left (field_bits ~width ~endian value) above in
            expected rest (Exact.add literals placed) pins builder
        | Bit_pin var ->
            let integer = Bit_layout_check.field_integer ~signed ~width in
            let pin = pinned cx span var integer in
            fits cx builder ~check span pin integer ~signed ~width (fun builder ->
                let bits = low_bits cx builder span ~from:integer ~into:window pin in
                let bits =
                  match endian with
                  | Little_endian when width >= 16 ->
                      computed cx builder span (Integer window)
                        (Reverse_bytes { at = window; count = width / 8; operand = bits })
                  | Little_endian | Big_endian ->
                      if width = bits_of window then bits
                      else
                        bitwise cx builder span window And bits
                          (integer_constant window (low_ones width))
                in
                expected rest literals
                  (shift cx builder span window Shift_left bits above :: pins)
                  builder)
        | Bit_bind _ | Bit_skip -> Internal_error.at span "a run of other than literals and pins")
  in
  expected run Exact.zero [] builder

(* The value of the pinned variable [var], of the type [integer] its
   field binds, read as a use of the variable is. *)
and pinned cx span var integer : Core_ir.operand =
  let ty = Types.constructed (Builtin (Integer integer)) [] in
  match lower_var cx { desc = Var var; ty; span } var with
  | [ operand ] -> operand
  | [] | _ :: _ :: _ -> Internal_error.at span "a pin of other than one leaf"

(* [k builder] where [pin], of the type [integer], is a value of a field
   of [width] bits and its signedness. *)
and fits cx builder ~check span pin integer ~signed ~width k =
  if width = bits_of integer then k builder
  else if not signed then
    check builder (ordering cx builder span integer Less_or_equal pin (integer_constant integer (low_ones width))) k
  else
    let bound = Exact.shift_left (Exact.of_int 1) (width - 1) in
    check builder
      (ordering cx builder span integer Greater_or_equal pin (integer_constant integer (Exact.negate bound)))
      (fun builder ->
        check builder
          (ordering cx builder span integer Less_or_equal pin
             (integer_constant integer (Exact.subtract bound (Exact.of_int 1))))
          k)

(* [k value builder] with [size]'s value, an [i64] in [int]'s range,
   where it has one: each name's value in [int], each operation's result
   in [int] and each divisor not zero, every other outcome the failure of
   the size's check. *)
and size_value cx builder ~check ~walked ~integer_of span (size : Typed_tree.bit_size) k =
  let within builder value k =
    check builder
      (ordering cx builder span I64 Greater_or_equal value (integer_constant I64 int_least))
      (fun builder ->
        check builder
          (ordering cx builder span I64 Less_or_equal value (integer_constant I64 int_greatest))
          (k value))
  in
  match size with
  | Bit_size.Literal value -> k (integer_constant I64 value) builder
  | Bit_size.Name var -> (
      match Var_map.find_opt var walked with
      | Some [ value ] ->
          let integer = integer_of var in
          let fitting builder k =
            match integer with
            | I8 | I16 | I32 | U8 | U16 -> k builder
            | U32 | U64 ->
                check builder
                  (ordering cx builder span integer Less_or_equal value
                     (integer_constant integer int_greatest))
                  k
            | I64 -> within builder value (fun _ builder -> k builder)
          in
          fitting builder (fun builder ->
              k (low_bits cx builder span ~from:integer ~into:I64 value) builder)
      | Some ([] | _ :: _ :: _) -> Internal_error.at span "a size names other than one leaf"
      | None -> (
          (* A constant: its value, or no value in [int]. *)
          let value = top_integer cx span var in
          if Exact.compare value int_least >= 0 && Exact.compare value int_greatest <= 0 then
            k (integer_constant I64 value) builder
          else check builder (Constant (Bool false)) (k (integer_constant I64 Exact.zero))))
  | Bit_size.Operation { operator; left; right } ->
      size_value cx builder ~check ~walked ~integer_of span left (fun left builder ->
          size_value cx builder ~check ~walked ~integer_of span right (fun right builder ->
              let nonzero builder k =
                check builder
                  (equality cx builder span I64 Not_equal_to right (integer_constant I64 Exact.zero))
                  k
              in
              let result operation builder =
                within builder (arithmetic cx builder span I64 operation left right) k
              in
              match operator with
              | Ast.Size_add -> result Add builder
              | Size_sub -> result Subtract builder
              | Size_mul -> result Multiply builder
              | Size_div -> nonzero builder (result Floor_divide)
              | Size_mod -> nonzero builder (result Floor_modulo)))

(* The values [exps] name. *)
and uses_in cx exps =
  let tally = new_tally cx.state.mono (ref Var_map.empty) (ref Var_set.empty) in
  List.iter (tally_exp tally) exps;
  tally.uses

(* [fn rules] as a function value: its code is a function of its own, closure
   code, whose own parameters are the leaves of the argument and whose
   captured ones are those of the variables of enclosing code it uses, in
   the order they were bound; the [Fn] passes them from where it stands.
   One rule of a simple pattern binds the argument directly; otherwise the
   body matches it against each rule in turn. *)
and lower_fn ~name ~placed cx builder (exp : Typed_tree.exp) rules =
  let domain =
    match Types.revealed_view exp.ty with
    | Function { domain; _ } -> domain
    | Variable _ | Tuple _ | Record _ | Constructed _ ->
        Internal_error.at exp.span "a fn not of a function type"
  in
  let tally = new_tally cx.state.mono (ref Var_map.empty) (ref Var_set.empty) in
  List.iter (tally_rule tally) rules;
  let captured =
    capture_parameters cx
      (captured_by cx.state.scope.binder_types cx.state.scope.captures tally)
  in
  let records = enclosing_captures captured in
  let env =
    List.fold_left
      (fun env (var, vars) -> Var_map.add var (operands vars) env)
      Var_map.empty captured
  in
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
          let patterns, env, bits = lower_pat inside inside.env rule.pat in
          lower_rule { inside with env } patterns bits rule.guard rule.body
        in
        block (fun builder ->
            define inside builder "t" exp.span results
              (Match
                 {
                   subjects = operands own;
                   rules = List.map rule rules;
                 }))
  in
  let code =
    push_code cx ~name ~wraps:None exp.span ~own
      ~captured:(List.concat_map snd captured)
      ~captures:records ~signature body
  in
  let passed =
    List.concat_map (fun (var, _) -> lookup cx exp.span var) captured
  in
  closure_of ~name ~placed cx builder exp.span exp.ty code passed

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
    | Pat_bind var | Pat_as { var; _ } -> Value_var.name var
    | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _ | Pat_record _
    | Pat_list _ | Pat_bits _ ->
        "t"
  in
  match binding.generalized with
  | [] ->
      [ (binding.pattern, lower_exp ~name cx builder binding.definition, None) ]
  | _ :: _ ->
      List.map
        (fun value ->
          let at = { cx with place = Mono.value_place value } in
          ( binding.pattern,
            lower_exp ~name at builder binding.definition,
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
        let patterns, env, bits = lower_pat at start pat in
        let result = leaves cx (whole : Typed_tree.exp).span whole.ty in
        let rule =
          rule_of { at with env } patterns bits None ~scope:[ whole ]
            (fun inside builder ->
              bind_patterns (scope inside.env) builder ~whole rest continue)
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
  let tally = new_tally cx.state.mono (ref Var_map.empty) (ref Var_set.empty) in
  List.iter (tally_exp tally) [ condition; body ];
  let captured =
    capture_parameters cx
      (captured_by cx.state.scope.binder_types cx.state.scope.captures tally)
  in
  let records = enclosing_captures captured in
  let loop = Core_name.func cx.state.names "while" exp.span in
  let parameters = List.concat_map snd captured in
  let loop_region =
    Option.map
      (fun _ -> opening (Core_name.region cx.state.authority cx.state.names Loop exp.span))
      cx.innermost
  in
  let taken () =
    match loop_region with
    | Some opened when opened.named -> Some opened.region
    | Some _ | None -> None
  in
  let inside =
    entered cx
      ~env:
        (List.fold_left
           (fun env (var, vars) -> Var_map.add var (operands vars) env)
           Var_map.empty captured)
      ~innermost:loop_region
  in
  let again builder =
    ignore (lower_exp inside builder body);
    emit builder
      {
        defined = [];
        computation =
          Core_ir.call cx.state.authority
            ~callee:loop ~region:(taken ()) ~arguments:(operands parameters)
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
  let region = taken () in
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
  let passed =
    List.concat_map (fun (var, _) -> lookup cx exp.span var) captured
  in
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

(* One instance's function: the leaves of its curried arguments, then
   those of the variables of enclosing functions it uses.  One clause of
   simple patterns binds its parameters directly; otherwise the body
   matches the parameters against each clause in turn. *)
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
    capture_parameters cx
      (Option.value ~default:Var_set.empty
         (Var_map.find_opt binding.var state.scope.captures))
  in
  let records = enclosing_captures captured in
  let cx =
    {
      cx with
      env =
        List.fold_left
          (fun env (var, vars) -> Var_map.add var (operands vars) env)
          Var_map.empty captured;
    }
  in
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
        ( List.concat own,
          block (fun builder ->
              lower_exp { cx with env } builder clause.desc.clause_body) )
    | clauses ->
        let own =
          List.concat_map
            (fun (pat : Typed_tree.pat) ->
              List.map (fresh cx "arg" pat.span) (leaves cx pat.span pat.ty))
            first.desc.params
        in
        let rule (clause : Typed_tree.clause Ast.node) : Core_ir.rule =
          let patterns, env, bits = lower_pats cx cx.env clause.desc.params in
          lower_rule { cx with env } patterns bits clause.desc.clause_guard
            clause.desc.clause_body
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
    ~parameters:(own @ List.concat_map snd captured)
    ~captured:records
    ~results
    ~marks:signature.marks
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
            | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
            | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
            | Freeze _ | Read_element _ | Write_element _ | Length _
            | Load_window _ | Reverse_bytes _ | Match _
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
    | Call_with_environment _ | Call_value _ | Fn _ | Construct _ | New_ref _
    | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
    | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Match _ | Decide _ | Region_block _ ->
        { binding with computation = Core_ir.map_sub_blocks bindings binding.computation }
  in
  {
    program with
    functions =
      List.map
        (fun (func : Core_ir.func) -> Core_ir.updated func ~bindings:(bindings func.body.bindings))
        program.functions;
  }

let program authority expansion mono =
  let state =
    {
      names = Mono.supply mono;
      authority;
      mono;
      scope = scope_of mono;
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
    }
  in
  let lower instance =
    state.inner_functions <- [];
    let func = lower_function state instance in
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
