(** Locality_facts: the validated core program printed as the facts of
    the locality rules' fact schema, one row for each definition and each
    operand, for the locality rules' specification to check.

    The print is one pass over the program, function by function, each
    block read through Core_tree's list of nested blocks and each
    computation matched with every constructor named, so a new form of
    computation does not compile until it is printed.  Every leaf of a
    borrowing type (Core_type.borrows) is a value; a leaf of a data type
    is in no row.  Positions, environment slots and result positions are
    numbered from 1 over all the leaves, data leaves included, so the
    rows of a function may have gaps.

    Symbols are numbered in the order the print first names them, by kind:
    [f<k>] a function, [v<k>] a value, [r<k>] a region, which is also the
    block that opens it, [c<k>] a call, [s<k>] a store and [t<k>] a
    function type, one for each distinct set of type rows.  A native
    function is the operation's name and its type, as [sub_t2].  So the
    print of one program is the same text on every run, whatever numbers
    its names carry.

    What each form prints:
    - a call, a call with an environment and a call through a value: a
      [call] with its target ([direct], or [indirect] through the callee's
      value), its operands and the [call_result] of each defined value;
    - a [Fn]: a [closure] at the closure's function type with a [capture]
      for each slot; [region_alloc] when placed, [standalone] on the heap
      when it captures nothing, [heap_alloc] otherwise;
    - a constructor: by where Layout places its value, an object
      ([heap_alloc] or [region_alloc] with a [part] for each field), an
      image singleton ([standalone]), or words in slots (a [flow] from each
      field, [standalone] when every field is data);
    - [New_ref]: an allocation and a [store] of each contents leaf; a
      write of a ref: a [store];
    - the operations on refs, arrays and vectors that are no store (a read
      of a ref, a new array, a new array of zeros, a freeze, a read and a
      write of an element, a length): a direct call of a native function
      with its type.  The object operand is marked [local], a written
      element or initial value and every result unmarked, but for the
      result of a freeze, which is marked;
    - a match: a [flow] from its subject to each variable a pattern binds,
      and from each rule's result to the leaf the match defines there;
    - a region block: a [block] and a [block_result] for each result
      position, its body read inside it;
    - a constant of a borrowing type: a value of its own where it is used,
      [standalone], with its [closure] row where it is a closure object;
    - a fault and an operation on scalars: [standalone] for any borrowing
      leaf they define.

    Not printed: [ascribed] and [scoped], which the core program has no
    form for. *)

(** [print layout checked]: the facts of the validated program
    [checked], whose datatype instances [layout] lays out, one row per
    line in the order of the schema's text form: every function type,
    then every native function, then each function of the program in
    order with its rows.  Raises [Invalid_argument] on a decision, which
    the core program, before match compilation, holds none of. *)
val print : Layout.t -> Core_check.t -> string
