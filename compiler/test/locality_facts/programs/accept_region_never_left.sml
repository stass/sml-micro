fun drain n =
  let val k = region r limit 64 in n - 1 end
  in if n = 0 then 0 else drain k end
fun notTail n =
  region r limit 64 in
    if n = 0 then 0 else 1 + notTail (n - 1)
  end
fun notLast n =
  if n = 0 then 0
  else let val k = region r limit 64 in notLast (n - 1) end in k + 1 end
fun outerNotLast n =
  if n = 0 then 0
  else
    let
      val k =
        region outer limit 256 in
          region inner limit 64 in outerNotLast (n - 1) end
        end
    in k + 1 end
fun main () = drain 3 + notTail 3 + notLast 3 + outerNotLast 3
