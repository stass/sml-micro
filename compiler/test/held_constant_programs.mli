(** Held_constant_programs: programs whose loops load constants each pass, of
    every kind that a slot can hold: their answers tell a constant held in a
    slot that something else wrote, or passed to another loop, and the order
    of a fault and a load. *)

val programs : Build_programs.program list
