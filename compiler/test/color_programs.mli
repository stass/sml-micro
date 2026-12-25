(** Programs over the colors of [Color], for the differential test, of the
    kind [String_programs] holds.  Each gives a value where every color it
    computes is the one that the arithmetic here gives, part by part, and a
    fault otherwise. *)
val written_programs : String_programs.program list

(** Those of them that dim, each of which a faulty [Color.dim] must change. *)
val dimming : String_programs.program list
