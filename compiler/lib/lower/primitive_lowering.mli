(** Primitive_lowering: lowering's fact about each primitive: the
    computations of the core IR it becomes, each at
    the operand type typing decided (Primitive.t), so Lower never reads an
    operation's type from its operand.  [form] is a total function
    over the closed set, so a primitive added to Primitive.t does not
    compile until its form is stated here (a negative compile test checks
    it).  It is a module of its own, apart from
    Lower, for that test: it reads nothing but the set and the core IR's
    vocabulary, none of which depends on Primitive, so the test can
    compile it alone against the set with one member more.  Lower builds
    each form; the comments below name what it builds. *)

type form =
  | Operation of { operation : Infix.operation; at : Core_type.leaf }
      (** one operation on the pair of integers or characters [at] *)
  | Unit_equality of Infix.equality
      (** [=] or [<>] on [unit]: the constant answer, after the operands
          ran, since [unit] has one value *)
  | Constructor_equality of Infix.equality
      (** [=] or [<>] on [bool] or a nullary enum: one equality on the
          pair at the operand's leaf, an enumerated leaf that names the
          instance (a datatype's at its arguments, or [bool]), a fact of
          lowering, not of typing *)
  | Address_equality of Infix.equality
      (** [=] or [<>] on [pid]: whether both words of the two addresses, the
          slot and the generation, are equal *)
  | Integer_operation of {
      operation : Core_ir.integer_operation;
      at : Types.integer;
    }  (** one integer operation on the pair, at [at] *)
  | Negate of Types.integer
      (** at its integer type, [0 - x], which faults where [~x] does; a
          float's is a [Float_sign] *)
  | Absolute of Types.integer
      (** at its integer type, a match on [x < 0] whose [true] rule
          computes [0 - x] *)
  | Complement of Types.integer
      (** [xorb] with the constant whose every bit is set *)
  | Convert of {
      from : Core_type.leaf;
      into : Core_type.leaf;
      misfit : Core_ir.misfit;
    }
      (** one conversion, faulting or keeping the low bits where the
          value does not fit *)
  | Convert_option of { from : Types.integer; into : Types.integer }
      (** to the [option] of [into]: the bounds of it that [from] can
          pass, tested; [SOME] of the conversion when every test passes,
          [NONE] otherwise *)
  | Fault of Core_ir.fault  (** the fault, after its [unit] operand *)
  | Float_sign of {
      format : Types.float_format;
      operation : Core_ir.integer_operation;
      mask : Exact.t;
    }
      (** a float's negation or absolute value, which the VM defines on
          the sign bit alone: [toBits], then [operation] ([xorb] or
          [andb]) with [mask] at the unsigned integer of [format]'s width,
          then [fromBits], so every other bit of the pattern, a NaN's
          payload included, is kept *)
  | Deref  (** [!]: one read of each leaf the ref holds *)
  | Assign  (** [:=]: one write of each leaf the ref holds *)
  | New_array  (** [Array.array]: one new array of its length and initial element *)
  | New_array_in
      (** [Array.newIn]: [New_array] in the innermost region, the one its
          region argument names *)
  | Try_new_array_in
      (** [Array.tryNewIn]: [New_array_in] checked, giving [NONE] where the
          region's ceiling leaves no room and [SOME] of the array where it
          does *)
  | Element_read
      (** [Array.sub], [Vector.sub]: one read of the element at the index *)
  | Element_write  (** [Array.update]: one write of the element at the index *)
  | Object_length  (** [Array.length], [Vector.length]: one length *)
  | New_zeroed_array
      (** the array of zeros a builder's body makes: one new array of its
          length, every element zero or null *)
  | New_zeroed_array_in
      (** [New_zeroed_array] in the innermost region, the one its region
          argument names *)
  | Freeze  (** one freeze of the array a builder's body has filled *)
  | Same_leaves
      (** a conversion between [string], [bytes] and [bits], or between
          lists of them: no computation, the leaves of the operand *)
  | Same_place
      (** whether two views have one owner and start at one place in it: a
          comparison of the owners and, where they are one, of the starts *)
  | View_length of Core_ir.view_type
      (** the elements of a view, bytes or bits, from its length in bits *)
  | View_read of { view : Core_ir.view_type; into : Types.integer }
      (** the big-endian integer at an element's index of a view: the index
          tested against the length, then one window load *)
  | View_slice of Core_ir.view_type
      (** the view of a range of a view's elements: its ends tested, then
          the offset and the length computed; nothing is loaded *)
  | Bit_read
      (** whether the bit at an index of a [bits] value is 1, read as
          [View_read] reads *)
  | Append_views
      (** one build in the heap of the bytes of two views, each copied *)
  | Bytes_limit  (** the constant count of bytes a byte string holds at most *)
  | Bytes_reserve
      (** a body's reserve in the heap, of its count of bytes in
          bits *)
  | Bytes_reserve_in
      (** [Bytes_reserve] in the innermost region, the one its region
          argument names *)
  | Bytes_copy  (** one bulk copy of a view into the open build *)
  | Bytes_put of { width : int }
      (** one write of the low bits of an integer to the open build *)
  | Bytes_seal  (** the seal of a build in the heap *)
  | Bytes_seal_in
      (** the seal of a build in the innermost region, the one its region
          argument names *)
  | Send
      (** one send of the message, to an address of two words or a service of
          one, and a match on its outcome that gives the [result] *)
  | Receive of { form : Primitive.receive_form; origin : bool }
      (** one receive, in the heap or in the innermost region, the one its
          region argument names; without [origin], the words that say where the
          message came from are not read *)
  | Instant_after  (** the instant a count of microseconds after the clock *)
  | Sleep  (** the wait until the clock is later than an instant *)
  | Device_operation of Device_kind.call
      (** a call is one step; the other forms are not compiled *)
  | Device_watch
      (** one registration, the watch of a device, which delivers the message to
          the process itself and gives its token *)
  | Timer of { repeats : bool }
      (** one registration of a timer that delivers the message to the process
          itself, which gives its token *)
  | Cancel  (** the end of the registration that a token names *)
  | Expect  (** the opening of a reply target, which gives its address and its token *)
  | Reply
      (** one reply to the target of an address of two leaves, and a match on its
          outcome that gives the [result] *)
  | Own_address  (** the address of the process *)
  | Service_address  (** the option of the address of a service's process *)
  | Service_number of { class_name : string }
      (** a service, a value and no function: the constant number of the
          class's service *)
  | Body of string
      (** no computation: the Basis function of this name, the
          primitive's body, which Write_back puts in place of every use
          of the primitive, at the type of the use.  The name is
          resolved once, among the functions the Basis's source declares
          (Basis_bodies), never at a use, so a program's function of the
          same name is ordinary code *)

val form : Primitive.t -> form
