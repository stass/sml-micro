(** Build_plan: what stands between the operands of a build and the build
    itself: the checks of its fields and of its length, and the reversal of
    its little-endian fields.

    The operands are evaluated already.  The checks are made in the order
    of the fields, each its size, start, end and value, so that of several
    that fail the first decides the fault: [Bounds] for a size, a start and
    an operand of another length, [Overflow] for an end beyond [int] and an
    integer outside its field.  The last sum of the ends is the build's
    length.  That a [bytes] value is whole bytes is the build's own first
    test, which faults with [Bounds] before it asks for room.

    Caller: Lower. *)

type term =
  | Integer of {
      value : Core_ir.operand;
      at : Types.integer;  (** the type of [value] *)
      field : Types.integer_form;
      endian : Ast.endian;
    }
  | Run of {
      run : Ast.run;
      size : Core_ir.operand option;  (** an [int], in the unit of [run] *)
      max : int option;
      view : (Core_ir.operand * Core_ir.operand * Core_ir.operand) option;
          (** the owner, offset and length of a [bytes] or [bits] operand;
              [None] for a [pad], which has a size *)
    }

(** A field, with where a fault of its operand and one of its place and
    size are reported. *)
type field = { term : term; term_span : Span.t; format_span : Span.t }

(** [plan names ~span fields]: the bindings of the checks and reversals of a
    build of [fields] at [span], and then the length and the fields of the build. *)
val plan :
  Core_name.supply ->
  span:Span.t ->
  field list ->
  Core_ir.binding list * Core_ir.operand * Core_ir.build_field list

(** [constant_size ~constant size]: the value of [size] where [constant]
    gives one for each name it reads and it has a value in [int]. *)
val constant_size :
  constant:(Value_var.t -> Exact.t option) -> Bit_pattern.size -> Exact.t option
