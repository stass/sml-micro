(* Bytes: byte strings, sequences of `u8` with the functions of SML's
   MONO_VECTOR signature under its names and with its meanings.  An index
   outside the value and a negative length fault with `Bounds`, where SML
   raises `Subscript` and `Size`, and a length above what a byte string
   holds with `ObjectTooLarge`.  `slice`, `compare`, `equal`, `empty`, the
   copies and `toBits` are SMLMicro's own.

   `buildIn (r, <<...>>)` builds whole bytes in the innermost region `r`,
   and `buildHeap <<...>>` builds an immutable heap value.  Each is a build
   function, the name of a build rather than a value: it stands only
   applied to its builder.

   Left out: `update`, a copy of the whole value for one byte; `concat`,
   which `concatHeap` and `concatIn` name with their destination; and
   `maxLen`.

   The concatenations, the copies, `fromList` and the two builds that texts
   use, of characters and of integers' bytes, are primitives, which the
   evaluator computes itself.  The compiled program runs each as Basis
   code, its body below, which no name this file leaves visible reaches:
   every use of one, under any name, is a use of its body.  A body opens
   one build, writes each byte into it once and seals it.  While the build
   is open a body only walks its list, chooses, copies and writes: the compiler
   refuses anything else there, a call included, so the loop of writes is
   each body's own and no function that two call. *)

local
  (* `total` and the bytes of `part`; `ObjectTooLarge` where they are more
     than a byte string holds, so no sum leaves `int`. *)
  fun longer (part, total) =
    let
      val sum = total + Primitive.bytesLength part
    in
      if Primitive.bytesLimit () < sum then Primitive.objectTooLargeFault () else sum
    end

  (* The bytes of the parts together, and `total`. *)
  fun totalLength ([], total) = total
    | totalLength (part :: rest, total) = totalLength (rest, longer (part, total))

  (* The body of `Bytes.concatHeap`. *)
  fun bytesConcatHeap parts =
    let
      val total = totalLength (parts, 0)
      fun copyEach [] = ()
        | copyEach (part :: rest) = (Primitive.bytesCopy part; copyEach rest)
    in
      Primitive.bytesReserve total;
      copyEach parts;
      Primitive.bytesSeal ()
    end

  (* The body of `Bytes.concatIn`: that of `Bytes.concatHeap` with its
     build, and so the value, placed in region `r`. *)
  fun bytesConcatIn (r, parts) =
    let
      val total = totalLength (parts, 0)
      fun copyEach [] = ()
        | copyEach (part :: rest) = (Primitive.bytesCopy part; copyEach rest)
    in
      Primitive.bytesReserveIn (r, total);
      copyEach parts;
      Primitive.bytesSealIn r
    end

  (* The body of the concatenation of `parts` with `between` between each
     two of them. *)
  fun bytesConcatWith (_, []) = bytesConcatHeap []
    | bytesConcatWith (between, first :: rest) =
        let
          fun lengths ([], total) = total
            | lengths (part :: rest, total) =
                lengths (rest, longer (part, longer (between, total)))
          val total = lengths (rest, longer (first, 0))
          fun copyEach [] = ()
            | copyEach (part :: rest) =
                (Primitive.bytesCopy between; Primitive.bytesCopy part; copyEach rest)
        in
          Primitive.bytesReserve total;
          Primitive.bytesCopy first;
          copyEach rest;
          Primitive.bytesSeal ()
        end

  (* The body of the byte string of up to 24 bytes that three integers hold,
     which it ends at the last byte of `low`: `count` bytes, 1 to 24. *)
  fun bytesFromWords (count, high, middle, low) =
    let
      val whole = (count - 1) div 8
      val first = if whole = 0 then low else if whole = 1 then middle else high
      val firstCount = count - 8 * whole
    in
      Primitive.bytesReserve count;
      (case firstCount of
         1 => Primitive.bytesPutLast1 first
       | 2 => Primitive.bytesPutLast2 first
       | 3 => Primitive.bytesPutLast3 first
       | 4 => Primitive.bytesPutLast4 first
       | 5 => Primitive.bytesPutLast5 first
       | 6 => Primitive.bytesPutLast6 first
       | 7 => Primitive.bytesPutLast7 first
       | _ => Primitive.bytesPutLast8 first);
      (case whole of
         0 => ()
       | 1 => Primitive.bytesPutLast8 low
       | _ => (Primitive.bytesPutLast8 middle; Primitive.bytesPutLast8 low));
      Primitive.bytesSeal ()
    end

  (* The body of `Bytes.copyHeap`. *)
  fun bytesCopyHeap b =
    let
      val size = Primitive.bytesLength b
    in
      Primitive.bytesReserve size;
      Primitive.bytesCopy b;
      Primitive.bytesSeal ()
    end

  (* The body of `Bytes.copyIn`. *)
  fun bytesCopyIn (r, b) =
    let
      val size = Primitive.bytesLength b
    in
      Primitive.bytesReserveIn (r, size);
      Primitive.bytesCopy b;
      Primitive.bytesSealIn r
    end

  fun checkedLength n =
    if Primitive.bytesLimit () < n then Primitive.objectTooLargeFault () else n

  (* The body of `Bytes.fromList`. *)
  fun bytesFromList bytes =
    let
      val size = checkedLength (List.length bytes)
      fun putEach [] = ()
        | putEach (byte :: rest) = (Primitive.bytesPutU8 byte; putEach rest)
    in
      Primitive.bytesReserve size;
      putEach bytes;
      Primitive.bytesSeal ()
    end

  (* The body of the byte string of a list's characters. *)
  fun bytesFromChars chars =
    let
      val size = checkedLength (List.length chars)
      fun putEach [] = ()
        | putEach (c :: rest) = (Primitive.bytesPutChar c; putEach rest)
    in
      Primitive.bytesReserve size;
      putEach chars;
      Primitive.bytesSeal ()
    end

  (* The order of `a` and `b`, which are equal before `i` and both have the
     bytes before `shorter`.  Four bytes read as one number, the first the
     most significant, compare as the bytes do. *)
  fun bytewise (a, b, i, shorter) =
    if i = shorter then
      Int.compare (Primitive.bytesLength a, Primitive.bytesLength b)
    else
      let
        val x = Primitive.bytesReadU8 (a, i)
        val y = Primitive.bytesReadU8 (b, i)
      in
        if x = y then bytewise (a, b, i + 1, shorter)
        else if x < y then LESS
        else GREATER
      end

  fun wordwise (a, b, i, shorter) =
    if shorter - i < 4 then bytewise (a, b, i, shorter)
    else
      let
        val x = Primitive.bytesReadU32 (a, i)
        val y = Primitive.bytesReadU32 (b, i)
      in
        if x = y then wordwise (a, b, i + 4, shorter)
        else if x < y then LESS
        else GREATER
      end
in
  structure Bytes = struct
    open Primitive.Bytes

    val empty = Primitive.stringToBytes ""
    val length = Primitive.bytesLength

    (* `sub (b, i)`: the byte at index `i`. *)
    val sub = Primitive.bytesReadU8

    (* `slice (b, i, n)`: the view of the `n` bytes from index `i`;
       `Bounds` where they are not all inside `b`. *)
    val slice = Primitive.bytesSlice

    (* `toBits b`: the same view as a `bits` value. *)
    val toBits = Primitive.bytesToBits

    (* `copyHeap b`: a heap value of the bytes of `b`, which may lie in a
       region or a loan, or be a small part of a large value. *)
    val copyHeap = Primitive.bytesCopyHeap

    (* `copyIn (r, b)`: `copyHeap b`, placed in region `r`. *)
    val copyIn = Primitive.bytesCopyIn

    (* `concatHeap parts`: one heap value of the parts' bytes, in list
       order.  The parts may lie in a region or a loan, since their bytes
       are copied.  `ObjectTooLarge` where they are more than a byte string
       holds. *)
    val concatHeap = Primitive.bytesConcatHeap

    (* `concatIn (r, parts)`: `concatHeap parts`, placed in region `r`. *)
    val concatIn = Primitive.bytesConcatIn

    (* `fromList bytes`: one heap value of the bytes, in order. *)
    val fromList = Primitive.bytesFromList

    (* `compare (a, b)`: the order of the first bytes that differ, unsigned;
       a value comes before every longer one that it begins. *)
    fun compare (a, b) =
      wordwise (a, b, 0, Int.min (length a, length b))

    (* `equal (a, b)`: whether the bytes are the same; values of two lengths
       are told apart unread. *)
    fun equal (a, b) = length a = length b andalso compare (a, b) = EQUAL

    fun foldli f init b =
      let
        val size = length b
        fun from (i, acc) =
          if i = size then acc else from (i + 1, f (i, sub (b, i), acc))
      in
        from (0, init)
      end
    fun foldl f init b = foldli (fn (_, byte, acc) => f (byte, acc)) init b

    fun foldri f init b =
      let
        fun down (0, acc) = acc
          | down (i, acc) = down (i - 1, f (i - 1, sub (b, i - 1), acc))
      in
        down (length b, init)
      end
    fun foldr f init b = foldri (fn (_, byte, acc) => f (byte, acc)) init b

    fun appi f b = foldli (fn (i, byte, ()) => f (i, byte)) () b
    fun app f b = foldli (fn (_, byte, ()) => f byte) () b

    fun findi f b =
      let
        val size = length b
        fun from i =
          if i = size then NONE
          else
            let
              val byte = sub (b, i)
            in
              if f (i, byte) then SOME (i, byte) else from (i + 1)
            end
      in
        from 0
      end
    fun find f b = Option.map (fn (_, byte) => byte) (findi (fn (_, byte) => f byte) b)
    fun exists f b = Option.isSome (findi (fn (_, byte) => f byte) b)
    fun all f b = not (exists (fn byte => not (f byte)) b)

    (* The results of `f` are gathered in a list, and the value is built
       from it once `f` runs no more. *)
    fun mapi f b =
      fromList (List.rev (foldli (fn (i, byte, l) => f (i, byte) :: l) [] b))
    fun map f b = mapi (fn (_, byte) => f byte) b

    (* `tabulate (n, f)`: `f 0`, ..., `f (n - 1)`, applied in that order,
       once `n` is known to be a length. *)
    fun tabulate (n, f) =
      let
        fun from (i, l) = if i = n then List.rev l else from (i + 1, f i :: l)
      in
        if n < 0 then Primitive.boundsFault ()
        else (ignore (checkedLength n); fromList (from (0, [])))
      end

    (* `collate f (a, b)`: the lexicographic order of the bytes under `f`. *)
    fun collate f (a, b) =
      let
        val shorter = Int.min (length a, length b)
        fun from i =
          if i = shorter then Int.compare (length a, length b)
          else
            case f (sub (a, i), sub (b, i)) of
              EQUAL => from (i + 1)
            | order => order
      in
        from 0
      end
  end
end
