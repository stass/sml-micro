(** The core IR: the program from lowering to the conversion to SSA, and,
    before match compilation or any later pass, the core program.  It names no
    slot, tag or instruction.

    Every value is a leaf (Core_type); a tuple, a record or [unit] is a
    sequence of leaves in component order.  Every variable has exactly one
    definition: a function's parameter, a binding, or a pattern.  A use
    follows its definition in the same function and inside the block the
    definition lies in, and names the very variable the definition made
    (Core_name), as a datatype leaf names the very instance the program
    declares.  Functions are known code: a direct call names its
    function, and nothing is built.  A function value is built by a [Fn]
    from the code of a function and the leaves it captures, listed
    exactly, and a call through it passes the leaves of its type.  Bindings run in order, the order of
    evaluation of the source.  These invariants, and that every operand is
    used at its own type, are stated and checked by Core_check; nothing
    else may assume them of a program Core_check has not accepted.

    A function type carries its marks, so types compare them.  A region
    is a name (Core_name.region), never a value: a function takes at most
    one, a [Region_block] opens one for its body, an allocation is placed
    in one or on the heap, and a call names the region it passes apart
    from its arguments.  The region an operation names is open where it
    stands and is the innermost open there; a call passes a region exactly
    when its callee takes one.  Match compilation (Match_compile) replaces
    each match by a decision, so a program after it holds none. *)

(** The constructor at [index] (from 0, in declaration order) of a
    datatype instance the program declares. *)
type constructor = { datatype : Core_type.datatype; index : int }

(** A constant: a scalar, a constructor applied to constants, one for
    each payload leaf, or a reference to one of the program's constant
    objects ([program.objects]) by its [object_id], of type
    [object_type].  An integer's value is exact; Core_check refuses one
    its type does not hold.  A float is its bit pattern, a NaN's payload
    included. *)
type constant =
  | Integer of { integer : Types.integer; value : Exact.t }
  | Float of Float_pattern.t
  | Bool of bool
  | Char of Source_text.character
  | Constructed of { constructor : constructor; payload : constant list }
  | Object of { object_id : int; object_type : Core_type.leaf }

(** What a constant object holds: a vector's elements, in index order,
    each the constants of the element's leaves; or a constructor of a
    datatype the image holds as an object, with the constants of its
    payload leaves.  Which constructors are objects is the program's
    layout's answer (Layout.placement), so no [Constructed] constant
    names one.  Or the image singleton of a constructor whose payload has
    no word: its header alone, the constructor standing for its one value,
    so that value is never spelled out, however deep its payload's types
    nest.  Or a closure of closure code that captures nothing: its header
    alone, its shape naming the code.  Or a byte string of the built-in
    shape, holding these bytes, the owner of the views that name it. *)
type contents =
  | Elements of constant list list
  | Construction of { constructor : constructor; payload : constant list }
  | Singleton of constructor
  | Closure of Core_name.func
  | Byte_string of string

(** An object the image holds as a constant, of type [object_type]: a
    vector type for [Elements], the constructor's datatype for a
    [Construction] or a [Singleton], the code's function type for a
    [Closure], [Owner] for a [Byte_string].
    [object_id] numbers it among the program's objects,
    and every reference to it names that number, so an object that
    several constants reach is one object.  [span] is the use that reached
    it first, where a refusal of its type points. *)
type constant_object = {
  object_id : int;
  object_type : Core_type.leaf;
  contents : contents;
  span : Span.t;
}

type operand = Var of Core_name.var | Constant of constant

(** Where an allocation places its object: the collected heap, or the
    region [In] names.  Private: only the makers under "Region operands"
    below make one. *)
type placement = private Heap | In of Core_name.region

