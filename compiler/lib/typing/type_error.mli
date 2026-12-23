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
  | Parse_arms  (** the bodies of the arms of [parse] *)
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
  | At_region  (** the name after [at], a region *)
  | Region_limit  (** the limit of a [region] block, of an integer type *)
  | Bit_layout_name
      (** a variable a pin of a bit pattern names, whose type was still
          open, and the type the field binds *)
  | Build_target
      (** the region or writer a build names, and the type its
          destination takes *)
  | Builder_term
      (** a builder's term and the type its field binds, or a size name
          whose type was still open and [int] *)

(** The names of SML's REAL that SMLMicro refuses in a float structure:
    [compare] and [sign] fail only on a NaN, where [compareReal] cannot
    fail; [fromLarge] takes a rounding mode, and only rounding to nearest
    exists. *)
type float_name = Float_compare | Float_sign | Float_from_large

(** A refusal of the rules for regions: where a region name may stand,
    which region an allocation may name, and which types may hold
    [region]. *)
type region_problem =
  | At_no_object  (** [e at r] where [e] is no construction, [ref] or [fn] *)
  | At_not_region of string  (** the name after [at] is no value in scope *)
  | Val_rec_at  (** [val rec f = (fn ...) at r] *)
  | Region_as_value of string
      (** a region name other than after [at] or as an argument of a call *)
  | Region_out_of_scope of string
      (** a region of an enclosing function, named in a [fn] or [fun] *)
  | Not_innermost of { named : string; innermost : string }
  | Partial_application of string
      (** a known function whose region parameter is not its last, used
          with fewer arguments than it declares *)
  | Region_parameters  (** a function with two region parameters *)
  | Type_holds_region of Types.t
      (** a value, field or result whose type holds [region] *)
  | Instance_holds_region of Types.t
      (** a type variable instantiated with a type that holds [region] *)

