(* Kind_structure: see kind_structure.mli.

   The declaration is made as a tree and not as text, so that its own names, the
   primitives' structure and the parameter of a function, are ones that no
   program and no declaration of a kind can write: nothing that a kind names
   hides them. *)

open Ast
(* Both have records with a [name], told apart by the types stated. *)
open! Device_kind

let primitives = "the primitives"
let given = "the operands"
let word_name index = Printf.sprintf "word %d" index
let callback_case = "Callback"

let error_structure operation = String.capitalize_ascii operation

(* {1 Trees} *)

let node desc =
  let start : Span.position = { line = 1; column = 1 } in
  { desc; span = { Span.file = Source_text.path "the kinds of device"; start; stop = start } }

let name name = { qualifiers = []; name }
let primitive named = { qualifiers = [ primitives ]; name = Primitive.name named }
let var spelled = node (Name (name spelled))
let apply func arg = node (Apply { func; arg })
let apply_primitive named arg = apply (node (Name (primitive named))) arg
let tuple_of make = function [ one ] -> one | parts -> node (make parts)
let tuple = tuple_of (fun parts -> Tuple parts)
let pat_tuple = tuple_of (fun parts -> Pat_tuple parts)
let bound spelled = node (Pat_name (name spelled))
let wildcard = node Pat_wildcard
let pat_word n = node (Pat_literal (Word (Int64.of_int n)))
let rule pat body = { pat; guard = None; body }
let case_of subject rules = node (Case { subject; rules })
let construct con arg = apply (node (Name con)) arg
let deconstruct con arg = node (Pat_con { con = name con; arg })

let structure_of structure_name decs =
  node
    (Structure [ node { structure_name; ascription = None; structure_body = Struct decs } ])

(* A case of the error type of [operation]. *)
let case_name operation case =
  { qualifiers = [ error_structure operation.operation ]; name = case }

(* {1 The functions} *)

(* The scalar that a word of the driver's answer holds. *)
let read operation index scalar =
  let word = var (word_name index) in
  let from : Types.integer = if operation.errors = [] then raw scalar else U32 in
  match scalar with
  | Bool -> case_of word [ rule (pat_word 0) (var "false"); rule wildcard (var "true") ]
  | Integer into when into = from -> word
  | Integer into -> apply_primitive (Convert { from; into; misfit = Keep_low_bits }) word

let read_all operation scalars = tuple (List.mapi (read operation) scalars)
let words_of scalars = List.mapi (fun index _ -> bound (word_name index)) scalars

(* The one word beside a status: that of these scalars, if they have any. *)
let word_of scalars = match words_of scalars with [] -> wildcard | word :: _ -> word

(* What the program gets for a status, from 0, with the pattern of the word
   beside it. *)
type outcome = { status : int; word : pat; result : exp }

let failures operation =
  let failure index ({ case; carries } : error_case) =
    let con = case_name operation case in
    let error =
      match carries with
      | [] -> node (Name con)
      | _ :: _ -> construct con (read_all operation carries)
    in
    { status = index + 1; word = word_of carries; result = construct (name "Err") error }
  in
  List.mapi failure operation.errors

(* A status that the declaration lacks is a defect of the driver. *)
let no_other_status = rule wildcard (apply_primitive Unreachable_fault (tuple []))

let body_of_call operation answer =
  let { results; errors; _ } = operation in
  match (errors, results) with
  | [], [] -> answer
  | [], _ :: _ -> case_of answer [ rule (pat_tuple (words_of results)) (read_all operation results) ]
  | _ :: _, _ ->
      let success =
        { status = 0; word = word_of results;
          result = construct (name "Ok") (read_all operation results) }
      in
      let has_word = List.length (answers operation) > 1 in
      let rule_of { status; word; result } =
        rule (pat_tuple (pat_word status :: (if has_word then [ word ] else []))) result
      in
      case_of answer (List.map rule_of (success :: failures operation) @ [ no_other_status ])

(* The answer of a scope has a third part, what the callback returned. *)
let body_of_scope operation ~accepted answer =
  let accepted_rule (returned, result) =
    rule (pat_tuple [ pat_word 0; wildcard; returned ]) result
  in
  let failure_rule { status; word; result } =
    rule (pat_tuple [ pat_word status; word; wildcard ]) result
  in
  case_of answer
    (List.map accepted_rule accepted
    @ List.map failure_rule (failures operation)
    @ [ no_other_status ])

let returned = "what the callback returned"

let body ({ called; _ } as call) =
  let answer = apply_primitive (Device_operation call) (var given) in
  match called.form with
  | Call -> body_of_call called answer
  | Take | Take_prefix ->
      body_of_scope called answer
        ~accepted:[ (bound returned, construct (name "Ok") (var returned)) ]
  | Fill ->
      let callback = construct (case_name called callback_case) (var returned) in
      body_of_scope called answer
        ~accepted:
          [ (deconstruct "Ok" wildcard, construct (name "Ok") (tuple []));
            (deconstruct "Err" (bound returned), construct (name "Err") callback) ]

let function_of ({ called; _ } as call) =
  let clause =
    { fun_name = called.operation;
      params = [ bound given ];
      result_ty = None;
      clause_guard = None;
      clause_body = body call }
  in
  node (Fun { annotations = []; tyvars = []; functions = [ [ node clause ] ] })

(* {1 The types} *)

let scalar_type scalar =
  let con =
    match scalar with Bool -> "bool" | Integer integer -> Types.integer_name integer
  in
  node (Ty_con { args = []; con = name con })

(* The structure of the error type of an operation that can fail. *)
let errors_of { operation; form; errors; _ } =
  let constructor constructor_name argument = node { constructor_name; argument } in
  let declared { case; carries } =
    constructor case
      (match carries with
      | [] -> None
      | [ scalar ] -> Some (scalar_type scalar)
      | scalars -> Some (node (Ty_tuple (List.map scalar_type scalars))))
  in
  let cases = List.map declared errors in
  let error datatype_params constructors =
    let datatype = node { datatype_params; datatype_name = "error"; constructors } in
    Some
      (structure_of (error_structure operation)
         [ node (Datatype { datatypes = [ datatype ]; withtypes = [] }) ])
  in
  match (form, errors) with
  | _, [] -> None
  | Fill, _ :: _ ->
      error [ "e" ] (cases @ [ constructor callback_case (Some (node (Ty_var "e"))) ])
  | (Call | Take | Take_prefix), _ :: _ -> error [] cases

let type_of structure ({ name = kind; _ } : Device_kind.t) =
  let before = String.length structure + 1 in
  let type_name = String.sub kind before (String.length kind - before) in
  let abbreviation =
    node (Ty_con { args = []; con = { qualifiers = [ primitives ]; name = kind } })
  in
  node (Type [ node { type_params = []; type_name; abbreviation } ])

(* The types come last, so that a kind named as a scalar hides none of the types
   that the errors carry. *)
let declaration { structure; kinds; basis = _ } =
  let calls = List.concat_map calls kinds in
  structure_of structure
    (List.filter_map (fun { called; _ } -> errors_of called) calls
    @ List.map function_of calls
    @ List.map (type_of structure) kinds)
