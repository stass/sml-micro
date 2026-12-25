(* Message_variables: see message_variables.mli.

   One walk numbers the variables each declaration quantifies, and each
   top-level declaration, and notes every use of a binder with the numbers in
   scope there.  A number is reached where a message is: a variable's where a
   message has a type that holds it, a top-level declaration's where its code,
   or code it uses, has a message operation.  From the operations the answer
   spreads against the uses: a number reached looks at the uses of the binders
   its declaration makes, and reaches what each gives it.

   The number of a declaration is for the values of top-level [val]s.  Such a
   value is walked at the types of its uses (Mono.constant), and a seal can
   give a use a variable that the binder's own type does not show, so every
   variable in the type of a use counts where the value may send.  A function
   comes into such a value only through a name in its declaration or in one that
   it uses, since a program has no state at build time that another declaration
   could fill.

   Each use is read once and only where its binder's declaration is reached, so
   a program that sends nothing is walked once and no type of it is read. *)

module Var_map = Map.Make (Value_var)
module Numbers = Set.Make (Int)

type numbered = (Types.variable * int) list

(* The variables in scope, the innermost first, and the top-level declaration
   around. *)
type scope = { variables : numbered; around : int option }

(* A top-level declaration's number, and whether it is a [val]. *)
type top = { number : int; is_value : bool }

(* A binder's type, the variables its declaration quantifies, and that
   declaration if it stands at top level. *)
type declared = { ty : Types.t; quantified : numbered; top : top option }

type use = { scope : scope; span : Span.t; at : Types.t }

type found = {
  max_nodes : int;
  mutable numbered : int;
  mutable declared : declared Var_map.t;
  mutable binders : (int * Value_var.t) list;
      (* each number with a binder of its declaration *)
  mutable uses : use list Var_map.t;
  mutable sent : Numbers.t;
}

type t = { declarations : declared Var_map.t; reached : Numbers.t }

let number_of (numbered : numbered) variable =
  List.find_map
    (fun (other, number) ->
      if Types.same_variable variable other then Some number else None)
    numbered

(* The declaration around, with the variables numbered [variables]. *)
let with_around scope variables =
  Numbers.of_list (Option.to_list scope.around @ variables)

let all_in scope = with_around scope (List.map snd scope.variables)

(* What is reached with [ty], a type in [scope]: the declaration around, and
   the variables of [ty], or all in scope where [ty] is too large to read, so
   that none is missed. *)
let numbers_in ~max_nodes scope ty =
  match Type_instance.variables ~limit:max_nodes ty with
  | Some variables ->
      with_around scope (List.filter_map (number_of scope.variables) variables)
  | None -> all_in scope

(* ---- The walk ---- *)

let next_number found =
  found.numbered <- found.numbered + 1;
  found.numbered

let quantify found variables : numbered =
  List.map (fun variable -> (variable, next_number found)) variables

(* The declaration that stands in [scope], if at top level. *)
let top_in found scope ~is_value =
  match scope.around with
  | None -> Some { number = next_number found; is_value }
  | Some _ -> None

(* The scope of the code of a declaration in [scope]. *)
let inside scope quantified top =
  {
    variables = quantified @ scope.variables;
    around =
      (match top with Some { number; _ } -> Some number | None -> scope.around);
  }

let declare found quantified top (var, ty) =
  found.declared <- Var_map.add var { ty; quantified; top } found.declared;
  let numbers =
    List.map snd quantified
    @ Option.to_list (Option.map (fun top -> top.number) top)
  in
  List.iter
    (fun number -> found.binders <- (number, var) :: found.binders)
    numbers

let rec exp found scope (node : Typed_tree.exp) =
  let exps = List.iter (exp found scope) in
  match node.desc with
  | Literal _ | Con _ -> ()
  | Var var ->
      let use = { scope; span = node.span; at = node.ty } in
      found.uses <-
        Var_map.update var
          (fun uses -> Some (use :: Option.value uses ~default:[]))
          found.uses
  | Operation primitive ->
      let reach ty =
        let numbers = numbers_in ~max_nodes:found.max_nodes scope ty in
        found.sent <- Numbers.union numbers found.sent
      in
      Option.iter reach (Primitive.message_type primitive node.ty);
      (* The kind of a watched device is settled as a message's type is. *)
      Option.iter reach (Primitive.watched_type primitive node.ty)
  | Tuple parts | Sequence parts | List parts -> exps parts
  | Select { record; _ } -> exps [ record ]
  | Record fields ->
      exps (List.map (fun { Typed_tree.value; _ } -> value) fields)
  | Let { decs; body } ->
      List.iter (dec found scope) decs;
      exps [ body ]
  | Apply { func; arg } -> exps [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } -> exps [ left; right ]
  | If { condition; consequent; alternative } ->
      exps [ condition; consequent; alternative ]
  | While { condition; body } -> exps [ condition; body ]
  | Case { subject; rules; written = _ } ->
      exps (subject :: List.concat_map Typed_tree_walk.rule_exps rules)
  | Fn rules -> exps (List.concat_map Typed_tree_walk.rule_exps rules)
  | Region_block { limit; body; region = _ } -> exps [ limit; body ]
  | At { exp = placed; region = _ } -> exps [ placed ]
  | Build { destination; segments } ->
      exps (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      exps [ subject; on_done; on_need; on_bad ]

and dec found scope (node : Typed_tree.dec) =
  match node.desc with
  | Val bindings -> List.iter (value found scope) bindings
  | Fun { functions; generalized; _ } ->
      let quantified = quantify found generalized in
      let top = top_in found scope ~is_value:false in
      List.iter (func found (inside scope quantified top) quantified top) functions
  | Datatype _ -> ()
  | Local { hidden; visible } ->
      List.iter (dec found scope) (hidden @ visible)

and value found scope (binding : Typed_tree.val_binding) =
  let quantified = quantify found binding.generalized in
  let top = top_in found scope ~is_value:true in
  List.iter
    (declare found quantified top)
    (Typed_tree_walk.pattern_binders binding.pattern);
  exp found (inside scope quantified top) binding.definition

and func found scope quantified top (binding : Typed_tree.function_binding) =
  declare found quantified top (binding.var, binding.function_ty);
  List.iter
    (fun (clause : Typed_tree.clause Ast.node) ->
      List.iter (exp found scope) (Typed_tree_walk.clause_exps clause.desc))
    binding.clauses

(* ---- The spread ---- *)

(* What one use of a binder reaches for each number of its declaration.  A use
   too large to read gives each variable all in scope. *)
let given ~max_nodes { ty = generic; quantified; top } { scope; span; at } =
  let reached_with = numbers_in ~max_nodes scope in
  let of_variables =
    match
      Type_instance.sealed_bindings ~limit:max_nodes span
        (List.map fst quantified) ~generic ~at
    with
    | Some bound ->
        List.filter_map
          (fun (variable, given) ->
            Option.map
              (fun number -> (number, reached_with given))
              (number_of quantified variable))
          bound
    | None ->
        List.map (fun (_, number) -> (number, all_in scope)) quantified
  in
  match top with
  | None -> of_variables
  | Some { number; is_value } ->
      let reached = if is_value then reached_with at else with_around scope [] in
      (number, reached) :: of_variables

(* The numbers reached from [found.sent].  The uses of a binder are read once,
   when the first number of its declaration is reached: [reaching] then has,
   for each of those numbers, what its uses give it. *)
let spread found =
  let binders = Array.make (found.numbered + 1) [] in
  List.iter
    (fun (number, var) -> binders.(number) <- var :: binders.(number))
    found.binders;
  let reaching = Array.make (found.numbered + 1) Numbers.empty in
  let give (number, numbers) =
    reaching.(number) <- Numbers.union numbers reaching.(number)
  in
  (* Each binder whose uses are still to be read. *)
  let unread = ref found.uses in
  let read_uses var =
    let uses = Option.value (Var_map.find_opt var !unread) ~default:[] in
    unread := Var_map.remove var !unread;
    let declared = Var_map.find var found.declared in
    List.iter
      (fun use ->
        List.iter give (given ~max_nodes:found.max_nodes declared use))
      uses
  in
  let rec from reached = function
    | [] -> reached
    | number :: rest when Numbers.mem number reached -> from reached rest
    | number :: rest ->
        List.iter read_uses binders.(number);
        from (Numbers.add number reached)
          (List.rev_append (Numbers.elements reaching.(number)) rest)
  in
  from Numbers.empty (Numbers.elements found.sent)

let of_program ~max_nodes program =
  let found =
    { max_nodes; numbered = 0; declared = Var_map.empty; binders = [];
      uses = Var_map.empty; sent = Numbers.empty }
  in
  List.iter (dec found { variables = []; around = None }) program;
  { declarations = found.declared; reached = spread found }

let reaches t binder variable =
  match Var_map.find_opt binder t.declarations with
  | None -> false
  | Some { quantified; ty = _; top = _ } -> (
      match number_of quantified variable with
      | Some number -> Numbers.mem number t.reached
      | None -> false)
