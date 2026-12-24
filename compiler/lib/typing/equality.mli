(** Equality: why SMLMicro's [=] and [<>] refuse a type.  They compare two
    values of one type that is [unit], a nullary enum, a scalar other than
    a float, [string], [pid] or an abstract type that admits them, and are refused on every other type; Types decides which
    (an overload's admitted families), and this names the refusal. *)

(** Why [=] is refused on a type; each names what to write instead. *)
type refused =
  | On_float  (** [real], [f32]: [Real.==], [F32.==], [toBits] *)
  | On_list  (** a list: [List.collate] *)
  | On_ref  (** a ref cell: compare what it holds *)
  | On_array
      (** an array: [Array.collate] on its elements; SML's [=] compares
          identity, which is not offered *)
  | On_vector  (** a vector: [Vector.collate] *)
  | On_bit_string  (** [bytes] or [bits] *)
  | On_mailbox  (** a mailbox: no comparison exists *)
  | On_device  (** a device: no comparison exists *)
  | On_service  (** a service: no comparison exists *)
  | On_reply_address  (** the address of a reply target: no comparison exists *)
  | On_function  (** no comparison exists *)
  | On_tuple  (** compare the components *)
  | On_record  (** compare the fields *)
  | On_datatype
      (** a datatype with a constructor that takes an argument: a function
          that matches both *)
  | On_type_variable
      (** a type variable an annotation names, which stands for any type:
          a comparison passed as an argument *)
  | On_abstract
      (** an abstract type specified [type], not [eqtype]: the [eqtype]
          specification or an exported comparison *)

(** [refusal ty] is why [=] does not apply to [ty], a type Types refused
    for it: none of the types it admits, and no variable but one an
    annotation names. *)
val refusal : Types.t -> refused
