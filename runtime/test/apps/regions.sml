(* Messages of a vector of records and a text, each received into a region
   that is left before the next. *)

fun wrong (_ : string) = General.unreachable ()

type parcel = (int * bool) vector * string * int

fun label n = Int.toString (n * 1111) ^ " \194\181s"

fun parcel n : parcel =
  (Vector.tabulate (n, fn i => (i * n, i mod 2 = 1)), label n, n)

fun write (0, _) = ()
  | write (n, self : int Process.mailbox) =
      (ignore (Service.send (Services.reader, parcel n));
       if Process.receive self = n then write (n - 1, self)
       else wrong "another parcel was read")

fun writer ((), self : int Process.mailbox) = write (12, self)

(* Whether the elements of v from i on are those of parcel n. *)
fun elements_of (v : (int * bool) vector, i, n) =
  if i = n then Vector.length v = n
  else
    let val (a, odd) = Vector.sub (v, i)
    in a = i * n andalso odd = (i mod 2 = 1) andalso elements_of (v, i + 1, n) end

fun read (0, _) = ()
  | read (n, self : parcel Process.mailbox) =
      let
        val got =
          region r limit 1024 in
            let val (v, s, k) = Process.receiveIn (r, self)
            in
              if Vector.length v = k andalso elements_of (v, 0, k)
                 andalso s = label k
              then k else ~1
            end
          end
      in
        if got <> n then wrong "a parcel arrived otherwise"
        else (ignore (Service.send (Services.writer, got)); read (n - 1, self))
      end

fun reader ((), self : parcel Process.mailbox) = read (12, self)
