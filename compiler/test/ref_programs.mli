(** Ref_programs: programs with refs that their functions keep to themselves
    and refs that something else sees, run by the differential test like the
    builds. *)

val programs : Build_programs.program list

(** Programs with datatypes that reach themselves through a ref. *)
val linked : Build_programs.program list

(** Programs with refs in the payloads of objects, some of which only the
    object holds. *)
val held : Build_programs.program list

(** The name and text of a program that ends with RegionLimit because a ref
    that nothing else sees takes part of its region's limit. *)
val fills_its_region : string * string
