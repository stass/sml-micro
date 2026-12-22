(* Bits: bit strings of any length, whose elements are `bool`, `true` for a
   bit that is 1.  A position and a length count bits.  `buildIn (r,
   <<...>>)` builds a value of any length in the innermost region `r`; it
   is a build function, the name of a build rather than a value, and stands
   only applied to its builder.  An index outside the value faults with
   `Bounds`. *)

structure Bits = struct
  open Primitive.Bits

  val empty = Primitive.bytesToBits (Primitive.stringToBytes "")
  val length = Primitive.bitsLength

  (* `sub (b, i)`: whether the bit at index `i` is 1. *)
  val sub = Primitive.bitsSub

  (* `slice (b, i, n)`: the view of the `n` bits from index `i`; `Bounds`
     where they are not all inside `b`. *)
  val slice = Primitive.bitsSlice

  local
    (* The order of `a` and `b`, which are equal before `i` and both have
       the bits before `shorter`.  32 bits read as one number, the first the
       most significant, compare as the bits do. *)
    fun bitwise (a, b, i, shorter) =
      if i = shorter then Int.compare (length a, length b)
      else
        case (sub (a, i), sub (b, i)) of
          (false, true) => LESS
        | (true, false) => GREATER
        | _ => bitwise (a, b, i + 1, shorter)

    fun wordwise (a, b, i, shorter) =
      if shorter - i < 32 then bitwise (a, b, i, shorter)
      else
        let
          val x = Primitive.bitsReadU32 (a, i)
          val y = Primitive.bitsReadU32 (b, i)
        in
          if x = y then wordwise (a, b, i + 32, shorter)
          else if x < y then LESS
          else GREATER
        end
  in
    (* `compare (a, b)`: 0 before 1 at the first bits that differ; a value
       comes before every longer one that it begins. *)
    fun compare (a, b) =
      wordwise (a, b, 0, Int.min (length a, length b))
  end

  (* `equal (a, b)`: whether the bits are the same; values of two lengths
     are told apart unread. *)
  fun equal (a, b) = length a = length b andalso compare (a, b) = EQUAL

  fun foldl f init b =
    let
      val size = length b
      fun from (i, acc) = if i = size then acc else from (i + 1, f (sub (b, i), acc))
    in
      from (0, init)
    end

  fun foldr f init b =
    let
      fun down (0, acc) = acc
        | down (i, acc) = down (i - 1, f (sub (b, i - 1), acc))
    in
      down (length b, init)
    end

  fun app f b = foldl (fn (bit, ()) => f bit) () b

  fun exists f b =
    let
      val size = length b
      fun from i = i < size andalso (f (sub (b, i)) orelse from (i + 1))
    in
      from 0
    end
  fun all f b = not (exists (fn bit => not (f bit)) b)
end
