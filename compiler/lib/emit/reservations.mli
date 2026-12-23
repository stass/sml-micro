(** Where a block's reservations go: one [RESERVE] for each straight-line
    group of the block's allocations of static size, a receive's room among
    them, before the group's
    first allocation, whose count is the words of every allocation of the
    group, each object's payload and header.

    The verifier's balance starts at zero at every instruction an edge
    reaches; any block may be a branch target, so a group starts afresh
    at each block, except that the first allocation after the branch on what a
    receive with a deadline found may join that receive's group.  A call, a heap
    allocation of computed size
    (which reserves for itself) and an instruction that does not fall
    through end a reservation; so a group runs from an allocation up to
    the block's end or the next instruction that ends a reservation, and
    every allocation in it takes from the one [RESERVE] before it.  A group
    whose words would exceed [limit] closes before the allocation that
    would push it over, which opens the next. *)

(** What one instruction of a block does to a reservation open before
    it. *)
type role =
  | Allocates of int
      (** creates an object of static size, taking that many words, its
          payload and header, from the reservation *)
  | Receives of int
      (** takes the room of a message, of at most that many words, from a
          reservation of its own, which later allocations join: a program that
          drops each message before the next needs the room of one, and a
          sum over successive receives would ask for all of them at once *)
  | Receives_by of int
      (** a receive with a deadline, whose room is [Receives]'s: an object the
          next block makes of the message can lie in it too ([counts]) *)
  | Ends  (** ends the reservation: a call, a heap allocation of computed
              size, or an instruction that does not fall through *)
  | Passes  (** neither takes from the reservation nor ends it *)

(** [counts ~limit ~before roles ~after] is, for each instruction of a block, in order,
    the count of the [RESERVE] placed before it: [Some] for the first
    allocation of each group, [None] for every other instruction.  An
    allocation of more than [limit] words alone is an internal error at
    [span]: no [RESERVE] can state it, and none arises, since an object of
    static size is bounded far below a [RESERVE]'s count by the largest
    payload a shape describes, and a message by the words a decode makes.

    [before] and [after] are the roles of the block whose code goes on to this
    one and to nothing else, and of the one that this block's code goes on to
    so, or none.  Where the first instruction of such a next block allocates,
    and the last group of the block before it is open at its end, was opened by
    a receive with a deadline and has room for those words too, that group
    counts them: the object made of a message lies in the room reserved before
    the wait.  No other allocation joins from another block, since the way of a
    receive that gave up would pay for it. *)
val counts :
  span:Span.t -> limit:int -> before:role list -> role list -> after:role list -> int option list
