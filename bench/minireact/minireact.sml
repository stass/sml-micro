(* MiniReact: a small renderer of component trees, ported from the MiniReact
   benchmark of Hermes.

   Copyright (c) Meta Platforms, Inc. and affiliates.

   This source code is licensed under the MIT license found in the LICENSE
   file in the directory of this source file.

   main () runs the benchmark [iterations] times and returns 85914225, the
   check value, or the first result that differs from it.  One iteration
   makes a root [rounds] times.  In each round a form with a closed dialog
   is rendered to a string, two events change its state, and it is rendered
   again.

   A render walks the tree of fibers, one for each element, in preorder.  A
   component's fiber calls the component and reconciles the element it gives
   with the fiber's child: a fiber of the same type is kept and takes the new
   properties, and any other makes room for a new one. *)

val iterations = 1
val rounds = 24
val checkValue = 85914225

datatype tag =
    Button | Div | Heading1 | Heading2 | Heading3 | Input | Option | Paragraph
  | Select | TextArea

fun tagName tag =
  case tag of
    Button => "button"
  | Div => "div"
  | Heading1 => "h1"
  | Heading2 => "h2"
  | Heading3 => "h3"
  | Input => "input"
  | Option => "option"
  | Paragraph => "p"
  | Select => "select"
  | TextArea => "textarea"

(* The hosts that an event can be sent to by name. *)
datatype id = ToggleModal | UpdateText

fun idName ToggleModal = "toggle-modal"
  | idName UpdateText = "update-text"

(* What the user did to a control: gave it a text, or switched it. *)
datatype change = Entered of string | Switched of bool

type click = unit -> unit
type changed = change -> unit

(* A property of a host. *)
datatype property =
    Id of id
  | Kind of string
  | Text of string
  | Number of int
  | Checked of bool
  | Min of int
  | Max of int
  | Step of int
  | Width of int
  | ClassName of string
  | OnClick of click
  | OnChange of changed

type key = int option

type choice = {label : string, value : int}

datatype element =
    Words of string
  | Host of {tag : tag, properties : property list, key : key,
             children : element list}
  | Component of component

(* A component with its properties. *)
and component =
    App
  | ButtonOf of {id : id, onClick : click}
  | InputOf of {id : id, value : string, onChange : changed}
  | TextAreaOf of {value : string, onChange : changed}
  | SelectOf of {options : choice list, onChange : changed}
  | Checkbox of {checked : bool, onChange : changed}
  | Radio of {checked : bool, onChange : changed}
  | Slider of {min : int, max : int, step : int, value : int,
               onChange : changed}
  | ProgressBar of int
  | Spinner
  | Modal of {isOpen : bool, onClose : click, children : element list}
  | Tooltip of {isOpen : bool, onClose : click, children : element list}

(* Whether two elements are of one component, whatever their properties. *)
fun sameComponent (now, former) =
  case (now, former) of
    (App, App) => true
  | (ButtonOf _, ButtonOf _) => true
  | (InputOf _, InputOf _) => true
  | (TextAreaOf _, TextAreaOf _) => true
  | (SelectOf _, SelectOf _) => true
  | (Checkbox _, Checkbox _) => true
  | (Radio _, Radio _) => true
  | (Slider _, Slider _) => true
  | (ProgressBar _, ProgressBar _) => true
  | (Spinner, Spinner) => true
  | (Modal _, Modal _) => true
  | (Tooltip _, Tooltip _) => true
  | _ => false

(* The states of one component, in the order its render asks for them. *)
datatype states =
    NoState
  | TextState of {value : string ref, next : states ref}
  | NumberState of {value : int ref, next : states ref}
  | FlagState of {value : bool ref, next : states ref}

(* A fiber: the work for one element.  parent, child and sibling link the
   fibers into a tree. *)
datatype fiber =
    NoFiber
  | Fiber of {work : work, key : key, parent : fiber, child : fiber ref,
              sibling : fiber ref}

