(* feed: a list of posts of several kinds that is scrolled, of which only
   those in the window have elements.

   main () runs the benchmark [iterations] times and returns 252402718, the
   check value, or the first result that differs from it.  One iteration
   makes the posts, opens the page and plays a session to it: the feed is
   scrolled down and up again, and on the way posts are liked and unfolded
   and polls voted in. *)

val iterations = 1
val checkValue = 252402718

type choice = {label : string, votes : int}

datatype body =
    Note of {text : string, isUnfolded : bool}
  | Photo of {source : string, caption : string, height : int}
  | Poll of {question : string, choices : choice list, isClosed : bool}
  | Link of {title : string, site : string}
  | Shared of {remark : string, post : post}

(* A post; revision counts its changes, so two posts of one id are equal if
   their revisions are. *)
and post =
    PostOf of {id : int, revision : int, author : string, minutes : int,
               likes : int, isLiked : bool, body : body}

(* The feed; top is the position of the window over it, and starts holds the
   position of each post and of the end. *)
type state = {posts : post vector, starts : int vector, top : int}

datatype event =
    Scroll of int
  | Like of int
  | Unfold of int
  | Vote of int * int

datatype part =
    Feed of state
  | Post of {post : post, isNested : bool}
  | Author of {name : string, minutes : int}
  | NoteBody of {id : int, text : string, isUnfolded : bool}
  | PhotoBody of {source : string, caption : string, height : int}
  | PollBody of {id : int, question : string, choices : choice list,
                 isClosed : bool}
  | LinkBody of {title : string, site : string}
  | Actions of {id : int, likes : int, isLiked : bool}

val windowHeight = 400

(* How far around the window posts have elements. *)
val margin = 60

(* A note longer than this is folded. *)
val foldedSize = 40

(* The height of a post on the screen. *)
fun heightOf (PostOf {body, ...}) =
  56 + (case body of
          Note {text, isUnfolded} =>
            if isUnfolded then 16 * (1 + String.size text div foldedSize)
            else 16
        | Photo {height, ...} => height + 16
        | Poll {choices, ...} => 16 + 20 * List.length choices
        | Link _ => 32
        | Shared {post, ...} => 16 + heightOf post)

fun startsOf posts =
  Vector.fromList
    (List.rev
       (Vector.foldl (fn (post, starts) =>
                        (List.hd starts + heightOf post) :: starts)
                     [0] posts))

(* The first post that ends below position, by halves. *)
fun postAt (starts, position) =
  let
    fun search (low, high) =
      if low >= high then low
      else
        let val middle = (low + high) div 2 in
          if Vector.sub (starts, middle + 1) > position then
            search (low, middle)
          else search (middle + 1, high)
        end
  in search (0, Vector.length starts - 2) end

fun liked (PostOf {id, revision, author, minutes, likes, isLiked, body}) =
  PostOf {id = id, revision = revision + 1, author = author,
          minutes = minutes, isLiked = not isLiked, body = body,
          likes = if isLiked then likes - 1 else likes + 1}

fun withBody (PostOf {id, revision, author, minutes, likes, isLiked, ...},
              body) =
  PostOf {id = id, revision = revision + 1, author = author,
          minutes = minutes, likes = likes, isLiked = isLiked, body = body}

fun unfolded (post as PostOf {body, ...}) =
  case body of
    Note {text, isUnfolded} =>
      withBody (post, Note {text = text, isUnfolded = not isUnfolded})
  | _ => post

fun voted (post as PostOf {body, ...}, choice) =
  case body of
    Poll {question, choices, isClosed = false} =>
      let
        fun vote (_, []) = []
          | vote (place, (this as {label, votes}) :: rest) =
              if place = 0 then {label = label, votes = votes + 1} :: rest
              else this :: vote (place - 1, rest)
      in
        withBody (post, Poll {question = question, isClosed = true,
                              choices = vote (choice, choices)})
      end
  | _ => post

(* The posts have the numbers from firstId on; the numbers below are the keys
   of the space over and under the window. *)
val firstId = 2

fun update (event, {posts, starts, top} : state) : state =
  let
    fun change (id, f) =
      let
        val place = id - firstId
        val posts = Vector.update (posts, place, f (Vector.sub (posts, place)))
      in {posts = posts, starts = startsOf posts, top = top} end
  in
    case event of
      Scroll distance =>
        let
          val bottom = Vector.sub (starts, Vector.length posts) - windowHeight
        in
          {posts = posts, starts = starts,
           top = Int.max (0, Int.min (bottom, top + distance))}
        end
    | Like id => change (id, liked)
    | Unfold id => change (id, unfolded)
    | Vote (id, choice) => change (id, fn post => voted (post, choice))
  end

fun space (key, height) =
  Host {key = Key key, tag = Division, attributes = [Height height],
        handlers = [], children = []}

