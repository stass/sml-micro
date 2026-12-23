(** Writer_programs: programs that append builds to a writer.  Each has a
    [main] that takes the writer it is lent and gives an [int].  The test
    of the evaluator states what some runs give; the differential test
    lends a block of every capacity named here to each program, on the
    evaluator and on the runtime, and compares the answer and the bytes. *)

(** What a run gives: [main]'s value, or the fault that ended it. *)
type answer = Value of int | Fault of Isa.fault

(** A run stated by hand: the capacity of the block, the answer and the
    bytes counted in the block when the program ends. *)
type run = { capacity : int; answer : answer; contents : string }

type program = {
  name : string;
  text : string;
  runs : run list;
  capacities : int list;  (** other blocks to compare the two sides on *)
}

val programs : program list
