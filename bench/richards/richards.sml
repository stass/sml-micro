(* Richards, ported from Octane's richards.js.

   Copyright 2006-2008 the V8 project authors. All rights reserved.
   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are
   met:

       * Redistributions of source code must retain the above copyright
         notice, this list of conditions and the following disclaimer.
       * Redistributions in binary form must reproduce the above
         copyright notice, this list of conditions and the following
         disclaimer in the documentation and/or other materials provided
         with the distribution.
       * Neither the name of Google Inc. nor the names of its
         contributors may be used to endorse or promote products derived
         from this software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
   "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
   LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
   A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
   OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
   SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
   LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
   DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
   THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
   (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   The Richards benchmark simulates the task dispatcher of an operating
   system; Martin Richards wrote it in BCPL.  main () runs it
   [innerIterations] times, the idle task scheduled [idleCount] times in
   each run, and returns 23246, the number of packets queued, when every
   run queued 23246 packets and held a task 9297 times, or ~1 when one
   did not.

   The original's null is a nullary constructor here ([NoPacket],
   [NoTask]), so an empty link costs no allocation.  The scheduler's
   [currentTcb] is [NoTask] only once its list is done; where a task's
   run reads it, the original dereferences it, and the [NoTask] arm
   there answers [NoTask], which ends the run and fails its check. *)

val innerIterations = 1

val idleCount = 10000
val expectedQueueCount = 23246
val expectedHoldCount = 9297

val idIdle = 0
val idWorker = 1
val idHandlerA = 2
val idHandlerB = 3
val idDeviceA = 4
val idDeviceB = 5
val numberOfIds = 6

val dataSize = 4

