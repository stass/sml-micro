(* Equality: the reason [=] and [<>] refuse a type, for the diagnostic.
   Which types they admit is Types's decision (its overload families);
   a type it admits reaching here is an internal error.  Entry point:
   [refusal].  Caller: Type_error. *)

type refused =
  | On_float
  | On_list
  | On_ref
  | On_array
  | On_vector
  | On_bit_string
  | On_mailbox
  | On_device
  | On_service
  | On_reply_address
  | On_function
  | On_tuple
  | On_record
  | On_datatype
  | On_type_variable
  | On_abstract

let admitted_here () =
  Internal_error.unlocated "the refusal of a type `=` admits"

let builtin_refusal : Types.builtin -> refused = function
  | Float _ -> On_float
  | List -> On_list
  | Option | Result -> On_datatype
  | Ref -> On_ref
  | Array -> On_array
  | Vector -> On_vector
  | Bytes | Bits -> On_bit_string
  | Mailbox -> On_mailbox
  | Service -> On_service
  | Reply_to -> On_reply_address
  | Device | Kind _ -> On_device
  | Integer _ | Bool | Char | String | Pid -> admitted_here ()

let refusal operand =
  match Types.view operand with
  | Constructed { tycon = Builtin builtin; _ } -> builtin_refusal builtin
  | Constructed { tycon = Datatype datatype; _ } ->
      if Types.nullary_enum datatype || Types.names_registration datatype then admitted_here ()
      else On_datatype
  | Constructed { tycon = Abstract _; _ } ->
      if Types.admits_equality operand then admitted_here () else On_abstract
  | Function _ -> On_function
  | Tuple (_ :: _) -> On_tuple
  | Record _ -> On_record
  | Variable _ -> On_type_variable
  | Tuple [] -> admitted_here ()