and work =
    TextWork of string ref
  | HostWork of {tag : tag, properties : property list ref}
  | ComponentWork of {component : component ref, states : states ref}

type counts = {rendered : int ref, mounted : int ref, kept : int ref,
               textsChanged : int ref, updates : int ref}

(* A root: the tree of fibers, the updates of states that wait for the next
   render, each telling whether it changed its state, and the handlers that
   an event can be sent to. *)
type root = {tree : fiber ref, waiting : (unit -> bool) list ref,
             clicks : (id * click) list ref,
             changes : (id * changed) list ref, counts : counts}

fun tick counter = counter := !counter + 1

(* The state hooks.  [place] is the link to the state that the next hook of the
   component being rendered takes; the first render makes the states. *)
type hooks = {root : root, place : states ref ref}

fun updateLater ({waiting, ...} : root, update) = waiting := update :: !waiting

fun useText ({root, place} : hooks, initial) =
  let
    val {value, next} =
      case !(!place) of
        TextState state => state
      | NoState =>
          let val state = {value = ref initial, next = ref NoState} in
            !place := TextState state;
            state
          end
      | _ => General.unreachable ()
    fun set now =
      updateLater (root, fn () =>
        let val changed = !value <> now in value := now; changed end)
  in
    place := next;
    (!value, set)
  end

fun useNumber ({root, place} : hooks, initial) =
  let
    val {value, next} =
      case !(!place) of
        NumberState state => state
      | NoState =>
          let val state = {value = ref initial, next = ref NoState} in
            !place := NumberState state;
            state
          end
      | _ => General.unreachable ()
    fun set now =
      updateLater (root, fn () =>
        let val changed = !value <> now in value := now; changed end)
  in
    place := next;
    (!value, set)
  end

fun useFlag ({root, place} : hooks, initial) =
  let
    val {value, next} =
      case !(!place) of
        FlagState state => state
      | NoState =>
          let val state = {value = ref initial, next = ref NoState} in
            !place := FlagState state;
            state
          end
      | _ => General.unreachable ()
    fun set now =
      updateLater (root, fn () =>
        let val changed = !value <> now in value := now; changed end)
  in
    place := next;
    (!value, set)
  end

(* A host without a key. *)
fun host (tag, properties, children) =
  Host {tag = tag, properties = properties, key = NONE, children = children}

fun app hooks =
  let
    val (text, setText) = useText (hooks, "")
    val (number, setNumber) = useNumber (hooks, 0)
    val (isChecked, setIsChecked) = useFlag (hooks, false)
    val (isSelected, setIsSelected) = useFlag (hooks, false)
    val (isOpen, setIsOpen) = useFlag (hooks, false)
    val (isTooltipOpen, setIsTooltipOpen) = useFlag (hooks, true)
    fun textChanged (Entered now) = setText now
      | textChanged (Switched _) = ()
    fun numberChanged (Entered now) =
          setNumber (getOpt (Int.fromString now, 0))
      | numberChanged (Switched _) = ()
    fun switched set (Switched now) = set now
      | switched _ (Entered _) = ()
  in
    host (Div, [],
      [host (Heading1, [], [Words "React Benchmark"]),
       Component (ButtonOf {id = ToggleModal,
                            onClick = fn () => setIsOpen (not isOpen)}),
       Component (Modal
         {isOpen = isOpen, onClose = fn () => setIsOpen false,
          children =
            [host (Heading2, [], [Words "Modal Content"]),
             host (Paragraph, [], [Words "This is some modal content."]),
             Component (Tooltip
               {isOpen = isTooltipOpen,
                onClose = fn () => setIsTooltipOpen false,
                children =
                  [host (Heading3, [], [Words "Tooltip Content"]),
                   host (Paragraph, [],
                         [Words "This is some tooltip content."])]})]}),
       host (Div, [],
         [host (Heading2, [], [Words "Form Elements"]),
          Component (InputOf {id = UpdateText, value = text,
                              onChange = textChanged}),
          Component (TextAreaOf {value = text, onChange = textChanged}),
          Component (SelectOf
            {options = [{label = "Option 1", value = 1},
                        {label = "Option 2", value = 2},
                        {label = "Option 3", value = 3}],
             onChange = numberChanged}),
          Component (Checkbox {checked = isChecked,
                               onChange = switched setIsChecked}),
          Component (Radio {checked = isSelected,
                            onChange = switched setIsSelected}),
          Component (Slider {min = 0, max = 100, step = 1, value = number,
                             onChange = numberChanged}),
          Component (ProgressBar number),
          Component Spinner])])
  end