(* A task's state, a set of bits as in the original. *)
val stateRunning : u32 = 0w0
val stateRunnable : u32 = 0w1
val stateSuspended : u32 = 0w2
val stateHeld : u32 = 0w4
val stateSuspendedRunnable = U32.orb (stateSuspended, stateRunnable)
val stateNotHeld = U32.notb stateHeld

datatype kind = KindDevice | KindWork

(* A packet of work; packets also link into the work queues. *)
datatype packet = NoPacket | Packet of contents
withtype contents = {link : packet ref, id : int ref, kind : kind,
                     a1 : int ref, a2 : int array}

(* Each kind of task with the fields it keeps between runs, named as in
   the original: the idle task's seed [v1] and the runs left [count];
   the worker's destination handler [v1] and data counter [v2]; the
   handler's queues of work [v1] and of device packets [v2]; the device's
   pending packet [v1]. *)
datatype task =
    IdleTask of {v1 : u32 ref, count : int ref}
  | WorkerTask of {v1 : int ref, v2 : int ref}
  | HandlerTask of {v1 : packet ref, v2 : packet ref}
  | DeviceTask of {v1 : packet ref}

(* A task control block: a task, its queue of packets and its state. *)
datatype tcb = NoTask | Tcb of block
withtype block = {link : tcb, id : int, priority : int, queue : packet ref,
                  task : task, state : u32 ref}

type scheduler = {queueCount : int ref, holdCount : int ref,
                  blocks : tcb array, list : tcb ref,
                  currentTcb : tcb ref, currentId : int ref}

fun newPacket (link, id, kind) =
  Packet {link = ref link, id = ref id, kind = kind, a1 = ref 0,
          a2 = Array.array (dataSize, 0)}

(* Adds [packet] to the end of the worklist [queue] and returns the
   worklist.  A packet is passed as its [packet] value and its
   [contents]: the value to store, which building [Packet contents] again
   would allocate, and the fields to change. *)
fun addTo (packet, {link, ...} : contents, queue) =
  (link := NoPacket;
   case queue of
     NoPacket => packet
   | Packet first =>
       let
         fun last (next : contents) =
           case !(#link next) of
             NoPacket => next
           | Packet peek => last peek
       in
         #link (last first) := packet;
         queue
       end)

fun isHeldOrSuspended ({state, ...} : block) =
  U32.andb (!state, stateHeld) <> 0w0 orelse !state = stateSuspended

fun markAsNotHeld ({state, ...} : block) =
  state := U32.andb (!state, stateNotHeld)

(* Adds [packet] to the queue of [t] and returns the block to run next:
   [t] when the packet made it runnable and it outranks the running
   block, else the running block. *)
fun checkPriorityAdd (s : scheduler, t, {queue, state, priority, ...} : block,
                      packet, contents) =
  case !queue of
    NoPacket =>
      (queue := packet;
       state := U32.orb (!state, stateRunnable);
       case !(#currentTcb s) of
         NoTask => NoTask
       | cur as Tcb current => if priority > #priority current then t else cur)
  | Packet _ =>
      (queue := addTo (packet, contents, !queue);
       !(#currentTcb s))

(* Sends [packet] to the task its id names, as from the running task. *)
fun queuePacket (s : scheduler, packet,
                 contents as {link, id, ...} : contents) =
  case Array.sub (#blocks s, !id) of
    NoTask => NoTask
  | t as Tcb fields =>
      (#queueCount s := !(#queueCount s) + 1;
       link := NoPacket;
       id := !(#currentId s);
       checkPriorityAdd (s, t, fields, packet, contents))

(* Releases the task [id] names and returns the block to run next. *)
fun release (s : scheduler, id) =
  case Array.sub (#blocks s, id) of
    NoTask => NoTask
  | t as Tcb fields =>
      (markAsNotHeld fields;
       case !(#currentTcb s) of
         NoTask => NoTask
       | cur as Tcb current =>
           if #priority fields > #priority current then t else cur)

(* Holds the running block until it is released and returns the next. *)
fun holdCurrent (s : scheduler) =
  (#holdCount s := !(#holdCount s) + 1;
   case !(#currentTcb s) of
     NoTask => NoTask
   | Tcb {state, link, ...} =>
       (state := U32.orb (!state, stateHeld);
        link))

(* Suspends the running block until work is added to it. *)
fun suspendCurrent (s : scheduler) =
  case !(#currentTcb s) of
    NoTask => NoTask
  | cur as Tcb {state, ...} =>
      (state := U32.orb (!state, stateSuspended);
       cur)

fun runIdle (s, {v1, count}) =
  (count := !count - 1;
   if !count = 0 then holdCurrent s
   else if U32.andb (!v1, 0w1) = 0w0 then
     (v1 := U32.shiftRight (!v1, 0w1);
      release (s, idDeviceA))
   else
     (v1 := U32.xorb (U32.shiftRight (!v1, 0w1), 0wxD008);
      release (s, idDeviceB)))

fun runDevice (s, {v1}, packet) =
  case packet of
    NoPacket =>
      (case !v1 of
         NoPacket => suspendCurrent s
       | v as Packet contents =>
           (v1 := NoPacket;
            queuePacket (s, v, contents)))
  | Packet _ =>
      (v1 := packet;
       holdCurrent s)

fun runWorker (s, {v1, v2}, packet) =
  case packet of
    NoPacket => suspendCurrent s
  | Packet (contents as {id, a1, a2, ...}) =>
      let
        (* The original's [for] loop over the packet's data. *)
        fun fill i =
          if i >= dataSize then ()
          else
            (v2 := !v2 + 1;
             if !v2 > 26 then v2 := 1 else ();
             Array.update (a2, i, !v2);
             fill (i + 1))
      in
        v1 := (if !v1 = idHandlerA then idHandlerB else idHandlerA);
        id := !v1;
        a1 := 0;
        fill 0;
        queuePacket (s, packet, contents)
      end

fun runHandler (s, {v1 = work, v2 = devices}, packet) =
  ((case packet of
      NoPacket => ()
    | Packet (contents as {kind = KindWork, ...}) =>
        work := addTo (packet, contents, !work)
    | Packet (contents as {kind = KindDevice, ...}) =>
        devices := addTo (packet, contents, !devices));
   case !work of
     NoPacket => suspendCurrent s
   | w as Packet (workContents as {link = workLink, a1 = workA1,
                                   a2 = workA2, ...}) =>
       let
         val count = !workA1
       in
         if count < dataSize then
           case !devices of
             NoPacket => suspendCurrent s
           | v as Packet (contents as {link, a1 = deviceA1, ...}) =>
               (devices := !link;
                deviceA1 := Array.sub (workA2, count);
                workA1 := count + 1;
                queuePacket (s, v, contents))
         else
           (work := !workLink;
            queuePacket (s, w, workContents))
       end)

(* Runs the block whose fields are [fields] and returns the block to run
   next. *)
fun run (s, {queue, state, task, ...} : block) =
  let
    val packet =
      if !state = stateSuspendedRunnable then
        case !queue of
          (* Not met: the runnable bit is set only with a packet queued,
             and cleared when the last one is taken. *)
          NoPacket => NoPacket
        | p as Packet {link, ...} =>
            (queue := !link;
             state := (case !queue of
                         NoPacket => stateRunning
                       | Packet _ => stateRunnable);
             p)
      else NoPacket
  in
    case task of
      IdleTask fields => runIdle (s, fields)
    | WorkerTask fields => runWorker (s, fields, packet)
    | HandlerTask fields => runHandler (s, fields, packet)
    | DeviceTask fields => runDevice (s, fields, packet)
  end

fun addTask (s : scheduler, id, priority, queue, task) =
  let
    val t =
      Tcb {link = !(#list s), id = id, priority = priority,
           queue = ref queue, task = task,
           state = ref (case queue of
                          NoPacket => stateSuspended
                        | Packet _ => stateSuspendedRunnable)}
  in
    #currentTcb s := t;
    #list s := t;
    Array.update (#blocks s, id, t)
  end

fun addRunningTask (s : scheduler, id, priority, queue, task) =
  (addTask (s, id, priority, queue, task);
   case !(#currentTcb s) of
     NoTask => ()
   | Tcb {state, ...} => state := stateRunning)

fun schedule (s : scheduler) =
  let
    fun loop () =
      case !(#currentTcb s) of
        NoTask => ()
      | Tcb fields =>
          (if isHeldOrSuspended fields then #currentTcb s := #link fields
           else
             (#currentId s := #id fields;
              #currentTcb s := run (s, fields));
           loop ())
  in
    #currentTcb s := !(#list s);
    loop ()
  end

(* One run of the benchmark: whether its counts are the expected ones. *)
fun benchmark () =
  let
    val s : scheduler =
      {queueCount = ref 0, holdCount = ref 0,
       blocks = Array.array (numberOfIds, NoTask), list = ref NoTask,
       currentTcb = ref NoTask, currentId = ref 0}
    val () =
      addRunningTask (s, idIdle, 0, NoPacket,
                      IdleTask {v1 = ref 0w1, count = ref idleCount})
    val work = newPacket (NoPacket, idWorker, KindWork)
    val work = newPacket (work, idWorker, KindWork)
    val () = addTask (s, idWorker, 1000, work,
                      WorkerTask {v1 = ref idHandlerA, v2 = ref 0})
    val deviceA = newPacket (NoPacket, idDeviceA, KindDevice)
    val deviceA = newPacket (deviceA, idDeviceA, KindDevice)
    val deviceA = newPacket (deviceA, idDeviceA, KindDevice)
    val () = addTask (s, idHandlerA, 2000, deviceA,
                      HandlerTask {v1 = ref NoPacket, v2 = ref NoPacket})
    val deviceB = newPacket (NoPacket, idDeviceB, KindDevice)
    val deviceB = newPacket (deviceB, idDeviceB, KindDevice)
    val deviceB = newPacket (deviceB, idDeviceB, KindDevice)
    val () = addTask (s, idHandlerB, 3000, deviceB,
                      HandlerTask {v1 = ref NoPacket, v2 = ref NoPacket})
    val () = addTask (s, idDeviceA, 4000, NoPacket,
                      DeviceTask {v1 = ref NoPacket})
    val () = addTask (s, idDeviceB, 5000, NoPacket,
                      DeviceTask {v1 = ref NoPacket})
  in
    schedule s;
    !(#queueCount s) = expectedQueueCount
    andalso !(#holdCount s) = expectedHoldCount
  end

fun innerBenchmarkLoop n =
  if n = 0 then expectedQueueCount
  else if benchmark () then innerBenchmarkLoop (n - 1)
  else ~1

fun main () = innerBenchmarkLoop innerIterations
