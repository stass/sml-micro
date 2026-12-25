(** The heap of a class whose project file states none: an equal share of the
    app's default memory for each of its slots, as [spec/budget]'s [shared_heap]
    has it. *)

(** The slots that share: every slot of every class that states no heap. *)
val slots : Manifest.process_class list -> int

(** [bytes classes] is the share of each, or the least heap where that is more or no slot
    shares.
    Each class comes with the bytes that one slot of it takes beside its heap: its
    stack, its scratch and its ring. *)
val bytes : (Manifest.process_class * int) list -> int
