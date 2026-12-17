(** Random well-typed first-order integer programs, with the type the
    generator intended for each top-level binder. *)

(** The types a generated program uses: integers of every width,
    booleans, tuples and the program's own datatypes. *)
type ty =
  | Integer of Types.integer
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
    shrinks to smaller programs that are well typed as well. *)
val program : t QCheck2.Gen.t
