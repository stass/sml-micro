(** Equality: design 4's rule for [=] and [<>].  They compare two values
    of one type that is a nullary enum or a scalar other than a float, and
    are refused on every other type.  The operand type must be fixed
    within the smallest enclosing top-level declaration. *)

(** Why [=] is refused on a type; each names what to write instead. *)
type refused =
  | On_text  (** [string]: [String.compare] *)
  | On_list  (** a list: a function that walks both *)
  | On_ref  (** a ref cell: compare what it holds *)
  | On_function  (** no comparison exists *)
  | On_tuple  (** compare the components *)
  | On_unit  (** one value: the comparison is always true *)
  | On_record  (** compare the fields *)
  | On_datatype
      (** a datatype other than a nullary enum: a function that matches
          both *)

type verdict =
  | Admitted
  | Open  (** the operand type is still a variable: an annotation is needed *)
  | Refused of refused

(** [classify operand] is the verdict on [=] at the type [operand], read
    when its top-level declaration is complete. *)
val classify : Types.t -> verdict
