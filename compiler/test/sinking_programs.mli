(** Sinking_programs: programs that do work above the test that decides whether it is needed:
    their answers tell work done on the wrong path, on none, or with a value
    of another path, and the order of a fault and a test. *)

val programs : Build_programs.program list