fun feed ({posts, starts, top} : state) =
  let
    val first = postAt (starts, top - margin)
    val last = postAt (starts, top + windowHeight + margin)
    fun shown place =
      let val post as PostOf {id, ...} = Vector.sub (posts, place) in
        Part (Key id, Post {post = post, isNested = false})
      end
  in
    host (Division, [Class "feed"],
      space (0, Vector.sub (starts, first))
      :: List.tabulate (last - first + 1, fn i => shown (first + i))
      @ [space (1, Vector.sub (starts, Vector.length posts)
                   - Vector.sub (starts, last + 1))])
  end

fun post (PostOf {id, author, minutes, likes, isLiked, body, ...}, isNested) =
  let
    val head = Part (Place, Author {name = author, minutes = minutes})
    val middle =
      case body of
        Note {text, isUnfolded} =>
          [Part (Place, NoteBody {id = id, text = text,
                                  isUnfolded = isUnfolded})]
      | Photo photo => [Part (Place, PhotoBody photo)]
      | Poll {question, choices, isClosed} =>
          [Part (Place, PollBody {id = id, question = question,
                                  choices = choices, isClosed = isClosed})]
      | Link link => [Part (Place, LinkBody link)]
      | Shared {remark, post} =>
          [host (Paragraph, [Class "remark"], [Text remark]),
           Part (Place, Post {post = post, isNested = true})]
    val actions =
      if isNested then []
      else [Part (Place, Actions {id = id, likes = likes, isLiked = isLiked})]
  in
    host (Division, [Class (if isNested then "nested post" else "post")],
          head :: middle @ actions)
  end

(* The time since a post was made. *)
fun age minutes =
  if minutes < 60 then Int.toString minutes ^ " min"
  else Int.toString (minutes div 60) ^ " h"

fun note {id, text, isUnfolded} =
  if String.size text <= foldedSize then
    host (Paragraph, [Class "note"], [Text text])
  else
    host (Paragraph, [Class "note"],
      [Text (if isUnfolded then text
             else String.substring (text, 0, foldedSize)),
       control (Anchor, [Class "fold"], OnClick (Unfold id),
                [Text (if isUnfolded then "less" else "more")])])

fun poll {id, question, choices, isClosed} =
  let
    val total = List.foldl (fn ({votes, ...} : choice, sum) => votes + sum) 0
                           choices
    fun choice (_, []) = []
      | choice (place, {label, votes} :: rest) =
          (if isClosed then
             host (Item, [Class "result"],
               [Text label,
                host (Span, [Class "share"],
                      [Text (Int.toString (100 * votes div total) ^ "%")])])
           else
             host (Item, [Class "choice"],
               [control (Button, [], OnClick (Vote (id, place)),
                         [Text label])]))
          :: choice (place + 1, rest)
  in
    host (Division, [Class "poll"],
      [host (Paragraph, [], [Text question]),
       host (List, [], choice (0, choices))])
  end

fun render part =
  case part of
    Feed state => feed state
  | Post {post = shown, isNested} => post (shown, isNested)
  | Author {name, minutes} =>
      host (Header, [Class "author"],
        [host (Strong, [], [Text name]),
         host (Span, [Class "age"], [Text (age minutes)])])
  | NoteBody body => note body
  | PhotoBody {source, caption, height} =>
      host (Division, [Class "photo"],
        [host (Image, [Source source, Height height], []),
         host (Paragraph, [Class "caption"], [Text caption])])
  | PollBody body => poll body
  | LinkBody {title, site} =>
      host (Anchor, [Class "link"],
        [host (Strong, [], [Text title]),
         host (Span, [Class "site"], [Text site])])
  | Actions {id, likes, isLiked} =>
      host (Footer, [Class "actions"],
        [control (Button, [Class (if isLiked then "liked" else "like")],
                  OnClick (Like id), [Text "Like"]),
         host (Span, [Class "likes"], [Text (Int.toString likes)])])

fun sameChoices (shown, choices) =
  case (shown, choices) of
    ([], []) => true
  | ((a : choice) :: shown, (b : choice) :: choices) =>
      #votes a = #votes b andalso #label a = #label b
      andalso sameChoices (shown, choices)
  | _ => false

fun likeness isSame = if isSame then Same else Changed

