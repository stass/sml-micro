(** Primitive: the one closed set of what the compiler itself computes: the
    overloaded operations typing resolves (Overload), and the named primitives
    the Basis binds to its public names ([val toInt = Primitive.u8ToI32]).

    Each fact about a primitive is a total function over this type in the
    stage that owns the fact, so a new primitive does not compile until
    every stage states it: typing its name (here) and its type
    (Initial.primitive_scheme for a named one, Infer for an overload); the
    evaluator its value and whether build-time evaluation may run it
    (Eval); lowering its instructions or its refusal (Lower).

    A named primitive is visible only where the Basis is elaborated, as
    the members of the structure [Primitive] (Initial.basis_environment);
    a program that names it gets the unbound-name diagnostic. *)

(** [andb], [orb], [xorb]: on the two's-complement pattern of the type. *)
type bitwise = And | Or | Xor

(** SMLMicro's shifts: total, so a count at or past the width gives 0, or the
    sign fill for [Right_arithmetic]. *)
type shift = Left | Right_logical | Right_arithmetic

(** What a conversion gives when the value does not fit the target type:
    SMLMicro's naming rule, [fromInt] faults, [toU16] returns [option] and
    [truncate] keeps the low bits of the pattern, read with the target's
    signedness. *)
type misfit = Fault_overflow | None_option | Keep_low_bits

(** How a receive waits, and where the message's objects go: ['a mailbox] for as
    long as it takes; [region * 'a mailbox] likewise, into the region passed;
    and ['a mailbox * u64], which gives the option of its result and [NONE]
    where the mailbox is empty at the instant or after it; and
    ['a mailbox * reply_token * u64], likewise, where the [NONE] also closes the
    reply target of the token.  All but the second go to the heap. *)
type receive_form = Waiting | Into_region | Until_instant | Closing_target

type named =
  | Quotient of Types.integer
      (** [quot]: truncates toward zero; faults [DivideByZero], and
          [Overflow] for the signed minimum by [~1] *)
  | Remainder of Types.integer
      (** [rem]: the remainder that goes with [quot], the sign of the
          dividend *)
  | Bitwise of { operation : bitwise; at : Types.integer }
  | Complement of Types.integer  (** [notb]: every bit of the pattern *)
  | Shift of { shift : shift; at : Types.integer }
      (** the value of type [at] shifted by a [word] count *)
  | Convert of { from : Types.integer; into : Types.integer; misfit : misfit }
      (** the same number at another integer type *)
  | Char_to_u8  (** a character's ordinal; no instruction *)
  | U8_to_char  (** the character of an ordinal; no instruction *)
  | Bounds_fault
      (** [unit -> 'a]: stops the process with the [Bounds] fault, for
          the Basis code SML raises [Subscript] or [Size] in *)
  | Overflow_fault  (** [unit -> 'a]: stops the process with the [Overflow] fault *)
  | Unreachable_fault
      (** [unit -> 'a]: stops the process with the [Unreachable] fault;
          [General.unreachable] names it, for a branch the program's
          logic excludes *)
  | Deref  (** ['a ref -> 'a]: [!], what the ref holds *)
  | Assign
      (** ['a ref * 'a -> unit]: [:=], [General.assign], which stores the
          value into the ref *)
  | Array_make
      (** [int * 'a -> 'a array]: [Array.array], a new array of that many
          copies of the value; [Bounds] for a negative length *)
  | Array_new_in
      (** [region * int * 'a -> 'a array]: [Array.newIn], [Array_make] in
          the region passed *)
  | Array_try_new_in
      (** [region * int * 'a -> 'a array option]: [Array.tryNewIn],
          [Array_new_in] giving [NONE] where the region has no room *)
  | Array_from_list
      (** ['a list -> 'a array]: [Array.fromList], a new array of the
          list's elements in order *)
  | Array_tabulate
      (** [int * (int -> 'a) -> 'a array]: [Array.tabulate], a new array
          of the function applied to each index in increasing order;
          [Bounds] for a negative length, before the function is
          applied *)
  | Array_sub
      (** ['a array * int -> 'a]: [Array.sub], the element at an index;
          [Bounds] outside the array *)
  | Array_update
      (** ['a array * int * 'a -> unit]: [Array.update], which stores the
          value at an index; [Bounds] outside the array *)
  | Array_length  (** ['a array -> int]: [Array.length] *)
  | Array_zeroed
      (** [int -> 'a array]: a new array in the heap of that many
          elements, each zero or null, so no element holds a value of
          ['a] until it is written; [Bounds] for a negative length.  Only
          a builder's body may reach it, and the evaluator has no value
          for it *)
  | Array_zeroed_in
      (** [region * int -> 'a array]: [Array_zeroed] in the region passed.
          Only a builder's body may reach it, and the evaluator has no
          value for it *)
  | Freeze
      (** ['a array -> 'a vector]: the same object, from then on a
          vector, once a builder's body has written every element.  Only
          a builder's body may reach it, and the evaluator has no value
          for it *)
  | Vector_from_list
      (** ['a list -> 'a vector]: [Vector.fromList] and the top-level
          [vector] *)
  | Vector_from_list_in
      (** [region * 'a list -> 'a vector]: [Vector.fromListIn],
          [Vector_from_list] in the region passed *)
  | Vector_tabulate
      (** [int * (int -> 'a) -> 'a vector]: [Vector.tabulate], the
          function applied to each index in increasing order; [Bounds] for
          a negative length *)
  | Vector_tabulate_in
      (** [region * int * (int -> 'a) -> 'a vector]: [Vector.tabulateIn],
          [Vector_tabulate] in the region passed *)
  | Vector_concat
      (** ['a vector list -> 'a vector]: [Vector.concat], the elements of
          each vector in order *)
  | Vector_sub
      (** ['a vector * int -> 'a]: [Vector.sub], the element at an
          index; [Bounds] outside the vector *)
  | Vector_length  (** ['a vector -> int]: [Vector.length] *)
  | String_to_bytes
      (** [string -> bytes]: [String.toBytes], the same view, which no
          instruction makes *)
  | String_of_bytes
      (** [bytes -> string]: the same view as a text.  The bytes are UTF-8:
          the Basis applies it only where it has established that *)
  | Strings_to_bytes
      (** [string list -> bytes list]: the same list, whose texts are the
          views of their bytes, which no instruction makes *)
  | String_same_place
      (** [string * string -> bool]: true only where the two texts are one
          text at one place in memory, so of the same characters where they
          have the same size.  False says nothing: which texts share their
          place is the compiler's and the runtime's to choose, so a use must
          come to the same answer either way.  The evaluator's is false. *)
  | Bytes_length  (** [bytes -> int]: the number of bytes *)
  | Bytes_read of Types.integer
      (** [bytes * int -> t]: the unsigned integer of the [U8] or [U32]
          type whose first, most significant byte is the one at an index;
          [Bounds] where it is not wholly inside the value *)
  | Bytes_slice
      (** [bytes * int * int -> bytes]: the view of the bytes from an index,
          as many as the count says; [Bounds] where they are not inside the
          value *)
  | Bytes_to_bits
      (** [bytes -> bits]: [Bytes.toBits], the same view, which no
          instruction makes *)
  | Bits_length  (** [bits -> int]: the number of bits *)
  | Bits_sub
      (** [bits * int -> bool]: whether the bit at an index is 1; [Bounds]
          outside the value *)
  | Bits_read of Types.integer
      (** [bits * int -> t]: [Bytes_read] at the index of a bit *)
  | Bits_slice
      (** [bits * int * int -> bits]: [Bytes_slice] over bits *)
  | String_append
      (** [string * string -> string]: [String.append], a new text in the
          heap of the bytes of the first and then of the second;
          [ObjectTooLarge] above the limit of a byte string *)
  | Bytes_limit  (** [unit -> int]: the most bytes a byte string holds *)
  | Object_too_large_fault
      (** [unit -> 'a]: stops the process with the [ObjectTooLarge] fault *)
  | Bytes_concat
      (** [bytes list -> bytes]: [Bytes.concatHeap], the bytes of the
          list's values in list order; [ObjectTooLarge] where they are more
          than a byte string holds *)
  | Bytes_concat_in
      (** [region * bytes list -> bytes]: [Bytes.concatIn],
          [Bytes_concat] in the region passed *)
  | Bytes_concat_with
      (** [bytes * bytes list -> bytes]: [Bytes_concat] with the first
          between each two of the list's values *)
  | Bytes_from_list
      (** [u8 list -> bytes]: [Bytes.fromList]; [ObjectTooLarge] for more
          bytes than a byte string holds *)
  | Bytes_from_chars
      (** [char list -> bytes]: [Bytes_from_list] of the characters' bytes;
          the two element types make two types of list *)
  | Bytes_from_words
      (** [int * u64 * u64 * u64 -> bytes]: the last bytes, as many as the
          count says, 1 to 24, of the three integers written one after
          another, the most significant byte of each first; [Bounds] for
          another count *)
  | Bytes_copy_heap  (** [bytes -> bytes]: [Bytes.copyHeap] *)
  | Bytes_copy_in
      (** [region * bytes -> bytes]: [Bytes.copyIn], [Bytes_copy_heap] in
          the region passed *)
  | Bytes_reserve
      (** [int -> unit]: opens a build of that many bytes in the heap, at
          most a byte string's limit.  Only the body of a primitive may
          reach it and those down to [Bytes_seal_in], and the evaluator has no value for
          them *)
  | Bytes_reserve_in
      (** [region * int -> unit]: [Bytes_reserve] in the region passed *)
  | Bytes_copy  (** [bytes -> unit]: writes a value's bytes to the open build *)
  | Bytes_put_u8  (** [u8 -> unit]: writes a byte to the open build *)
  | Bytes_put_char  (** [char -> unit]: [Bytes_put_u8] of a character's byte *)
  | Bytes_put_last of int
      (** [u64 -> unit]: writes the last bytes, 1 to 8, of an integer to the
          open build, the most significant first *)
  | Bytes_seal
      (** [unit -> bytes]: ends the build that [Bytes_reserve] opened and
          gives its value *)
  | Bytes_seal_in
      (** [region -> bytes]: [Bytes_seal] for [Bytes_reserve_in], of the
          region passed *)
  | Process_send
      (** ['a pid * 'a -> (unit, sendError) result]: [Process.send], a copy
          of the message put into the mailbox of the process *)
  | Process_receive of { form : receive_form; origin : bool }
      (** the message at the head of the mailbox, ['a], or with [origin] that
          message and where it came from, [{message : 'a, origin : origin}]:
          [Process.receive] and its forms, and [Process.receiveFrom] and its;
          those that close a target are [Reply]'s *)
  | Process_self
      (** ['a mailbox -> 'a pid]: [Process.self], the address of the process
          the mailbox belongs to *)
  | Time_due
      (** [u64 -> u64]: the instant, in ticks of the engine's clock, that lies
          so many microseconds after the clock's value *)
  | Process_sleep
      (** [u64 -> unit]: the process waits until the engine's clock is later than
          the instant, in ticks, and leaves its mailbox alone meanwhile *)
  | Process_send_after
      (** ['a mailbox * u64 * 'a -> token]: [Process.sendAfter], a copy of the
          message delivered to the process itself after so many microseconds *)
  | Process_send_every
      (** ['a mailbox * u64 * 'a -> token]: [Process.sendEvery], the same after
          each further period *)
  | Process_watch
      (** ['k device * 'a mailbox * 'a -> token]: a copy of the message arrives
          when an operation of the device is worth another attempt *)
  | Device_operation of Device_kind.call
      (** an operation of a kind of device, as its driver answers it
          (Initial.primitive_scheme); not one of [all], which are the same for
          every program *)
  | Process_cancel
      (** [token -> unit]: [Process.cancel], the end of the registration *)
  | Reply_expect
      (** ['a mailbox -> {replyTo : 'a replyTo, token : reply_token}]:
          [Reply.expect], a reply target of the process, opened *)
  | Reply_send
      (** ['a replyTo * 'a -> (unit, replyError) result]: [Reply.send], a copy
          of the message given to the target, if it still waits *)
  | Reply_cancel
      (** [reply_token -> unit]: [Reply.cancel], the end of the target *)
  | Service_send
      (** ['a service * 'a -> (unit, sendError) result]: [Service.send], a send
          to the process that the service names now *)
  | Service_whereis
      (** ['a service -> 'a pid option]: [Service.whereis], the address of
          the process that the service names now, if one is live *)
  | Float_equal of Types.float_format
      (** [==]: IEEE 754's equality, false when either operand is a NaN,
          true for the two zeros *)
  | Float_to_bits of Types.float_format
      (** [toBits]: the pattern as a [u32] or [u64]; a bit operation *)
  | Float_of_bits of Types.float_format
      (** [fromBits]: the float a [u32] or [u64] pattern is, its whole
          pattern kept; a bit operation *)
  | Float_convert of { from : Types.float_format; into : Types.float_format }
      (** an arithmetic step: [f32] to [real] exactly, [real] to [f32]
          rounded once; a NaN becomes the canonical NaN *)
  | Integer_to_float of { from : Types.integer; into : Types.float_format }
      (** rounded once to nearest with ties to even; never faults *)
  | Float_to_integer of {
      from : Types.float_format;
      into : Types.integer;
      rounding : Float_rounding.rounding;
    }
      (** the integer [rounding] gives; faults [Overflow] for a NaN, an
          infinity or a value that does not fit [into] *)

(** A primitive as a name or an operator refers to it, before typing has
    settled an overload's type: what the environment holds and what Infer
    types at each use. *)
type reference =
  | Overload_reference of Overload.t
  | Named_reference of named
  | Service_reference of { class_name : string }
      (** the service of a process class, of the type Infer gives the class *)

(** {1 An overload at its type}

    Typing settles every overload's type when its top-level declaration
    closes ([resolve]); the typed tree holds the operation at that type.
    Each type below is the closed set of types the overload policy admits for
    one kind of operation, so an operation at a type the policy refuses, such as
    [~] at [bool] or [/] at [int], cannot be written. *)

(** A number type: what [+], [-], [*], [~] and [abs] are over.  [abs] is
    over the signed integer types and the floats; at an unsigned type it
    would be the identity, which typing never asks for. *)
type number =
  | Integer_number of Types.integer
  | Float_number of Types.float_format

(** What [<], [>], [<=] and [>=] are over: the numbers, [char] and
    [string], whose texts are ordered by their bytes, unsigned. *)
type ordered = Ordered_number of number | Ordered_char | Ordered_string

(** What [=] and [<>] are over: the integer types, [char], [string], whose
    texts are equal when their bytes are, [unit], whose
    one value is equal to itself, and the enumerations ([bool] and every
    nullary enum), whose values are equal when they are the same
    constructor; [Equal_address] is [pid], whose values are equal when they
    name one process, the same slot in the same generation. *)
type equality_type =
  | Equal_integer of Types.integer
  | Equal_char
  | Equal_string
  | Equal_unit
  | Equal_constructor
  | Equal_address

type ring = Add | Subtract | Multiply

(** [div] and [mod], both floor. *)
type division = Floor_divide | Floor_modulo

(** An operator's operation at its operand type. *)
type operator =
  | Ring of { operation : ring; at : number }  (** [+], [-], [*] *)
  | Float_divide of Types.float_format  (** [/] *)
  | Integer_division of { operation : division; at : Types.integer }
  | Ordering of { ordering : Infix.ordering; at : ordered }
  | Equality of { equality : Infix.equality; at : equality_type }

(** An overload (Overload.t) at its type. *)
type overload =
  | Operator of operator
  | Negate of number  (** [~] *)
  | Absolute of number  (** [abs] *)

(** A primitive at the type of its use, as the typed tree holds it. *)
type t =
  | Overloaded of overload
  | Named of named
  | Service of { class_name : string }
      (** a value and no function: the service of the process class *)

(** Whether only the body of a primitive may reach [named]: the operations
    that a value still being filled needs, an array with an element that
    has no value until it is written or a byte string whose build is open.
    The Basis build checks that no visible name reaches one except through
    a primitive with a body (Body_only_check). *)
val body_only : named -> bool

(** Whether a primitive registers a delivery of a message to the process itself,
    as often as it is applied: a timer or a reply target, and not a watch, of
    which a device has one. *)
val registers : t -> bool

(** [watched_type primitive ty]: where [primitive] sets the watch of a device, the
    type of that device in a use of it at the function type [ty]. *)
val watched_type : t -> Types.t -> Types.t option

(** [message_type primitive ty]: where [primitive] is a message operation,
    the type of its message in a use of it at the function type [ty]: the
    message sent, or the messages of the mailbox or the service it is given. *)
val message_type : t -> Types.t -> Types.t option

(** [resolve reference ty] is [reference] at [ty], the function type of a
    use whose top-level declaration has closed, so every overloaded
    variable in it is fixed to a type.  The one place an overload's type
    is read: a type the overload policy refused is an internal error
    here, never in a consumer. *)
val resolve : reference -> Types.t -> t

(** [operation operator] is the operation the operator denotes. *)
val operation : operator -> Infix.operation

(** Every named primitive, in a fixed order: the members of the structure
    [Primitive].  A [Convert] from a type to itself is not one, and one
    that keeps the low bits is either from [i64] or [u64] into a narrower
    type of the same signedness, SMLMicro's [truncate], or between the
    signed and the unsigned type of one width, its [toBits] and
    [fromBits].  The conversions
    between floats and integers are those the Basis names: from [int] and
    [i64], and to [int] by each rounding. *)
val all : named list

(** [text_equality equality] is [=] or [<>] at [string]. *)
val text_equality : Infix.equality -> t

(** The operators that compare two texts, each [string * string -> bool]:
    [=], [<>] and the four orderings at [string]. *)
val text_comparisons : t list

(** [bits_type format] is the unsigned integer type of [format]'s width,
    which holds its pattern in [toBits] and [fromBits]. *)
val bits_type : Types.float_format -> Types.integer

(** [name primitive] is its member name in the structure [Primitive]:
    [quotI32], [andbU8], [shiftLeftU16], [i32ToU8] (faults),
    [i32ToU8Option], [u64ToU8Truncate], [charToU8], [u8ToChar],
    [boundsFault], [unreachableFault], [equalF64], [f32ToBits],
    [f32FromBits], [f32ToF64], [i64ToF32], [f64ToI32Floor]. *)
val name : named -> string

(** [spelling primitive] is how a diagnostic names it: an overload as a
    program writes it, a named one as [Primitive.name]. *)
val spelling : t -> string
