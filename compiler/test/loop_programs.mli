(** Programs whose loops a wrong order of blocks or a wrong test could end
    a pass early or late, or leave by the wrong exit or with a value of the
    pass before, and whether each gives a value or a fault. *)

val programs : Build_programs.program list