(** Where a new array of a length and an initial value goes: [Placed] as
    any allocation is, faulting where its room is short, or [Checked] in
    a region, which gives the [NONE] of the array's option where the
    region's ceiling leaves no room for it. *)
type array_placement = private Placed of placement | Checked of Core_name.region

(** The limit of a region block, the count of bytes [ENTER] reads, which
    the source's limit gives once it is evaluated, before the region opens:
    a negative value gives 0 and one above [2^32 - 1] gives [2^32 - 1], so
    no value wraps.  The two forms differ only in what the memory report
    says of the region. *)
type limit =
  | Stated of Exact.t
      (** a constant limit, written as an integer literal or the name of a
          top-level [val]: the count, from 0 to [2^32 - 1], the report
          states *)
  | Computed of operand
      (** any other limit: an operand of type [u32] that holds the count,
          defined before the block *)

(** The integer operations of the Basis: [quot]
    truncates toward zero and faults [DivideByZero], and [Overflow] for
    the signed minimum by [~1]; [rem] is the remainder that goes with it;
    the bitwise operations act on the two's-complement pattern; a shift
    takes a [word] count and is total, a count at or past the width
    giving 0, or the sign fill for [Shift_right_arithmetic].
    [Low_product] is the low bits of the product at a type of 32
    or 64 bits:
    Known_ranges makes them of the products that cannot overflow, and
    Core_check refuses one in a core program. *)
type integer_operation =
  | Quotient
  | Remainder
  | And
  | Or
  | Xor
  | Shift_left
  | Shift_right_logical
  | Shift_right_arithmetic
  | Low_product

(** A language fault, from spec/isa's one list of them: what a
    [Fault] ends the process with.  Basis code names [Bounds]; the other
    faults come from the operations that raise them. *)
type fault = Isa.fault

(** What a conversion gives for a value the target type does not hold.
    Between two integer types (SMLMicro's naming rule): [fromInt] faults with
    [Overflow], and [truncate] keeps the low bits of its two's-complement
    pattern, read with the target's signedness.  A float's [toBits] and
    [fromBits] keep every bit ([Same_bits]).  [Always_fits] is a pass's word
    that the target holds every value the operand can have, so the
    conversion takes no step: Known_ranges makes them of an SSA program, and
    Core_check refuses one in a core program; as it does [Keep_high_word],
    which gives the high word of an [i64] or a [u64] at a type of 32 bits.
    A conversion into a float gives
    the nearest float of the target format, ties to even ([Nearest_float]);
    one from a float to an integer gives the integer its rounding names, and
    faults with [Overflow] for a NaN, an infinity or a rounded value the
    target does not hold ([Rounded]). *)
type misfit =
  | Fault_overflow
  | Keep_low_bits
  | Always_fits
  | Keep_high_word
  | Same_bits
  | Nearest_float
  | Rounded of Float_rounding.rounding

(** What the source applied in a [Call_value], which decides whether the
    locality rules read it as a direct call where its value is a closure of
    known code.

    Lowering sets it from the source alone, and nothing in the core
    program can check it: an alias of a known function holds the same
    closure as the function's own name.  Its invariant is that a
    [Known_name] call applies a known function as the source wrote it, so
    that the validated program reads a call by a code's summary only where
    the source named that code. *)
type applied =
  | Known_name
      (** a [fn], placed or not, applied where it stands, or a name bound
          by [val] directly to one, applied in its scope, itself or
          through the parameter that lifting or a capturing [fn] adds for
          it: a call of a known function, made direct (Known_closures)
          before the core program is validated *)
  | Function_value
      (** any other expression of function type, an alias bound inside a
          function among them: a call through the value's type until the
          core program is validated, made direct only after *)

(** The payloads of the operations that place an object or pass a region,
    and below them that of a region block, are private: a pass reads every
    field and matches on them, and makes or rewrites one only through the
    operations under "Region operands" below, which keep its region operand
    with it. *)

type call = private {
  callee : Core_name.func;
  region : Core_name.region option;
  arguments : operand list;
  contract : Core_type.marks option;
}

type call_with_environment = private {
  callee : Core_name.func;
  region : Core_name.region option;
  environment : operand;
  arguments : operand list;
}

type fn = private { code : Core_name.func; placement : placement; captures : operand list }

type call_value = private {
  callee : operand;
  applied : applied;
  region : Core_name.region option;
  arguments : operand list;
}

(** A take or a fill of the kind of the app's need numbered [need], on the
    device that [device], a [u32], names among those of the process, with
    [arguments] for the driver.  [callback] is the function value that runs
    while the driver lends. *)
type scoped_call = private {
  operation : Device_kind.call;
  need : int;
  device : operand;
  arguments : operand list;
  callback : operand;
}

type construct = private {
  constructor : constructor;
  placement : placement;
  payload : operand list;
}

type new_ref = private { placement : placement; contents : operand list }

type new_array = private {
  placement : array_placement;
  length : operand;
  initial : operand list;
}

type new_zeroed_array = private {
  placement : placement;
  length : operand;
  element : Core_type.leaf list;
}

(** Whether a view is a [bytes] value, which holds whole bytes, or a
    [bits] value. *)
type view_type = Bytes_view | Bits_view

(** A field of a build. *)
type build_field =
  | Integer_bits of { value : operand; width : int }
      (** the low [width] bits (1 to 64) of [value], of any integer type
          whose words hold as many, the most significant first *)
  | Copied of { owner : operand; offset : operand; length : operand }
      (** the bits of the view of these three leaves ([view_leaves]) *)
  | Zeros of operand  (** as many zeros as this [int] counts *)

(** Where the bits of a build go. *)
type build_place =
  | Made of { placement : placement; string : view_type }
      (** into a value of its own at [placement], [bytes] or [bits] as
          [string] says *)
  | Appended_to of operand
      (** behind the bytes that this writer (a [Writer] leaf) counts, whole
          bytes, or nowhere where its block has no room for them all *)

(** A build: its fields' bits in order, put at [place].  [length], an [int],
    is the bits its fields write, which the checks before the build have
    summed.  In the runtime a build of another length faults with Bounds, so
    a wrong one never makes a value and never moves a writer's count. *)
type build = private {
  place : build_place;
  length : operand;
  fields : build_field list;
}

(** A step of a build that a body writes in steps.  The build is open from its
    reserve to its seal, and that nothing else runs while it is open is
    [Ssa_check.Open_build]'s, not the core program's.  Only the body of a
    primitive makes these. *)
type build_step = private
  | Reserve of { placement : placement; length : operand }
      (** opens a build of [length] bits, whole bytes and no more than a byte
          string holds, at [placement]; it defines no leaf, and in the
          runtime faults with RegionLimit or HeapLimit where its placement
          has no room for the whole value *)
  | Copy of { owner : operand; offset : operand; length : operand }
      (** writes the bits of the view of these leaves ([view_leaves]) to
          the open build, after those already written; it defines no leaf *)
  | Put of { value : operand; width : int }
      (** writes the low [width] bits (1 to 64) of [value], an integer or a
          character, to the open build, after those already written; it defines no leaf *)
  | Seal of { placement : placement }
      (** ends the open build, which its reserve opened at [placement], and
          defines its value's view leaves *)

(* [body] labels both a rule's block and a region block's. *)
[@@@warning "-duplicate-definitions"]

(** A message as a step names it: the number of its descriptor in the image,
    the leaves of a value of its type, and the most words of objects, their
    headers included, that a decode of one creates. *)
type message = { descriptor : int; leaves : Core_type.leaf list; words : int }

(** Where a message goes: to the process at an address, or to the process that
    the service of this number has when the step runs. *)
type destination = To_process of { slot : operand; generation : operand } | To_service of operand

(** What a receive with a deadline defines.  What it may give are the leaves of
    the message, and with an origin that the program reads, the origin's too. *)
type given =
  | Whole_option
      (** the option of what it may give, a datatype whose constructors are one
          of no argument and then one of those leaves, and whose number lies in
          a word before them *)
  | Beside_message
      (** a [u32] that is 1 where a message came and 0 where none did, and then
          those leaves, which hold no value of their types in the second case *)

(** A step on the mailboxes and the addresses of the app's processes.  Each acts
    on state of the engine, so none is dropped, made twice or moved over
    another. *)
type message_step = private
  | Send of { destination : destination; message : message; value : operand list }
      (** puts a copy of [value], the leaves of [message], into the mailbox of
          the destination, and defines its outcome, a [u32] that is one of
          [Isa.send_outcome]'s numbers; it never waits *)
  | Receive of { placement : placement; message : message; origin : Core_type.leaf option }
      (** takes the message at the head of the mailbox of the process, its
          objects made at [placement], and defines its leaves and then
          where it came from: a value of [origin], which is the datatype of
          origins, or without one the [origin_words] that nothing reads; it
          waits while the mailbox is empty, and faults
          with RegionLimit or HeapLimit where its placement has no room for
          [words] *)
  | Receive_by of {
      deadline : operand;
      closes : operand option;
      message : message;
      origin : Core_type.leaf option;
      given : given;
    }
      (** [Receive] into the heap that gives up where the mailbox is empty once
          the instant [deadline], a [u64], has come; it defines what [given]
          says of the message and of an [origin], and then the [origin_words]
          where there is none.  Where it gives up, it also closes the reply
          target whose token [closes] is, a [u32], if there is one *)
  | Instant_after of operand
      (** reads the clock and defines the instant, a [u64], this many
          microseconds, a [u64], later *)
  | Sleep of operand
      (** lets the process wait until the clock is later than the instant, a
          [u64], whatever arrives meanwhile *)
  | Timer of { duration : operand; repeats : bool; message : message; value : operand list }
      (** registers a timer that delivers a copy of [value], the leaves of
          [message], to the process itself [duration] microseconds, a [u64],
          later, and again after each further [duration] where it [repeats];
          defines the registration's token, a [u32]; it faults with Quota where
          the process has no free registration or the message is above the app's
          limit *)
  | Device_call of {
      device : operand;
      need : int;
      operation : int;
      arguments : operand list;
      takes : Core_type.leaf list;
      answers : Core_type.leaf list;
    }
      (** calls the operation numbered [operation] of the kind of the app's need
          numbered [need] on the device that this [u32], its place among those
          of the process, names, with [arguments] of the types [takes] for the driver, and defines
          what it answers, the leaves [answers], of whole words; one past the
          last that the operation has is a word that nothing reads *)
  | Watch of { device : operand; message : message; value : operand list }
      (** sets the watch of the device that this [u32], its place among those of
          the process, names: it delivers a copy of [value], the leaves of
          [message], to the process itself now and after each signal of the
          device, and ends the watch that the device had; defines the token of
          the registration, a [u32]; it faults with Quota as [Timer] does, but
          for want of a free one only where the device had none *)
  | Cancel of operand
      (** ends the registration whose token this [u32] is, if it is one, and
          defines nothing *)
  | Expect
      (** opens a reply target of the process and defines its address,
          [reply_address_leaves], and its token, a [u32]; it faults with Quota
          where the process has no free registration *)
  | Reply of { target : operand; serial : operand; message : message; value : operand list }
      (** gives a copy of [value], the leaves of [message], to the reply target
          of the address [target] and [serial], and defines its outcome as a
          send does, which is never that of a full mailbox *)
  | Own_address  (** defines the address of the process, [address_leaves] *)
  | Service_address of operand
      (** defines the option of the address of the process that the service of
          this number has now, a datatype whose constructors are one of no
          argument and then one of [address_leaves] *)

(** What the offset and the displacement of a window load count. *)
type counted = In_bits | In_bytes

type computation =
  | Operation of {
      operation : Infix.operation;
      at : Core_type.leaf;
      left : operand;
      right : operand;
    }
      (** an operation of SMLMicro at the leaf type [at], whose operands
          are both of that type; it defines one leaf, of type [at] for
          arithmetic and [bool] for a comparison.  Equality is at a
          scalar or at a datatype instance whose constructors carry no
          payload (a nullary enumeration). *)
  | Integer_operation of {
      operation : integer_operation;
      at : Types.integer;
      left : operand;
      right : operand;
    }
      (** an integer operation of the Basis at [at]: [left] is of type
          [at], and so is [right] but for a shift, whose count is a
          [word]; it defines one leaf of type [at] *)
  | Convert of {
      from : Core_type.leaf;
      into : Core_type.leaf;
      misfit : misfit;
      operand : operand;
    }
      (** the same number at the type [into], from an operand of type
          [from], [misfit] saying what a value [into] does not hold
          gives: between two different integer types, faulting or keeping
          the low bits ([Keep_low_bits] is defined for any such pair,
          though lowering makes it only from [i64] or [u64], or between
          the signed and the unsigned type of one width), or, in the SSA
          form alone, [Always_fits]; between [char]
          and [u8], where every value fits and [misfit] is
          [Fault_overflow]; between a float and the unsigned integer of
          its width, [Same_bits]; between the two float formats, or from
          an integer type with a float conversion opcode in spec/isa
          ([i32], [i64], [u64]) to a float, [Nearest_float]; from a float
          to [i32] or [i64], [Rounded].  It defines one leaf of type
          [into]. *)
  | Fault of fault
      (** ends the process with the language fault; it never gives the
          leaves it defines, which may be of any type *)
  | Call of call
      (** a plain direct call: the arguments are all the callee's
          parameter leaves, its own and then its captured ones, [region]
          the region it passes where the callee takes one, and it defines
          the callee's result leaves.  The callee is direct code, never
          closure code: see [func].  [contract] is there when the source
          named the callee through an opaque signature that specifies it:
          the specification's marks, one for each argument and each
          result, which the locality rules read the call through and hold
          the callee to, in place of its summary.  Only a name a signature
          exports (Value_var.as_specified) makes one. *)
  | Call_with_environment of call_with_environment
      (** a direct call of [callee], the code of the closure
          [environment]: the arguments are the callee's own parameter
          leaves, its captured parameters are the closure's captures, and
          it defines the callee's result leaves.  [environment] is a
          closure of [callee] on every path: a variable a [Fn] of
          [callee] defines, or a captured parameter whose capture is
          [known] to be one (capture); [region] as for [Call] *)
  | Fn of fn
      (** a function value of [code]: [captures] are the leaves of
          [code]'s captured parameters, one for each in order, and the
          parameters before them are the value's own.  It defines one
          leaf, of type [Function] of those own parameters' types and
          [code]'s results, passing a region where [code] takes one, and
          allocates the closure at [placement] *)
  | Call_value of call_value
      (** a call through the function value [callee], which the source
          wrote as [applied]: the arguments are the leaves of its type's
          parameters, [region] the region it passes where the type passes
          one, and it defines the leaves of its results *)
  | Scoped_call of scoped_call
      (** asks the driver once; where it lends, runs the callback on what is
          lent and closes the scope.  It defines the status, a [u32] that is 0
          where the callback ran and else the number of the case that the
          driver declined with, the [u32] that the case carries, and the
          leaves of the callback's results, which hold no value of their types
          where it declined.  The callback's type has the three properties of
          a scoped interface: every parameter that borrows is marked
          [local], no result is, and it takes no region *)
  | Construct of construct
      (** the constructor applied to its payload leaves, placed at
          [placement]; it defines one leaf of the datatype instance *)
  | New_ref of new_ref
      (** a new ref holding the leaves [contents], placed at [placement];
          it defines one leaf, of type [Ref] of their types *)
  | Read_ref of { ref : operand; leaf : int }
      (** the leaf at [leaf] (from 0) of what the ref holds; it defines
          that one leaf *)
  | Write_ref of { ref : operand; leaf : int; value : operand }
      (** stores [value] as the leaf at [leaf] of what the ref holds; it
          defines no leaf.  Assigning a ref of several leaves is one write
          of each, in leaf order. *)
  | New_array of new_array
      (** a new array of [length] elements, each the leaves [initial],
          at [placement]; placed, it defines one leaf, of type [Array] of
          their types, and checked, one leaf of a datatype of option's
          shape whose [SOME] carries that array.  It faults with [Bounds]
          where [length] is negative, and in the runtime with
          ObjectTooLarge where [length] is above its shape's limit, with
          HeapLimit where the heap has no room for an array in it and
          with RegionLimit where a region's ceiling leaves none for an
          array placed there *)
  | New_zeroed_array of new_zeroed_array
      (** a new array of [length] elements of the leaves [element], every
          word of each zero or null, at [placement]; it defines one leaf, of type [Array]
          of [element], and faults as [New_array] does.  Only a builder's
          body makes one, and it writes every element before the array
          leaves it *)
  | Freeze of operand
      (** the array [operand], from then on a vector of the same element:
          the same object, nothing copied; it defines one leaf, of type
          [Vector] of the array's element *)
  | Read_element of { indexed : operand; index : operand; addend : int }
      (** the element at [index] plus [addend] (from 0) of the array or
          vector [indexed], the sum on 32-bit words and read unsigned: it
          defines every leaf of the element, and faults with [Bounds] where
          the sum is not below the length.  Every pass but
          Known_ranges gives an [addend] of 0, and that one a constant that
          a signed byte holds, for an element of two bytes alone *)
  | Write_element of { array : operand; index : operand; addend : int; value : operand list }
      (** stores the leaves [value] as the element at [index] plus [addend]
          of [array]; it defines no leaf, and faults with [Bounds] where the sum is
          not below the length *)
  | Length of operand
      (** the count of elements of an array or a vector; it defines one
          [int] *)
  | Load_window of {
      owner : operand;
      offset : operand;
      counted : counted;
      width : int;
      displacement : int;
    }
      (** the window load, the one computation that reads the bits of a
          [bytes] or [bits] value: the [width] bits (1 to 64) from bit
          [offset] plus [displacement] (a constant from 0 to the largest
          the instruction set's window holds) of the extent that [owner],
          an [Owner] leaf, gives the executing process, the first bit most
          significant.  [offset] is an [int], read as an unsigned word, so
          a negative one gives a window outside every extent.  It defines
          one leaf, a [u32] for a width up to 32 and a [u64] above, whose
          bits above the window are zero, and faults with [Bounds] where
          the window is not wholly inside the extent, or [owner] gives
          none.  [In_bytes], both count bytes, the displacement is one that
          a signed byte holds, and the window is one byte *)
  | Reverse_bytes of { at : Types.integer; count : int; operand : operand }
      (** the low [count] bytes of [operand], of type [at], in reverse
          order, with zeros above them: [at] is [u32] with a [count] of 2
          to 4, or [u64] with 2 to 8.  It defines one leaf of type [at]
          and never faults *)
  | Check_field of { at : Types.integer; field : Types.integer_form; operand : operand }
      (** faults with [Overflow] where [operand], of type [at], is no value
          of the integer field [field] of a build, of 1 to 64 bits; it
          defines no leaf *)
  | Build of build
      (** the reserve, the write of each field and the seal of a build, one
          computation: nothing has a place between them.  It defines
          [build_leaves] of its place: the view of the value made, or the
          outcome of an append, which is a value where the block has no
          room.  In the runtime a value made faults with
          Bounds where a [bytes] value is no whole bytes, with
          ObjectTooLarge where its length is above the limit of a string,
          and with RegionLimit or HeapLimit where its placement has no room
          for the whole value.  Its fields' checks stand before it, and so
          does the byte reversal of a little-endian one *)
  | Build_step of build_step
      (** one step of a build whose number of parts depends on data *)
  | Message_step of message_step
  | Match of { subjects : operand list; rules : rule list }
      (** the first rule whose patterns match the subjects runs; it
          defines the leaves of that rule's block result.  There is at
          least one rule.  The rules cover every value, which the match
          check established on the source and Core_check does not check
          again. *)
  | Decide of { joins : join list; tree : tree }
      (** a match after match compilation: the tree runs, and the block of the
          join point it jumps to gives the leaves the decision defines. *)
  | Region_block of region_block
      (** opens [region], with a ceiling of [limit] bytes, runs [body], in which it is the innermost open region until a
          nested block opens another, then leaves it, releasing every
          object placed in it; it defines the leaves of [body]'s result *)

and region_block = private { region : Core_name.region; limit : limit; body : block }

(** A binding defines [defined] by [computation], which [span] locates in
    the source. *)
and binding = {
  defined : Core_name.var list;
  computation : computation;
  span : Span.t;
}

(** Bindings in order, then the leaves the block results in. *)
and block = { bindings : binding list; result : operand list }

(** One pattern for each subject leaf, the guard, and the block the rule
    runs: the rule matches only where the patterns match and the guard,
    if any, then gives [true].  The block sees the variables the patterns
    bind and the guard's [gives]. *)
and rule = { patterns : pattern list; guard : guard option; body : block }

(** A guard: [test] results in one [bool] leaf followed by one leaf for
    each of [gives], the leaves it computed for what runs where it gives
    [true].  [gives] are bound to those leaves there alone, in its rule's
    block or in the [pass] of a tree's [Guard], and are in scope nowhere
    where it gives [false], so a value read from a guard was computed on
    the path that reads it. *)
and guard = { test : block; gives : Core_name.var list }

and pattern =
  | Pat_wildcard
  | Pat_constant of constant
  | Pat_constructor of { constructor : constructor; payload : pattern list }
      (** one pattern for each payload leaf *)
  | Pat_bind of { var : Core_name.var; pattern : pattern }
      (** binds the leaf to [var], which must also match [pattern]: a
          plain variable pattern has [Pat_wildcard] *)
  | Pat_length of { bound : length_bound; subject : view_type }
      (** on the length leaf of a view, an integer counting bits: the
          length is [bound].  [subject] is the view's type, which decides
          the lengths it can have: whole bytes for a [bytes], any length
          for a [bits]; match compilation decides one length pattern by
          arithmetic over what the path's comparisons of the leaf
          established. *)
  | Pat_bits of bit_pattern
      (** on the length leaf of a view: the bits it holds match the
          pattern.  Match compilation makes its tests and loads those of
          the tree (Bit_column) or code of its rule (Bit_rule). *)

and length_bound = Exactly of int | At_least of int

(** A bit pattern over a view of type [subject], whose leaves are
    [owner], [offset] and [length]: variables that patterns before it, or
    around it, bind, or what stands for them.

    [layout] is the pattern as typing settled it: the format of each
    field with its size, the literal, pin or binder it holds, and the
    schedule of its checks.  Its names are the source's variables, by
    which Bit_test, the one reader of which lengths and tests a pattern
    has, tells whether two patterns make the same test.  The rest is what
    those names stand for in this program: [fields] for the term of each
    field, in field order, and [constants] for the value of each constant
    a size names.  [span] is the pattern's. *)
and bit_pattern = {
  subject : view_type;
  owner : operand;
  offset : operand;
  length : operand;
  layout : Bit_pattern.t;
  fields : bit_field list;
  constants : (Value_var.t * Exact.t) list;
  span : Span.t;
}

(** A field's term.  The variables are in scope in what follows the
    pattern in its rule: the guard and the block. *)
and bit_field =
  | No_leaf
      (** a skipped field, a literal, or a binder that neither the guard
          nor the block reads *)
  | Value of Core_name.var  (** binds an integer field's value *)
  | View of { offset : Core_name.var option; length : Core_name.var option }
      (** a binder of a view, whose owner is the subject's: binds the
          offset and the length of the view, each absent where the rule
          reads an operand it has already: the subject's own, or a static
          length *)
  | Pinned of operand  (** the value a pin's field must equal *)

(** A join point: the block a jump runs with [join_parameters] bound to
    the jump's arguments.  Its parameters are in scope in [join_body]
    alone, which sees the enclosing block too but nothing the tree
    defines. *)
and join = { join_parameters : Core_name.var list; join_body : block }

(** A decision tree: tests on one leaf at a time, ending in jumps. *)
and tree =
  | Jump of { join : int; arguments : operand list }
      (** to the join point at [join] (from 0) of the decision, passing
          exactly its parameter leaves *)
  | Switch of { subject : operand; cases : case list; default : tree option }
      (** the case naming the subject's value, or [default] when none
          does.  The cases are distinct; [default] is absent only when
          they name every value of a [bool] or a datatype instance. *)
  | Guard of { guard : guard; pass : tree; fail : tree }
      (** runs [guard]'s test, then [pass] where it gives [true], with its
          [gives] in scope, and [fail] where it gives [false], without
          them.  The test sees what a switch's subtree at its place sees,
          and the variables it defines are in scope in it alone.  A
          [Guard] holds a copy of its rule's guard of its own, every
          variable it defines and gives new, so a guard reached on two
          paths of the tree defines nothing twice. *)
  | Test of { test : block; pass : tree; fail : tree }
      (** a two-way test of the tree itself, on leaves of the subjects:
          runs [test], which results in one [bool], then [pass] where it
          gives [true] and [fail] where it gives [false].  [test] sees
          what a [Guard]'s test at its place sees, and the variables it
          defines are in scope in it alone. *)
  | Step of { step : block; gives : Core_name.var list; next : tree }
      (** runs [step], a computation that cannot reject a rule, whose
          result is one leaf for each of [gives], then [next], in which
          [gives] are bound to those leaves.  [step] sees what [next]'s
          place sees, and the variables it defines are in scope in it
          alone. *)

and case =
  | Value_case of { value : constant; tree : tree }
      (** a scalar subject equal to [value] *)
  | Constructor_case of {
      constructor : constructor;
      fields : Core_name.var option list;
      tree : tree;
    }
      (** a datatype subject built by [constructor]: one entry for each
          payload leaf, the variable [tree] reads it as, or [None] where
          [tree] does not use it.  The variables are in scope in [tree]
          alone. *)

[@@@warning "+duplicate-definitions"]

(** A variable of an enclosing function that a nested function, or the
    code of a [Fn], takes as parameters: its name as the program writes
    it, kept for the diagnostic on the limits of a call (Call_limits), and
    its leaves, at least one: a variable of no leaf is passed as nothing
    and has no capture, so a function has no capture exactly when its
    closures capture no operand.
    [known] names the code of the closure it stands for when
    it stands for a known binding of a [Fn]: then it is one leaf, and every
    value it receives, from the arguments of each direct call without an
    environment and from the captures of each [Fn] of the function, is a
    closure of that code, so that a direct call may take its environment
    from it. *)
type capture = {
  variable : string;
  leaves : int;
  known : Core_name.func option;
}

(** An effect annotation a function carries: [annotation], written at
    [span] before the [fun] that declares the function. *)
type effect_annotation = { annotation : Annotation.t; span : Span.t }

(** A function: its parameter leaves, the types of its result leaves and
    its body.  Every function is closed: it uses only its parameters and
    what its body defines.  Its last parameters stand for the variables of
    enclosing functions it uses, [captured] in order, each as many
    parameters as its [leaves]; the others are its own.  It is entered in
    one way, its role (Core_check.role): closure code, which some [Fn]
    names, some capture is known to hold a closure of or some call with an
    environment calls, is entered only by a call through a closure of it
    or a direct call with a closure of it as its environment, which pass
    its own parameters while the closure gives the captured ones; any
    other function is direct code, entered by a plain [Call] passing all
    of them.  A function used both ways is two functions.  [marks] mark
    its own parameters and its results, one each: closure code has the
    marks of the type of its closures, and a function declared with [n]
    arguments the marks of its declaration, each argument's from its
    arrow and the results' from the last arrow's result.  [region] is its
    region parameter, at most one, which no leaf stands for: its body
    begins with it as the innermost open region, and every call of it
    passes one.  [annotations] are the effect annotations of the [fun]
    whose function it is an instance of, which its effect summary must
    keep; code lowering makes on its own (closure code, a loop) carries
    none, and a copy of a function carries those of what it copies.
    Private: a function takes a region parameter only as lowering gives
    it one (Core_ir.func), so no pass names another region its parameter;
    a pass replaces a function's body and captures with its region
    parameter kept (Core_ir.updated), and a function a pass makes is a
    clone of one that takes none (Core_ir.clone) or an arm of one
    (Core_ir.arm_as_function), so no pass drops a region parameter; a function lowering builds without the region
    parameter its body uses is refused by Core_check, at its body's region
    operands or at the calls that pass one. *)
type func = private {
  name : Core_name.func;
  region : Core_name.region option;
  parameters : Core_name.var list;
  captured : capture list;
  results : Core_type.leaf list;
  marks : Core_type.marks;
  annotations : effect_annotation list;
  body : block;
}

type constructor_declaration = {
  constructor_name : string;  (** for listings *)
  payload_types : Core_type.leaf list;
}

(** Whether a source declaration is exempt from boxing on a cycle: its
    payloads reach a datatype only through its own type parameters, which
    the leaves no longer show. *)
type exemption =
  | Exempt  (** also where the contents of a [ref] count as payload *)
  | Exempt_outside_refs
      (** only where a [ref] leads nowhere: inside one, a payload names a
          datatype, as ['a cell] does in [Cell of 'a * 'a cell ref] *)
  | Not_exempt

(** A datatype instance with its constructors in declaration order.  All
    instances of a declaration share its [exemption]. *)
type datatype_declaration = {
  declared : Core_type.datatype;
  exemption : exemption;
  constructors : constructor_declaration list;
}

(** [entries] are the functions the program is entered at other than by
    a call: the app's entry.  [objects] are the constant objects in the
    order of their [object_id], from 0; an object's elements reference
    only objects before it. *)
type program = {
  datatypes : datatype_declaration list;
  functions : func list;
  entries : Core_name.func list;
  objects : constant_object list;
}

(** [window_integer width] is the type of the leaf a [Load_window] of
    [width] bits defines: [u32] where the window fits in one slot, [u64]
    above. *)
val window_integer : int -> Types.integer

(** {1 Region operands}

    Only lowering makes a region (Core_name.region), a placement, a region
    a call passes or an operation that holds one: each maker takes the
    authority (Core_name.authority) lowering alone holds.  A later pass
    reads such an operation and replaces its other operands, and the
    region operand stays with its operation: the calls a pass makes pass no
    region, or pass the one of the call they replace.  A pass
    renames regions only as the program pairs them: a copy of a region
    block takes a new region, binder for binder, and a function built in
    place has its region parameter stand for the region its call passes,
    as each of its parameters stands for its argument.  Each of the two is
    one operation here that walks the code itself, so no renaming over
    regions is a value a pass holds. *)

val heap : Core_name.authority -> placement

val in_region : Core_name.authority -> Core_name.region -> placement

(** [placed placement]: an array placed as any allocation is, at
    [placement].  It needs no authority: only a maker puts it on an
    operation. *)
val placed : placement -> array_placement

val checked : Core_name.authority -> Core_name.region -> array_placement

(** {2 Makers}

    Each makes the operation of its name from its fields, the region
    operand among them. *)

val call :
  Core_name.authority ->
  callee:Core_name.func ->
  region:Core_name.region option ->
  arguments:operand list ->
  contract:Core_type.marks option ->
  computation

val call_with_environment :
  Core_name.authority ->
  callee:Core_name.func ->
  region:Core_name.region option ->
  environment:operand ->
  arguments:operand list ->
  computation

val fn :
  Core_name.authority ->
  code:Core_name.func ->
  placement:placement ->
  captures:operand list ->
  computation

val call_value :
  Core_name.authority ->
  callee:operand ->
  applied:applied ->
  region:Core_name.region option ->
  arguments:operand list ->
  computation

(** The leaves of the arguments that an operation of a device takes. *)
val device_arguments : Device_kind.operation -> Core_type.leaf list

val scoped_call :
  Core_name.authority ->
  operation:Device_kind.call ->
  need:int ->
  device:operand ->
  arguments:operand list ->
  callback:operand ->
  computation

val construct :
  Core_name.authority ->
  constructor:constructor ->
  placement:placement ->
  payload:operand list ->
  computation

val new_ref : Core_name.authority -> placement:placement -> contents:operand list -> computation

val new_array :
  Core_name.authority ->
  placement:array_placement ->
  length:operand ->
  initial:operand list ->
  computation

val new_zeroed_array :
  Core_name.authority ->
  placement:placement ->
  length:operand ->
  element:Core_type.leaf list ->
  computation

val build :
  Core_name.authority ->
  place:build_place ->
  length:operand ->
  fields:build_field list ->
  computation

(** The steps of a build that a body writes in steps ([build_step]). *)
val reserve : Core_name.authority -> placement:placement -> length:operand -> computation

val copy_view :
  Core_name.authority -> owner:operand -> offset:operand -> length:operand -> computation

val put : Core_name.authority -> value:operand -> width:int -> computation

val seal : Core_name.authority -> placement:placement -> computation

(** The steps on mailboxes and addresses ([message_step]). *)
val send :
  Core_name.authority -> destination:destination -> message:message -> value:operand list -> computation

val receive :
  Core_name.authority ->
  placement:placement -> message:message -> origin:Core_type.leaf option -> computation
val receive_by :
  Core_name.authority ->
  deadline:operand ->
  closes:operand option ->
  message:message -> origin:Core_type.leaf option -> given:given -> computation

val instant_after : Core_name.authority -> duration:operand -> computation
val sleep : Core_name.authority -> instant:operand -> computation

val timer :
  Core_name.authority ->
  duration:operand -> repeats:bool -> message:message -> value:operand list -> computation

val watch :
  Core_name.authority -> device:operand -> message:message -> value:operand list -> computation

val cancel : Core_name.authority -> token:operand -> computation
val expect : Core_name.authority -> computation

val reply :
  Core_name.authority ->
  target:operand -> serial:operand -> message:message -> value:operand list -> computation

val own_address : Core_name.authority -> computation

(** A [Device_call]. *)
val device_call :
  Core_name.authority ->
  device:operand ->
  need:int ->
  operation:int ->
  arguments:operand list ->
  takes:Core_type.leaf list ->
  answers:Core_type.leaf list ->
  computation
val service_address : Core_name.authority -> service:operand -> computation

(** The leaves of a process's address: its slot and the slot's generation. *)
val address_leaves : Core_type.leaf list

(** The leaves of a reply target's address: the word that names its process slot
    and registration slot, and its serial. *)
val reply_address_leaves : Core_type.leaf list

(** What a receive defines after its message where the program does not read
    where the message came from. *)
val origin_words : Core_type.leaf list

(** The payload of each constructor of the datatype of origins, in the order of
    the constructors: the words that a receive writes after the kind's number. *)
val origin_payloads : Core_type.leaf list list

(** The operands of a step on mailboxes and addresses, in order. *)
val message_step_operands : message_step -> operand list

(** The leaves of a view, a [bytes] or [bits] value: the reference to the
    object its bits lie in, its bit offset in that object and its bit
    length. *)
val view_leaves : Core_type.leaf list

(** The one leaf an append defines: the number of its outcome
    ([Isa.append_outcome]). *)
val append_leaves : Core_type.leaf list

(** What a build that goes to this place defines. *)
val build_leaves : build_place -> Core_type.leaf list

(** The operands of a build in order: the writer it appends to, if it does,
    its length and then those of each field. *)
val build_operands : build -> operand list

(** The operands of a step of a build, in order. *)
val build_step_operands : build_step -> operand list

(** The value of an operand that is an integer constant, where the host's
    [int] holds it. *)
val constant_integer : operand -> int option

(** The bytes of the object that a build makes a value in, its header
    included, where its length is a constant that a string can have. *)
val build_object_bytes : build -> int option

(** The most bits a byte string or a bit string holds. *)
val string_bits_max : int

val region_block :
  Core_name.authority -> region:Core_name.region -> limit:limit -> body:block -> computation

(** [func authority ~name ~region ...]: the function of these fields,
    taking [region] as its region parameter. *)
val func :
  Core_name.authority ->
  name:Core_name.func ->
  region:Core_name.region option ->
  parameters:Core_name.var list ->
  captured:capture list ->
  results:Core_type.leaf list ->
  marks:Core_type.marks ->
  annotations:effect_annotation list ->
  body:block ->
  func

(** {2 What a pass makes and rewrites} *)

(** [clone names code ~name]: a function named [name] that computes what
    [code] does: new parameters, one for each of [code]'s, drawn from
    [names], and a copy of [code]'s body (copy_block) reading them; its
    captures, results, marks and annotations those of [code].  A pass
    makes a function only so or by arm_as_function, so its result operands
    are the copies of [code]'s, which Core_ir.updated keeps.  Invalid_argument
    where [code] takes a region, or its body reads a variable that is not
    one of its parameters. *)
val clone : Core_name.supply -> func -> name:Core_name.func -> func

(** [arm_as_function names code block ~name ~span]: [block], in tail
    position in [code] and inside no region block of it, made the body of a
    function named [name], and a block to stand in its place, whose one
    binding, at [span], calls that function and gives what it returns.  The
    function's parameters are the variables [block] reads from outside
    itself: the parameters of [code] among them in their order, then the
    others in the order it reads them, then the captures of [code] it reads,
    each whole, which are its captures.  Its results are [code]'s.  A
    parameter of [code] keeps its mark, any other is [Plain], and the
    function has no annotation: what reads marks and annotations has given
    its verdict on the program as lowered.  Invalid_argument where [code]
    takes a region. *)
val arm_as_function :
  Core_name.supply -> func -> block -> name:Core_name.func -> span:Span.t -> func * block

(** [updated f ?captured ?bindings]: [f] with the captures and the
    bindings of its body given in place of its own, its name, region
    parameter, what its body results in and every other field kept.  A pass
    rewrites what a function computes, never what it returns. *)
val updated : ?captured:capture list -> ?bindings:binding list -> func -> func

(** [call_passing_none ~callee ~arguments ~contract]: a plain direct call
    that passes no region, of a callee that takes none. *)
val call_passing_none :
  callee:Core_name.func -> arguments:operand list -> contract:Core_type.marks option -> computation

(** [direct_call c ~callee ~arguments ~contract]: the call [c] through a
    function value made a plain direct call of [callee], passing the region
    [c] passes. *)
val direct_call :
  call_value ->
  callee:Core_name.func ->
  arguments:operand list ->
  contract:Core_type.marks option ->
  computation

(** [direct_call_with_environment c ~callee ~environment ~arguments]: the
    call [c] through a function value made a direct call of [callee] with
    the closure [environment], passing the region [c] passes. *)
val direct_call_with_environment :
  call_value ->
  callee:Core_name.func ->
  environment:operand ->
  arguments:operand list ->
  computation

(** [map_limit f limit]: [limit] with the operand it reads replaced by [f]
    of it. *)
val map_limit : (operand -> operand) -> limit -> limit

(** [bound_by_bits p]: the variables [p] binds, in field order, a view's
    offset before its length. *)
val bound_by_bits : bit_pattern -> Core_name.var list

(** [bit_operands p]: the operands [p] reads: its subject's leaves, then
    its pins in field order. *)
val bit_operands : bit_pattern -> operand list

(** [map_bits ~operand ~binder p]: [p] with [operand] of each operand it
    reads and [binder] of each variable it binds, the subject's leaves
    first, then the fields in order. *)
val map_bits :
  operand:(operand -> operand) ->
  binder:(Core_name.var -> Core_name.var) ->
  bit_pattern ->
  bit_pattern

(** [map_operands f c]: [c] with each operand it reads itself replaced by
    [f] of it, those of a match's bit patterns and the switch subjects and
    jump arguments of a decision's tree included; its region operand, and the operands of its nested blocks,
    unchanged. *)
val map_operands : (operand -> operand) -> computation -> computation

(** [map_sub_blocks f c]: [c] with the bindings of each block it holds one
    level down (Core_tree.sub_blocks) replaced by [f] of them; what each
    such block results in, and everything else of [c], operands and region
    operand included, unchanged.  So a pass never splits a region block
    or returns a value of its region through the block's result: writing
    a result is making a block.  [f] is applied in the order
    Core_tree.sub_blocks lists the blocks but for a rule, whose body it is
    applied to before its guard: an [f] that draws fresh names names them
    in this order. *)
val map_sub_blocks : (binding list -> binding list) -> computation -> computation

(** [map_bodies f c] is [map_sub_blocks f c] with the guards of a match left
    as they are: what a pass rewrites that must leave alone what match
    compilation copies. *)
val map_bodies : (binding list -> binding list) -> computation -> computation

(** {2 What lowering alone rewrites} *)

(** [rewrite_sub_blocks authority f c]: [c] with each block it holds one
    level down replaced by [f] of it, what it results in included, in the
    order of map_sub_blocks; the region operand of [c] unchanged.  Only
    lowering, which holds the authority, writes what a block results in. *)
val rewrite_sub_blocks :
  Core_name.authority -> (block -> block) -> computation -> computation

(** [with_body authority f body]: [f] with [body] in place of its own,
    what it results in included. *)
val with_body : Core_name.authority -> func -> block -> func

(** {2 The two renamings} *)

(** [copy_block names b ~free ~step]: a copy of [b], every variable it
    defines (by a binding, a pattern, a join's parameters or a case's
    fields) a new one, and each read of such a variable a read of its
    copy; a read of a variable [b] does not define is replaced by [free]
    of it, which is asked of no other.  Every region block in it opens a
    new region made from [names], and every operation of that block's
    body, at any depth, that places an object in the old region or passes
    it names the new one instead.  [step] runs once for each binding,
    pattern node and operand copied.  The copy has the structure of [b]
    and what [b] results in: a caller says what stands for the block's
    free variables, nothing else. *)
val copy_block :
  Core_name.supply ->
  block ->
  free:(Core_name.var -> operand) ->
  step:(unit -> unit) ->
  block

(** [body_in_place callee c]: the body of [callee], to be built in place
    of [c], a direct call of it: where [callee] takes a region, every
    operation of the body, at any depth, that places an object in that
    region parameter or passes it names the region [c] passes instead.
    Invalid_argument where [c] is not a direct call of [callee], or passes
    a region where [callee] takes none or none where it takes one. *)
val body_in_place : func -> computation -> block
