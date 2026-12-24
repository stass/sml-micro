(* asked_image MANIFEST SOURCE FIELD PIN END OUT: builds the app with a request
   for its output pin FIELD in the image, the entry PIN with the end policy END,
   and writes the image to OUT. *)

let fail text =
  prerr_endline ("asked_image: " ^ text);
  exit 1

let read path = In_channel.with_open_bin path In_channel.input_all

let end_number name =
  let ends =
    List.concat_map
      (fun (structure : Device_kind.structure) ->
        List.concat_map
          (fun (kind : Device_kind.t) -> if kind.name = "Pin.output" then kind.ends else [])
          structure.kinds)
      (Kinds.release ())
  in
  match List.find_index (( = ) name) (List.sort String.compare ends) with
  | Some at -> at + 1
  | None -> fail ("Pin.output has no end policy " ^ name)

let written ~out built =
  match Driver.image built with
  | Ok image -> Out_channel.with_open_bin out (fun file -> Out_channel.output_string file image)
  | Error (Driver.Refused texts) -> fail (String.concat "\n" texts)
  | Error (Internal text) -> fail text

let () =
  match Array.to_list Sys.argv with
  | [ _; manifest; source; field; device; last; out ] -> (
      match Manifest.read (read manifest) with
      | Error reason -> fail reason
      | Ok manifest -> (
          let request : Container.request = { device; values = []; end_policy = end_number last } in
          match
            Driver.app ~requests:[ (field, request) ] Driver.chosen ~kinds:(Kinds.release ()) ~manifest
              ~path:source (read source)
          with
          | Ok built -> written ~out built
          | Error (Refused texts) -> fail (String.concat "\n" texts)
          | Error (Internal text) -> fail text))
  | _ -> fail "usage: asked_image MANIFEST SOURCE FIELD PIN END OUT"
