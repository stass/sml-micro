(* Type_error: the problems typing reports and their text.  Entry point:
   [describe].  Callers: Infer (raises the problems), the front end and
   tests (print them). *)

type role =
  | Applied_function
  | Application_argument
  | If_condition
  | If_branches
  | While_condition
  | Andalso_operand
  | Orelse_operand
  | Match_patterns
  | Match_bodies
  | List_elements
  | Val_pattern
  | Clause_parameter
  | Clause_result
  | Constructor_argument
  | Annotation

type unsupported =
  | Flexible_record_patterns
  | Datatypes_in_expressions
  | Type_variables_in_annotations
  | Explicit_type_variables
  | Qualified_names
  | Word_literals
  | Real_literals
  | Float_division

type problem =
  | Mismatch of { role : role; expected : Types.t; found : Types.t }
  | Cyclic of { role : role; expected : Types.t; found : Types.t }
  | Beyond_bound of Types.bound
  | Unbound_name
  | Not_a_constructor
  | Constructor_needs_argument
  | Constructor_takes_no_argument
  | Operator_not_constructor of Infix.t
  | Constructor_rebound
  | Duplicate_binder
  | Clause_name_differs
  | Clause_arity_differs
  | Val_rec_not_variable
  | Val_rec_not_fn
  | Int_literal_out_of_range
  | Float_literal_pattern
  | Equality_refused of Equality.refused
  | Equality_open
  | Undetermined_binding of Types.t
  | Unbound_type_name
  | Type_arity of { takes : int; given : int }
  | Unbound_type_variable
  | Duplicate_type_parameter
  | Duplicate_type_name
  | Duplicate_constructor
  | Initial_constructor_rebound
  | Duplicate_label
  | Selector_unapplied
  | Selector_type_unknown
  | Selector_no_field of Types.t
  | Unsupported of unsupported

type t = { span : Span.t; problem : problem }

let role_text = function
  | Applied_function -> "the applied expression, which must be a function"
  | Application_argument -> "the argument of an application"
  | If_condition -> "the condition of `if`"
  | If_branches -> "the branches of `if`"
  | While_condition -> "the condition of `while`"
  | Andalso_operand -> "an operand of `andalso`"
  | Orelse_operand -> "an operand of `orelse`"
  | Match_patterns -> "the patterns of a match"
  | Match_bodies -> "the bodies of a match"
  | List_elements -> "the elements of a list"
  | Val_pattern -> "a `val` pattern and its definition"
  | Clause_parameter -> "a parameter of a function's clauses"
  | Clause_result -> "the results of a function's clauses"
  | Constructor_argument -> "the argument of a constructor pattern"
  | Annotation -> "a type annotation"

let unsupported_text = function
  | Flexible_record_patterns -> "record patterns with `...`"
  | Datatypes_in_expressions ->
      "`datatype` declarations inside `let`; declare the datatype at the top \
       level"
  | Type_variables_in_annotations -> "type variables in annotations"
  | Explicit_type_variables -> "explicit type variables after `val` or `fun`"
  | Qualified_names -> "qualified names, which need structures"
  | Word_literals -> "word literals"
  | Real_literals -> "float literals"
  | Float_division -> "`/`, which divides floats"

let bound_text : Types.bound -> string = function
  | Too_deep ->
      Printf.sprintf
        "a type here is nested more than %d deep"
        Types.max_depth
  | Too_much_work ->
      Printf.sprintf
        "the types of this program take more than %d steps to check: a type \
         grows too large"
        Types.max_steps

let refused_text : Equality.refused -> string = function
  | On_text ->
      "`=` does not apply to strings; compare them with `String.compare`"
  | On_list ->
      "`=` does not apply to lists; compare them with a function that walks \
       both"
  | On_ref -> "`=` does not apply to ref cells; compare what they hold"
  | On_function -> "`=` does not apply to functions, which have no comparison"
  | On_tuple -> "`=` does not apply to tuples; compare their components"
  | On_unit -> "`=` does not apply to unit, which has one value"
  | On_record -> "`=` does not apply to records; compare their fields"
  | On_datatype ->
      "`=` applies to a datatype only when it has two or more constructors \
       and none takes an argument; compare these with a function that \
       matches both"

