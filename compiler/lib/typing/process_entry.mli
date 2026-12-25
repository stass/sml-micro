(** Process_entry: the function at which the processes of an app start, by the
    name that the app's manifest or the compiler's default gives it.  An entry
    of a process class takes the process's argument, a unit, and its mailbox,
    and returns unit; the messages of the mailbox give the class its message
    type.  Where the program leaves the type of the messages or of the result
    free, it is unit.  A program compiled without process classes starts at a
    function of a unit. *)

(** A device that the process is handed: the field that has it, and the name of
    its kind with its structure's. *)
type device = { field : string; kind : string }

(** The name of the kind that devices of the type [ty] are of; [None] for a type
    of none, and for one that leaves the kind open. *)
val kind_of : Types.t -> string option

(** What an entry's type makes of it. *)
type form =
  | Process of { devices : device list; message : Types.t }
      (** [unit * message Process.mailbox -> unit], [message] as the program
          writes it outside the entry's structure, its seals kept *)
  | Unit_function  (** [unit -> t] *)
  | Other_type

type t = {
  var : Value_var.t;
  ty : Types.t;
      (** as its name has it where the program ends, with unit for a free type
          of its messages or of its result *)
  form : form;
}

type refusal =
  | Unbound  (** the name is bound to no value *)
  | Not_function
      (** a constructor, or a value that no top-level [fun] declares *)
  | Polymorphic of { var : Value_var.t; ty : Types.t }
      (** its type [ty] has a free type in another place *)

(** [spelled name] is [name] as a program writes it. *)
val spelled : Ast.long_name -> string

(** [declared environment name] is what [name] names in [environment], where
    that is a value of one type, or of one whose free types are unit as an
    entry's. *)
val declared : Env.t -> Ast.long_name -> t option

(** [find environment program name] is the entry [name] in the environment
    that [program] leaves, a binder being of one elaboration. *)
val find : Env.t -> Typed_tree.program -> Ast.long_name -> (t, refusal) result

(** [process_type ~message] is the type of a class's entry whose mailbox
    has messages of the type [message]. *)
val process_type : message:Types.t -> Types.t
