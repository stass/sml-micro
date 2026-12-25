(** The types of Eval's answers, declared once for eval.mli and eval.ml. *)

(** What build-time evaluation refuses. *)
type unsupported =
  | State_at_build_time of string
      (** an operation that creates, reads or updates state, which build-time
          evaluation may not run, as SMLMicro's diagnostic names it: "creating
          an array" *)
  | Regions
      (** a region block, which build-time evaluation does not run: a
          region exists only while the program runs *)
  | Device_outside_app
  | Scoped_device_operation of { spelled : string }
  | Clock_outside_app
      (** a reading of the clock in a program evaluated by itself, where no
          schedule gives the clock a value *)

(** A language fault of SMLMicro: spec/isa's list, the type a compiled
    program's fault has (Core_ir.fault), so the two compare without a
    mapping.  The evaluator raises [Overflow], [Divide_by_zero] and
    [Bounds]. *)
type fault = Isa.fault

(** Where a value was stored: mutable storage, or a vector. *)
type storage = Ref_contents | Array_slot | Vector_element

(** Why evaluation stopped. *)
type stop =
  | Fault of fault  (** a language fault *)
  | Unsupported of unsupported
  | Too_deep  (** more evaluations open at once than Eval.max_depth *)
  | Region_ended of Value_var.t
      (** a block's result that reaches the block's own region, which
          ends as the block is left.  The binder is the region's name in
          that block *)
  | Region_stored of { region : Value_var.t; into : storage }
      (** a value that reaches a region stored into a ref, an array slot
          or a vector element, which hold only values of the heap and the
          image; the region is still open.  [region] is the binder of the
          youngest region the value reaches *)
  | Step_bound of int
      (** more steps than the build-time step bound, the figure given *)

type stopped = {
  stop : stop;
  at : Span.t;  (** the expression that stopped *)
  declaration : Span.t;
      (** the top-level declaration being evaluated; for a stop in the
          entry (Eval.program), the entry binder's position *)
}

(** A binder of the program's top level and its value. *)
type binding = { var : Value_var.t; value : Value.t }

type outcome = {
  bindings : binding list;
      (** by binder number (Value_var.compare: the order elaboration met
          them, declaration by declaration), every binder that the
          top-level declarations
          before the stop bind, the hidden part of a [local] included:
          code that uses a hidden value needs it as code that uses a
          visible one does.  Which binder a name means at the top level
          is the environment's answer (Env), not this list's *)
  stopped : stopped option;  (** the first stop, if any *)
  steps : int;
      (** the steps the evaluation of the top-level declarations took, up
          to the stop *)
  stamps_drawn : int;
      (** the stamp after the last one the top level drew: that of the first
          object a process makes *)
  entry : (Value.t, stopped) result option;
      (** what the entry function applied to [()] at run time gave, when
          one was named and the declarations did not stop *)
}

(** Where a program sends a message: to one process, or to the process that a
    class has at the time of the send. *)
type destination = To_process of Value.address | To_service of { class_name : string }

(** Why a message was not sent, in the order the reasons are looked for:
    [sendError]'s constructors. *)
type refusal =
  | Closed  (** no process is there *)
  | Too_large  (** the message has more bytes than the app's limit *)
  | Full  (** the mailbox has no room for it now *)

type send_outcome = (unit, refusal) result

(** One process of an app, evaluated up to the next thing it does that another
    process can tell, or its end.  What a process does between two of these no
    other can see, since processes share nothing.  A process that sends or
    receives waits on a stack of its own, so it must either go on by [resume]
    or be given up by [abandon], one of them, once. *)
type process =
  | Sends of {
      destination : destination;
      message : Value.t;
      resume : send_outcome -> process;
      abandon : unit -> unit;
    }
  | Receives of {
      deadline : Logical_time.ticks option;
      closes : Mailbox.token option;
      resume : Mailbox.item option -> process;
      abandon : unit -> unit;
    }
      (** resumed with the item at the head of its mailbox, or with none where
          it gives up at its deadline, which closes the reply target of
          [closes] *)
  | Makes_instant of {
      microseconds : Exact.t;
      resume : Logical_time.ticks -> process;
      abandon : unit -> unit;
    }  (** resumed with the instant so many microseconds after the clock *)
  | Sleeps_past of {
      instant : Logical_time.ticks;
      resume : unit -> process;
      abandon : unit -> unit;
    }  (** resumed once the clock is later than the instant *)
  | Calls_device of {
      device : int;
      call : Device_kind.call;
      arguments : Exact.t list;
      resume : Exact.t list -> process;
      abandon : unit -> unit;
    }
      (** a call on the device in this place among those of the process, resumed
          with the parts of the driver's answer (Device_kind.answers) *)
  | Registers of {
      microseconds : Exact.t;
      repeats : bool;
      message : Value.t;
      resume : Mailbox.token -> process;
      abandon : unit -> unit;
    }  (** a timer into its own mailbox *)
  | Watches of {
      device : int;
      message : Value.t;
      resume : Mailbox.token -> process;
      abandon : unit -> unit;
    }  (** the watch of the device in this place among those of the process *)
  | Expects of {
      resume : Mailbox.token * Value.reply_address -> process;
      abandon : unit -> unit;
    }  (** a reply target in its own mailbox *)
  | Replies of {
      target : Value.reply_address;
      message : Value.t;
      resume : send_outcome -> process;
      abandon : unit -> unit;
    }  (** never refused as [Full] *)
  | Cancels of { token : Mailbox.token; resume : unit -> process; abandon : unit -> unit }
  | Looks_up of {
      class_name : string;
      resume : Value.address option -> process;
      abandon : unit -> unit;
    }
      (** resumed with the address of the process that a service has at that
          moment, if one is live *)
  | Returned
  | Stopped of stopped
