fun drain n =
  region r limit 64 in
    if n = 0 then 0 else drain (n - 1)
  end
fun main () = drain 3
