(* Mono: monomorphization.  [program] first checks each entry ([entry])
   against the environment the program leaves.  Then it registers every
   function, datatype and polymorphic local value declaration of the typed
   tree (the functions with the group's quantified variables and the function
   they are nested in; the values with the variables they generalize and the
   code they stand in).  Then a work list settles the instances from the
   entries: it takes a pending datatype instance, whose constructors' payloads
   it spreads, then a pending value instance, whose definition it walks,
   before the next function instance, whose clauses it walks; a type a walk
   spreads names datatype instances, a use of a known function names a
   function instance and a use of a polymorphic local value names a value
   instance, each made the first time and queued.  Every type is counted
   against [max_leaves] and [max_nodes] before it is spread ([counted]), and
   every instance made is counted against the cap ([check_cap]).

   One spreading funnel ([spread]) serves both stages: while collecting
   ([Make]) it makes instances and refuses with [Refused]; for lowering
   ([Find]) it only looks the settled instances up, and anything it would
   refuse or make is an internal error.  [Refused] is raised in two
   places: [refuse] (bounds, unsupported types and uses) and [check_cap]
   (the cap, only while collecting); each carries the path from an entry
   to the instance it was raised in, and [program] catches it.

   Functions as code.  [with_code] runs the same work list over the same
   roots with each function's key widened by the code its parameters are
   given.  A call is decided once, at its head, while the walk of the
   instance it stands in is on it ([decide]), and [codes] keeps each
   function it gave by the instance and the span it is written at; lowering's
   question about the same call finds the code there, or finds none and takes
   a value, so no decision is taken twice or recorded apart.  A call by which
   a function passes its parameters on to itself is not decided: it gives what
   they hold in the instance ([pass_on]), so it calls that instance.

   Messages.  A variable that a message reaches (Message_variables) is part of
   an instance's key by its type as well, so every message operation a walk
   meets sends a type without variables ([walk_operation]).

   Entry: [program]; lowering then asks [leaves], [callee],
   [value_instances] and [value_used]. *)

type unsupported =
  | Captured_polymorphic_value

(* Mono reads every type through Types.revealed_view, which views an
   abstract type as its representation, so none reaches a decision. *)
let revealed_abstract () =
  Internal_error.unlocated "an abstract type Mono did not reveal"

type step = { instance : string; reached_at : Span.t option }

type reason =
  | Too_many_leaves
  | Too_many_nodes
  | Too_many_constants
  | Too_many_instances of {
      datatypes : int;
      functions : int;
      values : int;
      most : (string * int) list;
    }
  | Object_too_large of { constructor : string; words : int }
  | Build_too_long of { bits : int }
  | Unsupported of unsupported

type walk_error = { reason : reason; span : Span.t; path : step list }

type entry_refusal =
  | Entry_unbound
  | Entry_not_function
  | Entry_polymorphic
  | Entry_other_type

type entry_error = { entry_name : string; refusal : entry_refusal }

type error = Entry of entry_error | Walk of walk_error

exception Refused of walk_error

let max_leaves = 256

let max_nodes = 4_096

let max_instances = 4_096

(* Leaves, and keys made of them *)

type leaves = Core_type.leaf list

let compare_arguments = List.compare (List.compare Core_type.compare)

let leaves_text leaves =
  "[" ^ String.concat ", " (List.map Core_type.text leaves) ^ "]"

(* What a function or a value instance is made at, for one variable its
   declaration quantifies: the variable's leaves, and its type where a message
   reaches the variable (Message_variables), since the leaves do not say what
   is sent. *)
type argument = { argument_leaves : leaves; sent_as : Closed_type.t option }

let compare_argument a b =
  match List.compare Core_type.compare a.argument_leaves b.argument_leaves with
  | 0 -> Option.compare Closed_type.compare a.sent_as b.sent_as
  | order -> order

let argument_text { argument_leaves; sent_as } =
  match sent_as with
  | None -> leaves_text argument_leaves
  | Some ty -> "[" ^ Closed_type.text ty ^ "]"

(* A declaration's name with its arguments, each as text, as listings show
   it. *)
let instance_text name arguments = String.concat " " (name :: arguments)

let datatype_instance_text name arguments =
  instance_text name (List.map leaves_text arguments)

let made_text name arguments =
  instance_text name (List.map argument_text arguments)

module Var_map = Map.Make (Value_var)

module Tycon_map = Map.Make (struct
  type t = Types.tycon

  let compare = Types.compare_tycon
end)

module Datatype_key = struct
  type t = { tycon : Types.tycon; arguments : leaves list }

  let compare a b =
    match Types.compare_tycon a.tycon b.tycon with
    | 0 -> compare_arguments a.arguments b.arguments
    | order -> order
end

module Datatype_map = Map.Make (Datatype_key)

(* A function instance's key: its function, the number of the place its
   group is declared in, the arguments for its group's variables and, for each
   of its parameters that takes code, the number of the code it is given,
   or none for a value. *)
module Function_key = struct
  type t = {
    var : Value_var.t;
    inside : int option;
    arguments : argument list;
    codes : int option list;
  }

  let compare a b =
    match Value_var.compare a.var b.var with
    | 0 -> (
        match Option.compare Int.compare a.inside b.inside with
        | 0 -> (
            match List.compare compare_argument a.arguments b.arguments with
            | 0 -> List.compare (Option.compare Int.compare) a.codes b.codes
            | order -> order)
        | order -> order)
    | order -> order
end

module Function_map = Map.Make (Function_key)

(* A value instance's key: the first variable its binding binds, the
   number of the place its [val] is declared in, and the arguments for the
   variables the binding generalizes. *)
module Value_key = struct
  type t = { first : Value_var.t; inside : int; arguments : argument list }

  let compare a b =
    match Value_var.compare a.first b.first with
    | 0 -> (
        match Int.compare a.inside b.inside with
        | 0 -> List.compare compare_argument a.arguments b.arguments
        | order -> order)
    | order -> order
end

module Value_map = Map.Make (Value_key)

(* A function given as code: the number of the place it is given in, and the
   span of the expression that gives it, one of the place: the function as
   written, or the name of a parameter that is passed on. *)