let arguments count =
  Printf.sprintf "%d argument%s" count (if count = 1 then "" else "s")

let two_types expected found =
  match Types.describe [ expected; found ] with
  | [ expected; found ] -> (expected, found)
  | _ -> Internal_error.unlocated "describe answered the wrong count"

let one_type t =
  match Types.describe [ t ] with
  | [ described ] -> described
  | _ -> Internal_error.unlocated "describe answered the wrong count"

let problem_text = function
  | Mismatch { role; expected; found } ->
      let expected, found = two_types expected found in
      Printf.sprintf
        "type mismatch in %s: expected %s, found %s"
        (role_text role)
        expected
        found
  | Cyclic { role; expected; found } ->
      let expected, found = two_types expected found in
      Printf.sprintf
        "cyclic type in %s: %s would have to equal %s, which contains it"
        (role_text role)
        expected
        found
  | Beyond_bound bound -> bound_text bound
  | Unbound_name -> "this name is not bound"
  | Not_a_constructor -> "this pattern applies a name that is not a constructor"
  | Constructor_needs_argument -> "this constructor needs an argument"
  | Constructor_takes_no_argument -> "this constructor takes no argument"
  | Operator_not_constructor operator ->
      Printf.sprintf
        "`op %s` is not a constructor: only `::` is one"
        (Infix.spelling operator)
  | Constructor_rebound ->
      "this name is a constructor, which a binding cannot rebind"
  | Duplicate_binder -> "this name is bound twice in one binding"
  | Clause_name_differs ->
      "this clause names another function than the first clause of its \
       function"
  | Clause_arity_differs ->
      "this clause takes another number of parameters than the first clause \
       of its function"
  | Val_rec_not_variable -> "`val rec` binds a name, not a pattern"
  | Val_rec_not_fn -> "`val rec` binds a `fn` expression"
  | Int_literal_out_of_range ->
      "this literal is outside the range of int, -2147483648 to 2147483647"
  | Float_literal_pattern ->
      "a float literal cannot be a pattern; compare with `Real.==` in the \
       clause body"
  | Equality_refused refused -> refused_text refused
  | Equality_open ->
      "the operand type of this `=` or `<>` is not fixed by its declaration; \
       an annotation is needed"
  | Undetermined_binding t ->
      Printf.sprintf
        "the type %s of this top-level binding is not fixed by its \
         declaration; an annotation is needed"
        (one_type t)
  | Unbound_type_name -> "this type name is not bound"
  | Type_arity { takes; given } ->
      Printf.sprintf
        "this type takes %s, not %d"
        (arguments takes)
        given
  | Unbound_type_variable ->
      "this type variable is not a parameter of its declaration"
  | Duplicate_type_parameter ->
      "this declaration names a type parameter twice"
  | Duplicate_type_name -> "this type name is bound twice in one declaration"
  | Duplicate_constructor ->
      "this constructor name is bound twice in one declaration"
  | Initial_constructor_rebound ->
      "a datatype cannot declare a constructor of the initial environment \
       again"
  | Duplicate_label -> "this label appears twice in one record"
  | Selector_unapplied ->
      "a field selector needs a record type known where it stands: apply it \
       to a record, or write a `fn` whose parameter is annotated"
  | Selector_type_unknown ->
      "the record type this field selector applies to is not known here; an \
       annotation is needed"
  | Selector_no_field t ->
      Printf.sprintf
        "this field selector names no field of the type %s"
        (one_type t)
  | Unsupported what ->
      Printf.sprintf "typing does not support %s" (unsupported_text what)

let describe { span; problem } =
  Printf.sprintf "%s: %s" (Span.describe span) (problem_text problem)
