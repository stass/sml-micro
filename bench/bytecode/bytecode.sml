(* bytecode: the loop of a small interpreter, a stack machine whose
   instructions are integers in a vector.

   main () runs the benchmark [iterations] times and returns 1457, the check
   value, or the first result that differs from it.  One iteration runs one
   program of the machine, which adds up the lengths of the Collatz
   sequences that start at 1 to [starts]. *)

val iterations = 1

val starts = 60

(* An instruction is its operation times 256 and an operand from 0 to 255:
   a number, a variable or the position of an instruction. *)
datatype operation =
    Push        (* the operand *)
  | Load        (* the variable *)
  | Store       (* into the variable *)
  | Add | Multiply | Divide | Remainder
  | Less        (* 1 or 0 *)
  | Jump
  | JumpIfZero
  | Return      (* the top of the stack *)

fun number operation =
  case operation of
    Push => 0 | Load => 1 | Store => 2 | Add => 3 | Multiply => 4
  | Divide => 5 | Remainder => 6 | Less => 7 | Jump => 8 | JumpIfZero => 9
  | Return => 10

(* The variables: the start, its sequence's current number, the total, and
   the last start. *)
val program =
  let val start = 0 val n = 1 val total = 2 val last = 3 in
    Vector.fromList (List.map (fn (operation, x) => number operation * 256 + x)
      [(Push, starts), (Store, last),
       (Push, 1), (Store, start),
       (* 4: the next start, until the last *)
       (Load, last), (Load, start), (Less, 0), (JumpIfZero, 10),
       (Load, total), (Return, 0),
       (* 10 *)
       (Load, start), (Store, n),
       (* 12: the next number, until 1 *)
       (Push, 1), (Load, n), (Less, 0), (JumpIfZero, 35),
       (Load, total), (Push, 1), (Add, 0), (Store, total),
       (Load, n), (Push, 2), (Remainder, 0), (JumpIfZero, 30),
       (* 24: 3 n + 1 for an odd number *)
       (Load, n), (Push, 3), (Multiply, 0), (Push, 1), (Add, 0), (Jump, 33),
       (* 30: the half of an even number *)
       (Load, n), (Push, 2), (Divide, 0),
       (* 33 *)
       (Store, n), (Jump, 12),
       (* 35: the sequence is over *)
       (Load, start), (Push, 1), (Add, 0), (Store, start), (Jump, 4)])
  end

(* Runs a program: stack holds the values below top, whose last is on top. *)
fun run code =
  let
    val stack = Array.array (16, 0)
    val variables = Array.array (8, 0)
    fun step (pc, top) =
      let
        val instruction = Vector.sub (code, pc)
        val operand = instruction mod 256
        fun push x = (Array.update (stack, top, x); step (pc + 1, top + 1))
        (* What the last two values become. *)
        fun combine f =
          (Array.update (stack, top - 2,
             f (Array.sub (stack, top - 2), Array.sub (stack, top - 1)));
           step (pc + 1, top - 1))
      in
        case instruction div 256 of
          0 (* Push *) => push operand
        | 1 (* Load *) => push (Array.sub (variables, operand))
        | 2 (* Store *) =>
            (Array.update (variables, operand, Array.sub (stack, top - 1));
             step (pc + 1, top - 1))
        | 3 (* Add *) => combine (fn (x, y) => x + y)
        | 4 (* Multiply *) => combine (fn (x, y) => x * y)
        | 5 (* Divide *) => combine (fn (x, y) => x div y)
        | 6 (* Remainder *) => combine (fn (x, y) => x mod y)
        | 7 (* Less *) => combine (fn (x, y) => if x < y then 1 else 0)
        | 8 (* Jump *) => step (operand, top)
        | 9 (* JumpIfZero *) =>
            step (if Array.sub (stack, top - 1) = 0 then operand else pc + 1,
              top - 1)
        | _ (* Return *) => Array.sub (stack, top - 1)
      end
  in step (0, 0) end

fun benchmark () = run program

val check = 1457

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
