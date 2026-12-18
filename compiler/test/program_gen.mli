(** Random well-typed first-order programs over integers and, on request,
    floats, with the type the generator intended for each top-level
    binder. *)

(** The types a generated program uses: integers of every width, the
    float formats when asked for, booleans, tuples and the program's own
    datatypes. *)
type ty =
  | Integer of Types.integer
  | Float of Types.float_format
  | Bool
  | Tuple of ty list  (** two or three components *)
  | Data of datatype

and datatype = { datatype_name : string; constructors : constructor list }

and constructor = { constructor_name : string; argument : ty option }

(** The intended type of a top-level binder: a value's, or a function's,
    whose parameters are in order, a fuel parameter of type [int] first
    when the function recurses. *)
type binder_ty =
  | Value_ty of ty
  | Function_ty of { params : ty list; result : ty }

type binder = { binder_name : string; binder_ty : binder_ty }

(** A program and its top-level binders in source order. *)
type t = { program : Ast.program; binders : binder list }

(** Programs of a few datatypes, functions and values; the last
    declaration is the app's entry, [fun main () = e], whose binder type
    has no parameters.  Deterministic for a given random state; it
    shrinks to smaller programs that are well typed as well.  With
    [~floats:true] the programs compute with [real] and [f32] as well. *)
val generate : floats:bool -> t QCheck2.Gen.t

(** [generate ~floats:false]: integer programs, which the tests of the
    stages before the VM use (tracker [stage_tests_draw_floats]). *)
val program : t QCheck2.Gen.t
