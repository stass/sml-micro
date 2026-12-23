(* components: user interfaces of components.  The view of a state is a tree
   of elements made afresh for each state; [replace] compares it with the last
   one and applies the changes to a document, moving children by React's rule.
   This file stands ahead of each program that uses it.

   A program gives two types: ['part], a component with its properties, and
   ['event], what the user can do. *)

(* The document: a tree of nodes that is changed in place, as a browser's is.
   The children of an element are a list linked both ways. *)

datatype tag =
    Anchor | Button | Cell | Division | Footer | Header | Heading | Image
  | Input | Item | Label | List | Paragraph | Row | Span | Strong | Table

datatype attribute =
    Class of string
  | Value of string
  | Source of string
  | Checked of bool
  | Height of int

datatype node =
    Nothing
  | Node of {content : content, previous : node ref, next : node ref}

and content =
    Characters of string ref
  | Element of {tag : tag, attributes : attribute list ref, first : node ref,
                last : node ref}

fun newNode content =
  Node {content = content, previous = ref Nothing, next = ref Nothing}

fun newElement (tag, attributes) =
  newNode (Element {tag = tag, attributes = ref attributes,
                    first = ref Nothing, last = ref Nothing})

fun newText text = newNode (Characters (ref text))

(* Takes node out of parent's children. *)
fun unlink (parent, node) =
  case (parent, node) of
    (Node {content = Element {first, last, ...}, ...},
     Node {previous, next, ...}) =>
      ((case !previous of
          Nothing => first := !next
        | Node {next = link, ...} => link := !next);
       (case !next of
          Nothing => last := !previous
        | Node {previous = link, ...} => link := !previous))
  | _ => General.unreachable ()

(* Puts node, which stands nowhere, ahead of follower among parent's children,
   or at their end if follower is Nothing. *)
fun link (parent, node, follower) =
  case (parent, node) of
    (Node {content = Element {first, last, ...}, ...},
     Node {previous, next, ...}) =>
      let
        val leader =
          case follower of
            Nothing => !last
          | Node {previous, ...} => !previous
      in
        previous := leader;
        next := follower;
        (case leader of
           Nothing => first := node
         | Node {next, ...} => next := node);
        (case follower of
           Nothing => last := node
         | Node {previous, ...} => previous := node)
      end
  | _ => General.unreachable ()

(* A number for the name of an attribute. *)
fun nameNumber attribute =
  case attribute of
    Class _ => 0w1
  | Value _ => 0w2
  | Source _ => 0w3
  | Checked _ => 0w4
  | Height _ => 0w5

fun sameName (a, b) = nameNumber a = nameNumber b

fun sameAttribute (a, b) =
  case (a, b) of
    (Class a, Class b) => a = b
  | (Value a, Value b) => a = b
  | (Source a, Source b) => a = b
  | (Checked a, Checked b) => a = b
  | (Height a, Height b) => a = b
  | _ => false

fun setText (node, text) =
  case node of
    Node {content = Characters characters, ...} => characters := text
  | _ => General.unreachable ()

fun removeAttribute (node, attribute) =
  case node of
    Node {content = Element {attributes, ...}, ...} =>
      attributes := List.filter (fn other => not (sameName (other, attribute)))
                                (!attributes)
  | _ => General.unreachable ()

fun setAttribute (node, attribute) =
  (removeAttribute (node, attribute);
   case node of
     Node {content = Element {attributes, ...}, ...} =>
       attributes := attribute :: !attributes
   | _ => General.unreachable ())

(* Elements. *)

(* What tells an element from its siblings: its place among them, or a number
   that it keeps wherever it goes. *)
datatype key = Place | Key of int

fun sameKey (Place, Place) = true
  | sameKey (Key a, Key b) = a = b
  | sameKey _ = false

(* What an element does with an event of the document. *)
datatype 'event handler =
    OnClick of 'event
  | OnDoubleClick of 'event
  | OnEscape of 'event
  | OnEnter of string -> 'event

datatype ('part, 'event) element =
    Text of string
  | Host of {key : key, tag : tag, attributes : attribute list,
             handlers : 'event handler list,
             children : ('part, 'event) element list}
  | Part of key * 'part

(* A host without a key and without handlers. *)
fun host (tag, attributes, children) =
  Host {key = Place, tag = tag, attributes = attributes, handlers = [],
        children = children}

(* A host with one handler. *)
fun control (tag, attributes, handler, children) =
  Host {key = Place, tag = tag, attributes = attributes, handlers = [handler],
        children = children}

(* What a part is to the part that stood in its place: the same with the same
   properties, so its view is kept; the same with others; or another
   component. *)
datatype likeness = Same | Changed | Another

(* What a program counts of its work: the elements that were shown or compared,
   the comparisons, the parts that were the same, the nodes that were
   inserted, moved and removed, and the texts and attributes that changed. *)
type counts = int array

val elements = 0
val compared = 1
val skipped = 2
val inserted = 3
val moved = 4
val removed = 5
val textsChanged = 6
val attributesChanged = 7

fun newCounts () : counts = Array.array (8, 0)

fun count (counts : counts, which) =
  Array.update (counts, which, Array.sub (counts, which) + 1)

type ('part, 'event) view =
  {render : 'part -> ('part, 'event) element,
   compare : 'part * 'part -> likeness,
   counts : counts}

(* An element that is shown, with the node that shows it. *)
datatype ('part, 'event) shown =
    ShownText of {text : string, node : node}
  | ShownHost of {key : key, tag : tag, attributes : attribute list,
                  handlers : 'event handler list,
                  children : ('part, 'event) shown list, node : node}
  | ShownPart of {key : key, part : 'part, child : ('part, 'event) shown}

fun nodeOf shown =
  case shown of
    ShownText {node, ...} => node
  | ShownHost {node, ...} => node
  | ShownPart {child, ...} => nodeOf child

fun keyOf element =
  case element of
    Text _ => Place
  | Host {key, ...} => key
  | Part (key, _) => key

fun shownKey shown =
  case shown of
    ShownText _ => Place
  | ShownHost {key, ...} => key
  | ShownPart {key, ...} => key

fun insert (counts : counts, parent, shown, follower) =
  (count (counts, inserted); link (parent, nodeOf shown, follower))

fun remove (counts : counts, parent) shown =
  (count (counts, removed); unlink (parent, nodeOf shown))

(* Shows element anew, in nodes that stand nowhere yet. *)
fun show (view : ('part, 'event) view, element : ('part, 'event) element)
    : ('part, 'event) shown =
  case element of
    Text text => ShownText {text = text, node = newText text}
  | Host {key, tag, attributes, handlers, children} =>
      let
        val node = newElement (tag, attributes)
        fun showChild child =
          let val shown = mount (view, child) in
            insert (#counts view, node, shown, Nothing);
            shown
          end
      in
        ShownHost {key = key, tag = tag, attributes = attributes,
                   handlers = handlers, children = List.map showChild children,
                   node = node}
      end
  | Part (key, part) =>
      ShownPart {key = key, part = part,
                 child = mount (view, #render view part)}

(* Shows an element that nothing was compared with. *)
and mount (view, element) =
  (count (#counts view, elements); show (view, element))

(* Changes the attributes of node from old to new. *)
fun changeAttributes (counts : counts, node, old, new) =
  let
    fun change attribute =
      if List.exists (fn other => sameAttribute (other, attribute)) old then ()
      else (count (counts, attributesChanged); setAttribute (node, attribute))
    fun drop attribute =
      if List.exists (fn other => sameName (other, attribute)) new then ()
      else (count (counts, attributesChanged);
            removeAttribute (node, attribute))
  in
    List.app change new;
    List.app drop old
  end

(* The children that are shown and not matched yet, each with its place, in
   buckets by key; one without a key goes by its place. *)

fun bucketOf (table, key, place) =
  (case key of Key n => n | Place => place) mod Array.length table

fun tableOf (shown, place) =
  let
    val table = Array.array (List.length shown, [])
    fun enter (_, []) = ()
      | enter (place, child :: rest) =
          let val bucket = bucketOf (table, shownKey child, place) in
            Array.update (table, bucket,
                          (place, child) :: Array.sub (table, bucket));
            enter (place + 1, rest)
          end
  in
    enter (place, shown);
    table
  end

(* Takes the child for key at place out of table. *)
fun take (table, key, place) =
  let
    val bucket = bucketOf (table, key, place)
    fun wanted (there, child) =
      case (key, shownKey child) of
        (Place, Place) => there = place
      | keys => sameKey keys
    fun search (_, []) = NONE
      | search (passed, entry :: rest) =
          if wanted entry then
            (Array.update (table, bucket, List.revAppend (passed, rest));
             SOME entry)
          else search (entry :: passed, rest)
  in search ([], Array.sub (table, bucket)) end

(* Shows element by changes to what shows old, or tells by NONE that the two
   are not of one kind.  parent is the element that old stands in. *)
fun change (view : ('part, 'event) view, parent, old : ('part, 'event) shown,
            element : ('part, 'event) element)
    : ('part, 'event) shown option =
  (count (#counts view, elements);
   count (#counts view, compared);
   case (old, element) of
     (ShownText {text = shown, node}, Text text) =>
       if text = shown then SOME old
       else (count (#counts view, textsChanged);
             setText (node, text);
             SOME (ShownText {text = text, node = node}))
   | (ShownHost shown, Host new) if #tag shown = #tag new =>
       let val node = #node shown in
         changeAttributes (#counts view, node, #attributes shown,
                           #attributes new);
         SOME (ShownHost {key = #key new, tag = #tag new,
                          attributes = #attributes new,
                          handlers = #handlers new, node = node,
                          children = changeChildren (view, node,
                                                     #children shown,
                                                     #children new)})
       end
   | (ShownPart {part = shown, child, ...}, Part (key, part)) =>
       (case #compare view (shown, part) of
          Same => (count (#counts view, skipped); SOME old)
        | Changed =>
            SOME (ShownPart {key = key, part = part,
                             child = replace (view, parent, child,
                                              #render view part)})
        | Another => NONE)
   | _ => NONE)

(* Shows element where old stands. *)
and replace (view, parent, old, element) =
  case change (view, parent, old, element) of
    SOME shown => shown
  | NONE =>
      let val shown = show (view, element) in
        insert (#counts view, parent, shown, nodeOf old);
        remove (#counts view, parent) old;
        shown
      end

(* Shows the elements new where the children old of parent stand, in two
   passes as React does.  The first goes along both lists while their keys
   agree; once no old child is left, the rest are new.  The second finds the
   old child of each element that is left by its key.  A child stays in its
   place if it stood behind every one that stayed before it, and moves
   otherwise. *)
and changeChildren (view, parent, old, new) =
  let
    val counts = #counts view

    (* The children to show, last first, each with whether it stays, from
       those that are done and the elements from place on.  last is the
       place that the last child to stay had. *)
    fun choose (_, [], _, _, chosen) = chosen
      | choose (table, element :: rest, place, last, chosen) =
          case take (table, keyOf element, place) of
            NONE => choose (table, rest, place + 1, last,
                            (mount (view, element), NONE) :: chosen)
          | SOME (there, child) =>
              (case change (view, parent, child, element) of
                 NONE =>
                   (remove (counts, parent) child;
                    choose (table, rest, place + 1, last,
                            (show (view, element), NONE) :: chosen))
               | SOME shown =>
                   choose (table, rest, place + 1, Int.max (last, there),
                           (shown, SOME (there >= last)) :: chosen))

    (* Puts the chosen children, last first, ahead of follower and of the
       children that are done. *)
    fun settle ([], _, done) = done
      | settle ((shown, was) :: rest, follower, done) =
          let val node = nodeOf shown in
            (case was of
               SOME true => ()
             | SOME false =>
                 (count (counts, moved);
                  unlink (parent, node);
                  link (parent, node, follower))
             | NONE => insert (counts, parent, shown, follower));
            settle (rest, node, shown :: done)
          end

    fun along (old, [], _, done) =
          (List.app (remove (counts, parent)) old; List.rev done)
      | along ([], element :: new, place, done) =
          let val shown = mount (view, element) in
            insert (counts, parent, shown, Nothing);
            along ([], new, place + 1, shown :: done)
          end
      | along (child :: old, element :: new, place, done)
        if sameKey (shownKey child, keyOf element) =
          along (old, new, place + 1,
                 replace (view, parent, child, element) :: done)
      | along (old, new, place, done) =
          let
            val table = tableOf (old, place)
            val chosen = choose (table, new, place, place, [])
          in
            Array.app (List.app (fn (_, child) =>
                                   remove (counts, parent) child))
                      table;
            List.revAppend (done, settle (chosen, Nothing, []))
          end
  in along (old, new, 0, []) end

(* The handlers of the element that path leads to from shown, a child's place
   for each host on the way. *)
fun handlersAt (shown, path) =
  case (shown, path) of
    (ShownPart {child, ...}, _) => handlersAt (child, path)
  | (ShownHost {handlers, ...}, []) => handlers
  | (ShownHost {children, ...}, place :: rest) =>
      handlersAt (List.nth (children, place), rest)
  | (ShownText _, _) => []

(* What the user does to an element of the document. *)
datatype gesture = Click | DoubleClick | Escape | Enter of string

(* The event of gesture on the element that path leads to; the element must
   have a handler for it. *)
fun eventOf (shown, path, gesture) =
  let
    fun first [] = General.unreachable ()
      | first (handler :: rest) =
          case (handler, gesture) of
            (OnClick event, Click) => event
          | (OnDoubleClick event, DoubleClick) => event
          | (OnEscape event, Escape) => event
          | (OnEnter event, Enter text) => event text
          | _ => first rest
  in first (handlersAt (shown, path)) end

(* A checksum of a document and of what it took to change it. *)

fun mix (sum, n) = sum * 0w31 + U32.fromInt n

fun mixText (sum, text) =
  let
    val size = String.size text
    fun from (i, sum) =
      if i = size then sum
      else from (i + 1, mix (sum, Char.ord (String.sub (text, i))))
  in from (0, sum) end

fun tagNumber tag =
  case tag of
    Anchor => 1
  | Button => 2
  | Cell => 3
  | Division => 4
  | Footer => 5
  | Header => 6
  | Heading => 7
  | Image => 8
  | Input => 9
  | Item => 10
  | Label => 11
  | List => 12
  | Paragraph => 13
  | Row => 14
  | Span => 15
  | Strong => 16
  | Table => 17

(* An attribute's name and value as a number, whatever its place among an
   element's attributes. *)
fun attributeSum attribute =
  let val name = nameNumber attribute in
    case attribute of
      Class text => mixText (name, text)
    | Value text => mixText (name, text)
    | Source text => mixText (name, text)
    | Checked checked => mix (name, if checked then 1 else 0)
    | Height n => mix (name, n)
  end

(* Mixes node, those below it and those behind it into sum. *)
fun mixDocument (sum, node) =
  case node of
    Nothing => mix (sum, 0)
  | Node {content, next, ...} =>
      let
        val sum =
          case content of
            Characters text => mixText (mix (sum, 18), !text)
          | Element {tag, attributes, first, ...} =>
              let
                val sum = mix (sum, tagNumber tag)
                val sum = List.foldl (fn (attribute, sum) =>
                                        sum + attributeSum attribute)
                                     sum (!attributes)
              in mixDocument (sum, !first) end
      in mixDocument (sum, !next) end

fun mixCounts (sum, counts : counts) =
  Array.foldl (fn (n, sum) => mix (sum, n)) sum counts

(* A page: its program, whose state an event changes, and its document. *)

type ('state, 'part, 'event) program =
  {page : 'state -> 'part, update : 'event * 'state -> 'state,
   render : 'part -> ('part, 'event) element,
   compare : 'part * 'part -> likeness}

(* A step of a session: what the user does to the element that a path leads
   to, or an event that comes from no element. *)
datatype 'event step = On of int list * gesture | Send of 'event

(* The document is summed after every seventh step, so that the sums take a
   small part of the time and in some round follow each step of a session. *)
val stepsToSum = 7

(* Opens the page of a state in an empty document and plays session to it
   [rounds] times.  Gives a checksum of the sums of the document and of the
   counts. *)
fun play ({page, update, render, compare}
            : ('state, 'part, 'event) program,
          state : 'state, session : 'event step list, rounds) =
  let
    val counts = newCounts ()
    val view = {render = render, compare = compare, counts = counts}
    val document = newElement (Division, [])
    val shown = mount (view, Part (Place, page state))
    fun go ([], state, shown, left, wait, sum) =
          if left = 1 then sum
          else go (session, state, shown, left - 1, wait, sum)
      | go (step :: rest, state, shown, left, wait, sum) =
          let
            val event =
              case step of
                On (path, gesture) => eventOf (shown, path, gesture)
              | Send event => event
            val state = update (event, state)
            val shown = replace (view, document, shown,
                                 Part (Place, page state))
          in
            if wait = 1 then
              go (rest, state, shown, left, stepsToSum,
                  mixDocument (sum, document))
            else go (rest, state, shown, left, wait - 1, sum)
          end
  in
    insert (counts, document, shown, Nothing);
    let val sum = go (session, state, shown, rounds, stepsToSum, 0w0) in
      U32.toInt (U32.andb (mixCounts (sum, counts), 0wx3fffffff))
    end
  end

(* The result of play, repeated [iterations] times as long as it is
   checkValue. *)
fun repeat (benchmark, checkValue : int, iterations) =
  let val result = benchmark () in
    if iterations = 1 orelse result <> checkValue then result
    else repeat (benchmark, checkValue, iterations - 1)
  end
