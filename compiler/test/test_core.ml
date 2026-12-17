(* Tests of the core IR (Core_check, Core_print): a hand-built program
   that uses every form of the IR is accepted and printed; then every
   invariant is broken, one change to that program at a time, in each
   way a check of it guards, and refused with its name, its span and its
   reason; a refused program still prints.  The spans of the program are
   on distinct lines, so a refusal's line says which construct it
   blames. *)

let at line =
  { Span.file = Source_text.path "test.sml";
    start = { line; column = 1 };
    stop = { line; column = 2 } }

let names = Core_name.supply ()

let datatypes = Core_type.supply ()

let var name leaf line = Core_name.var names name leaf (at line)

let u32 : Core_type.leaf = Integer U32

let integer integer n : Core_ir.operand =
  Constant (Integer { integer; value = Exact.of_int n })

let bind defined computation line : Core_ir.binding =
  { defined; computation; span = at line }

(* The accepted program.

   datatype shape = Circle of u32 | Square of u32 * u32 | Empty
   fun twice x = let d = x + x in (d, 100 < d) end
   fun area s = case s of Circle 0 => 0 | Circle r => #1 (twice r)
                        | Square (w, h) => w * h | Empty => 0
   fun unit_square () = Square (1, 1)
   fun first_letter (c, b) = case (b, c) of (true, #"a") => true | _ => b
   datatype color = Red | Green
   fun is_red k = (k = Red, Square (2, 3)) *)

let shape = Core_type.datatype datatypes "shape" (at 1)

let color = Core_type.datatype datatypes "color" (at 16)

let color_declaration : Core_ir.datatype_declaration =
  {
    declared = color;
    option = false;
    constructors =
      [
        { constructor_name = "Red"; payload_types = [] };
        { constructor_name = "Green"; payload_types = [] };
      ];
  }

let shape_declaration : Core_ir.datatype_declaration =
  {
    declared = shape;
    option = false;
    constructors =
      [
        { constructor_name = "Circle"; payload_types = [ u32 ] };
        { constructor_name = "Square"; payload_types = [ u32; u32 ] };
        { constructor_name = "Empty"; payload_types = [] };
      ];
  }

let circle : Core_ir.constructor = { datatype = shape; index = 0 }

let square : Core_ir.constructor = { datatype = shape; index = 1 }

let empty : Core_ir.constructor = { datatype = shape; index = 2 }

let twice_name = Core_name.func names "twice" (at 2)

let x = var "x" u32 2

let d = var "d" u32 3

let big = var "big" Bool 4

let d_binding =
  bind [ d ]
    (Operation
       { operation = Arithmetic Add; at = u32; left = Var x; right = Var x })
    3

let big_binding =
  bind [ big ]
    (Operation
       {
         operation = Ordering Less_than;
         at = u32;
         left = integer U32 100;
         right = Var d;
       })
    4

let twice : Core_ir.func =
  {
    name = twice_name;
    loop = false;
    parameters = [ x ];
    results = [ u32; Bool ];
    body =
      { bindings = [ d_binding; big_binding ]; result = [ Var d; Var big ] };
  }

let area_name = Core_name.func names "area" (at 5)

let s = var "s" (Datatype shape) 5

let a = var "a" u32 6

let zero = var "z" u32 7

let r = var "r" u32 8

let m = var "m" u32 9

let unused = var "unused" Bool 9

let w = var "w" u32 10

let h = var "h" u32 10

let p = var "p" u32 11

let bound var : Core_ir.pattern = Pat_bind { var; pattern = Pat_wildcard }

let zero_rule : Core_ir.rule =
  {
    patterns =
      [
        Pat_constructor
          {
            constructor = circle;
            payload =
              [
                Pat_bind
                  {
                    var = zero;
                    pattern =
                      Pat_constant
                        (Integer { integer = U32; value = Exact.zero });
                  };
              ];
          };
      ];
    body = { bindings = []; result = [ Var zero ] };
  }

let circle_rule_calling computation : Core_ir.rule =
  {
    patterns =
      [ Pat_constructor { constructor = circle; payload = [ bound r ] } ];
    body =
      { bindings = [ bind [ m; unused ] computation 9 ]; result = [ Var m ] };
  }

let call_twice : Core_ir.computation =
  Call { callee = twice_name; arguments = [ Var r ] }

let square_rule : Core_ir.rule =
  {
    patterns =
      [
        Pat_constructor
          { constructor = square; payload = [ bound w; bound h ] };
      ];
    body =
      {
        bindings =
          [
            bind [ p ]
              (Operation
                 {
                   operation = Arithmetic Multiply;
                   at = u32;
                   left = Var w;
                   right = Var h;
                 })
              11;
          ];
        result = [ Var p ];
      };
  }

let empty_rule : Core_ir.rule =
  {
    patterns = [ Pat_constructor { constructor = empty; payload = [] } ];
    body = { bindings = []; result = [ integer U32 0 ] };
  }

(* [area_with ~circle_call ~result]: area, with the call in its circle
   rule and its result as given. *)
let area_with ~circle_call ~result : Core_ir.func =
  let rules =
    [ zero_rule; circle_rule_calling circle_call; square_rule; empty_rule ]
  in
  {
    name = area_name;
    loop = false;
    parameters = [ s ];
    results = [ u32 ];
    body =
      {
        bindings = [ bind [ a ] (Match { subjects = [ Var s ]; rules }) 6 ];
        result;
      };
  }

let area = area_with ~circle_call:call_twice ~result:[ Var a ]

let unit_square_name = Core_name.func names "unit_square" (at 12)

let e = var "e" (Datatype shape) 13

let square_binding operands =
  bind [ e ] (Construct { constructor = square; payload = operands }) 13

let unit_square : Core_ir.func =
  {
    name = unit_square_name;
    loop = false;
    parameters = [];
    results = [ Datatype shape ];
    body =
      {
        bindings = [ square_binding [ integer U32 1; integer U32 1 ] ];
        result = [ Var e ];
      };
  }

let letter_name = Core_name.func names "first_letter" (at 14)

let c = var "c" Char 14

let b = var "b" Bool 14

let l = var "l" Bool 15

let letter_rules : Core_ir.rule list =
  [
    {
      patterns =
        [
          Pat_constant (Bool true);
          Pat_constant (Char (Source_text.character 'a'));
        ];
      body = { bindings = []; result = [ Constant (Bool true) ] };
    };
    {
      patterns = [ Pat_wildcard; Pat_wildcard ];
      body = { bindings = []; result = [ Var b ] };
    };
  ]

let first_letter : Core_ir.func =
  {
    name = letter_name;
    loop = false;
    parameters = [ c; b ];
    results = [ Bool ];
    body =
      {
        bindings =
          [
            bind [ l ]
              (Match { subjects = [ Var b; Var c ]; rules = letter_rules })
              15;
          ];
        result = [ Var l ];
      };
  }

let is_red_name = Core_name.func names "is_red" (at 17)

let k = var "k" (Datatype color) 17

let t = var "t" Bool 18

let red : Core_ir.constant =
  Constructed { constructor = { datatype = color; index = 0 }; payload = [] }

let red_test operation at right =
  bind [ t ] (Operation { operation; at; left = Var k; right }) 18

let square_constant : Core_ir.constant =
  Constructed
    {
      constructor = square;
      payload =
        [
          Integer { integer = U32; value = Exact.of_int 2 };
          Integer { integer = U32; value = Exact.of_int 3 };
        ];
    }

let is_red_with bindings : Core_ir.func =
  {
    name = is_red_name;
    loop = false;
    parameters = [ k ];
    results = [ Bool; Datatype shape ];
    body = { bindings; result = [ Var t; Constant square_constant ] };
  }

let is_red =
  is_red_with [ red_test (Equality Equal_to) (Datatype color) (Constant red) ]

let accepted : Core_ir.program =
  {
    datatypes = [ shape_declaration; color_declaration ];
    functions = [ twice; area; unit_square; first_letter; is_red ];
  }

let expected_text =
  {|datatype shape.0 =
  | Circle of u32
  | Square of u32, u32
  | Empty
datatype color.1 =
  | Red
  | Green
fun twice.0 (x.1 : u32) : (u32, bool) =
  let d.2 : u32 = add@u32 x.1 x.1
  let big.3 : bool = lt@u32 100:u32 d.2
  in (d.2, big.3)
fun area.4 (s.5 : shape.0) : (u32) =
  let a.6 : u32 = match (s.5)
    | Circle (z.7 as 0:u32) =>
      in (z.7)
    | Circle (r.8) =>
      let m.9 : u32, unused.10 : bool = call twice.0 (r.8)
      in (m.9)
    | Square (w.11, h.12) =>
      let p.13 : u32 = mul@u32 w.11 h.12
      in (p.13)
    | Empty =>
      in (0:u32)
  in (a.6)
fun unit_square.14 () : (shape.0) =
  let e.15 : shape.0 = Square (1:u32, 1:u32)
  in (e.15)
fun first_letter.16 (c.17 : char, b.18 : bool) : (bool) =
  let l.19 : bool = match (b.18, c.17)
    | true, #"a" =>
      in (true)
    | _, _ =>
      in (b.18)
  in (l.19)
fun is_red.20 (k.21 : color.1) : (bool, shape.0) =
  let t.22 : bool = eq@color.1 k.21 Red
  in (t.22, Square (2:u32, 3:u32))
|}

let accepted_and_printed () =
  (match Core_check.check accepted with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what);
  Alcotest.(check string) "listing" expected_text (Core_print.program accepted)

let empty_program () =
  match Core_check.check { datatypes = []; functions = [] } with
  | Ok validated ->
      Alcotest.(check string) "listing" ""
        (Core_print.program (Core_check.program validated))
  | Error failure -> Alcotest.fail failure.what

(* Refusals: each a program that differs from [accepted] in one function
   or one declaration, refused with (invariant, line, reason). *)

let refusal (invariant, line, what) =
  Printf.sprintf "%s at line %d: %s"
    (Core_check.invariant_name invariant)
    line what

let refused name program expected =
  Alcotest.test_case name `Quick (fun () ->
      let found =
        match Core_check.check program with
        | Ok _ -> "accepted"
        | Error failure ->
            refusal (failure.invariant, failure.span.start.line, failure.what)
      in
      Alcotest.(check string) name (refusal expected) found)

let replace_function (replacement : Core_ir.func) =
  {
    accepted with
    functions =
      List.map
        (fun (func : Core_ir.func) ->
          if Core_name.same_func func.name replacement.name then
            replacement
          else func)
        accepted.functions;
  }

let with_twice_bindings bindings =
  replace_function { twice with body = { twice.body with bindings } }

let with_circle_call circle_call =
  replace_function (area_with ~circle_call ~result:[ Var a ])

(* Names the refusals need, made before the list, whose elements OCaml
   evaluates in no stated order. *)

let missing = Core_name.func names "missing" (at 20)

let twice_bound = var "y" Bool 19

let twice_bound_rules : Core_ir.rule list =
  [
    {
      patterns = [ bound twice_bound; Pat_wildcard ];
      body = { bindings = []; result = [ Var b ] };
    };
    {
      patterns = [ bound twice_bound; Pat_wildcard ];
      body = { bindings = []; result = [ Var b ] };
    };
  ]

(* A variable of another supply, whose number is that of [x]. *)
let stranger =
  let other = Core_name.supply () in
  ignore (Core_name.var other "first" u32 (at 21));
  Core_name.var other "stranger" u32 (at 21)

(* A function and a datatype of other supplies, whose numbers are those
   of [twice] and [shape]. *)
let lookalike_func = Core_name.func (Core_name.supply ()) "other" (at 22)

let lookalike_datatype =
  Core_type.datatype (Core_type.supply ()) "ghost" (at 22)

let integer_constant integer n : Core_ir.constant =
  Integer { integer; value = Exact.of_int n }

(* [with_square_constant payload]: is_red, with the payload of the
   [Square] constant in its result as given. *)
let with_square_constant payload =
  replace_function
    {
      is_red with
      body =
        {
          is_red.body with
          result =
            [
              Var t;
              Constant (Constructed { constructor = square; payload });
            ];
        };
    }

let negative_index =
  replace_function
    {
      unit_square with
      body =
        {
          unit_square.body with
          bindings =
            [
              bind [ e ]
                (Construct
                   {
                     constructor = { datatype = shape; index = -1 };
                     payload = [];
                   })
                13;
            ];
        };
    }

(* The listing of a refused program names an undeclared constructor by
   its datatype and index. *)
let refused_printed () =
  let lines = String.split_on_char '\n' (Core_print.program negative_index) in
  Alcotest.(check bool)
    "undeclared constructor printed" true
    (List.mem "  let e.15 : shape.0 = shape.0#-1" lines)

let in_scope_message var =
  Core_name.var_text var ^ " is used outside the scope of its definition"

(* [twice] as a loop function: [area] is its one call outside itself.
   [again] calls it from a second place. *)
let twice_loop = replace_function { twice with loop = true }

let again_name = Core_name.func names "again" (at 30)

let again : Core_ir.func =
  let y = var "y" u32 30 in
  let e = var "e" u32 31 in
  let f = var "f" Bool 31 in
  {
    name = again_name;
    loop = false;
    parameters = [ y ];
    results = [ u32; Bool ];
    body =
      {
        bindings = [ bind [ e; f ] (Call { callee = twice_name; arguments = [ Var y ] }) 31 ];
        result = [ Var e; Var f ];
      };
  }

let loop_called_once () =
  match Core_check.check twice_loop with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail failure.what

let refusals =
  [
    refused "a loop function called from a second place"
      { twice_loop with functions = twice_loop.functions @ [ again ] }
      ( Loop_called_once,
        31,
        Printf.sprintf "loop function %s is called from a second place outside itself"
          (Core_name.func_text twice_name) );
    refused "a loop function never called"
      (replace_function { is_red with loop = true })
      ( Loop_called_once,
        17,
        Printf.sprintf "loop function %s is never called outside itself"
          (Core_name.func_text is_red_name) );
    refused "a variable used in its own definition"
      (with_twice_bindings
         [
           bind [ d ]
             (Operation
                {
                  operation = Arithmetic Add;
                  at = u32;
                  left = Var x;
                  right = Var d;
                })
             3;
           big_binding;
         ])
      (Scope, 3, in_scope_message d);
    refused "a variable of another supply with an in-scope number"
      (with_twice_bindings
         [
           bind [ d ]
             (Operation
                {
                  operation = Arithmetic Add;
                  at = u32;
                  left = Var x;
                  right = Var stranger;
                })
             3;
           big_binding;
         ])
      (Scope, 3, in_scope_message stranger);
    refused "a pattern variable bound in two rules"
      (replace_function
         {
           first_letter with
           body =
             {
               bindings =
                 [
                   bind [ l ]
                     (Match
                        {
                          subjects = [ Var b; Var c ];
                          rules = twice_bound_rules;
                        })
                     15;
                 ];
               result = [ Var l ];
             };
         })
      ( One_definition,
        19,
        Core_name.var_text twice_bound ^ " is defined twice" );
    refused "a datatype declared twice"
      { accepted with datatypes = accepted.datatypes @ [ shape_declaration ] }
      (One_definition, 1, "datatype shape.0 is declared twice");
    refused "a negative constructor index" negative_index
      (Declared, 13, "constructor -1 of datatype shape.0 is not declared");
    refused "a constant with a payload leaf missing"
      (with_square_constant [ integer_constant U32 2 ])
      ( Exact_leaves,
        17,
        "the constant's payload: 1 leaves where its place takes 2" );
    refused "a constant with a payload leaf of another type"
      (with_square_constant [ integer_constant U8 2; integer_constant U32 3 ])
      ( Operand_type,
        17,
        "the constant's payload: a leaf of type u8 where u32 is expected" );
    refused "a constant of an undeclared constructor"
      (replace_function
         {
           is_red with
           body =
             {
               is_red.body with
               result =
                 [
                   Var t;
                   Constant
                     (Constructed
                        {
                          constructor = { datatype = shape; index = 5 };
                          payload = [];
                        });
                 ];
             };
         })
      (Declared, 17, "constructor 5 of datatype shape.0 is not declared");
    refused "a function of another supply with a declared number"
      (with_circle_call
         (Call { callee = lookalike_func; arguments = [ Var r ] }))
      (Declared, 9, "function other.0 is not declared");
    refused "a datatype of another supply with a declared number"
      (replace_function
         (is_red_with
            [
              red_test (Equality Equal_to) (Datatype lookalike_datatype)
                (Constant red);
            ]))
      (Declared, 18, "datatype ghost.0 is not declared");
    refused "a match with no rules"
      (replace_function
         (is_red_with
            [ bind [ t ] (Match { subjects = [ Var k ]; rules = [] }) 18 ]))
      (Exact_leaves, 18, "the match has no rule to give its leaves");
    refused "equality at a datatype with a payload"
      (replace_function
         (is_red_with
            [
              bind [ t ]
                (Operation
                   {
                     operation = Equality Equal_to;
                     at = Datatype shape;
                     left = Constant square_constant;
                     right = Constant square_constant;
                   })
                18;
            ]))
      (Operation_type, 18, "the operation is not defined at shape.0");
    refused "a variable defined twice"
      (with_twice_bindings [ d_binding; d_binding; big_binding ])
      (One_definition, 3, "d.2 is defined twice");
    refused "a function declared twice"
      { accepted with functions = accepted.functions @ [ twice ] }
      (One_definition, 2, "function twice.0 is declared twice");
    refused "a rule's variable used after its match"
      (replace_function (area_with ~circle_call:call_twice ~result:[ Var r ]))
      (Scope, 5, "r.8 is used outside the scope of its definition");
    refused "another function's variable"
      (replace_function
         {
           unit_square with
           body =
             {
               unit_square.body with
               bindings = [ square_binding [ Var x; integer U32 1 ] ];
             };
         })
      (Scope, 13, "x.1 is used outside the scope of its definition");
    refused "a use before the definition"
      (with_twice_bindings [ big_binding; d_binding ])
      (Scope, 4, "d.2 is used outside the scope of its definition");
    refused "a call of an undeclared function"
      (with_circle_call (Call { callee = missing; arguments = [ Var r ] }))
      ( Declared,
        9,
        "function " ^ Core_name.func_text missing ^ " is not declared" );
    refused "an argument of another type"
      (with_circle_call
         (Call { callee = twice_name; arguments = [ integer U8 1 ] }))
      ( Operand_type,
        9,
        "the arguments: a leaf of type u8 where u32 is expected" );
    refused "an ordering of booleans"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Operation
                {
                  operation = Ordering Less_than;
                  at = Bool;
                  left = Constant (Bool false);
                  right = Constant (Bool true);
                })
             4;
         ])
      (Operation_type, 4, "the operation is not defined at bool");
    refused "a conversion from a boolean"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Convert
                {
                  from = Bool;
                  into = Integer U32;
                  misfit = Fault_overflow;
                  operand = Constant (Bool true);
                })
             4;
         ])
      (Operation_type, 4, "no conversion from bool to u32");
    (* Every [u8] is a character, so there are no low bits to keep. *)
    refused "a conversion to a character that keeps the low bits"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Convert
                {
                  from = Integer U8;
                  into = Char;
                  misfit = Keep_low_bits;
                  operand =
                    Constant (Integer { integer = U8; value = Exact.of_int 99 });
                })
             4;
         ])
      ( Operation_type,
        4,
        "no conversion from u8 to char that keeps the low bits" );
    (* A shift's count is a word whatever type it shifts. *)
    refused "a shift by a count of another type"
      (with_twice_bindings
         [
           d_binding;
           bind [ big ]
             (Integer_operation
                {
                  operation = Shift_left;
                  at = U16;
                  left = integer U16 1;
                  right = integer U16 1;
                })
             4;
         ])
      ( Operand_type,
        4,
        "the operands: a leaf of type u16 where u32 is expected" );
    refused "a call with an argument missing"
      (with_circle_call (Call { callee = twice_name; arguments = [] }))
      (Exact_leaves, 9, "the arguments: 0 leaves where its place takes 1");
    refused "a constant its type does not hold"
      (with_twice_bindings
         [
           d_binding;
           {
             big_binding with
             computation =
               Operation
                 {
                   operation = Ordering Less_than;
                   at = u32;
                   left =
                     Constant
                       (Integer
                          {
                            integer = U32;
                            value = Exact.of_int 0x1_0000_0000;
                          });
                   right = Var d;
                 };
           };
         ])
      (Constant_range, 4, "4294967296 is not a value of u32");
  ]

let () =
  Alcotest.run "core"
    [
      ( "accepted",
        [
          Alcotest.test_case "every form, printed" `Quick accepted_and_printed;
          Alcotest.test_case "the empty program" `Quick empty_program;
          Alcotest.test_case "a loop function called once" `Quick
            loop_called_once;
          Alcotest.test_case "a refused program, printed" `Quick
            refused_printed;
        ] );
      ("refused", refusals);
    ]
