(* Smlmc: the compiler's command-line entry.

   Refuses a host whose OCaml int is narrower than 63 bits (the compiler's
   arithmetic assumes a 64-bit host), then asks Cli what the arguments
   mean, prints its answer to standard error and exits with its status.
   Everything else lives in Cli. *)

let () =
  if Sys.int_size < 63 then begin
    prerr_string "smlmc: unsupported host: smlmc needs a 64-bit host\n";
    exit 2
  end;
  let args =
    match Array.to_list Sys.argv with
    | [] -> []
    | _program :: args -> args
  in
  let outcome = Cli.run args in
  prerr_string outcome.stderr;
  exit outcome.status