(* The element that component gives for its properties and its states. *)
fun render (hooks, component) =
  case component of
    App => app hooks
  | ButtonOf {id, onClick} =>
      host (Button, [Id id, OnClick onClick], [Words "Click me"])
  | InputOf {id, value, onChange} =>
      host (Input, [Id id, Kind "text", OnChange onChange, Text value], [])
  | TextAreaOf {value, onChange} =>
      host (TextArea, [OnChange onChange], [Words value])
  | SelectOf {options, onChange} =>
      host (Select, [OnChange onChange],
            List.map (fn {label, value} =>
                        Host {tag = Option, properties = [Number value],
                              key = SOME value, children = [Words label]})
                     options)
  | Checkbox {checked, onChange} =>
      host (Input, [Kind "checkbox", Checked checked, OnChange onChange], [])
  | Radio {checked, onChange} =>
      host (Input, [Kind "radio", Checked checked, OnChange onChange], [])
  | Slider {min, max, step, value, onChange} =>
      host (Input, [Kind "range", Min min, Max max, Step step, Number value,
                    OnChange onChange], [])
  | ProgressBar progress => host (Div, [Width progress], [])
  | Spinner => host (Div, [ClassName "spinner"], [Words "Loading..."])
  | Modal {isOpen, onClose, children} =>
      if isOpen then
        host (Div, [ClassName "modal open"],
              [host (Div, [ClassName "overlay", OnClick onClose], [Words "X"]),
               host (Div, [ClassName "content"], children)])
      else host (Div, [ClassName "modal closed"], [])
  | Tooltip {isOpen, children, ...} =>
      if isOpen then
        host (Div, [ClassName "tooltip open"],
              [host (Div, [ClassName "arrow"], []),
               host (Div, [ClassName "content"], children)])
      else host (Div, [ClassName "tooltip closed"], [])

fun keyOf (Host {key, ...}) = key
  | keyOf _ = NONE

