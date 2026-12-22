(** Random well-typed programs over integers and, on request, floats
    and objects, with the type the generator intended for each top-level
    binder. *)

(** The types a generated program uses: integers of every width, the
    float formats when asked for, booleans, tuples, the program's own
    datatypes and, when asked for, lists, refs, arrays, vectors and
    functions. *)
type ty =
  | Integer of Types.integer
  | Float of Types.float_format
  | Bool
  | Tuple of ty list  (** two or three components *)
  | Data of datatype
  | Text  (** [string] *)
  | List of ty
  | Ref of ty
  | Array of ty
  | Vector of ty
  | Arrow of { domain : ty; range : ty }

and datatype = { datatype_name : string; constructors : constructor list }

and constructor = { constructor_name : string; argument : ty option }

(** The intended type of a top-level binder: a value's, or a function's,
    whose parameters are in order, a fuel parameter of type [int] first
    when the function recurses, after a parameter of type [region] when
    [region] holds. *)
type binder_ty =
  | Value_ty of ty
  | Function_ty of { region : bool; params : ty list; result : ty }
  | Loop_ty
      (** a loop's that is given functions: some function type, left unsaid *)

(** The figures of functions as code that the programs reach and pass, for a
    build to give code within. *)
val figures : Mono.figures

(** How the name begins of a loop that is given functions and passes each on
    to itself, in its place; no other top-level name begins so. *)
val passing_on_prefix : string

type binder = { binder_name : string; binder_ty : binder_ty }

(** A program and its top-level binders in source order. *)
type t = { program : Ast.program; binders : binder list }

(** Programs of a few datatypes, functions and values; the last
    declaration is the app's entry, [fun main () = e], whose binder type
    has no parameters.  Deterministic for a given random state; it
    shrinks to smaller programs that are well typed as well.  With
    [~floats:true] the programs compute with [real] and [f32] as well;
    with [~objects:true] they build objects and read them back, and are
    typed after the Basis, whose functions they name, and they open
    regions, place objects in them and pass them to functions taking one,
    so that typing and the locality check accept them; and many declare
    loops that are given functions, and give them and the Basis's functions
    that capture, write and fault.  The type of a
    top-level value and of [main]'s result reaches no object either way. *)
val generate : floats:bool -> objects:bool -> t QCheck2.Gen.t