fun compare (shown, part) =
  case (shown, part) of
    (Feed _, Feed _) => Changed
  | (Post {post = PostOf a, ...}, Post {post = PostOf b, ...}) =>
      likeness (#id a = #id b andalso #revision a = #revision b)
  | (Author a, Author b) =>
      likeness (#minutes a = #minutes b andalso #name a = #name b)
  | (NoteBody a, NoteBody b) =>
      likeness (#id a = #id b andalso #isUnfolded a = #isUnfolded b
                andalso #text a = #text b)
  | (PhotoBody a, PhotoBody b) =>
      likeness (#height a = #height b andalso #source a = #source b
                andalso #caption a = #caption b)
  | (PollBody a, PollBody b) =>
      likeness (#id a = #id b andalso #isClosed a = #isClosed b
                andalso #question a = #question b
                andalso sameChoices (#choices a, #choices b))
  | (LinkBody a, LinkBody b) =>
      likeness (#title a = #title b andalso #site a = #site b)
  | (Actions a, Actions b) =>
      likeness (#id a = #id b andalso #likes a = #likes b
                andalso #isLiked a = #isLiked b)
  | _ => Another

val authors = vector ["Ada", "Bruno", "Chandra", "Dmitri", "Elena"]
val notes = vector
  ["The ferry runs again from Monday.",
   "We repaired the old mill over the weekend, and the wheel turns as it \
   \did a hundred years ago.",
   "Does anyone have a ladder to lend?",
   "Three things I learned from keeping bees: be slow, be calm, and never \
   \open the hive in the rain."]

(* The post of number id, whose kind and content follow from the number. *)
fun newPost id =
  let
    val n = id - firstId
    val body =
      case n mod 6 of
        0 => Note {text = Vector.sub (notes, n div 6 mod 4),
                   isUnfolded = false}
      | 1 => Photo {source = "photo" ^ Int.toString n,
                    caption = "Harbor at dawn", height = 80 + n mod 3 * 30}
      | 2 => Note {text = Vector.sub (notes, (n div 6 + 1) mod 4),
                   isUnfolded = false}
      | 3 => Poll {question = "Where do we meet?", isClosed = false,
                   choices = [{label = "Library", votes = n mod 7},
                              {label = "Harbor", votes = n mod 5},
                              {label = "Market", votes = n mod 4}]}
      | 4 => Link {title = "Tide tables", site = "harbor.example"}
      | _ => Shared {remark = "Worth a look", post = newPost (id - 4)}
  in
    PostOf {id = id, revision = 0, author = Vector.sub (authors, n mod 5),
            minutes = 7 * n, likes = n * n mod 23, isLiked = false,
            body = body}
  end

(* What the user does to the child of the feed at place: like has the place of
   the actions within the post too, and vote the choice. *)
fun like (place, actions) = On ([place, actions, 0], Click)
fun fold place = On ([place, 1, 1], Click)
fun vote (place, choice) = On ([place, 1, 1, choice, 0], Click)

val session : event step list =
  [like (1, 2), Send (Scroll 80), fold 3, Send (Scroll 80), Send (Scroll 80),
   Send (Scroll 80), Send (Scroll 80), like (3, 2), Send (Scroll 80),
   Send (Scroll 80), like (2, 3), Send (Scroll 80), Send (Scroll 80), fold 2,
   Send (Scroll 80), Send (Scroll 80), like (3, 2), Send (Scroll 80),
   Send (Scroll 80), like (2, 2), Send (Scroll 80), Send (Scroll 80),
   like (3, 2), Send (Scroll 80), Send (Scroll 80), like (3, 3),
   Send (Scroll 80), Send (Scroll 80), like (2, 2), Send (Scroll 80),
   Send (Scroll 80), like (3, 2), Send (Scroll 80), Send (Scroll 80), fold 2,
   Send (Scroll 80), Send (Scroll 80), vote (2, 0), Send (Scroll 80),
   Send (Scroll 80), like (3, 3), Send (Scroll 80), Send (Scroll 80), fold 2,
   Send (Scroll 80), Send (Scroll 80), Send (Scroll 80), Send (Scroll 80),
   like (3, 2), Send (Scroll 80), Send (Scroll 80), vote (3, 0),
   Send (Scroll 80), Send (Scroll 2000), like (2, 2), Send (Scroll ~160),
   Send (Scroll ~160), Send (Scroll ~160), vote (3, 0), Send (Scroll ~160),
   Send (Scroll ~160), fold 2, Send (Scroll ~160), Send (Scroll ~160),
   like (2, 2), Send (Scroll ~160), Send (Scroll ~160), fold 3,
   Send (Scroll ~160), Send (Scroll ~160), like (3, 2), Send (Scroll ~160),
   Send (Scroll ~160), like (3, 2), Send (Scroll ~160), Send (Scroll ~160),
   fold 2, Send (Scroll ~160), Send (Scroll ~160), like (3, 3),
   Send (Scroll ~160), Send (Scroll ~9999), like (1, 2)]

val postCount = 48

fun newFeed () : state =
  let val posts = Vector.tabulate (postCount, fn i => newPost (firstId + i)) in
    {posts = posts, starts = startsOf posts, top = 0}
  end

val program = {page = Feed, update = update, render = render,
               compare = compare}

fun main () =
  repeat (fn () => play (program, newFeed (), session, 1),
          checkValue, iterations)