module Code_map = Map.Make (struct
  type t = int * Span.t

  let compare (a, at) (b, at') =
    match Int.compare a b with 0 -> Span.compare at at' | order -> order
end)

(* The value instances of one [val] in one function instance. *)
module Binding_map = Map.Make (struct
  type t = Value_var.t * int

  let compare (a, i) (b, j) =
    match Value_var.compare a b with 0 -> Int.compare i j | order -> order
end)

(* Declarations and instances *)

(* A function of a [fun] group: its binding, the variables its group
   quantifies, and the declaration its group is nested in. *)
type function_info = {
  binding : Typed_tree.function_binding;
  group : Types.variable list;
  nested_in : Value_var.t option;
}

(* The code a construct stands in: its function, and the innermost
   [while] loop or [fn] around it inside that function, each code of its
   own. *)
type code = { in_function : Value_var.t; inner : Span.t option }

(* The code of the [while] loop or [fn] [exp], inside [code]. *)
let inner_code (exp : Typed_tree.exp) code = { code with inner = Some exp.span }

let same_code a b =
  Value_var.equal a.in_function b.in_function
  && Option.equal ( = ) a.inner b.inner

(* A variable of a polymorphic local [val]: its binding, the first
   variable the binding binds, the variables it generalizes, its type in
   the pattern, the code the [val] stands in and the declaration it is
   nested in. *)
type value_info = {
  value_binding : Typed_tree.val_binding;
  first : Value_var.t;
  generalized : Types.variable list;
  binder_ty : Types.t;
  owner : code;
  value_nested_in : Value_var.t;
}

(* Where a declaration inside a function stands: the code it stands in,
   and the innermost declaration around it that makes instances, a
   function or a polymorphic local [val] (named by its first variable).
   A declaration nested in one has its instances made inside each
   instance of it, since its types and captures may name the variables
   that instance assigns. *)
type within = { code : code; around : Value_var.t }

(* A declared datatype: where, and its constructors with their schemes. *)
type declared = {
  declared_at : Span.t;
  constructors : (Constructor.t * Types.scheme) list;
}

(* What a type variable in scope stands for.  [nodes] counts the
   structure of [leaves]: one for each leaf, and beneath each ref, array,
   vector or function type the leaves it holds ([structure_nodes]).  A
   variable standing for unit has no leaf but is still a node, so the
   count is at least one.  A count of a type charges a variable [nodes],
   so a function type nested at each instance of a chain is bounded by
   its structure, not by its one leaf.  A variable that a message reaches has
   its type in [sent_type], whose nodes count where they are more. *)
type assigned = {
  leaves : leaves;
  nodes : int;
  sent_type : Closed_type.t option;
}

type assignment = (Types.variable * assigned) list

type datatype_instance = {
  declared : Core_type.datatype;
  tycon : Types.tycon;
  type_arguments : leaves list;
  made_by : node;  (* a datatype instance is always made by a use *)
  made_at : Span.t;
}

and instance = {
  func : Core_name.func;
  number : int;  (* one numbering over instances of all kinds, in order made *)
  info : function_info;
  enclosing : place option;  (* where its group is declared, none at top *)
  arguments : argument list;  (* one for each variable of [info.group] *)
  assignment : assignment;  (* [enclosing]'s, then the group's *)
  given : given list;  (* one for each of its parameters that takes code *)
  reached_from : origin;
}

(* What an instance's parameter that takes code is given: a code, or none for
   a value.  [leaf] is the parameter's place among the leaves of the declared
   parameters. *)
and given = {
  parameter : Code_parameter.t;
  leaf : int;
  given_code : given_code option;
}

(* A function given as code, in the instance it is written in: a [fn], or a
   known function named with fewer arguments than it takes, whose code is
   that of the first missing argument.  [holds] is the values that a call of
   it passes after its argument: for each of its captured variables, in the
   order of [captured], the variable's own value or what the code it holds
   holds; then the arguments given to a named function. *)
and given_code = {
  code_number : int;
      (* distinct for distinct codes, in the order given: how many functions
         were given or passed on before it *)
  code_func : Core_name.func;
  given_at : Span.t;
  captured : Value_var.t list;  (* in the order they were bound *)
  holds : held_value list;
}

(* A value of one leaf or more, bound at [held_at]: [held_name] is what a
   diagnostic calls it, the variable it was captured as or the argument it is,
   and [held_as] the name of the variables that stand for it.  Codes passed on
   bring values of other instances, so one variable of the source can name
   several of a code's: the names are for reading, never a key. *)
and held_value = {
  held_name : string;
  held_as : string;
  held_at : Span.t;
  held_leaves : leaves;
}

(* A polymorphic local value at one argument for each variable its
   binding generalizes, inside the place its [val] is declared in; always
   made by a use. *)
and value_instance = {
  value_number : int;  (* the same numbering as [instance.number] *)
  value_info : value_info;
  declared_in : place;
  value_arguments : argument list;  (* one for each generalized variable *)
  value_assignment : assignment;  (* [declared_in]'s, then the value's *)
  value_reached_from : origin;
}

(* Where a type in a body is spread, and where a declaration nested in a
   function is declared: a function instance's body, or a value
   instance's definition and pattern.  Its assignment says what every
   type variable in scope there stands for.  Every question about a type
   or a use there, while collecting and while lowering, is asked at it,
   and an instance of a declaration nested there is made inside it. *)
and place = Function_place of instance | Value_place of value_instance

(* Where an instance was first used: none for an entry. *)
and origin = Root | Use of { from : node; at : Span.t }

and node =
  | Entry_node of Value_var.t  (* before its instance is made *)
  | Function_node of instance
  | Datatype_node of datatype_instance
  | Value_node of value_instance

let function_place instance = Function_place instance

let value_place value = Value_place value

let place_assignment = function
  | Function_place instance -> instance.assignment
  | Value_place value -> value.value_assignment

let place_number = function
  | Function_place instance -> instance.number
  | Value_place value -> value.value_number

(* [place] itself, or the innermost place around it, that is an instance
   of the declaration [name]: the chain of places around a use follows
   the source nesting, and a use stands inside the declarations it can
   see, so one is always found. *)
let rec declaration_place span name place =
  let declares, outer =
    match place with
    | Function_place instance ->
        (Value_var.equal instance.info.binding.var name, instance.enclosing)
    | Value_place value ->
        (Value_var.equal value.value_info.first name, Some value.declared_in)
  in
  if declares then place
  else
    match outer with
    | Some outer -> declaration_place span name outer
    | None ->
        Internal_error.at span "a nested declaration used outside its scope"

(* Top-level values as constants *)

(* A function value that a top-level value holds, at the type of its
   position: the use of the known function it is, with the instance
   [callee] that use calls, or of the constructor or primitive it is;
   [at] is the place whose type variables the use's type names.  Lowering
   builds the closure's code from it at [at], wherever the top-level
   value is used. *)
type function_constant =
  | Calls of { callee : instance; use : Typed_tree.exp; at : place }
  | Applies of { applied : Value.t; use : Typed_tree.exp; at : place }

(* An atom of a top-level value (Value: a tuple or a record is its
   fields) at the type of its position, as lowering writes it:
   - [Data]: it holds no function value, so its leaves alone decide its
     constant;
   - [Function]: a function value; [None] where it keeps values of the
     code that made it (Write_back.function_use), which no constant holds;
   - [Construction], [Elements]: a constructed value with a payload, or a
     vector, that holds function values: its payload's atoms or each
     element's; [number] names the one object it is, one for each type
     the value is written at. *)
type constant =
  | Data of Value.t
  | Function of function_constant option
  | Construction of {
      con : Constructor.t;
      number : int;
      payload : constant list;
    }
  | Elements of { number : int; elements : constant list list }

(* An object of the evaluator, by its stamp (Value), which is its identity, at
   a type at a place. Two keys are equal where their types have one
   structure and each type variable stands for the same argument, so a
   function value at either is one instance of its code. Equal leaves are
   not enough: ['a * 'b -> 'b * 'a] lays out alike at ['a = int * int, 'b =
   int] and at ['a = int, 'b = int * int], two instances of its code. *)
module Constant_key = struct
  type t = { stamp : int; assignment : assignment; ty : Types.t }

  let argument_for assignment variable =
    List.find_map
      (fun (other, assigned) ->
        if Types.same_variable variable other then
          Some
            { argument_leaves = assigned.leaves; sent_as = assigned.sent_type }
        else None)
      assignment

  let rec same_type assignment ty assignment' ty' =
    let same a b = same_type assignment a assignment' b in
    match (Types.revealed_view ty, Types.revealed_view ty') with
    | Variable variable, Variable variable' ->
        Option.equal
          (fun a b -> compare_argument a b = 0)
          (argument_for assignment variable)
          (argument_for assignment' variable')
    | Constructed a, Constructed b ->
        Types.same_tycon a.tycon b.tycon && List.equal same a.args b.args
    | Function a, Function b -> same a.domain b.domain && same a.range b.range
    | Tuple parts, Tuple parts' -> List.equal same parts parts'
    | Record fields, Record fields' ->
        List.equal
          (fun (field : Types.field) (field' : Types.field) ->
            String.equal field.label field'.label
            && same field.field_ty field'.field_ty)
          fields fields'
    | (Variable _ | Constructed _ | Function _ | Tuple _ | Record _), _ ->
        false

  let equal key key' =
    Int.equal key.stamp key'.stamp
    && same_type key.assignment key.ty key'.assignment key'.ty

  (* The stamp and the type's first levels, each type variable as the
     leaves it stands for, so equal keys hash alike, and the objects of a
     large value, and one object at many types, spread over the buckets.
     A value's structure is never read. *)
  let hash (key : t) =
    let rec type_hash depth ty =
      if depth = 0 then 0
      else
        let parts tag tys =
          Hashtbl.hash (tag, List.map (type_hash (depth - 1)) tys)
        in
        match Types.revealed_view ty with
        | Variable variable ->
            Hashtbl.hash
              (Option.map
                 (fun argument ->
                   List.map Core_type.hash argument.argument_leaves)
                 (argument_for key.assignment variable))
        | Constructed { args; _ } -> parts 1 args
        | Function { domain; range } -> parts 2 [ domain; range ]
        | Tuple tys -> parts 3 tys
        | Record fields ->
            parts 4
              (List.map (fun (field : Types.field) -> field.field_ty) fields)
    in
    Hashtbl.hash (key.stamp, type_hash 4 key.ty)
end

(* The stamp of an atom of a top-level value that [Constant_table] keeps:
   an object of the evaluator.  A scalar has none: it holds no function
   value, so it is its own constant, made again at no more cost than
   finding it. *)
let kept_stamp span (value : Value.t) =
  match value with
  | Constructed { stamp; _ } | Vector { stamp; _ } | Function { stamp; _ } ->
      Some stamp
  | Integer _ | Float _ | Char _ | String _ | Ref _ | Array _ | Region _ | Writer _ | Process _
  | Bit_string _ ->
      None
  | Record _ -> Internal_error.at span "a record as an atom of a value"

module Constant_table = Hashtbl.Make (Constant_key)

(* The constant nodes the walks of the uses of top-level values may make
   in all, each value's counted once at each type it is written at and
   each reference to it once more, so a short source cannot multiply one
   large value by its uses. *)
let max_constant_nodes = 65_536

type binder = Captures.binder = Known_function | Polymorphic_value | Value

type figures = { versions : int; leaves : int }

type switch = Give_code of figures | Keep_closures

let chosen_figures = { versions = 16; leaves = 8 }

type cause = Versions | Leaves of int | Written_in_callee

type declined = { callee : Value_var.t; given_at : Span.t; cause : cause }

(* What decides the calls that give code: the captures of the program as
   written, the functions whose calls are expanded, and the figures. *)
type giving = {
  captures : Captures.t;
  expanded : Value_var.t -> bool;
  figures : figures;
}

(* Every declaration of the program, from [register]. *)
type registry = {
  functions : function_info Var_map.t;
  datatypes : declared Tycon_map.t;
  values : value_info Var_map.t;
  message_variables : Message_variables.t;
}

(* A message operation a walk met: where it stands, the type of its message,
   closed, the place that type is of and the instance whose walk met it. *)
type met =
  | Operation
  | Registration
  | Watch of { kind : string option }
  | Mailbox of { entry : int }

type message = {
  operation : Span.t;
  sent : Closed_type.t;
  sent_at : place;
  sent_from : node;
  met : met;
}

module Message_set = Set.Make (struct
  type t = Span.t * Closed_type.t * met

  let compare (at, sent, met) (at', sent', met') =
    match Span.compare at at' with
    | 0 -> (
        match Closed_type.compare sent sent' with
        | 0 -> (
            (* An entry's position is not negative. *)
            let rank = function
              | Operation -> (-3, None)
              | Registration -> (-2, None)
              | Watch { kind } -> (-1, kind)
              | Mailbox { entry } -> (entry, None)
            in
            let place, kind = rank met and place', kind' = rank met' in
            match Int.compare place place' with
            | 0 -> Option.compare String.compare kind kind'
            | order -> order)
        | order -> order)
    | order -> order
end)

(* The state of one collection; only [program] and the walks it starts
   change it. *)
type state = {
  names : Core_name.supply;
  datatype_names : Core_type.supply;
  registry : registry;
  mutable datatype_table : datatype_instance Datatype_map.t;
  mutable function_table : instance Function_map.t;
  mutable value_table : value_instance Value_map.t;
  mutable made : int;  (* instances of all three kinds *)
  mutable made_datatypes :
    (datatype_instance * Core_ir.datatype_declaration) list;
      (* newest first *)
  mutable made_functions : instance list;  (* newest first *)
  mutable made_values : value_instance list;  (* newest first *)
  pending_datatypes : datatype_instance Queue.t;
  pending_values : value_instance Queue.t;
  pending_functions : instance Queue.t;
  giving : giving option;  (* none for the program as written *)
  mutable code_parameters : Code_parameter.t list Var_map.t;
      (* of each top-level function asked for *)
  mutable codes : given_code Code_map.t;
  mutable versions : int Function_map.t;
      (* the instances with code of each function, by the key that gives it
         values alone *)
  mutable declined : declined list;  (* newest first *)
  written : Write_back.t;
  top_values : Value.t Var_map.t;  (* the evaluator's, by binder *)
  constants : constant Constant_table.t;
  mutable constant_nodes : int;  (* of [max_constant_nodes], still to make *)
  mutable constants_numbered : int;  (* [Construction]s and [Elements] *)
  mutable messages : message list;  (* newest first *)
  mutable messages_met : Message_set.t;  (* of [messages] *)
}

type t = {
  settled_registry : registry;
  settled_datatypes : datatype_instance Datatype_map.t;
  settled_functions : instance Function_map.t;
  settled_values : value_instance Value_map.t;
  by_binding : value_instance list Binding_map.t;  (* each in order made *)
  in_order : (datatype_instance * Core_ir.datatype_declaration) list;
      (* in dependency order *)
  layout : Layout.t;  (* of the instances of [in_order] *)
  instances : instance list;  (* in work-list order *)
  entries : instance list;  (* the entries' instances, in the order given *)
  values_made : value_instance list;  (* in order made *)
  supply : Core_name.supply;  (* the instances' names came from *)
  written : Write_back.t;  (* the program settled *)
  settled_constants : constant Constant_table.t;
  roots : Process_entry.t list;
  captures : Captures.t Lazy.t;  (* of the program as written *)
  settled_parameters : Code_parameter.t list Var_map.t;
  settled_codes : given_code Code_map.t;
  calls_declined : declined list;  (* in the order decided *)
  settled_messages : message list;  (* in the order met *)
}

(* Who answers a question about an instance: the collection, which makes
   it, or the settled instances, which only find it. *)
type maker = Make of { state : state; from : node } | Find of t

let datatypes t = List.map snd t.in_order

let layout t = t.layout

let functions t = t.instances
let entries t = t.entries

let needs t =
  List.map
    (fun (root : Process_entry.t) ->
      match root.form with
      | Process { devices; message = _ } -> devices
      | Unit_function | Other_type -> [])
    t.roots

let func instance = instance.func

let given (instance : instance) = instance.given

let binding instance = instance.info.binding

let value_number value = value.value_number

let classify_in registry var =
  if Var_map.mem var registry.functions then Known_function
  else if Var_map.mem var registry.values then Polymorphic_value
  else Value

let classify t var = classify_in t.settled_registry var

(* The number of arguments a [fun] takes: the parameters of its first
   clause, as typing gives every clause the same number. *)
let arity (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | first :: _ -> List.length first.desc.params
  | [] ->
      Internal_error.at (Value_var.span binding.var) "a function with no clause"

(* Diagnostics *)

let unsupported_text = function
  | Captured_polymorphic_value ->
      "a polymorphic value used inside a nested function or loop its val \
       does not stand in is not compiled yet"

let step_text step =
  match step.reached_at with
  | None -> step.instance
  | Some span ->
      Printf.sprintf "%s (used at %s)" step.instance (Span.describe span)

(* A path longer than [shown] steps keeps its first and last steps. *)
let path_text steps =
  let shown = 8 in
  let count = List.length steps in
  let texts = List.map step_text steps in
  if count <= shown then String.concat " -> " texts
  else
    let first = List.filteri (fun index _ -> index < shown / 2) texts in
    let last =
      List.filteri (fun index _ -> index >= count - (shown / 2)) texts
    in
    String.concat " -> "
      (first @ [ Printf.sprintf "... %d more ..." (count - shown) ] @ last)

let most_text most =
  String.concat ", "
    (List.map (fun (declaration, count) -> Printf.sprintf "%s %d" declaration count) most)

let reason_text = function
  | Too_many_leaves ->
      Printf.sprintf "this type has more than %d leaves, the slots of a frame"
        max_leaves
  | Too_many_nodes ->
      Printf.sprintf "this type has more than %d nodes" max_nodes
  | Too_many_constants ->
      Printf.sprintf
        "the top-level values used up to this one hold more than %d \
         constants, more than a program's top-level values may hold"
        max_constant_nodes
  | Too_many_instances { datatypes; functions; values; most } ->
      Printf.sprintf
        "the program needs more than %d instances of its datatypes, \
         functions and values (made: %d datatype, %d function and %d value \
         instances; most: %s)"
        max_instances datatypes functions values (most_text most)
  | Object_too_large { constructor; words } ->
      Printf.sprintf
        "the constructor %s of this datatype needs an object of %d payload \
         words, more than the %d a boxed datatype's object may hold"
        constructor words Layout.max_object_payload_words
  | Build_too_long { bits } ->
      Printf.sprintf
        "this build makes a value of %d bits, more than the %d a `bytes` or \
         `bits` value holds"
        bits Core_ir.string_bits_max
  | Unsupported unsupported -> unsupported_text unsupported

let entry_text entry_name = function
  | Entry_unbound -> Printf.sprintf "the entry %s names no value" entry_name
  | Entry_not_function ->
      Printf.sprintf "the entry %s is not a function a top-level fun declares"
        entry_name
  | Entry_polymorphic ->
      Printf.sprintf
        "the entry %s is polymorphic: only the type of its messages and that \
         of its result may be left free"
        entry_name
  | Entry_other_type ->
      Printf.sprintf
        "the entry %s does not have a type unit -> t, or unit * t \
         Process.mailbox -> unit"
        entry_name

let with_path text = function
  | [] -> text
  | path -> Printf.sprintf "%s; instantiation path: %s" text (path_text path)

let describe_error = function
  | Entry { entry_name; refusal } -> entry_text entry_name refusal
  | Walk { reason; span = _; path } -> with_path (reason_text reason) path

(* Registering the declarations *)

let register_function nested_in group registry
    (binding : Typed_tree.function_binding) =
  let info = { binding; group; nested_in } in
  { registry with functions = Var_map.add binding.var info registry.functions }

let register_datatype declared_at registry
    (declaration : Typed_tree.datatype_declaration) =
  let declared = { declared_at; constructors = declaration.constructors } in
  {
    registry with
    datatypes =
      Tycon_map.add (Datatype declaration.datatype) declared
        registry.datatypes;
  }

(* A [val] inside a function whose type generalizes variables: each
   variable it binds names its value instances.  A top-level [val], and
   one inside the definition of a top-level [val], is a constant of the
   evaluator and has none.  Answers the registry and where the [val]'s
   definition stands: inside the [val] itself where it makes instances. *)
let register_value within registry (binding : Typed_tree.val_binding) =
  let binders = Typed_tree_walk.pattern_binders binding.pattern in
  match (within, binding.generalized, binders) with
  | None, _, _ | Some _, [], _ | Some _, _ :: _, [] -> (registry, within)
  | ( Some { code = owner; around },
      (_ :: _ as generalized),
      ((first, _) :: _ as binders) ) ->
      let add values (var, binder_ty) =
        Var_map.add var
          {
            value_binding = binding;
            first;
            generalized;
            binder_ty;
            owner;
            value_nested_in = around;
          }
          values
      in
      ( { registry with values = List.fold_left add registry.values binders },
        Some { code = owner; around = first } )

(* [within]: where the declaration stands, none at top level. *)
let rec register_dec within registry (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.fold_left
        (fun registry (binding : Typed_tree.val_binding) ->
          let registry, definition = register_value within registry binding in
          register_exp definition registry binding.definition)
        registry bindings
  | Fun { functions; generalized; _ } ->
      let nested_in = Option.map (fun within -> within.around) within in
      let registry =
        List.fold_left
          (register_function nested_in generalized)
          registry functions
      in
      List.fold_left register_clauses registry functions
  | Datatype declarations ->
      List.fold_left (register_datatype dec.span) registry declarations
  | Local { hidden; visible } ->
      List.fold_left (register_dec within) registry (hidden @ visible)

and register_clauses registry (binding : Typed_tree.function_binding) =
  let within =
    Some
      {
        code = { in_function = binding.var; inner = None };
        around = binding.var;
      }
  in
  List.fold_left
    (fun registry (clause : Typed_tree.clause Ast.node) ->
      List.fold_left (register_exp within) registry
        (Typed_tree_walk.clause_exps clause.desc))
    registry binding.clauses

(* The code of the [while] loop or [fn] [exp], where [within] stands. *)
and inner_within exp within =
  Option.map
    (fun within -> { within with code = inner_code exp within.code })
    within

and register_exp within registry (exp : Typed_tree.exp) =
  let exps = register_exps within in
  match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ -> registry
  | Tuple parts | Sequence parts | List parts -> exps registry parts
  | Select { record; _ } -> exps registry [ record ]
  | Record fields ->
      exps registry (List.map (fun { Typed_tree.value; _ } -> value) fields)
  | Let { decs; body } ->
      exps (List.fold_left (register_dec within) registry decs) [ body ]
  | Apply { func; arg } -> exps registry [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } ->
      exps registry [ left; right ]
  | If { condition; consequent; alternative } ->
      exps registry [ condition; consequent; alternative ]
  | While { condition; body } ->
      register_exps (inner_within exp within) registry [ condition; body ]
  | Case { subject; rules; written = _ } ->
      exps registry (subject :: rule_bodies rules)
  | Fn rules ->
      register_exps (inner_within exp within) registry (rule_bodies rules)
  | Region_block { limit; body; region = _ } -> exps registry [ limit; body ]
  | At { exp = placed; region = _ } -> exps registry [ placed ]
  | Build { destination; segments } ->
      exps registry (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      exps registry [ subject; on_done; on_need; on_bad ]

and register_exps within registry exps =
  List.fold_left (register_exp within) registry exps

and rule_bodies rules = List.concat_map Typed_tree_walk.rule_exps rules

let register (program : Typed_tree.program) =
  let empty =
    {
      functions = Var_map.empty;
      datatypes = Tycon_map.empty;
      values = Var_map.empty;
      message_variables = Message_variables.of_program ~max_nodes program;
    }
  in
  List.fold_left (register_dec None) empty program

(* Entries *)

(* The entry [name] of the program [written] holds. *)
let entry written name =
  let refused refusal = Error { entry_name = Process_entry.spelled name; refusal } in
  match
    Process_entry.find (Write_back.environment written) (Write_back.typed written) name
  with
  | Ok ({ form = Process _ | Unit_function; _ } as entry) -> Ok entry
  | Ok { form = Other_type; _ } -> refused Entry_other_type
  | Error Unbound -> refused Entry_unbound
  | Error Not_function -> refused Entry_not_function
  | Error (Polymorphic _) -> refused Entry_polymorphic

(* Instantiation paths and the cap *)

let value_text value =
  made_text (Value_var.name value.value_info.first) value.value_arguments

let node_text = function
  | Entry_node var -> Value_var.name var
  | Function_node instance -> Core_name.func_text instance.func
  | Datatype_node instance -> Core_type.datatype_text instance.declared
  | Value_node value -> value_text value

let origin_of = function
  | Entry_node _ -> Root
  | Function_node instance -> instance.reached_from
  | Datatype_node instance ->
      Use { from = instance.made_by; at = instance.made_at }
  | Value_node value -> value.value_reached_from

(* The path from an entry to the instance [instance] names, reached from
   [origin], entry first: [later] holds the steps after [instance]. *)
let rec path ~instance origin later =
  match origin with
  | Root -> { instance; reached_at = None } :: later
  | Use { from; at } ->
      path ~instance:(node_text from) (origin_of from)
        ({ instance; reached_at = Some at } :: later)

let path_to node = path ~instance:(node_text node) (origin_of node) []

(* The one place a refusal of a construct is raised: with the path to the
   instance whose walk met it.  The settled instances refuse nothing:
   what they would refuse, monomorphization did not walk. *)
let refuse maker reason span =
  match maker with
  | Make { state = _; from } ->
      raise (Refused { reason; span; path = path_to from })
  | Find _ ->
      Internal_error.at span
        ("monomorphization did not settle this: "
        ^ describe_error (Walk { reason; span; path = [] }))

(* The declarations with the most instances, at most [shown], each named
   with where it is declared. *)
let most_instances state =
  let shown = 3 in
  let named name span = Printf.sprintf "%s (%s)" name (Span.describe span) in
  let module Declaration = struct
    (* A declaration, by identity: a datatype or a binder. *)
    type t = Declared_type of Types.tycon | Binder of Value_var.t

    let compare a b =
      match (a, b) with
      | Declared_type a, Declared_type b -> Types.compare_tycon a b
      | Binder a, Binder b -> Value_var.compare a b
      | Declared_type _, Binder _ -> -1
      | Binder _, Declared_type _ -> 1
  end in
  let module Counts = Map.Make (Declaration) in
  let declarations =
    List.map
      (fun (_, (instance : datatype_instance)) ->
        Declaration.Declared_type instance.tycon)
      (Datatype_map.bindings state.datatype_table)
    @ List.map
        (fun instance -> Declaration.Binder instance.info.binding.var)
        state.made_functions
    @ List.map
        (fun value -> Declaration.Binder value.value_info.first)
        state.made_values
  in
  let text = function
    | Declaration.Declared_type (Builtin _ as tycon) ->
        Types.tycon_name tycon ^ " (built in)"
    | Declared_type (Datatype _ as tycon) -> (
        match Tycon_map.find_opt tycon state.registry.datatypes with
        | Some declared -> named (Types.tycon_name tycon) declared.declared_at
        | None -> Types.tycon_name tycon)
    | Declared_type (Abstract _) -> revealed_abstract ()
    | Binder var -> named (Value_var.name var) (Value_var.span var)
  in
  let counts =
    List.fold_left
      (fun counts declaration ->
        Counts.update declaration
          (fun count -> Some (1 + Option.value count ~default:0))
          counts)
      Counts.empty declarations
  in
  let by_count (_, m) (_, n) = Int.compare n m in
  List.filteri
    (fun index _ -> index < shown)
    (List.stable_sort by_count
       (List.map
          (fun (declaration, count) -> (text declaration, count))
          (Counts.bindings counts)))

(* A guard: one more instance stays within the cap.  [instance] names the
   instance about to be made, for the path. *)
let check_cap state ~instance origin span =
  if state.made >= max_instances then
    let reason =
      Too_many_instances
        {
          datatypes = Datatype_map.cardinal state.datatype_table;
          functions = List.length state.made_functions;
          values = List.length state.made_values;
          most = most_instances state;
        }
    in
    raise (Refused { reason; span; path = path ~instance origin [] })

(* Counting a type: nodes over the whole type, leaves of the
   type and of each type it holds as an argument, cut short as soon as a
   count passes its bound. *)

type tally = { mutable nodes : int; mutable over : reason option }

let stands_for (assignment : assignment) span variable =
  let same (other, _) = Types.same_variable variable other in
  match List.find_opt same assignment with
  | Some (_, assigned) -> assigned
  | None -> Internal_error.at span "a type variable with no instance"

let sum = List.fold_left ( + ) 0

let field_types fields =
  List.map (fun (field : Types.field) -> field.field_ty) fields

(* The count: each node of [ty]'s structure is a node, a type variable
   the nodes of the structure it stands for.  [count_leaves] answers the
   leaves of [ty] as a value, a byte string and an address counted as one
   where each spreads into more; a function type and a datatype are one
   leaf, and their parts types of their own ([count_type]), whose leaves
   are bounded separately.  Once a count is over, every call answers 0
   and the walk unwinds. *)
let rec count_leaves assignment span tally ty =
  match tally.over with
  | Some _ -> 0
  | None ->
      tally.nodes <- tally.nodes + 1;
      if tally.nodes > max_nodes then (
        tally.over <- Some Too_many_nodes;
        0)
      else count_view assignment span tally ty

and count_view assignment span tally ty =
  let parts = List.map (count_leaves assignment span tally) in
  match Types.revealed_view ty with
  | Variable variable -> count_variable assignment span tally variable
  | Tuple components -> sum (parts components)
  | Record fields -> sum (parts (field_types fields))
  | Function { domain; range } ->
      List.iter (count_type assignment span tally) [ domain; range ];
      1
  | Constructed _ when Types.is_region ty -> 0
  | Constructed { tycon; args } ->
      List.iter (count_type assignment span tally) args;
      if Types.same_tycon tycon (Builtin Mailbox) then 0 else 1

(* A variable is the nodes of the structure it stands for, the parts of
   its objects and function types included, so no type spread or
   compared is larger than [max_nodes]; it answers the number of leaves
   it stands for. *)
and count_variable assignment span tally variable =
  let assigned = stands_for assignment span variable in
  tally.nodes <- tally.nodes + (assigned.nodes - 1);
  if tally.nodes > max_nodes then tally.over <- Some Too_many_nodes;
  List.length assigned.leaves

(* [ty] as a type of its own, whose leaves the bound applies to. *)
and count_type assignment span tally ty =
  let leaves = count_leaves assignment span tally ty in
  if leaves > max_leaves && Option.is_none tally.over then
    tally.over <- Some Too_many_leaves

(* The bound that [ty] at [assignment] is past, if it is. *)
let past_bound assignment span ty =
  let tally = { nodes = 0; over = None } in
  count_type assignment span tally ty;
  tally.over

(* A guard: [ty] at [assignment] is within both bounds. *)
let counted maker assignment span ty =
  match past_bound assignment span ty with
  | None -> ()
  | Some reason -> refuse maker reason span

(* Datatype instances *)

let declared_span registry span tycon =
  match Tycon_map.find_opt tycon registry.datatypes with
  | Some declared -> declared.declared_at
  | None -> span

let make_datatype state ~from span key =
  let { Datatype_key.tycon; arguments } = key in
  let name = Types.tycon_name tycon in
  check_cap state
    ~instance:(datatype_instance_text name arguments)
    (Use { from; at = span })
    span;
  let declared =
    Core_type.datatype state.datatype_names name
      (declared_span state.registry span tycon)
      ~enumeration:
        (match tycon with
        | Datatype datatype -> Types.nullary_enum datatype
        | Builtin _ -> false
        | Abstract _ -> revealed_abstract ())
  in
  let instance =
    {
      declared;
      tycon;
      type_arguments = arguments;
      made_by = from;
      made_at = span;
    }
  in
  state.made <- state.made + 1;
  state.datatype_table <- Datatype_map.add key instance state.datatype_table;
  Queue.add instance state.pending_datatypes;
  instance

let settled_datatype t span key =
  match Datatype_map.find_opt key t.settled_datatypes with
  | Some instance -> instance
  | None -> Internal_error.at span "a datatype instance not settled"

let found_or_made_datatype state ~from span key =
  match Datatype_map.find_opt key state.datatype_table with
  | Some instance -> instance
  | None -> make_datatype state ~from span key

let datatype_instance maker span tycon arguments =
  let key = { Datatype_key.tycon; arguments } in
  match maker with
  | Find t -> (settled_datatype t span key).declared
  | Make { state; from } ->
      (found_or_made_datatype state ~from span key).declared

(* Spreading a type into leaves *)

(* The marks of the parameter and the result of the function type [ty]. *)
let function_marks span ty =
  match Types.function_marks (Types.reveal ty) with
  | Some marks -> marks
  | None -> Internal_error.at span "marks of a type that is no function type"

(* Whether a function whose argument is of type [domain] takes a region:
   typing lets [region] stand in an argument only as the whole of it or
   as one component of its tuple. *)
let passes_region domain =
  Types.is_region domain
  ||
  match Types.revealed_view domain with
  | Tuple components -> List.exists Types.is_region components
  | Variable _ | Record _ | Function _ | Constructed _ -> false

(* [ty], already counted, spread into leaves.  A region is a name, never
   a value, so no leaf stands for it; a function type records whether
   its argument holds one. *)
let rec spread_counted maker assignment span ty : leaves =
  let parts = List.concat_map (spread_counted maker assignment span) in
  match Types.revealed_view ty with
  | Variable variable -> (stands_for assignment span variable).leaves
  | Tuple components -> parts components
  | Record fields -> parts (field_types fields)
  | Constructed _ when Types.is_region ty -> []
  (* Its slot and that slot's generation, in one word. *)
  | Constructed _ when Types.is_token ty -> [ Integer U32 ]
  | Constructed _ when Types.is_writer ty -> [ Writer ]
  | Function { domain; range } ->
      let domain_marks, range_marks = function_marks span ty in
      [
        Function
          (Core_type.function_type ~passes_region:(passes_region domain)
             ~parameters:(spread_marked maker assignment span domain domain_marks)
             ~results:(spread_marked maker assignment span range range_marks));
      ]
  | Constructed { tycon; args } ->
      spread_constructed maker assignment span tycon args

(* [ty], a position of a function type marked [marks], spread into
   leaves, each with its mark: a mark on the whole position marks every
   leaf it expands to, a type parameter's included, and marks per
   component go to the leaves of their components. *)
and spread_marked maker assignment span ty marks =
  match Types.marks_view marks with
  | Whole mark ->
      List.map (fun leaf -> (leaf, mark)) (spread_counted maker assignment span ty)
  | Per_component parts ->
      let components =
        match Types.revealed_view ty with
        | Tuple components -> components
        | Record fields -> field_types fields
        | Variable _ | Function _ | Constructed _ ->
            Internal_error.at span "marks per component on a type of none"
      in
      if List.compare_lengths components parts <> 0 then
        Internal_error.at span "marks for another number of components"
      else
        List.concat
          (List.map2 (spread_marked maker assignment span) components parts)

and spread_constructed maker assignment span tycon args : leaves =
  match (tycon : Types.tycon) with
  | Builtin (Integer integer) -> [ Integer integer ]
  | Builtin Bool -> [ Bool ]
  | Builtin Char -> [ Char ]
  | Builtin (Float format) -> [ Float format ]
  | Builtin (Bytes | Bits | String) -> Core_ir.view_leaves
  (* The number of its slot, then the generation of the process there. *)
  | Builtin Pid -> [ Integer U32; Integer U32 ]
  (* The word that names the target's slots, then its serial. *)
  | Builtin Reply_to -> Core_ir.reply_address_leaves
  (* A process has one mailbox, so an operation on it needs no value. *)
  | Builtin Mailbox -> []
  (* Its number in the app. *)
  | Builtin Service -> [ Integer U32 ]
  (* Its place among the devices of its process. *)
  | Builtin Device -> [ Integer U32 ]
  (* No value has it, and a function of devices of any kind is made for it. *)
  | Builtin (Kind _) -> []
  | Builtin Ref -> [ Ref (held maker assignment span args) ]
  | Builtin Array -> [ Array (held maker assignment span args) ]
  | Builtin Vector -> [ Vector (held maker assignment span args) ]
  | Builtin (List | Option | Result) | Datatype _ ->
      let arguments = List.map (spread_counted maker assignment span) args in
      [ Datatype (datatype_instance maker span tycon arguments) ]
  | Abstract _ -> revealed_abstract ()

(* The leaves a ref holds, or an array's or a vector's element: the one
   type argument of [ref], [array] and [vector], counted with the type
   that names it. *)
and held maker assignment span args : leaves =
  match args with
  | [ held ] -> spread_counted maker assignment span held
  | [] | _ :: _ :: _ ->
      Internal_error.at span "an object type of another arity than one"

(* The one funnel: count [ty], then spread it. *)
let spread maker assignment span ty =
  counted maker assignment span ty;
  spread_counted maker assignment span ty

(* The constructors of a datatype instance, each with its payload. *)

let constructors_of registry span (tycon : Types.tycon) =
  match tycon with
  | Builtin ((List | Option | Result) as builtin) ->
      List.map
        (fun con -> (con, Initial.constructor_scheme con))
        (Constructor.of_builtin builtin)
  | Builtin
      ( Integer _ | Float _ | Bool | Char | String | Ref | Array | Vector
      | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ ) ->
      Internal_error.at span "a datatype instance of a scalar or object type"
  | Datatype datatype -> (
      match Tycon_map.find_opt tycon registry.datatypes with
      | Some declared -> declared.constructors
      | None -> (
          (* The Basis names it, and no declaration of a program makes it. *)
          match Initial.made_constructors datatype with
          | _ :: _ as constructors -> constructors
          | [] -> Internal_error.at span "a datatype the program does not declare"))
  | Abstract _ -> revealed_abstract ()

(* The nodes of the structure of [leaves] ([assigned]), at least one and
   at most one past [max_nodes].  Every assigned leaf list is spread from
   a counted type and so within the bound; stopping one past it keeps
   the walk to that many leaves even if it were not. *)
let structure_nodes leaves =
  let rec over_leaves count = function
    | [] -> count
    | _ :: _ when count > max_nodes -> count
    | leaf :: rest -> over_leaves (over_leaf count leaf) rest
  and over_leaf count (leaf : Core_type.leaf) =
    let count = count + 1 in
    match leaf with
    | Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer -> count
    | Ref held | Array held | Vector held -> over_leaves count held
    | Function { parameters; results; _ } ->
        over_leaves (over_leaves count parameters) results
  in
  Int.max 1 (Int.min (max_nodes + 1) (over_leaves 0 leaves))

(* The one place a variable is assigned what it stands for, so every
   assigned variable carries the count of its structure, and of its type where
   a message reaches it: a type of units has nodes and no leaf. *)
let rec zip_assignment span variables arguments : assignment =
  match (variables, arguments) with
  | [], [] -> []
  | variable :: variables, { argument_leaves = leaves; sent_as } :: arguments ->
      let of_type = Option.fold ~none:0 ~some:Closed_type.nodes sent_as in
      let nodes = Int.max of_type (structure_nodes leaves) in
      (variable, { leaves; nodes; sent_type = sent_as })
      :: zip_assignment span variables arguments
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span "type arguments of another arity"

let payload maker instance span
    ((con : Constructor.t), (scheme : Types.scheme)) =
  let assignment =
    zip_assignment span scheme.quantified
      (List.map
         (fun leaves -> { argument_leaves = leaves; sent_as = None })
         instance.type_arguments)
  in
  let payload_types =
    match (con.has_argument, Types.revealed_view scheme.body) with
    | false, _ -> []
    | true, Function { domain; _ } -> spread maker assignment span domain
    | true, (Variable _ | Constructed _ | Tuple _ | Record _) ->
        Internal_error.at span
          "a constructor with an argument and no function type"
  in
  { Core_ir.constructor_name = con.name; payload_types }

(* Whether a declaration is exempt from boxing on a cycle, read from its
   constructors' generic types before any instance is made, so every instance
   of it shares the answer: its payloads, through tuples and records, reach a
   datatype only through one of its own type parameters (abbreviations are
   already expanded, Types).  A function type, an array, a vector and
   [string] lead nowhere, and so does a [ref] unless [in_refs]; any other
   named type with constructors, the declaration's own included, is a
   datatype. *)
let exemption span constructors : Core_ir.exemption =
  let rec through_parameters ~in_refs ty =
    let through_parameters = through_parameters ~in_refs in
    match Types.revealed_view ty with
    | Variable _ | Function _ -> true
    | Tuple components -> List.for_all through_parameters components
    | Record fields ->
        List.for_all
          (fun (field : Types.field) -> through_parameters field.field_ty)
          fields
    | Constructed { tycon = Builtin Ref; args } ->
        (not in_refs) || List.for_all through_parameters args
    | Constructed
        {
          tycon =
            Builtin
              ( Integer _ | Float _ | Bool | Char | String | Array
              | Vector | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ );
          _;
        } ->
        true
    | Constructed { tycon = Builtin (List | Option | Result) | Datatype _; _ } ->
        false
    | Constructed { tycon = Abstract _; _ } -> revealed_abstract ()
  in
  let exempt ~in_refs =
    List.for_all
      (fun ((con : Constructor.t), (scheme : Types.scheme)) ->
        match (con.has_argument, Types.revealed_view scheme.body) with
        | false, _ -> true
        | true, Function { domain; _ } -> through_parameters ~in_refs domain
        | true, (Variable _ | Constructed _ | Tuple _ | Record _) ->
            Internal_error.at span
              "a constructor with an argument and no function type")
      constructors
  in
  if exempt ~in_refs:true then Exempt
  else if exempt ~in_refs:false then Exempt_outside_refs
  else Not_exempt

(* The payloads of [instance], spread at its declaration: the span a
   payload's refusal, and an instance it makes, are given. *)
let declare_datatype state instance =
  let span = Core_type.datatype_span instance.declared in
  let maker = Make { state; from = Datatype_node instance } in
  let generic = constructors_of state.registry span instance.tycon in
  let declaration =
    {
      Core_ir.declared = instance.declared;
      exemption = exemption span generic;
      constructors = List.map (payload maker instance span) generic;
    }
  in
  state.made_datatypes <- (instance, declaration) :: state.made_datatypes

(* Function instances *)

let function_info registry span var =
  match Var_map.find_opt var registry.functions with
  | Some info -> info
  | None -> Internal_error.at span "a use of a function no fun group declares"

(* The payload's type in a value built by a constructor of type [scheme],
   its datatype applied to [args]. *)
let scheme_payload span scheme args =
  match Types.apply (Types.start ()) scheme args with
  | Within ty -> (
      match Types.revealed_view ty with
      | Function { domain; _ } -> domain
      | Variable _ | Constructed _ | Tuple _ | Record _ ->
          Internal_error.at span
            "a constructor with an argument and no function type")
  | Beyond _ -> Internal_error.at span "a payload type past typing's bounds"

(* The type of [con]'s payload in a value of [tycon] applied to [args]:
   the domain of its scheme applied to them. *)
let payload_type registry span tycon args (con : Constructor.t) =
  match
    List.find_opt
      (fun (other, _) -> Constructor.equal con other)
      (constructors_of registry span tycon)
  with
  | Some (_, scheme) -> scheme_payload span scheme args
  | None -> Internal_error.at span "a constructor its datatype does not have"

(* Functions as code *)

let new_code_parameters (giving : giving) info =
  match info.nested_in with
  | None -> Code_parameter.of_function giving.captures info.binding
  | Some _ -> []

(* The parameters of [info]'s function that take code: none in the program as
   written, whose every key gives values. *)
let code_parameters maker info =
  let var = info.binding.var in
  match maker with
  | Find t ->
      Option.value ~default:[] (Var_map.find_opt var t.settled_parameters)
  | Make { state; from = _ } -> (
      match (state.giving, Var_map.find_opt var state.code_parameters) with
      | None, _ -> []
      | Some _, Some parameters -> parameters
      | Some giving, None ->
          let parameters = new_code_parameters giving info in
          state.code_parameters <-
            Var_map.add var parameters state.code_parameters;
          parameters)

(* The code that [var], in scope at [place], holds there, if any. *)
let rec code_in place var =
  match place with
  | Value_place value -> code_in value.declared_in var
  | Function_place instance -> (
      match
        List.find_opt
          (fun (given : given) ->
            List.exists (Value_var.equal var) given.parameter.names)
          instance.given
      with
      | Some given -> given.given_code
      | None -> Option.bind instance.enclosing (fun outer -> code_in outer var))

(* The values that the captured variables [captured] of a function at [span]
   stand for at [place], where it stands.  A variable of no leaf passes
   nothing and is none, so the values are no more than their leaves. *)
let held_by maker place captures span captured =
  List.concat_map
    (fun var ->
      match code_in place var with
      | Some code -> code.holds
      | None -> (
          match Captures.binder_type captures var with
          | None ->
              Internal_error.at span "a captured variable with no binder"
          | Some ty -> (
              match spread maker (place_assignment place) span ty with
              | [] -> []
              | _ :: _ as held_leaves ->
                  [
                    {
                      held_name = Value_var.name var;
                      held_as = Value_var.name var;
                      held_at = Value_var.span var;
                      held_leaves;
                    };
                  ])))
    captured

let literal_name = "fn"

(* The types of the first [count] arguments of the function type [ty]. *)
let rec argument_types span ty count =
  if count = 0 then []
  else
    match Types.revealed_view ty with
    | Function { domain; range } ->
        domain :: argument_types span range (count - 1)
    | Variable _ | Tuple _ | Record _ | Constructed _ ->
        Internal_error.at span "a function of fewer arguments than it takes"

(* A function written as an argument, [given_at] the span of the whole
   expression: the [Rules] of a [fn], or the function [var], known and
   [Named] at [name_at] of type [ty] with [given] arguments, fewer than it
   takes. *)
type written = { given_at : Span.t; code : written_code }

and written_code =
  | Rules of Typed_tree.rule list
  | Named of { var : Value_var.t; name_at : Span.t; ty : Types.t; given : int }

let written_function registry (exp : Typed_tree.exp) =
  let rec named (head : Typed_tree.exp) given =
    match head.desc with
    | Apply { func; arg = _ } -> named func (given + 1)
    | Var var -> (
        match classify_in registry var with
        | Known_function
          when given < arity (function_info registry head.span var).binding ->
            Some
              {
                given_at = exp.span;
                code = Named { var; name_at = head.span; ty = head.ty; given };
              }
        | Known_function | Polymorphic_value | Value -> None)
    | Fn _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
    | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _
    | Case _ | Region_block _ | At _ | Build _ | Parse _ ->
        None
  in
  match exp.desc with
  | Fn rules -> Some { given_at = exp.span; code = Rules rules }
  | Var _ | Apply _ -> named exp 0
  | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _
  | Case _ | Region_block _ | At _ | Build _ | Parse _ ->
      None

(* The function that a call of [var] with [applied] writes for each of
   [parameters], where the call may give code at all: it names the function
   with all its arguments, not through an opaque signature. *)
let written_functions registry var (binding : Typed_tree.function_binding) applied parameters =
  let direct =
    List.length applied >= arity binding && not (Value_var.specified var)
  in
  List.map
    (fun (parameter : Code_parameter.t) ->
      if direct then
        Option.bind
          (Code_parameter.written_at parameter.position applied)
          (written_function registry)
      else None)
    parameters

(* A function that a call may give as code: the span of its expression, the
   name of its code and where that is written, the variables it captures and
   the values it holds. *)
type candidate = {
  given_at : Span.t;
  code_name : string;
  code_name_at : Span.t;
  captures_of : Value_var.t list;
  passes : held_value list;
}

let decline state callee given_at cause =
  state.declined <- { callee; given_at; cause } :: state.declined

let argument_name index name = Printf.sprintf "argument %d of %s" (index + 1) name

(* The values of the arguments given to the function [name] of type [ty],
   [given] of them. *)
let held_arguments maker place span name ty given =
  List.mapi
    (fun i ty ->
      {
        held_name = argument_name i name;
        held_as = "arg";
        held_at = span;
        held_leaves = spread maker (place_assignment place) span ty;
      })
    (argument_types span ty given)
  |> List.filter (fun held -> held.held_leaves <> [])

(* The function [written], given to a parameter of [callee], if what it holds
   is within the figure. *)
let candidate state from place (giving : giving) callee
    { given_at = span; code } =
  let maker = Make { state; from } in
  let code_name, code_name_at, captures_of, given =
    match code with
    | Rules rules ->
        (literal_name, span, Captures.of_fn giving.captures rules, [])
    | Named { var; name_at; ty; given } ->
        let name = Value_var.name var in
        ( name,
          name_at,
          Captures.of_function giving.captures var,
          held_arguments maker place name_at name ty given )
  in
  let passes = held_by maker place giving.captures span captures_of @ given in
  let leaves =
    List.fold_left
      (fun sum held -> sum + List.length held.held_leaves)
      0 passes
  in
  if leaves <= giving.figures.leaves then
    Some { given_at = span; code_name; code_name_at; captures_of; passes }
  else (
    decline state callee span (Leaves leaves);
    None)

(* Makes the code of [candidate], which one call gives. *)
let make_code state place
    { given_at; code_name; code_name_at; captures_of; passes } =
  let at = (place_number place, given_at) in
  if Code_map.mem at state.codes then
    Internal_error.at given_at "a function given as code twice";
  let code =
    {
      code_number = Code_map.cardinal state.codes;
      code_func = Core_name.func state.names code_name code_name_at;
      given_at;
      captured = captures_of;
      holds = passes;
    }
  in
  state.codes <- Code_map.add at code state.codes;
  code

(* The instance of the function [name] that [place] is in, itself or by a
   declaration inside it. *)
let rec instance_around name = function
  | Function_place instance ->
      if Value_var.equal instance.info.binding.var name then Some instance
      else Option.bind instance.enclosing (instance_around name)
  | Value_place value -> instance_around name value.declared_in

(* Decides one call, whose key with values alone is [plain]: the code each of
   its parameters that takes code is given, where the figures let it.  A
   function that calls itself with a function written in it takes a value
   there: code would make a copy for each level of its recursion, each of
   use at that level alone.  Each call is decided once, when the walk of the
   instance it stands in meets it. *)
let decide state from place callee plain functions =
  let values = List.map (fun _ -> None) functions in
  match state.giving with
  | None -> values
  | Some giving when giving.expanded callee -> values
  | Some _ when Option.is_some (instance_around callee place) ->
      List.iter
        (Option.iter (fun (written : written) ->
             decline state callee written.given_at Written_in_callee))
        functions;
      values
  | Some giving ->
      let candidates =
        List.map
          (fun written ->
            Option.bind written (candidate state from place giving callee))
          functions
      in
      let made =
        Option.value ~default:0 (Function_map.find_opt plain state.versions)
      in
      if List.for_all Option.is_none candidates then values
      else if made >= giving.figures.versions then (
        List.iter
          (Option.iter (fun (fn : candidate) ->
               decline state callee fn.given_at Versions))
          candidates;
        values)
      else (
        state.versions <- Function_map.add plain (made + 1) state.versions;
        List.map (Option.map (make_code state place)) candidates)

(* The code each parameter of [callee] that takes code holds in the instance
   around [place], where a call with [applied] passes them on. *)
let pass_on state place callee applied =
  let span = Value_var.span callee in
  let passed ({ parameter; leaf = _; given_code } : given) =
    match Code_parameter.passed_on parameter applied with
    | None ->
        Internal_error.at span
          "a call that passes on some of the parameters that take code"
    | Some exp ->
        Option.iter
          (fun code ->
            state.codes <-
              Code_map.add (place_number place, exp.span) code state.codes)
          given_code;
        given_code
  in
  match instance_around callee place with
  | Some instance -> List.map passed instance.given
  | None -> Internal_error.at span "a parameter passed on outside its function"

let code_at t place span =
  Code_map.find_opt (place_number place, span) t.settled_codes

let registry_of = function
  | Make { state; from = _ } -> state.registry
  | Find t -> t.settled_registry

(* The code each of [parameters] is given by the call of [var] with
   [applied] at [place]: what they hold, where the call passes them on, which
   it does with all of them or none, or decided; then found, where the call
   writes it. *)
let given_codes maker place var binding applied ~plain parameters =
  match maker with
  | Make { state; from } ->
      let passes parameter =
        Option.is_some (Code_parameter.passed_on parameter applied)
      in
      if List.exists passes parameters then
        pass_on state place var applied
      else
        decide state from place var plain
          (written_functions state.registry var binding applied parameters)
  | Find t ->
      List.map
        (fun (parameter : Code_parameter.t) ->
          Option.bind
            (Code_parameter.written_at parameter.position applied)
            (fun (written : Typed_tree.exp) -> code_at t place written.span))
        parameters

(* The key of the instance a use of [var] at [ty] in [from], applied to
   [applied], calls.  A variable of the group the use's type does not fix
   stands for unit. *)
type call = {
  key : Function_key.t;
  callee_info : function_info;
  callee_enclosing : place option;
  gives : given list;
}

(* [ty] at [assignment] as a type without variables: a type that reaches a
   message, so a message reaches each variable it has.  Its seals and their
   arguments, which no leaf shows, are counted here. *)
let closed maker assignment span ty =
  let stands_for variable =
    match (stands_for assignment span variable).sent_type with
    | Some ty -> ty
    | None ->
        Internal_error.at span "a message type of a variable known by leaves"
  in
  match Closed_type.close ~limit:max_nodes stands_for ty with
  | Some closed -> closed
  | None -> refuse maker Too_many_nodes span

(* The argument at [place] for each variable of [group], those that the
   declaration of [binder] quantifies, that [generic] has where the use's type
   [ty] has a type; a variable [ty] does not fix stands for unit.  A variable
   that a message reaches is read with the seals kept, its leaves too, since a
   message of its type can be sent whatever values the type itself shows. *)
let instantiation maker assignment span ~binder group ~generic ty =
  counted maker assignment span ty;
  let sent =
    Message_variables.reaches (registry_of maker).message_variables binder
  in
  let found bound variable =
    List.find_map
      (fun (other, at) ->
        if Types.same_variable variable other then Some at else None)
      bound
  in
  let bound = Type_instance.bindings span group ~generic ~at:ty in
  let bound_sent =
    lazy
      (match
         Type_instance.sealed_bindings ~limit:max_nodes span group ~generic
           ~at:ty
       with
      | Some bound -> bound
      | None -> refuse maker Too_many_nodes span)
  in
  let argument variable =
    if sent variable then
      match found (Lazy.force bound_sent) variable with
      | Some at ->
          let sent_as = Some (closed maker assignment span at) in
          { argument_leaves = spread maker assignment span at; sent_as }
      | None -> { argument_leaves = []; sent_as = Some Closed_type.unit }
    else
      let leaves =
        match found bound variable with
        | Some at -> spread maker assignment span at
        | None -> []
      in
      { argument_leaves = leaves; sent_as = None }
  in
  List.map argument group

(* The types of the arguments that [binding] takes. *)
let parameter_types (binding : Typed_tree.function_binding) =
  argument_types (Value_var.span binding.var) binding.function_ty
    (arity binding)

let call_of maker place span var ty applied =
  let info = function_info (registry_of maker) span var in
  let arguments =
    instantiation maker (place_assignment place) span ~binder:var info.group
      ~generic:info.binding.function_ty ty
  in
  let enclosing =
    Option.map (fun name -> declaration_place span name place) info.nested_in
  in
  let parameters = code_parameters maker info in
  let plain =
    {
      Function_key.var;
      inside = Option.map place_number enclosing;
      arguments;
      codes = List.map (fun _ -> None) parameters;
    }
  in
  let codes =
    given_codes maker place var info.binding applied ~plain parameters
  in
  (* A function with such a parameter is declared inside no function, so its
     types name the variables of its group alone. *)
  let count ty =
    List.length
      (spread maker (zip_assignment span info.group arguments) span ty)
  in
  let given (parameter : Code_parameter.t) given_code =
    let leaf =
      Code_parameter.leaves_before (Value_var.span var) parameter.position
        ~count
        (parameter_types info.binding)
    in
    { parameter; leaf; given_code }
  in
  {
    key =
      {
        plain with
        codes = List.map (Option.map (fun code -> code.code_number)) codes;
      };
    callee_info = info;
    callee_enclosing = enclosing;
    gives = List.map2 given parameters codes;
  }

let make_function state reached_from span call =
  let { key; callee_info = info; callee_enclosing = enclosing; gives } =
    call
  in
  let name = Value_var.name key.var in
  check_cap state
    ~instance:(made_text name key.arguments)
    reached_from span;
  let inherited =
    match enclosing with Some outer -> place_assignment outer | None -> []
  in
  let instance =
    {
      func = Core_name.func state.names name (Value_var.span key.var);
      number = state.made;
      info;
      enclosing;
      arguments = key.arguments;
      assignment = inherited @ zip_assignment span info.group key.arguments;
      given = gives;
      reached_from;
    }
  in
  state.made <- state.made + 1;
  state.made_functions <- instance :: state.made_functions;
  state.function_table <- Function_map.add key instance state.function_table;
  Queue.add instance state.pending_functions;
  instance

let settled_function t span call =
  match Function_map.find_opt call.key t.settled_functions with
  | Some instance -> instance
  | None -> Internal_error.at span "a function instance not settled"

let found_or_made_function state from span call =
  match Function_map.find_opt call.key state.function_table with
  | Some instance -> instance
  | None -> make_function state (Use { from; at = span }) span call

(* The instance that a use of [var] applied to [applied], none where it is
   used as a value, calls. *)
let callee_in maker place span var ty applied =
  let call = call_of maker place span var ty applied in
  match maker with
  | Find t -> settled_function t span call
  | Make { state; from } -> found_or_made_function state from span call

(* Value instances *)

let value_info registry span var =
  match Var_map.find_opt var registry.values with
  | Some info -> info
  | None -> Internal_error.at span "a use of a value no polymorphic val binds"

(* The key of the value instance a use of [info]'s variable at [ty], at
   [place], reads, and the place its [val] is declared in. *)
let value_key_of maker place span info ty =
  let arguments =
    instantiation maker (place_assignment place) span ~binder:info.first
      info.generalized
      ~generic:info.binder_ty ty
  in
  let declared_in = declaration_place span info.value_nested_in place in
  let inside = place_number declared_in in
  ({ Value_key.first = info.first; inside; arguments }, declared_in)

let make_value state reached_from span info ~declared_in key =
  let { Value_key.arguments; _ } = key in
  check_cap state
    ~instance:(made_text (Value_var.name info.first) arguments)
    reached_from span;
  let value =
    {
      value_number = state.made;
      value_info = info;
      declared_in;
      value_arguments = arguments;
      value_assignment =
        place_assignment declared_in
        @ zip_assignment span info.generalized arguments;
      value_reached_from = reached_from;
    }
  in
  state.made <- state.made + 1;
  state.made_values <- value :: state.made_values;
  state.value_table <- Value_map.add key value state.value_table;
  Queue.add value state.pending_values;
  value

(* The value instance a use of [var] at [ty], at [place], reads.  The use
   stands in the code its [val] stands in: a nested function or a loop
   would take it as a capture, one for each instance. *)
let value_in maker place ~code span var ty =
  let info = value_info (registry_of maker) span var in
  if not (same_code code info.owner) then
    refuse maker (Unsupported Captured_polymorphic_value) span;
  let key, declared_in = value_key_of maker place span info ty in
  match maker with
  | Find t -> (
      match Value_map.find_opt key t.settled_values with
      | Some value -> value
      | None -> Internal_error.at span "a value instance not settled")
  | Make { state; from } -> (
      match Value_map.find_opt key state.value_table with
      | Some value -> value
      | None ->
          make_value state (Use { from; at = span }) span info ~declared_in key)

(* The walk of a function instance's body, or of a value instance's
   definition: every expression's and pattern's type spread at the
   instance, every use of a known function, in call position or as a
   value, made a function instance and every use of a polymorphic local value made a
   value instance.  The function position of an application spreads
   nothing: lowering calls it or applies the constructor or operation
   there.  A polymorphic [val] is walked only at its value instances. *)

(* The atoms of a top-level value [value] at [ty] (Value: a tuple or a
   record is its fields, in label order), each given by [atom]. *)
let rec constant_atoms atom span ty (value : Value.t) : constant list =
  let parts types parts =
    if List.compare_lengths types parts <> 0 then
      Internal_error.at span "a top-level value not of its type"
    else List.concat (List.map2 (constant_atoms atom span) types parts)
  in
  match (value, Types.revealed_view ty) with
  | Record fields, Tuple types -> parts types (Iarray.to_list fields)
  | Record fields, Record types ->
      parts (field_types types) (Iarray.to_list fields)
  | Record _, (Variable _ | Function _ | Constructed _) ->
      Internal_error.at span "a top-level value not of its type"
  | ( ( Integer _ | Float _ | Char _ | String _ | Constructed _ | Ref _
      | Array _ | Vector _ | Function _ | Region _ | Writer _ | Process _ | Bit_string _ ),
      _ ) ->
      [ atom ty value ]

type cx = { state : state; place : place; from : node; code : code }

let maker cx = Make { state = cx.state; from = cx.from }

let spread_node cx span ty =
  ignore (spread (maker cx) (place_assignment cx.place) span ty)

let build_refusal span (destination : _ Build_form.destination)
    (segments : _ Typed_tree.build_segment list) =
  match destination with
  (* A length no block holds is an outcome of the append. *)
  | Writer _ -> None
  | Bytes_in _ | Bits_in _ | Bytes_heap -> (
      let add length (segment : _ Typed_tree.build_segment) =
        match (length, segment.static_width) with
        | Some length, Some width -> Some (length + width)
        | (Some _ | None), (Some _ | None) -> None
      in
      match List.fold_left add (Some 0) segments with
      | Some bits when bits > Core_ir.string_bits_max -> Some (Build_too_long { bits }, span)
      | Some _ | None -> None)


(* Notes [message] as the type of a message at [span], once for each type at one
   place of the source, and for each entry. *)
let note_message cx span message met =
  let assignment = place_assignment cx.place in
  counted (maker cx) assignment span message;
  (* An address or a mailbox names the type of its messages and holds none, so
     nothing else need have made the datatype instances that the check reads. *)
  let (_ : Core_type.leaf list) = spread (maker cx) assignment span message in
  let sent = closed (maker cx) assignment span message in
  let key = (span, sent, met) in
  if not (Message_set.mem key cx.state.messages_met) then begin
    cx.state.messages_met <- Message_set.add key cx.state.messages_met;
    cx.state.messages <-
      { operation = span; sent; sent_at = cx.place; sent_from = cx.from; met }
      :: cx.state.messages
  end

(* A use of a primitive, applied or as a value: a message operation is noted
   with the type it sends. *)
let walk_operation cx (exp : Typed_tree.exp) primitive =
  let watched device =
    let assignment = place_assignment cx.place in
    let device = Closed_type.ty (closed (maker cx) assignment exp.span device) in
    Watch { kind = Process_entry.kind_of device }
  in
  let met =
    match Primitive.watched_type primitive exp.ty with
    | Some device -> watched device
    | None -> if Primitive.registers primitive then Registration else Operation
  in
  Option.iter
    (fun message -> note_message cx exp.span message met)
    (Primitive.message_type primitive exp.ty)

let rec walk_exp cx (exp : Typed_tree.exp) =
  let walk = List.iter (walk_exp cx) in
  (match exp.desc with
  | Var var -> (
      match classify_in cx.state.registry var with
      | Polymorphic_value ->
          ignore (value_in (maker cx) cx.place ~code:cx.code exp.span var exp.ty)
      | Known_function ->
          (* Used as a value: lowering calls the instance from the code of
             the last fn it makes of the use. *)
          ignore (callee_in (maker cx) cx.place exp.span var exp.ty [])
      | Value -> (
          match Var_map.find_opt var cx.state.top_values with
          | Some value ->
              ignore
                (constant_atoms (constant_atom cx exp.span) exp.span exp.ty
                   value)
          | None -> ()))
  | Operation primitive -> walk_operation cx exp primitive
  | Con _ -> ()
  | Literal _ -> ()
  | Fn rules ->
      let inside = { cx with code = inner_code exp cx.code } in
      List.iter (walk_rule inside) rules
  | Tuple parts | Sequence parts | List parts -> walk parts
  | Select { record; _ } -> walk [ record ]
  | Record fields ->
      walk (List.map (fun { Typed_tree.value; _ } -> value) fields)
  | Let { decs; body } ->
      List.iter (walk_dec cx) decs;
      walk [ body ]
  | Apply { func; arg } ->
      walk_head cx func [ arg ];
      walk [ arg ]
  | Andalso { left; right } | Orelse { left; right } -> walk [ left; right ]
  | If { condition; consequent; alternative } ->
      walk [ condition; consequent; alternative ]
  | While { condition; body } ->
      let in_loop = { cx with code = inner_code exp cx.code } in
      List.iter (walk_exp in_loop) [ condition; body ]
  | Case { subject; rules; written = _ } ->
      walk [ subject ];
      List.iter (walk_rule cx) rules
  | Region_block { limit; body; region = _ } -> walk [ limit; body ]
  | At { exp = placed; region = _ } -> walk [ placed ]
  | Build { destination; segments } ->
      Option.iter
        (fun (reason, span) -> refuse (maker cx) reason span)
        (build_refusal exp.span destination segments);
      walk (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; layout; used = _; on_done; need = _; on_need; reason; offset = _; on_bad } ->
      walk [ subject ];
      walk_pat cx layout;
      if Option.is_some reason then spread_node cx layout.span Types.parse_failure;
      walk [ on_done; on_need; on_bad ]);
  spread_node cx exp.span exp.ty

(* The function position of an application to [applied], in order: a call
   is decided at its head, before any argument is walked.  An inner
   application's result is spread: lowering asks for its leaves where a
   function value it gives is applied further. *)
and walk_head cx (head : Typed_tree.exp) applied =
  match head.desc with
  | Var var -> walk_head_var cx head var applied
  | Apply { func; arg } ->
      walk_head cx func (arg :: applied);
      walk_exp cx arg;
      spread_node cx head.span head.ty
  | Operation primitive -> walk_operation cx head primitive
  | Con _ -> ()
  | Literal _ | Tuple _ | Select _ | Record _ | Sequence _ | List _ | Let _
  | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ | Region_block _
  | At _ | Build _ | Parse _ ->
      walk_exp cx head

(* A name in function position: a call of a known function, or a function
   value applied, whose type is spread. *)
and walk_head_var cx (head : Typed_tree.exp) var applied =
  match classify_in cx.state.registry var with
  | Known_function ->
      ignore (callee_in (maker cx) cx.place head.span var head.ty applied)
  | Polymorphic_value | Value -> walk_exp cx head

(* An atom of a top-level value at [ty], which lowering writes as
   constants ([constant]): walked once at each type ([Constant_table]),
   each function value it holds made the instance its use as a value
   calls.  The walk follows [ty] and not its leaves, since leaves do not
   keep how a type splits among a polymorphic function's type variables.
   Each walk of an atom, a first one or a reference to one walked
   before, is charged against [max_constant_nodes]. *)
and constant_atom cx span ty (value : Value.t) : constant =
  cx.state.constant_nodes <- cx.state.constant_nodes - 1;
  if cx.state.constant_nodes < 0 then
    refuse (maker cx) Too_many_constants span;
  match kept_stamp span value with
  | None -> Data value
  | Some stamp -> (
      let key =
        { Constant_key.stamp; assignment = place_assignment cx.place; ty }
      in
      match Constant_table.find_opt cx.state.constants key with
      | Some constant -> constant
      | None ->
          let constant = new_constant cx span ty value in
          Constant_table.add cx.state.constants key constant;
          constant)

(* The walk of an atom not met before at [ty]: a container whose parts
   hold no function value is [Data] as a whole. *)
and new_constant cx span ty (value : Value.t) : constant =
  let atoms = constant_atoms (constant_atom cx span) span in
  let holds_function =
    List.exists (fun (constant : constant) ->
        match constant with
        | Data _ -> false
        | Function _ | Construction _ | Elements _ -> true)
  in
  let number () =
    cx.state.constants_numbered <- cx.state.constants_numbered + 1;
    cx.state.constants_numbered
  in
  let not_its_type () =
    Internal_error.at span "a top-level value not of its type"
  in
  match value with
  | Integer _ | Float _ | Char _ | String _ | Ref _ | Array _ | Region _ | Writer _ | Process _
  | Bit_string _ | Constructed { arg = None; _ } ->
      Data value
  | Function { func; _ } ->
      Function (function_constant cx span ty ~applied:value func)
  | Constructed { con; arg = Some arg; _ } -> (
      match Types.revealed_view ty with
      | Constructed { tycon; args } ->
          let payload =
            atoms (payload_type cx.state.registry span tycon args con) arg
          in
          if holds_function payload then
            Construction { con; number = number (); payload }
          else Data value
      | Variable _ | Function _ | Tuple _ | Record _ -> not_its_type ())
  | Vector { elements; _ } -> (
      match Types.revealed_view ty with
      | Constructed { args = [ element ]; _ } ->
          let elements =
            List.map (atoms element) (Iarray.to_list elements :> Value.t list)
          in
          if List.exists holds_function elements then
            Elements { number = number (); elements }
          else Data value
      | Constructed _ | Variable _ | Function _ | Tuple _ | Record _ ->
          not_its_type ())
  | Record _ -> not_its_type ()

(* The function value [func] at [ty], which a top-level value holds: the
   use it stands for (Write_back.function_use), walked at this place so
   the instance a known function's use calls is made, with that
   instance; none where it keeps values of the code that made it. *)
and function_constant cx span ty ~applied func =
  Option.map
    (fun desc : function_constant ->
      let use : Typed_tree.exp = { desc; ty; span } in
      walk_exp cx use;
      match desc with
      | Var var ->
          Calls
            {
              callee = callee_in (maker cx) cx.place span var ty [];
              use;
              at = cx.place;
            }
      | Con _ | Operation _ -> Applies { applied; use; at = cx.place }
      | Literal _ | Tuple _ | Select _ | Record _ | Sequence _ | List _
      | Let _ | Apply _ | Andalso _ | Orelse _ | If _ | While _ | Case _
      | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
          Internal_error.at span
            "a function value that is no function, constructor or primitive")
    (Write_back.function_use cx.state.written func)

and walk_rule cx (rule : Typed_tree.rule) =
  walk_pat cx rule.pat;
  Option.iter (walk_exp cx) rule.guard;
  walk_exp cx rule.body

and walk_dec cx (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings -> List.iter (walk_val cx) bindings
  | Fun _ | Datatype _ -> ()
  | Local { hidden; visible } -> List.iter (walk_dec cx) (hidden @ visible)

and walk_val cx (binding : Typed_tree.val_binding) =
  match binding.generalized with
  | [] -> walk_binding cx binding
  | _ :: _ -> ()

and walk_binding cx (binding : Typed_tree.val_binding) =
  walk_exp cx binding.definition;
  walk_pat cx binding.pattern

and walk_pat cx (pat : Typed_tree.pat) =
  spread_node cx pat.span pat.ty;
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con { arg = None; _ } -> ()
  | Pat_con { arg = Some arg; _ } | Pat_as { pat = arg; _ } -> walk_pat cx arg
  | Pat_tuple parts | Pat_list parts -> List.iter (walk_pat cx) parts
  | Pat_record fields ->
      List.iter
        (fun (field : (_, _) Typed_tree.field) -> walk_pat cx field.value)
        fields
  | Pat_bits { fields; _ } ->
      (* A pin reads the variable it names, as a use of it does. *)
      List.iter
        (fun (var, ty) -> walk_exp cx { desc = Var var; ty; span = pat.span })
        (Typed_tree_walk.bit_pins fields)

let walk_instance state instance =
  let cx =
    {
      state;
      place = function_place instance;
      from = Function_node instance;
      code = { in_function = instance.info.binding.var; inner = None };
    }
  in
  List.iter
    (fun (clause : Typed_tree.clause Ast.node) ->
      List.iter (walk_pat cx) clause.desc.params;
      Option.iter (walk_exp cx) clause.desc.clause_guard;
      walk_exp cx clause.desc.clause_body)
    instance.info.binding.clauses

(* A value instance's definition and pattern, at the instance, in the code
   its [val] stands in. *)
let walk_value state value =
  walk_binding
    {
      state;
      place = value_place value;
      from = Value_node value;
      code = value.value_info.owner;
    }
    value.value_info.value_binding

(* Dependency order: a depth-first walk of the payload references from
   each instance in the order made, each instance placed after the ones it
   reaches; an explicit stack, as a chain of instances can be as long as
   the cap. *)

(* The datatype instances [leaves] name, through the leaves a ref, an
   array or a vector holds and a function type's parameters and results,
   so the order places an instance an object or a function type in a
   payload names before the payload's declaration, as it places one the
   payload names directly. *)
let rec reached_by leaves =
  List.concat_map
    (fun (leaf : Core_type.leaf) ->
      match leaf with
      | Datatype datatype -> [ datatype ]
      | Ref held | Array held | Vector held -> reached_by held
      | Function { parameters; results; _ } -> reached_by (parameters @ results)
      | Integer _ | Float _ | Bool | Char | Owner | Writer -> [])
    leaves

let referenced (declaration : Core_ir.datatype_declaration) =
  List.concat_map
    (fun (constructor : Core_ir.constructor_declaration) ->
      reached_by constructor.payload_types)
    declaration.constructors

module Core_datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

let dependency_order made =
  let by_datatype =
    List.fold_left
      (fun map ((instance : datatype_instance), declaration) ->
        Core_datatype_map.add instance.declared (instance, declaration) map)
      Core_datatype_map.empty made
  in
  let entry datatype =
    match Core_datatype_map.find_opt datatype by_datatype with
    | Some entry -> entry
    | None -> Internal_error.unlocated "a payload names an undeclared instance"
  in
  let visited = ref Core_datatype_map.empty in
  let placed = ref [] in
  let enter ((instance : datatype_instance), declaration) =
    visited := Core_datatype_map.add instance.declared () !visited;
    ((instance, declaration), referenced declaration)
  in
  (* Each stack entry: an instance and the references it has left. *)
  let rec run = function
    | [] -> ()
    | (top, []) :: rest ->
        placed := top :: !placed;
        run rest
    | (top, next :: later) :: rest ->
        if Core_datatype_map.mem next !visited then run ((top, later) :: rest)
        else run (enter (entry next) :: (top, later) :: rest)
  in
  let visit entry = run [ enter entry ] in
  List.iter
    (fun ((instance : datatype_instance), declaration) ->
      if not (Core_datatype_map.mem instance.declared !visited) then
        visit (instance, declaration))
    made;
  List.rev !placed

(* The work list: pending datatype instances first, then pending value
   instances, then the next function instance. *)
let rec settle state =
  match Queue.take_opt state.pending_datatypes with
  | Some instance ->
      declare_datatype state instance;
      settle state
  | None -> (
      match Queue.take_opt state.pending_values with
      | Some value ->
          walk_value state value;
          settle state
      | None -> (
          match Queue.take_opt state.pending_functions with
          | Some instance ->
              walk_instance state instance;
              settle state
          | None -> ()))

(* An entry has no parameter that takes code: its arguments are a unit or a
   record of devices and a mailbox at most. *)
let root_key state info ({ var; ty; form = _ } : Process_entry.t) =
  let arguments =
    instantiation
      (Make { state; from = Entry_node var })
      [] (Value_var.span var) ~binder:var info.group
      ~generic:info.binding.function_ty ty
  in
  { Function_key.var; inside = None; arguments; codes = [] }

(* The messages of the mailbox that the entry at [position] is handed, checked
   whether or not an operation of the program uses it: the type is that of the
   process class. *)
let note_mailbox state position (entry : Process_entry.t) instance =
  match entry.form with
  | Unit_function | Other_type -> ()
  | Process { message; devices = _ } ->
      note_message
        { state;
          place = function_place instance;
          from = Function_node instance;
          code = { in_function = entry.var; inner = None } }
        (Value_var.span entry.var) message
        (Mailbox { entry = position })

(* The instance of the entry at [position]: an entry named twice has one. *)
let make_root state position (entry : Process_entry.t) =
  let var = entry.var in
  let span = Value_var.span var in
  let info = function_info state.registry span var in
  let key = root_key state info entry in
  let call =
    { key; callee_info = info; callee_enclosing = None; gives = [] }
  in
  let instance =
    match Function_map.find_opt key state.function_table with
    | Some instance -> instance
    | None -> make_function state Root span call
  in
  note_mailbox state position entry instance;
  instance

(* The value instances of each [val] at each place it is declared in, in
   the order made. *)
let by_binding values =
  List.fold_left
    (fun map value ->
      Binding_map.update
        (value.value_info.first, place_number value.declared_in)
        (fun found -> Some (value :: Option.value found ~default:[]))
        map)
    Binding_map.empty (List.rev values)

(* The layout of the settled instances, or the refusal of a datatype whose
   object exceeds the limit, at its declaration. *)
let laid_out declarations =
  match Layout.program declarations with
  | Ok layout -> layout
  | Error { datatype; constructor; words } ->
      raise
        (Refused
           {
             reason = Object_too_large { constructor; words };
             span = Core_type.datatype_span datatype;
             path =
               [ { instance = Core_type.datatype_text datatype; reached_at = None } ];
           })

(* The instances of the program [written] reached from [roots]: with every
   key a value, or keyed by the code [giving] lets its calls give. *)
let collect names written roots giving =
  let program = Write_back.typed written in
  let state =
    {
      names;
      datatype_names = Core_type.supply ();
      registry = register program;
      datatype_table = Datatype_map.empty;
      function_table = Function_map.empty;
      value_table = Value_map.empty;
      made = 0;
      made_datatypes = [];
      made_functions = [];
      made_values = [];
      pending_datatypes = Queue.create ();
      pending_values = Queue.create ();
      pending_functions = Queue.create ();
      giving;
      code_parameters = Var_map.empty;
      codes = Code_map.empty;
      versions = Function_map.empty;
      declined = [];
      written;
      top_values =
        List.fold_left
          (fun values (binding : Eval.binding) ->
            Var_map.add binding.var binding.value values)
          Var_map.empty (Write_back.bindings written);
      constants = Constant_table.create 64;
      constant_nodes = max_constant_nodes;
      constants_numbered = 0;
      messages = [];
      messages_met = Message_set.empty;
    }
  in
  let entries = List.mapi (make_root state) roots in
  settle state;
  let values_made = List.rev state.made_values in
  let in_order = dependency_order (List.rev state.made_datatypes) in
  let instances = List.rev state.made_functions in
  let captures =
    match giving with
    | Some (giving : giving) -> Lazy.from_val giving.captures
    | None ->
        lazy
          (Captures.of_functions
             (classify_in state.registry)
             (List.map binding instances))
  in
  {
    settled_registry = state.registry;
    settled_datatypes = state.datatype_table;
    settled_functions = state.function_table;
    settled_values = state.value_table;
    by_binding = by_binding values_made;
    in_order;
    layout = laid_out (List.map snd in_order);
    instances;
    entries;
    values_made;
    supply = names;
    written;
    settled_constants = state.constants;
    roots;
    captures;
    settled_parameters = state.code_parameters;
    settled_codes = state.codes;
    calls_declined = List.rev state.declined;
    settled_messages = List.rev state.messages;
  }

(* Every entry is checked before any walk, the first refused in order
   stopping the build. *)
let rec roots written = function
  | [] -> Ok []
  | name :: rest ->
      Result.bind (entry written name) (fun root ->
          Result.map (List.cons root) (roots written rest))

let settled names written roots giving =
  match collect names written roots giving with
  | t -> Ok t
  | exception Refused error -> Error (Walk error)

let program names written entries =
  match roots written entries with
  | Error error -> Error (Entry error)
  | Ok roots -> settled names written roots None

let captures (t : t) = Lazy.force t.captures

let with_code names figures ~expanded (t : t) =
  settled names t.written t.roots
    (Some { captures = captures t; expanded; figures })

(* Lowering's questions *)

let supply t = t.supply
let values (t : t) = Write_back.bindings t.written

let leaves t place span ty = spread (Find t) (place_assignment place) span ty

let leaves_within t place span ty =
  let assignment = place_assignment place in
  match past_bound assignment span ty with
  | None -> Some (spread_counted (Find t) assignment span ty)
  | Some _ -> None

let constructors t span tycon args =
  List.map
    (fun ((con : Constructor.t), scheme) ->
      ( con.name,
        if con.has_argument then Some (scheme_payload span scheme args)
        else None ))
    (constructors_of t.settled_registry span tycon)

let constructor_schemes t span tycon =
  List.map snd (constructors_of t.settled_registry span tycon)

let signature t place span ty ~arguments =
  let maker = Find t and assignment = place_assignment place in
  counted maker assignment span ty;
  let marked = spread_marked maker assignment span in
  (* The parameters of [count] more arguments of [ty], then its results,
     and whether any of those arguments holds a region. *)
  let rec positions ty count =
    match Types.revealed_view ty with
    | Function { domain; range } ->
        let domain_marks, range_marks = function_marks span ty in
        let parameters = marked domain domain_marks in
        let region = passes_region domain in
        if count = 1 then (parameters, marked range range_marks, region)
        else
          let rest, results, later = positions range (count - 1) in
          (parameters @ rest, results, region || later)
    | Variable _ | Tuple _ | Record _ | Constructed _ ->
        Internal_error.at span "a function of fewer arguments than it takes"
  in
  if arguments < 1 then Internal_error.at span "a function of no argument"
  else
    let parameters, results, passes_region = positions ty arguments in
    Core_type.function_type ~passes_region ~parameters ~results

let datatype_text t datatype =
  match
    List.find_opt
      (fun ((instance : datatype_instance), _) ->
        Core_type.compare_datatype instance.declared datatype = 0)
      t.in_order
  with
  | Some (instance, _) ->
      datatype_instance_text
        (Types.tycon_name instance.tycon)
        instance.type_arguments
  | None -> Core_type.datatype_text datatype

let constant t place span ty value =
  constant_atoms
    (fun ty value ->
      match kept_stamp span value with
      | None -> Data value
      | Some stamp -> (
          match
            Constant_table.find_opt t.settled_constants
              { stamp; assignment = place_assignment place; ty }
          with
          | Some constant -> constant
          | None ->
              Internal_error.at span
                "a top-level value no walk met at its type"))
    span ty value

let messages t = t.settled_messages

let path_to_message message = path_to message.sent_from

let closed_at t place span ty =
  let assignment = place_assignment place in
  closed (Find t) assignment span ty

let callee t place span var ty applied =
  callee_in (Find t) place span var ty applied

let declined t = t.calls_declined

let gives_code t = not (Code_map.is_empty t.settled_codes)

let value_instances t place (binding : Typed_tree.val_binding) =
  match Typed_tree_walk.pattern_binders binding.pattern with
  | [] -> []
  | (first, _) :: _ ->
      Option.value ~default:[]
        (Binding_map.find_opt (first, place_number place) t.by_binding)

(* A use stands in the code of its value's [val]: [value_in] refused
   every other use while collecting. *)
let value_used t place span var ty =
  let info = value_info t.settled_registry span var in
  value_in (Find t) place ~code:info.owner span var ty

(* The listing *)

let constructor_text (constructor : Core_ir.constructor_declaration) =
  match constructor.payload_types with
  | [] -> constructor.constructor_name
  | payload ->
      Printf.sprintf "%s of %s" constructor.constructor_name
        (String.concat ", " (List.map Core_type.text payload))

let datatype_line
    ((instance : datatype_instance),
     (declaration : Core_ir.datatype_declaration)) =
  Printf.sprintf "datatype %s = %s: %s"
    (Core_type.datatype_text instance.declared)
    (datatype_instance_text
       (Types.tycon_name instance.tycon)
       instance.type_arguments)
    (String.concat " | " (List.map constructor_text declaration.constructors))

(* A value instance is named with the places it is declared in, since
   instances of one [val] declared in different places may have the same
   leaves. *)
let rec place_text = function
  | Function_place instance -> Core_name.func_text instance.func
  | Value_place value ->
      Printf.sprintf "value %s in %s" (value_text value)
        (place_text value.declared_in)

(* The code an instance's parameters are given: nothing for an instance whose
   parameters are all given values. *)
let given_text instance =
  let name (parameter : Code_parameter.t) =
    match parameter.names with var :: _ -> Value_var.name var | [] -> "_"
  in
  let texts =
    List.filter_map
      (fun { parameter; leaf = _; given_code } ->
        Option.map
          (fun code ->
            Printf.sprintf "%s = %s (%s)" (name parameter)
              (Core_name.func_text code.code_func)
              (Span.describe code.given_at))
          given_code)
      instance.given
  in
  match texts with
  | [] -> ""
  | _ :: _ -> " given " ^ String.concat ", " texts

let declined_line { callee; given_at; cause } =
  Printf.sprintf "declined %s for %s: %s" (Span.describe given_at)
    (Value_var.name callee)
    (match cause with
    | Versions -> "enough calls gave the function code already"
    | Leaves count -> Printf.sprintf "it captures %d leaves" count
    | Written_in_callee -> "it is written in the function it is given to")

let function_line instance =
  let inside =
    match instance.enclosing with
    | Some outer -> " in " ^ place_text outer
    | None -> ""
  in
  Printf.sprintf "function %s = %s%s%s"
    (Core_name.func_text instance.func)
    (made_text
       (Value_var.name instance.info.binding.var)
       instance.arguments)
    (given_text instance) inside

let value_line value = place_text (Value_place value)

let describe t =
  String.concat ""
    (List.map (fun line -> line ^ "\n")
       (List.map datatype_line t.in_order
       @ List.map function_line t.instances
       @ List.map declined_line t.calls_declined
       @ List.map value_line t.values_made))
