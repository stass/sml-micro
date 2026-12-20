fun pump n =
  region r limit 64 in
    if n = 0 then 0 else again (n - 1)
  end
and again n = pump n
fun main () = pump 3
