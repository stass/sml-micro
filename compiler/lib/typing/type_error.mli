(** Type_error: why typing refused a program, and the one line that says
    so.  A diagnostic quotes no source text: it names the construct by its
    span and the types by Types.describe. *)

(** Where two types had to agree. *)
type role =
  | Applied_function  (** the expression applied must be a function *)
  | Application_argument
  | If_condition
  | If_branches
  | While_condition
  | Andalso_operand
  | Orelse_operand
  | Match_patterns  (** the patterns of a [case] or [fn] *)
  | Match_bodies
  | List_elements
  | Val_pattern  (** a [val] pattern and its definition *)
  | Clause_parameter  (** a parameter of a [fun] clause *)
  | Clause_result
  | Constructor_argument  (** a constructor pattern's argument *)

(** A construct the typing of SMLMicro has but this typing does not yet
    handle; each is refused rather than typed wrongly. *)
type unsupported =
  | Records
  | Record_selectors
  | Type_annotations
  | Type_declarations
  | Datatype_declarations
  | Explicit_type_variables
  | Qualified_names
  | Word_literals
  | Real_literals
  | Float_division

type problem =
  | Mismatch of { role : role; expected : Types.t; found : Types.t }
  | Cyclic of { role : role; expected : Types.t; found : Types.t }
      (** the occurs check: [expected] and [found] are equal only if a
          variable contains itself *)
  | Beyond_bound of Types.bound
  | Unbound_name
  | Not_a_constructor  (** a constructor pattern names no constructor *)
  | Constructor_needs_argument
  | Constructor_takes_no_argument
  | Operator_not_constructor of Infix.t
      (** [op] before an operator other than [::] in a pattern *)
  | Constructor_rebound
      (** a binding of a constructor's name: [fun nil x = x], [nil as p] *)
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
      (** a top-level binder whose type keeps a variable that the value
          restriction kept from generalization *)
  | Unsupported of unsupported

type t = { span : Span.t; problem : problem }

(** [describe error] is one line that says where and what, without a
    newline. *)
val describe : t -> string
