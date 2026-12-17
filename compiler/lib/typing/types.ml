(* Types: the representation of types and the operations of inference on
   them.

   Model.  A variable is a mutable cell: unbound (with the let-nesting
   level at which it was made), linked to the type that solves it, or
   generic (quantified by a scheme).  [resolve] follows links, and every
   reader goes through it, so a solved variable is indistinguishable from
   its solution.  Generalization is by levels: [with_inner_level] makes the
   variables of a binding's definition one level deeper than the binding;
   unifying a variable with a type moves every variable of that type up to
   the variable's level (it now escapes as far as the variable does); so
   when the definition is done, the variables still deeper than the
   current level are exactly those nothing outside the binding mentions,
   and [close] may quantify them.  A binding the value restriction keeps
   monomorphic moves its deeper variables to the current level instead,
   so a later generalization at this level does not quantify them.

   Bounds.  Every walk of a type goes through [visit], which counts its
   depth against [max_depth] (the walks recurse on the native stack) and
   one step of the inference's budget against [max_steps] (a type can be
   exponentially larger than the program that spells it, as when each of
   n declarations pairs the previous value with itself).  A walk past
   either raises [Stopped], which each public operation turns into its
   answer; so does a failed unification.

   Entry points: [view] for readers; [start], [fresh], [unify], [close],
   [instantiate], [undetermined] for Infer; [describe] for diagnostics. *)

type builtin = Int | Bool | Char | String | List | Ref

type tycon = Builtin of builtin

type t =
  | Var of variable
  | Con of { tycon : tycon; args : t list }
  | Arrow of { domain : t; range : t }
  | Product of t list

and variable = { mutable state : state }

and state = Unbound of { level : int } | Link of t | Generic

type view =
  | Variable of variable
  | Constructed of { tycon : tycon; args : t list }
  | Function of { domain : t; range : t }
  | Tuple of t list

type scheme = { quantified : variable list; body : t }

type generalization = variable list

type cx = { mutable level : int; mutable steps_left : int }

type bound = Too_deep | Too_much_work

type 'a bounded = Within of 'a | Beyond of bound

type unification = Unified | Mismatch | Cyclic

type stop = Bound of bound | Clash | Cycle

exception Stopped of stop

