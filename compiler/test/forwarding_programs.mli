(** Forwarding_programs: programs that read a ref after a join or in a later
    round of a loop, where one path to it may have written it through another
    name, run by the differential test like the builds. *)

val programs : Build_programs.program list
