(* Call_limits: each function's argument and result words, counted only
   for the functions that stay functions of their own. *)

let max_argument_words = Isa.call_words - 1

let max_result_words = max_argument_words

let value_call_fits layout (callee : Core_type.leaf) =
  match callee with
  | Function { parameters; results; _ } ->
      Layout.count layout parameters <= max_argument_words
      && Layout.count layout results <= max_result_words
  | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _
  | Owner | Writer ->
      Internal_error.unlocated "Call_limits: a call through a leaf not a function"

type reason =
  | Too_many_argument_words of {
      name : string;
      own_words : int;
      captured : (string * int) list;
    }
  | Too_many_result_words of { name : string; words : int }
  | Element_too_wide of { collection : string; words : int }

type error = { reason : reason; span : Span.t }

(* The captured variables a refusal names; the rest it counts. *)
let named_captures = 6

let words_text words =
  if words = 1 then "1 word" else Printf.sprintf "%d words" words

let describe_error error =
  match error.reason with
  | Too_many_argument_words { name; own_words; captured = [] } ->
      Printf.sprintf
        "%s takes %d argument words, more than the %d a call passes; pass \
         some of them in a datatype"
        name own_words max_argument_words
  | Too_many_argument_words { name; own_words; captured } ->
      let total =
        List.fold_left (fun sum (_, words) -> sum + words) own_words captured
      in
      let named =
        List.filteri (fun index _ -> index < named_captures) captured
      in
      let more = List.length captured - List.length named in
      let uses =
        String.concat ", "
          (List.map
             (fun (name, words) ->
               Printf.sprintf "%s (%s)" name (words_text words))
             named)
        ^ if more > 0 then Printf.sprintf " and %d more" more else ""
      in
      Printf.sprintf
        "%s uses %s of enclosing functions, which with its own %s are %d \
         argument words, more than the %d a call passes; use fewer of them, \
         group them in a datatype, call %s from one place, or write %s as a \
         val-bound fn, which holds them in a closure"
        name uses (words_text own_words) total max_argument_words name name
  | Too_many_result_words { name; words } ->
      Printf.sprintf
        "%s returns %d result words, more than the %d a call returns; return \
         some of them in a datatype"
        name words max_result_words
  | Element_too_wide { collection; words } ->
      Printf.sprintf
        "the element of %s is %d words, more than the %d an element holds; \
         declare a datatype of one constructor that carries the element and \
         store its values, so each element is a one-word reference to an \
         object"
        collection words Image.element_words

exception Refused of error

(* An array or a vector held anywhere in [leaf], through refs, arrays and
   vectors, has an element of at most the element bound.  A datatype's
   payload is judged at its own declaration. *)
let rec check_elements layout span (leaf : Core_type.leaf) =
  match leaf with
  | Integer _ | Float _ | Bool | Char | Datatype _ | Owner | Writer -> ()
  | Ref held -> List.iter (check_elements layout span) held
  | Function { parameters; results; _ } ->
      List.iter (check_elements layout span) parameters;
      List.iter (check_elements layout span) results
  | Array element | Vector element ->
      let words = Layout.count layout element in
      if words > Image.element_words then
        raise
          (Refused
             {
               reason =
                 Element_too_wide { collection = Core_type.text leaf; words };
               span;
             });
      List.iter (check_elements layout span) element

(* [split_at count list] is the first [count] elements of [list] and the
   rest. *)
let rec split_at count list =
  match list with
  | first :: rest when count > 0 ->
      let taken, left = split_at (count - 1) rest in
      (first :: taken, left)
  | [] | _ :: _ -> ([], list)

(* [own_and_captured layout func] is the words of [func]'s own
   parameters, and each variable of an enclosing function it takes with
   its words, but one of no words, such as a unit, which adds none and is
   not named.  Core_check keeps the captured leaves within the
   parameters. *)
let own_and_captured layout (func : Core_ir.func) =
  let types = List.map Core_name.var_type func.parameters in
  let captured_leaves =
    List.fold_left
      (fun sum (capture : Core_ir.capture) -> sum + capture.leaves)
      0 func.captured
  in
  let own, rest = split_at (List.length types - captured_leaves) types in
  let rec named types (captured : Core_ir.capture list) =
    match captured with
    | [] -> []
    | capture :: captured -> (
        let leaves, types = split_at capture.leaves types in
        match Layout.count layout leaves with
        | 0 -> named types captured
        | words ->
            (Types.printed_name capture.variable, words) :: named types captured)
  in
  (Layout.count layout own, named rest func.captured)

(* [check_function layout role func]: [func]'s argument words are its own
   parameters' and, for direct code, those of the variables it captures,
   which a plain call passes beside its own.  Closure code takes its
   captured parameters from the closure it is entered with, never from a
   call, so only its own count. *)
let check_function layout role (func : Core_ir.func) =
  let name = Types.printed_name (Core_name.func_name func.name) in
  let span = Core_name.func_span func.name in
  let own_words, captured = own_and_captured layout func in
  let captured =
    match (role func.name : Core_check.role) with
    | Direct -> captured
    | Closure -> []
  in
  let argument_words =
    List.fold_left (fun sum (_, words) -> sum + words) own_words captured
  in
  if argument_words > max_argument_words then
    raise (Refused { reason = Too_many_argument_words { name; own_words; captured }; span });
  let result_words = Layout.count layout func.results in
  if result_words > max_result_words then
    raise (Refused { reason = Too_many_result_words { name; words = result_words }; span })

(* The functions of [checked] built as functions of their own, in its
   order: the ones a call enters. *)
let own_functions checked =
  let continuations = One_continuation.derive checked in
  List.filter
    (fun (func : Core_ir.func) ->
      match One_continuation.verdict continuations func.name with
      | Own -> true
      | In_place | Unreached -> false)
    (Core_check.program checked).functions

let over_limits layout checked =
  List.filter_map
    (fun (func : Core_ir.func) ->
      match check_function layout (Core_check.role checked) func with
      | () -> None
      | exception Refused _ -> Some func.name)
    (own_functions checked)

let check layout checked =
  match
    Leaf_uses.iter (Core_check.program checked) (fun leaf span ->
        check_elements layout span leaf);
    List.iter
      (check_function layout (Core_check.role checked))
      (own_functions checked)
  with
  | () -> Ok ()
  | exception Refused error -> Error error
