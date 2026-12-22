(** Programs whose answers turn on the compare-and-branch and add-constant
    instructions, each with the type of its answer: the differential suite
    runs each with each family of those instructions alone, with both, and
    with neither, against the evaluator. *)

type program = { name : string; answer : Program_gen.ty; text : string }

val programs : program list
