(* hash-table: a table that grows, with integers and with texts as keys.

   main () runs the benchmark [iterations] times and returns 38433, the check
   value, or the first result that differs from it.  One iteration fills a
   table of each kind of key, looks up keys that are there and keys that
   are not, replaces values, deletes a third of the keys, and takes a
   checksum of what it finds. *)

val iterations = 1

val keys = 500

(* A table of buckets, each a list of the entries whose keys hash to it.
   The number of buckets is a power of two, and doubles when the entries
   outnumber them. *)
type ('k, 'v) table =
  {hash : 'k -> u32, equal : 'k * 'k -> bool,
   buckets : ('k * 'v) list array ref, count : int ref}

fun newTable (hash, equal) : ('k, 'v) table =
  {hash = hash, equal = equal, buckets = ref (Array.array (8, [])),
   count = ref 0}

fun bucketOf (hash, buckets) =
  U32.toInt (U32.andb (hash, U32.fromInt (Array.length buckets - 1)))

fun find ({hash, equal, buckets, ...} : ('k, 'v) table, key) =
  let
    fun among [] = NONE
      | among ((other, value) :: rest) =
          if equal (key, other) then SOME value else among rest
  in among (Array.sub (!buckets, bucketOf (hash key, !buckets))) end

fun grow ({hash, buckets, ...} : ('k, 'v) table) =
  let
    val larger = Array.array (2 * Array.length (!buckets), [])
    fun move (entry as (key, _)) =
      let val i = bucketOf (hash key, larger) in
        Array.update (larger, i, entry :: Array.sub (larger, i))
      end
  in
    Array.app (fn entries => List.app move entries) (!buckets);
    buckets := larger
  end

(* The entries without the key's, or NONE if it has none. *)
fun without (equal, key, entries) =
  let
    fun from (_, []) = NONE
      | from (passed, (entry as (other, _)) :: rest) =
          if equal (key, other) then SOME (List.revAppend (passed, rest))
          else from (entry :: passed, rest)
  in from ([], entries) end

(* Gives the key a value, in place of the one it has if it has one. *)
fun insert (table as {hash, equal, buckets, count} : ('k, 'v) table, key,
            value) =
  let
    val i = bucketOf (hash key, !buckets)
    val entries = Array.sub (!buckets, i)
  in
    case without (equal, key, entries) of
      SOME others => Array.update (!buckets, i, (key, value) :: others)
    | NONE =>
        (Array.update (!buckets, i, (key, value) :: entries);
         count := !count + 1;
         if !count > Array.length (!buckets) then grow table else ())
  end

(* Takes a key and its value out; whether it was there. *)
fun delete ({hash, equal, buckets, count} : ('k, 'v) table, key) =
  let val i = bucketOf (hash key, !buckets) in
    case without (equal, key, Array.sub (!buckets, i)) of
      NONE => false
    | SOME others =>
        (Array.update (!buckets, i, others); count := !count - 1; true)
  end

(* The product's high bits, which every bit of the key reaches, are folded
   into the low ones, which name the bucket. *)
fun hashInt key =
  let val product = Int.toBits key * 0wx9E3779B9
  in U32.xorb (product, U32.shiftRight (product, 0w15)) end

(* FNV-1a. *)
fun hashText key =
  let
    val size = String.size key
    fun from (i, hash) =
      if i = size then hash
      else
        let val code = U32.fromInt (Char.ord (String.sub (key, i))) in
          from (i + 1, U32.xorb (hash, code) * 0wx01000193)
        end
  in from (0, 0wx811C9DC5) end

fun mix (sum, x) = (sum * 31 + x) mod 65521

(* Works a table whose keys are keyOf of integers. *)
fun work (table, keyOf, sum) =
  let
    fun fill i =
      if i = keys then ()
      else (insert (table, keyOf i, i); fill (i + 1))
    (* Half of the keys it looks up were never inserted. *)
    fun lookUp (i, sum) =
      if i = 2 * keys then sum
      else
        lookUp (i + 1,
          case find (table, keyOf i) of
            SOME value => mix (sum, value)
          | NONE => sum + 1)
    fun replace i =
      if i >= keys then ()
      else (insert (table, keyOf i, 3 * i); replace (i + 5))
    fun remove (i, sum) =
      if i >= 2 * keys then sum
      else remove (i + 3, if delete (table, keyOf i) then sum + 1 else sum)
    val () = fill 0
    val sum = lookUp (0, sum)
    val () = replace 0
    val sum = remove (0, sum)
    val sum = lookUp (0, sum)
  in mix (sum, !(#count table)) end

fun benchmark () =
  let
    val numbers = newTable (hashInt, fn (a : int, b) => a = b)
    val names = newTable (hashText, fn (a : string, b) => a = b)
    val sum = work (numbers, fn i => i * 7919 - 1000000, 0)
  in work (names, fn i => "sensor/" ^ Int.toString i ^ "/value", sum) end

val check = 38433

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
