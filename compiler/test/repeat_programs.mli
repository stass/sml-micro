(** Repeat_programs: programs that compute a value or read a place again
    where something between may have changed it, run by the differential test
    like the builds. *)

val programs : Build_programs.program list