(* Twice the syntax tree's nesting bound: deeper than the types programs
   write, and far from the native stack's limit. *)
let max_depth = 2 * Parse.max_nesting

(* Far above what the walks of ordinary programs take. *)
let max_steps = 20_000_000

(* Representation *)

let builtin_rank = function
  | Int -> 0
  | Bool -> 1
  | Char -> 2
  | String -> 3
  | List -> 4
  | Ref -> 5

let same_tycon (Builtin a) (Builtin b) = builtin_rank a = builtin_rank b

let arity (Builtin builtin) =
  match builtin with
  | Int | Bool | Char | String -> 0
  | List | Ref -> 1

let tycon_name (Builtin builtin) =
  match builtin with
  | Int -> "int"
  | Bool -> "bool"
  | Char -> "char"
  | String -> "string"
  | List -> "list"
  | Ref -> "ref"

let constructed tycon args =
  if List.compare_length_with args (arity tycon) <> 0 then
    Internal_error.unlocated "type constructor applied to the wrong arity";
  Con { tycon; args }

let arrow ~domain ~range = Arrow { domain; range }

let tuple components =
  if List.compare_length_with components 1 = 0 then
    Internal_error.unlocated "tuple type of one component";
  Product components

let monomorphic body = { quantified = []; body }

let same_variable a b = a == b

(* The end of a chain of links.  Tail-recursive, as is [compress], so a
   long chain takes no native stack. *)
let rec final_of t =
  match t with
  | Var { state = Link target; _ } -> final_of target
  | Var { state = Unbound _ | Generic; _ } | Con _ | Arrow _ | Product _ -> t

(* Points every link of the chain from [t] at [final], so the next resolve
   takes one step. *)
let rec compress t final =
  match t with
  | Var ({ state = Link target; _ } as variable) ->
      variable.state <- Link final;
      compress target final
  | Var { state = Unbound _ | Generic; _ } | Con _ | Arrow _ | Product _ -> ()

let resolve t =
  let final = final_of t in
  compress t final;
  final

let view t =
  match resolve t with
  | Var variable -> Variable variable
  | Con { tycon; args } -> Constructed { tycon; args }
  | Arrow { domain; range } -> Function { domain; range }
  | Product components -> Tuple components

(* Inference state *)

let start () = { level = 0; steps_left = max_steps }

let new_variable state = { state }

let fresh cx = Var (new_variable (Unbound { level = cx.level }))

let generic_scheme ~arity build =
  let quantified = List.init arity (fun _ -> new_variable Generic) in
  let variables = List.map (fun variable -> Var variable) quantified in
  { quantified; body = build variables }

(* The inference that raised past this point is abandoned with its
   context, so the level needs no restoring on that path. *)
let with_inner_level cx f =
  cx.level <- cx.level + 1;
  let result = f () in
  cx.level <- cx.level - 1;
  result

let visit cx depth =
  if depth > max_depth then raise (Stopped (Bound Too_deep));
  if cx.steps_left = 0 then raise (Stopped (Bound Too_much_work));
  cx.steps_left <- cx.steps_left - 1

(* [walk] for an operation whose only stop is a bound. *)
let bounded walk =
  match walk () with
  | result -> Within result
  | exception Stopped (Bound bound) -> Beyond bound
  | exception Stopped (Clash | Cycle) ->
      Internal_error.unlocated "unification stop outside unify"

(* Unification *)

(* Moves [other], a variable of the type [variable] is being solved with,
   to [variable]'s level, or stops if it is [variable] itself. *)
let adjust_level ~variable ~level other =
  if other == variable then raise (Stopped Cycle);
  match other.state with
  | Unbound { level = other_level } ->
      if other_level > level then other.state <- Unbound { level }
  | Generic -> Internal_error.unlocated "unifying with a generic variable"
  | Link _ -> Internal_error.unlocated "unresolved link"

(* The occurs check, with the level adjustment of the model above. *)
let rec occurs_adjust cx depth ~variable ~level t =
  visit cx depth;
  match resolve t with
  | Var other -> adjust_level ~variable ~level other
  | Con { args = parts; _ } | Product parts ->
      List.iter (occurs_adjust cx (depth + 1) ~variable ~level) parts
  | Arrow { domain; range } ->
      occurs_adjust cx (depth + 1) ~variable ~level domain;
      occurs_adjust cx (depth + 1) ~variable ~level range

let bind cx depth variable t =
  match variable.state with
  | Unbound { level } ->
      occurs_adjust cx depth ~variable ~level t;
      variable.state <- Link t
  | Generic -> Internal_error.unlocated "unifying a generic variable"
  | Link _ -> Internal_error.unlocated "unresolved link"

let rec unify_at cx depth expected found =
  visit cx depth;
  let expected = resolve expected in
  let found = resolve found in
  if expected != found then unify_resolved cx (depth + 1) expected found

and unify_resolved cx depth expected found =
  match (expected, found) with
  | Var variable, (Var _ | Con _ | Arrow _ | Product _) ->
      bind cx depth variable found
  | (Con _ | Arrow _ | Product _), Var variable ->
      bind cx depth variable expected
  | Con e, Con f ->
      if not (same_tycon e.tycon f.tycon) then raise (Stopped Clash);
      unify_parts cx depth e.args f.args
  | Arrow e, Arrow f ->
      unify_at cx depth e.domain f.domain;
      unify_at cx depth e.range f.range
  | Product e, Product f -> unify_parts cx depth e f
  | Con _, (Arrow _ | Product _)
  | Arrow _, (Con _ | Product _)
  | Product _, (Con _ | Arrow _) ->
      raise (Stopped Clash)

and unify_parts cx depth expected found =
  if List.compare_lengths expected found <> 0 then raise (Stopped Clash);
  List.iter2 (unify_at cx depth) expected found

let unify cx ~expected ~found =
  match unify_at cx 0 expected found with
  | () -> Within Unified
  | exception Stopped Clash -> Within Mismatch
  | exception Stopped Cycle -> Within Cyclic
  | exception Stopped (Bound bound) -> Beyond bound

(* Generalization *)

(* Applies [on_variable] to each variable of [t], once per occurrence. *)
let rec iter_variables cx depth on_variable t =
  visit cx depth;
  match resolve t with
  | Var variable -> on_variable variable
  | Con { args = parts; _ } | Product parts ->
      List.iter (iter_variables cx (depth + 1) on_variable) parts
  | Arrow { domain; range } ->
      iter_variables cx (depth + 1) on_variable domain;
      iter_variables cx (depth + 1) on_variable range

let deeper_than_current cx variable =
  match variable.state with
  | Unbound { level } -> level > cx.level
  | Generic | Link _ -> false

let generalize cx types =
  let generalized = ref [] in
  let quantify variable =
    if deeper_than_current cx variable then begin
      variable.state <- Generic;
      generalized := variable :: !generalized
    end
  in
  List.iter (iter_variables cx 0 quantify) types;
  List.rev !generalized

let keep_monomorphic cx types =
  let lower variable =
    if deeper_than_current cx variable then
      variable.state <- Unbound { level = cx.level }
  in
  List.iter (iter_variables cx 0 lower) types;
  []

let generalized generalization = generalization

let scheme quantified body = { quantified; body }

let close cx ~generalizable types =
  bounded (fun () ->
      if generalizable then generalize cx types else keep_monomorphic cx types)

(* Instantiation *)

(* A copy shares every part of [t] that holds no quantified variable, so
   instantiation allocates only along the paths to those variables. *)
let rec copy cx depth fresh_of t =
  visit cx depth;
  let resolved = resolve t in
  match resolved with
  | Var variable -> copy_variable cx depth fresh_of variable resolved
  | Con { tycon; args } ->
      let copies = List.map (copy cx (depth + 1) fresh_of) args in
      if List.equal ( == ) copies args then resolved
      else Con { tycon; args = copies }
  | Arrow { domain; range } ->
      let domain_copy = copy cx (depth + 1) fresh_of domain in
      let range_copy = copy cx (depth + 1) fresh_of range in
      if domain_copy == domain && range_copy == range then resolved
      else Arrow { domain = domain_copy; range = range_copy }
  | Product components ->
      let copies = List.map (copy cx (depth + 1) fresh_of) components in
      if List.equal ( == ) copies components then resolved
      else Product copies

(* The replacement of [variable], if the scheme quantifies it; each
   comparison is a step of the budget, as a scheme may quantify many. *)
and copy_variable cx depth fresh_of variable resolved =
  let rec find = function
    | [] -> resolved
    | (quantified, replacement) :: rest ->
        visit cx depth;
        if quantified == variable then replacement else find rest
  in
  find fresh_of

let instantiate cx scheme =
  match scheme.quantified with
  | [] -> Within scheme.body
  | _ :: _ ->
      let fresh_of =
        List.map (fun variable -> (variable, fresh cx)) scheme.quantified
      in
      bounded (fun () -> copy cx 0 fresh_of scheme.body)

let undetermined cx t =
  let unbound variable =
    match variable.state with
    | Unbound _ -> true
    | Generic | Link _ -> false
  in
  bounded (fun () ->
      let found = ref false in
      let note variable = found := !found || unbound variable in
      iter_variables cx 0 note t;
      !found)

(* Printing *)

(* A diagnostic shows the shape of a type, not all of it. *)
let max_printed_depth = 8

let max_printed_nodes = 60

(* Precedences: an arrow's domain, a tuple's component and a type
   constructor's argument are printed in parentheses below these. *)
let arrow_precedence = 0

let tuple_precedence = 1

let constructed_precedence = 2

type printer = {
  buffer : Buffer.t;
  mutable names : (variable * string) list;
  mutable nodes_left : int;
}

let variable_name index =
  if index < 26 then Printf.sprintf "'%c" (Char.chr (Char.code 'a' + index))
  else Printf.sprintf "'t%d" index

let name_of printer variable =
  match List.assq_opt variable printer.names with
  | Some name -> name
  | None ->
      let name = variable_name (List.length printer.names) in
      printer.names <- (variable, name) :: printer.names;
      name

let rec print printer depth precedence t =
  printer.nodes_left <- printer.nodes_left - 1;
  if depth > max_printed_depth || printer.nodes_left < 0 then
    Buffer.add_string printer.buffer "..."
  else print_view printer depth precedence (view t)

and print_view printer depth precedence = function
  | Variable variable ->
      Buffer.add_string printer.buffer (name_of printer variable)
  | Constructed { tycon; args } -> print_constructed printer depth tycon args
  | Tuple [] -> Buffer.add_string printer.buffer "unit"
  | Tuple components ->
      parenthesized printer (precedence > tuple_precedence) (fun () ->
          print_separated printer depth " * " components)
  | Function { domain; range } ->
      parenthesized printer (precedence > arrow_precedence) (fun () ->
          print printer (depth + 1) tuple_precedence domain;
          Buffer.add_string printer.buffer " -> ";
          print printer (depth + 1) arrow_precedence range)

and print_constructed printer depth tycon args =
  (match args with
  | [] -> ()
  | [ arg ] ->
      print printer (depth + 1) constructed_precedence arg;
      Buffer.add_char printer.buffer ' '
  | _ :: _ :: _ ->
      Buffer.add_char printer.buffer '(';
      print_separated_at printer depth arrow_precedence ", " args;
      Buffer.add_string printer.buffer ") ");
  Buffer.add_string printer.buffer (tycon_name tycon)

and print_separated printer depth separator components =
  print_separated_at printer depth constructed_precedence separator components

and print_separated_at printer depth precedence separator components =
  List.iteri
    (fun index component ->
      if index > 0 then Buffer.add_string printer.buffer separator;
      print printer (depth + 1) precedence component)
    components

and parenthesized printer needed print_inside =
  if needed then Buffer.add_char printer.buffer '(';
  print_inside ();
  if needed then Buffer.add_char printer.buffer ')'

let describe types =
  let printer =
    { buffer = Buffer.create 64; names = []; nodes_left = max_printed_nodes }
  in
  List.map
    (fun t ->
      Buffer.clear printer.buffer;
      printer.nodes_left <- max_printed_nodes;
      print printer 0 arrow_precedence t;
      Buffer.contents printer.buffer)
    types