(* Links the fibers that make gives for the elements below parent, in order.
   make also takes the link to the fiber that stood in the element's place. *)
fun linkChildren (Fiber {child, ...}, elements, make) =
      let
        fun link (_, []) = ()
          | link (place, element :: rest) =
              case make element of
                NoFiber => ()
              | made as Fiber {sibling, ...} =>
                  (place := made; link (sibling, rest))
      in
        child := NoFiber;
        link (child, elements)
      end
  | linkChildren (NoFiber, _, _) = ()

(* A new fiber for element, and for those below it as far as its hosts
   reach. *)
fun mount (counts : counts, element, parent) =
  let
    val work =
      case element of
        Words text => TextWork (ref text)
      | Host {tag, properties, ...} =>
          HostWork {tag = tag, properties = ref properties}
      | Component component =>
          ComponentWork {component = ref component, states = ref NoState}
    val fiber = Fiber {work = work, key = keyOf element, parent = parent,
                       child = ref NoFiber, sibling = ref NoFiber}
  in
    tick (#mounted counts);
    (case element of
       Host {children, ...} =>
         linkChildren (fiber, children,
                       fn child => mount (counts, child, fiber))
     | _ => ());
    fiber
  end

(* The fibers with keys, in buckets by key. *)
val buckets = 8

fun bucketOf key = key mod buckets

fun keyedFibers first =
  let
    val table = Array.array (buckets, [])
    fun enter NoFiber = ()
      | enter (fiber as Fiber {key, sibling, ...}) =
          ((case key of
              SOME key =>
                let val bucket = bucketOf key in
                  Array.update (table, bucket,
                                (key, fiber) :: Array.sub (table, bucket))
                end
            | NONE => ());
           enter (!sibling))
  in
    enter first;
    table
  end

fun findKeyed (table, key) =
  let
    fun find [] = NoFiber
      | find ((other, fiber) :: rest) =
          if other = key then fiber else find rest
  in find (Array.sub (table, bucketOf key)) end

(* The fiber for element where [former] stood: the same one if its type is
   element's, with element's properties, or a new one. *)
fun reconcile (counts : counts, parent, former, element) =
  case former of
    NoFiber => mount (counts, element, parent)
  | Fiber {work, ...} =>
      (case (work, element) of
         (TextWork text, Words now) =>
           (if !text = now then ()
            else (tick (#textsChanged counts); text := now);
            tick (#kept counts);
            former)
       | (HostWork {tag, properties}, Host new) if tag = #tag new =>
           (properties := #properties new;
            tick (#kept counts);
            reconcileChildren (counts, former, #children new);
            former)
       | (ComponentWork {component, ...}, Component now)
         if sameComponent (now, !component) =>
           (component := now; tick (#kept counts); former)
       | _ => mount (counts, element, parent))

(* A child with a key takes the fiber of that key, and one without takes the
   fiber in its place if that has no key either. *)
and reconcileChildren (counts, parent, children) =
  case parent of
    NoFiber => ()
  | Fiber {child, ...} =>
      (case children of
         [] => child := NoFiber
       | [only] =>
           (case reconcile (counts, parent, !child, only) of
              NoFiber => ()
            | kept as Fiber {sibling, ...} =>
                (child := kept; sibling := NoFiber))
       | _ =>
           let
             val keyed = keyedFibers (!child)
             val inPlace = ref (!child)
             fun next element =
               let
                 val there = !inPlace
                 val former =
                   case (keyOf element, there) of
                     (SOME key, _) => findKeyed (keyed, key)
                   | (NONE, Fiber {key = NONE, ...}) => there
                   | (NONE, _) => NoFiber
               in
                 (case there of
                    Fiber {sibling, ...} => inPlace := !sibling
                  | NoFiber => ());
                 reconcile (counts, parent, former, element)
               end
           in linkChildren (parent, children, next) end)

(* Puts handler in place of id's. *)
fun register (handlers, id : id, handler) =
  handlers := (id, handler) :: List.filter (fn (other, _) => other <> id)
                                           (!handlers)

fun registerHandlers ({clicks, changes, ...} : root, properties) =
  case List.find (fn Id _ => true | _ => false) properties of
    SOME (Id id) =>
      List.app (fn OnClick handler => register (clicks, id, handler)
                 | OnChange handler => register (changes, id, handler)
                 | _ => ())
               properties
  | _ => ()

fun renderFiber (root : root, fiber) =
  case fiber of
    Fiber {work = ComponentWork {component, states}, child, ...} =>
      (tick (#rendered (#counts root));
       child := reconcile (#counts root, fiber, !child,
                           render ({root = root, place = ref states},
                                   !component)))
  | Fiber {work = HostWork {properties, ...}, ...} =>
      registerHandlers (root, !properties)
  | _ => ()

(* The next fiber in preorder that is not below fiber. *)
fun after NoFiber = NoFiber
  | after (Fiber {sibling, parent, ...}) =
      case !sibling of
        NoFiber => after parent
      | next => next

fun renderAll (_, NoFiber) = ()
  | renderAll (root, fiber as Fiber {child, ...}) =
      (renderFiber (root, fiber);
       renderAll (root, case !child of NoFiber => after fiber | next => next))

(* Applies the updates that wait and renders the tree if one changed a state,
   or if there is no tree yet. *)
fun work (root as {tree, waiting, counts, ...} : root) =
  let
    val updates = List.rev (!waiting)
    val () = waiting := []
    val isNew = case !tree of NoFiber => true | _ => false
    val changed =
      List.foldl (fn (update, changed) =>
                    (tick (#updates counts); update () orelse changed))
                 false updates
  in
    if isNew then tree := mount (counts, Component App, NoFiber) else ();
    if isNew orelse changed then renderAll (root, !tree) else ()
  end

fun spaces 0 = ""
  | spaces n = " " ^ spaces (n - 1)

fun quoted text = String.concat ["\"", text, "\""]

(* The text of a property after the tag's name; a handler has none. *)
fun propertyText property =
  case property of
    Id id => " id=" ^ quoted (idName id)
  | Kind kind => " type=" ^ quoted kind
  | Text text => " value=" ^ quoted text
  | Number n => " value=" ^ Int.toString n
  | Checked checked => " checked=" ^ (if checked then "true" else "false")
  | Min n => " min=" ^ Int.toString n
  | Max n => " max=" ^ Int.toString n
  | Step n => " step=" ^ Int.toString n
  | Width n => String.concat [" style={\"width\":\"", Int.toString n, "%\"}"]
  | ClassName name => " className=" ^ quoted name
  | OnClick _ => ""
  | OnChange _ => ""

(* The lines of fiber and of those below it, last first, ahead of lines. *)
fun print (NoFiber, _, lines) = lines
  | print (Fiber {work, child, ...}, level, lines) =
      case work of
        TextWork text =>
          if !text = "" then lines else (spaces level ^ !text) :: lines
      | ComponentWork _ => printAll (!child, level, lines)
      | HostWork {tag, properties} =>
          let
            val name = tagName tag
            val start =
              String.concat (spaces level :: "<" :: name
                             :: List.map propertyText (!properties))
          in
            case !child of
              NoFiber => (start ^ " />") :: lines
            | first =>
                String.concat [spaces level, "</", name, ">"]
                :: printAll (first, level + 1, (start ^ ">") :: lines)
          end

and printAll (NoFiber, _, lines) = lines
  | printAll (fiber as Fiber {sibling, ...}, level, lines) =
      printAll (!sibling, level, print (fiber, level, lines))

fun renderToString (root : root) =
  (work root;
   String.concatWith "\n" (List.rev (print (!(#tree root), 0, []))))

fun handler (handlers, id : id) =
  case List.find (fn (other, _) => other = id) (!handlers) of
    SOME (_, handler) => handler
  | NONE => General.unreachable ()

fun mix (sum, n) = sum * 0w31 + U32.fromInt n

fun mixText (sum, text) =
  let
    val size = String.size text
    fun from (i, sum) =
      if i = size then sum
      else from (i + 1, mix (sum, Char.ord (String.sub (text, i))))
  in from (0, sum) end

fun benchmark () =
  let
    val counts : counts = {rendered = ref 0, mounted = ref 0, kept = ref 0,
                           textsChanged = ref 0, updates = ref 0}
    fun round (n, sum) =
      let
        val root = {tree = ref NoFiber, waiting = ref [], clicks = ref [],
                    changes = ref [], counts = counts}
        val closed = renderToString root
        val () = handler (#clicks root, ToggleModal) ()
        val () = handler (#changes root, UpdateText)
                         (Entered "!!!!! some text !!!!!")
        val opened = renderToString root
        val sum = mix (mix (sum, String.size closed), String.size opened)
      in
        if n = rounds then mixText (mixText (sum, closed), opened)
        else round (n + 1, sum)
      end
    val sum = round (1, 0w0)
    val {rendered, mounted, kept, textsChanged, updates} = counts
    val sum = List.foldl (fn (count, sum) => mix (sum, !count)) sum
                         [rendered, mounted, kept, textsChanged, updates]
  in U32.toInt (U32.andb (sum, 0wx3fffffff)) end

fun repeat n =
  let val result = benchmark () in
    if n = 1 orelse result <> checkValue then result else repeat (n - 1)
  end

fun main () = repeat iterations
