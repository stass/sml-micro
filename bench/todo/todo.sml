(* todo: a list of things to do, after the specification of TodoMVC.

   main () runs the benchmark [iterations] times and returns 63761917, the
   check value, or the first result that differs from it.  One iteration
   opens the page and plays a session to it [rounds] times, each step an
   action on an element of the document: entries are added, completed,
   edited, filtered and cleared. *)

val iterations = 1
val rounds = 6
val checkValue = 63761917

type todo = {id : int, title : string, isDone : bool}

datatype filter = All | Active | Completed

type state = {todos : todo list, nextId : int, filter : filter,
              editing : int option}

datatype event =
    Add of string
  | Toggle of int
  | ToggleAll
  | Destroy of int
  | Edit of int
  | Save of int * string
  | Cancel
  | Show of filter
  | ClearCompleted

datatype part =
    Page of state
  | Entry
  | Todo of {todo : todo, isEdited : bool}
  | Summary of {active : int, hasCompleted : bool, filter : filter}

(* text without the spaces at its ends. *)
fun trim text =
  let
    fun isSpace i = String.sub (text, i) = #" "
    fun start (first, last) =
      if first < last andalso isSpace first then start (first + 1, last)
      else first
    fun finish (first, last) =
      if first < last andalso isSpace (last - 1) then finish (first, last - 1)
      else last
    val first = start (0, String.size text)
    val last = finish (first, String.size text)
  in String.substring (text, first, last - first) end

