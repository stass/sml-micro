(** Type_error: why typing refused a program, and the one line that says
    so.  A diagnostic quotes no source text: it names the construct by its
    span and the types by Types.describe, which prints the names of
    declared datatypes and record labels: identifiers the lexer admitted,
    each cut short. *)

(** Where two types had to agree. *)
type role =
  | Applied_function  (** the expression applied must be a function *)
  | Application_argument
  | If_condition
  | If_branches
  | While_condition
  | Guard  (** the guard of a rule or a clause *)
  | Andalso_operand
  | Orelse_operand
  | Match_patterns  (** the patterns of a [case] or [fn] *)
  | Match_bodies
  | List_elements
  | Val_pattern  (** a [val] pattern and its definition *)
  | Val_star_definition
      (** the definition of a [val*] and [('a, 'e) result] *)
  | Val_star_pattern
      (** a [val*] pattern and what its definition's [Ok] holds *)
  | Val_star_rest
      (** what a [val*] scopes over and the [result] its [let] gives *)
  | Clause_parameter  (** a parameter of a [fun] clause *)
  | Clause_result
  | Constructor_argument  (** a constructor pattern's argument *)
  | Annotation  (** an annotation's type and the type of what it annotates *)
  | Selected_record  (** a field selector's argument and its record type *)

(** A construct the typing of SMLMicro has but this typing does not yet
    handle; each is refused rather than typed wrongly. *)
type unsupported =
  | Effect_annotation of Annotation.t
      (** checked from M6.10 on, when effect summaries exist; accepted
          unchecked it would promise what the build does not keep *)

(** The names of SML's REAL that design 4 refuses in a float structure:
    [compare] and [sign] fail only on a NaN, where [compareReal] cannot
    fail; [fromLarge] takes a rounding mode, and only rounding to nearest
    exists. *)
type float_name = Float_compare | Float_sign | Float_from_large

type problem =
  | Mismatch of {
      role : role;
      expected : Types.t;
      found : Types.t;
      fixed_by : Types.fixer option;
          (** the [=] whose operand type one of the two is, or the
              selection whose record type it is, if its own declaration
              fixed it *)
    }
  | Not_admitted of {
      use : Types.use;
      ty : Types.t;
      equality : Types.use option;
          (** an [=] whose operand type is the same variable *)
    }
      (** an overloaded operator or a literal met a type it does not
          admit, as [+] does [bool] *)
  | No_common_type of { first : Types.use; second : Types.use }
      (** two uses on one type that no type admits both of, as [/] and
          [div] *)
  | Cyclic of { role : role; expected : Types.t; found : Types.t }
      (** the occurs check: [expected] and [found] are equal only if a
          variable contains itself *)
  | Beyond_bound of Types.bound
  | Unbound_name
  | Unbound_from_large
      (** an unbound [fromLarge]: the unsigned structures have none,
          because SML's keeps the low bits, which only [truncate] does
          (design 4, "Numbers") *)
  | Unbound_vector_max_len
      (** an unbound [Vector.maxLen]: the longest vector depends on its
          element, so the diagnostic names the words its elements may
          fill *)
  | Unbound_float_name of { structure : string; name : float_name }
      (** a name of SML's REAL left unbound in [Real], [F64] or [F32], as
          the program qualified it (design 4, "Where SML raises",
          "Conversions are explicit") *)
  | Undeclared_basis_function of {
      operator : Infix.t;
      structure : string;
      name : string;
    }
      (** an operator whose Basis function the Basis does not declare where
          the operator is looked up: [^], as the Basis has no
          [String.append] *)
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
  | Literal_out_of_range of Types.integer
  | Float_literal_infinite of Types.float_format
      (** a float literal that rounds to an infinity in its format *)
  | Float_literal_pattern
  | Equality_open
      (** an [=] whose operand type nothing in its declaration fixes *)
  | Undetermined_binding of { ty : Types.t; kept_application : bool }
      (** a binding a top-level declaration makes visible whose type keeps
          a variable that the value restriction kept from
          generalization; [kept_application] when the binding is itself
          the expression the restriction kept *)
  | Unbound_type_name
  | Type_arity of { takes : int; given : int }
      (** a type name applied to another number of arguments than its
          parameters *)
  | Unbound_type_variable
      (** a type variable that is no parameter of its declaration *)
  | Type_variable_not_generalized of string
      (** a type variable an annotation names, by its name without the
          quote, that the declaration binding it does not generalize: the
          type of a binding it makes still holds it *)
  | Duplicate_type_variable
      (** a type variable twice in the parameters of a [type] or
          [datatype] declaration, or in the list after [val] or [fun] *)
  | Duplicate_type_name  (** a type name bound twice in one declaration *)
  | Unbound_structure
      (** a structure path, or the qualifier of a name, names no
          structure in scope *)
  | Qualified_variable
      (** a qualified name in a pattern that names no constructor *)
  | Duplicate_structure_name
      (** a structure name bound twice in one declaration *)
  | Nested_structure
      (** a [structure] declaration inside [let], or inside a [local]
          there, which may hold only core declarations *)
  | Duplicate_constructor
      (** a constructor name bound twice in one declaration *)
  | Initial_constructor_rebound
      (** a datatype that declares a constructor of the initial
          environment again, as [true] *)
  | Not_regular of {
      parameters : (string * Types.t) list;
      use : Types.t;
      parameter : Types.t;
    }
      (** a constructor's argument holds [use], a use of a datatype of the
          same declaration that passes [parameter] on inside a larger type,
          and a chain of such uses passes it back to [parameter] (design 6,
          "Recursive datatypes are regular"); [parameters] are the
          constructor's datatype's, each beside the name its declaration
          gives it (without the quote) *)
  | Duplicate_label  (** a label twice in one record *)
  | Record_unknown of Types.selector
      (** a field selector or record pattern with [...] whose record type
          nothing in its top-level declaration fixes *)
  | Val_star_not_result of Types.t
      (** the definition of a [val*] has this type, which is no [result]
          (design 4, "Passing an error on"); the diagnostic names
          [Result.fromOption] for an [option] and [case] otherwise *)
  | Val_star_error_types of { passed : Types.t; found : Types.t }
      (** what a [val*] scopes over gives a [result] whose error type
          [found] differs from the one the [val*] passes on, [passed]: the
          error type is one through a [let]; the diagnostic names
          [Result.mapErr] *)
  | Val_star_rest_not_result of Types.t
      (** what a [val*] scopes over gives this type, which is no [result] *)
  | Unsupported of unsupported

type t = { span : Span.t; problem : problem }

(** [describe error] is one line that says where and what, without a
    newline. *)
val describe : t -> string
