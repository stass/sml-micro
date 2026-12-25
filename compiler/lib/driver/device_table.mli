(** The [devices] table of an app's project file, which says which device of the
    board each device of the program is.  The text is untrusted.

    A key is a field of the record of devices that the entry of a process class
    takes.  Its value is the name that the board prints beside the device, or a
    table of that name under [Kind.name_key], the parameters of the device's kind
    under their own names, and under [Kind.end_key] what the device does when the
    app ends, one of the end policies that the kind has.  A parameter with a
    default may be left out, and so may the end policy.  A line that no entry
    takes, a device without a line, and two lines of one device are refused, each
    with what to write instead.  Whether the board has the name, and what of a
    line it admits, is not known here: the image asks, and the board's firmware
    answers when it loads the app. *)

type t

(** The key of the table in a project file. *)
val key : string

(** The table of the top level of a project file, for a judge of
    [Toml_table.read]: refused where the key holds no table. *)
val of_top : Toml_table.t -> t

(** [line table field] is the line of the device of [field], where the file
    states it. *)
val line : t -> string -> int option

(** [requests table ~kinds classes] is what the image asks for each device that
    [classes] take, by the name of its field, or why the table is refused, as
    [Toml_table.read] says it.  [classes] are the process classes in the file's order,
    each its name, its table and the devices that its entry takes, whose kinds
    [kinds] declare. *)
val requests :
  t ->
  kinds:Device_kind.structure list ->
  (string * Toml_table.t * Process_entry.device list) list ->
  ((string * Container.request) list, string) result