fun update (event, state as {todos, nextId, filter, editing} : state) : state =
  let
    fun withTodos todos =
      {todos = todos, nextId = nextId, filter = filter, editing = NONE}
    fun change (id, f) =
      withTodos (List.map (fn todo => if #id todo = id then f todo else todo)
                          todos)
    fun without id = withTodos (List.filter (fn todo => #id todo <> id) todos)
  in
    case event of
      Add text =>
        (case trim text of
           "" => state
         | title =>
             {todos = todos @ [{id = nextId, title = title, isDone = false}],
              nextId = nextId + 1, filter = filter, editing = NONE})
    | Toggle id =>
        change (id, fn {id, title, isDone} =>
                      {id = id, title = title, isDone = not isDone})
    | ToggleAll =>
        let val isDone = List.exists (fn todo => not (#isDone todo)) todos in
          withTodos (List.map (fn {id, title, ...} =>
                                 {id = id, title = title, isDone = isDone})
                              todos)
        end
    | Destroy id => without id
    | Edit id =>
        {todos = todos, nextId = nextId, filter = filter, editing = SOME id}
    | Save (id, text) =>
        (case trim text of
           "" => without id
         | title => change (id, fn {id, isDone, ...} =>
                                  {id = id, title = title, isDone = isDone}))
    | Cancel => withTodos todos
    | Show filter =>
        {todos = todos, nextId = nextId, filter = filter, editing = NONE}
    | ClearCompleted =>
        withTodos (List.filter (fn todo => not (#isDone todo)) todos)
  end

fun isShown (filter, isDone) =
  case filter of
    All => true
  | Active => not isDone
  | Completed => isDone

fun page ({todos, filter, editing, ...} : state) =
  let
    val total = List.length todos
    val active = List.foldl (fn (todo, n) => if #isDone todo then n else n + 1)
                            0 todos
    fun isEditing id =
      case editing of SOME edited => edited = id | NONE => false
    fun item (todo as {id, ...} : todo) =
      Part (Key id, Todo {todo = todo, isEdited = isEditing id})
    val entry = Part (Place, Entry)
    val below =
      if total = 0 then []
      else
        [host (Division, [Class "main"],
           [control (Input, [Class "toggle-all", Checked (active = 0)],
                    OnClick ToggleAll, []),
            host (List, [Class "todo-list"],
                  List.map item
                    (List.filter (fn todo => isShown (filter, #isDone todo))
                                 todos))]),
         Part (Place, Summary {active = active, hasCompleted = active < total,
                               filter = filter})]
  in host (Division, [Class "todoapp"], entry :: below) end

fun summary {active, hasCompleted, filter} =
  let
    fun link (label, to) =
      host (Item, [],
        [control (Anchor, if to = filter then [Class "selected"] else [],
                 OnClick (Show to), [Text label])])
    val left =
      host (Span, [Class "todo-count"],
        [host (Strong, [], [Text (Int.toString active)]),
         Text (if active = 1 then " item left" else " items left")])
    val filters =
      host (List, [Class "filters"],
        [link ("All", All), link ("Active", Active),
         link ("Completed", Completed)])
  in
    host (Footer, [Class "footer"],
      if hasCompleted then
        [left, filters,
         control (Button, [Class "clear-completed"], OnClick ClearCompleted,
                 [Text "Clear completed"])]
      else [left, filters])
  end

fun item {todo = {id, title, isDone}, isEdited} =
  host (Item, if isEdited then [Class "editing"]
              else if isDone then [Class "completed"]
              else [],
    host (Division, [Class "view"],
      [control (Input, [Class "toggle", Checked isDone], OnClick (Toggle id),
               []),
       control (Label, [], OnDoubleClick (Edit id), [Text title]),
       control (Button, [Class "destroy"], OnClick (Destroy id), [])])
    :: (if isEdited then
          [Host {key = Place, tag = Input,
                 attributes = [Class "edit", Value title],
                 handlers = [OnEnter (fn text => Save (id, text)),
                             OnEscape Cancel],
                 children = []}]
        else []))

fun render part =
  case part of
    Page state => page state
  | Entry =>
      host (Header, [Class "header"],
        [host (Heading, [], [Text "todos"]),
         control (Input, [Class "new-todo"], OnEnter Add, [])])
  | Todo todo => item todo
  | Summary properties => summary properties

fun compare (shown, part) =
  case (shown, part) of
    (Page _, Page _) => Changed
  | (Entry, Entry) => Same
  | (Todo {todo = shown, isEdited = was}, Todo {todo, isEdited}) =>
      if #id shown = #id todo andalso #isDone shown = #isDone todo
         andalso was = isEdited andalso #title shown = #title todo
      then Same else Changed
  | (Summary shown, Summary summary) =>
      if #active shown = #active summary
         andalso #hasCompleted shown = #hasCompleted summary
         andalso #filter shown = #filter summary
      then Same else Changed
  | _ => Another

(* The elements that the session acts on, as paths in the document. *)
val entry = [0, 1]
val toggleAll = [1, 0]
fun toggleOf place = [1, 1, place, 0, 0]
fun titleOf place = [1, 1, place, 0, 1]
fun destroyOf place = [1, 1, place, 0, 2]
fun editorOf place = [1, 1, place, 1]
val showAll = [2, 1, 0, 0]
val showActive = [2, 1, 1, 0]
val showCompleted = [2, 1, 2, 0]
val clearCompleted = [2, 2]

val session : event step list =
  [On (entry, Enter "  water the plants "),
   On (entry, Enter "call the plumber"), On (entry, Enter "   "),
   On (entry, Enter "buy bread and milk"),
   On (entry, Enter "return the library books"), On (toggleOf 1, Click),
   On (entry, Enter " sweep the stairs"), On (entry, Enter "mend the gate "),
   On (entry, Enter "write to Anna"), On (toggleOf 3, Click),
   On (toggleOf 1, Click), On (titleOf 2, DoubleClick),
   On (editorOf 2, Enter " buy bread, milk and eggs "),
   On (titleOf 5, DoubleClick), On (editorOf 5, Escape),
   On (showActive, Click), On (toggleOf 0, Click), On (toggleOf 2, Click),
   On (entry, Enter "feed the cat"), On (showCompleted, Click),
   On (toggleOf 1, Click), On (showAll, Click),
   On (entry, Enter "clean the windows"), On (entry, Enter "sort the tools"),
   On (destroyOf 4, Click), On (clearCompleted, Click),
   On (toggleOf 0, Click), On (titleOf 1, DoubleClick),
   On (editorOf 1, Enter "  "), On (toggleAll, Click), On (toggleAll, Click),
   On (showCompleted, Click), On (showActive, Click), On (toggleAll, Click),
   On (showAll, Click), On (clearCompleted, Click)]

val noTodos = {todos = [], nextId = 1, filter = All, editing = NONE}

val program = {page = Page, update = update, render = render,
               compare = compare}

fun main () =
  repeat (fn () => play (program, noTodos,
                         session, rounds),
          checkValue, iterations)
