(** Value: the values of the reference evaluator (Eval), and the origin of
    each.  Eval builds them, Value_text shows them.

    A value carries no type: the typed tree has every type the evaluator
    needs at the node that needs it.  An integer is exact and lies within
    the range of its integer type (Integer_arithmetic), whatever that type
    is.  A float is its pattern, which names its own format, since a
    pattern is read only with its width.  A tuple, a record and [()] are
    one kind of value, as in SML: its fields in Types' label order, the
    tuple's components in order, none for [()].  A value holds no label:
    typing decided each field's position.  [true], [false], [nil]
    and [::] are constructors like any declared one; [x :: xs] holds the
    pair [(x, xs)].  A function holds what applying it needs.

    A constructed value, a vector and a function value are objects: each
    holds a [stamp] no other object of the same run of the evaluator
    (Eval.program) holds, so two such values are one object exactly when
    their stamps are equal.  Lowering keys its constant objects by stamp,
    so an object's identity is a number, never its structure.

    Origins.  A region block, each time the running program enters it, is a
    [region] of its own, open until the block is left, and so is the scope in
    which a device's operation lends memory to its callback.  A value reaches a
    region when it is the region's name, an object placed in it ([at]), a
    [bytes], [bits] or [string] value built in it or cut from one that
    reaches it, or holds such a value: an object through its fields, a
    closure through the values its code names from its scope.  What a ref,
    an array slot and a vector element hold is [global]: it reaches no
    region, so the contents of mutable storage add nothing to what a
    location reaches, and no read of them can bring back a value of a region
    that has ended.  Regions open and end as a stack, and a value built while
    some are open reaches only open ones, so once any region it reaches has
    ended its youngest has too: an object holds only its youngest origin,
    and a value's is the youngest of its parts'.  A value built while no
    region is open reaches none. *)

type t =
  | Integer of Exact.t
  | Float of Float_pattern.t
      (** a float as its bit pattern *)
  | Char of Source_text.character
  | String of { bits : Bit_string.t; home : origin }
      (** a text: whole bytes, valid UTF-8, with [home] as for a
          [Bit_string]; a literal is [Global] *)
  | Record of t iarray
      (** the fields in Types' label order, each at its position
          (Typed_tree.position) *)
  | Constructed of {
      con : Constructor.t;
      arg : t option;
      stamp : int;
      origin : origin;
    }
      (** a datatype's value; [ref v] is a [Ref], never a [Constructed] *)
  | Ref of cell
  | Array of slots
  | Vector of { elements : global iarray; stamp : int; home : origin }
      (** an immutable vector, its elements in index order, placed in the
          region [home] or, [Global], in the heap; the evaluator builds it
          whole, never through an array *)
  | Function of { func : func; stamp : int; origin : origin }
  | Process of process_name
  | Region of region  (** a region's name, passed to a function *)
  | Writer of { writer : Writer.t; home : origin }
      (** a block that was lent, which builds append to: [home] is the
          scope that lends it, which it may not outlive *)
  | Bit_string of { bits : Bit_string.t; home : origin }
      (** a [bytes] or [bits] value, immutable: [home] is the region a
          build placed it in, that of the value it was cut from, the scope
          that lends it, or [Global] *)

(** A ref cell: a location whose contents [:=] replaces.  A
    location is its record: two refs are the same location exactly when
    they hold the same record, so sharing in a value is the sharing of
    its cells.  [placed] is the region the cell was placed in, or
    [Global]. *)
and cell = { mutable contents : global; placed : origin }

(** One entry of a scope, from the entry until the scope is left. *)
and region = {
  scope : scope;
  entered : int;
      (** drawn from the run's stamps when the scope is entered, so a
          region entered later has a larger number *)
  mutable ended : bool;  (** set once, when the scope is left *)
}

(** What opens a region: a region block, by the name it binds, or a device's
    operation, by its name in a diagnostic, for the memory that it lends to its
    callback. *)
and scope = Block of Value_var.t | Lent_by of { operation : string }

(** The youngest region a value reaches, or [Global] when it reaches
    none: the heap and the image only. *)
and origin = Global | Local of region

(** An array: locations, one per index, whose contents
    [Array.update] replaces.  As a ref's cell, an array is its record, so
    two arrays are the same exactly when they hold the same record, the
    empty ones included.  [home] is the region the array was placed in,
    or [Global] for one in the heap. *)
and slots = { slots : global array; home : origin }

(** A value that reaches no region: what a ref, an array slot and a
    vector element hold.  Only the function [global] makes one, so no
    write into mutable storage and no vector skips its check; [(v :> t)]
    reads it.  Any other mutable or long-lived part of a value holds a
    [global] too, or a value of an ended region could be read from it. *)
and global = private t

and func =
  | Closure of { rules : Typed_tree.rule list; env : env }
      (** [fn rules], with the scope it was evaluated in *)
  | Recursive of {
      group : Typed_tree.function_binding list;
      env : env;  (** the scope around the group *)
      name : Value_var.t;  (** which function of the group *)
      supplied : t list;
          (** the curried arguments applied so far, first first; fewer
              than the function's clauses take *)
    }
      (** a function of a [fun] group, or of [val rec] *)
  | Constructor_function of Constructor.t
      (** a constructor that takes an argument, as a value *)
  | Primitive_function of Primitive.t
      (** a primitive at the type of its use *)

(** What names a process to a program: a class, whose one process
    [Service.send] looks up at each send; the address of one process; or, in
    the process at that address alone, its mailbox; or the address of a
    process's reply target. *)
and process_name =
  | Class of { class_name : string }
  | Address of address
  | Mailbox of address
  | Device of int  (** its place among the devices of the process *)
  | Reply_target of reply_address

(** One process of an app: its slot among the app's process slots, from 0,
    and how many processes the slot held before it. *)
and address = { slot : int; generation : int }

(** One reply target of an app: the word that names the process slot and the
    registration slot it is in, and which of the targets of that process slot it
    is, from 1. *)
and reply_address = { target : int; serial : int }

(** The values bound in a scope, by binder. *)
and env = t Binder_map.t

(** The younger of two origins. *)
val youngest : origin -> origin -> origin

(** The youngest region [value] reaches.  A record is no object and holds
    no origin of its own: its fields'. *)
val origin : t -> origin

(** [value] as a ref, an array slot or a vector element may hold it, or
    the youngest region it reaches.  Other heap objects are not checked
    here. *)
val global : t -> (global, region) result