(** Why a type name brings no constructors to a replication of it. *)
type not_replicable =
  | Hidden_constructors  (** an abstract type *)
  | Abbreviation  (** a [type] name of a datatype *)
  | No_datatype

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
  | Unbound_time_now  (** an unbound [Time.now], SML's reading of the calendar *)
  | Unbound_from_large
      (** an unbound [fromLarge]: the unsigned structures have none,
          because SML's keeps the low bits, which only [truncate] does *)
  | Unbound_vector_max_len
      (** an unbound [Vector.maxLen]: the longest vector depends on its
          element, so the diagnostic names the words its elements may
          fill *)
  | Unbound_float_name of { structure : string; name : float_name }
      (** a name of SML's REAL left unbound in [Real], [F64] or [F32], as
          the program qualified it *)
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
  | Stray_builder
      (** a builder that is not the argument of a build function *)
  | Build_function_misused of {
      name : string;  (** as written *)
      destination : unit Build_form.destination;
    }
      (** a build function anywhere but at the head of a build with its
          builder shape: as a value, given another argument, or applied
          to part of its argument *)
  | Bit_layout of Bit_layout_check.finding list
      (** the layout check's findings on a bit pattern, in field order;
          never empty, and the diagnostic is the first's *)
  | Bit_subject_open
      (** a bit pattern whose subject nothing fixes as [bytes] or [bits] *)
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
  | Service_type_open of { class_name : string; entry : Ast.long_name }
      (** a declaration that names the service of the class where nothing
          has fixed the type of the class's messages *)
  | Entry_messages of {
      class_name : string;
      entry : Ast.long_name;
      found : Types.t;  (** the entry's type *)
      expected : Types.t;  (** the type of the messages of the class *)
      fixed_at : Span.t;  (** what fixed [expected] *)
    }
  | Services_declared
      (** a structure of the program that would hide the app's services *)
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
  | Unbound_signature  (** a signature name not declared before *)
  | Duplicate_signature_name
      (** a signature name bound twice in one declaration *)
  | Duplicate_specification
      (** a value, type or structure name specified twice in one
          signature, one an [include] brings or a constructor of a
          [datatype] specification among them *)
  | Equality_type_not_admitted of { name : string; declared : Types.t }
      (** [eqtype t] met by a type, [declared], that [=] does not admit *)
  | Missing_value of string
      (** a value the signature specifies and the structure lacks *)
  | Missing_type of string
      (** a type the signature specifies and the structure lacks *)
  | Missing_structure of string
      (** a structure the signature specifies and the structure lacks *)
  | Not_replicable of {
      name : string;
      means : Types.t;
      reason : not_replicable;
    }
      (** the right side of a datatype replication, whose name [name] means
          [means], brings no constructors *)
  | Not_the_datatype of {
      name : string;
      own_name : string;
      declared : Types.t;
      original : string;
      namesake : bool;
    }
      (** the type [name], by its path, that a structure declares as
          [declared], which is not the datatype [original] its signature's
          replication of [own_name], the last name of the path, names;
          [namesake] when the two are different types that print as
          [original] *)
  | Not_a_datatype of { name : string; declared : Types.t }
      (** a datatype the signature specifies, which the structure
          declares as [declared], no datatype at its own parameters *)
  | Built_in_datatype of {
      name : string;
      own_name : string;
      built_in : string;
      hidden : bool;
    }
      (** a [datatype] specification that lists constructors, for a type
          [name], by its path, the structure declares by replication as the
          datatype [built_in] of the initial environment; [own_name] is the
          last name of the path; [hidden] when another declaration has
          taken the name [built_in] where the specification stands *)
  | Missing_constructor of { datatype : string; constructor : string }
      (** a constructor a [datatype] specification lists, which the
          structure's datatype lacks or the structure leaves out of scope *)
  | Hidden_constructor of { datatype : string; constructor : string }
      (** a constructor a [datatype] specification lists, whose name
          another declaration of the structure has taken *)
  | Other_constructor of { datatype : string; constructor : string }
      (** a constructor a [datatype] specification lists, whose name means
          something else in the structure, which has the datatype only
          through an abbreviation *)
  | Unspecified_constructor of { datatype : string; constructor : string }
      (** a constructor of the structure's datatype that its [datatype]
          specification does not list *)
  | Constructor_not_matching of {
      name : string;
      specified : Types.t;
      declared : Types.t;
    }
      (** a constructor whose specified type differs from the one the
          structure's datatype gives it *)
  | Constructor_value_pattern of string
      (** a pattern naming a constructor that a signature exports as a
          value *)
  | Value_not_matching of {
      name : string;
      specified : Types.t;
      declared : Types.t;
    }
      (** a value whose specified type is not an instance of the type
          the structure declares it with: both as schemes' bodies *)
  | Value_not_generalized of {
      name : string;
      specified : Types.t;
      declared : Types.t;
    }
      (** a value whose declared type holds a variable the value
          restriction kept open, which a specification with a type
          variable of its own would make polymorphic *)
  | Type_not_matching of {
      name : string;
      specified : Types.t;
      declared : Types.t;
    }
      (** a type whose specified definition differs from the
          structure's *)
  | Type_arity_not_matching of {
      name : string;
      specified : int;
      declared : int;
    }
      (** a type specified with another number of parameters than the
          structure declares it with *)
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
          and a chain of such uses passes it back to [parameter]; [parameters]
          are the constructor's datatype's, each beside the name its declaration
          gives it (without the quote) *)
  | Duplicate_label  (** a label twice in one record *)
  | Record_unknown of Types.selector
      (** a field selector or record pattern with [...] whose record type
          nothing in its top-level declaration fixes *)
  | Val_star_not_result of Types.t
      (** the definition of a [val*] has this type, which is no [result]; the
          diagnostic names [Result.fromOption] for an [option] and [case]
          otherwise *)
  | Val_star_error_types of { passed : Types.t; found : Types.t }
      (** what a [val*] scopes over gives a [result] whose error type
          [found] differs from the one the [val*] passes on, [passed]: the
          error type is one through a [let]; the diagnostic names
          [Result.mapErr] *)
  | Val_star_rest_not_result of Types.t
      (** what a [val*] scopes over gives this type, which is no [result] *)
  | Region of region_problem
  | Local_not_at_position
      (** [local] written where it marks no parameter or result of a
          function type, nor a component of one: on a type an expression,
          a value's pattern or a declaration's definition has, or inside a
          type constructor's argument *)
  | Marks_differ of {
      position : Types.t;
      expected_mark : Types.mark;
      found_mark : Types.mark;
      variable_typed : bool;
    }
      (** two function types unified whose marks differ at a position of
          type [position] that can hold a reference; [variable_typed] when
          the mark is also that of a position whose own type is a type
          variable, which has one mark at every use *)
  | Val_marks_not_matching of {
      name : string;
      position : Types.t;
      specified_mark : Types.mark;
      binding_mark : Types.mark;
    }
      (** a value bound by [val] whose type a signature's specification
          of [name] does not equal in a mark, at a position of type
          [position] that can hold a reference, the mark fixed by the
          binding's own item *)
  | Val_marks_fixed_before of {
      name : string;
      position : Types.t;
      specified_mark : Types.mark;
      binding_mark : Types.mark;
      fixed_at : Span.t option;
    }
      (** the same, the binding's mark fixed before its item: at
          [fixed_at], or when an earlier declaration it names closed *)

type t = { span : Span.t; problem : problem }

(** [describe error] is one line that says where and what, without a
    newline. *)
val describe : t -> string
