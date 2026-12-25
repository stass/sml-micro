------------------------------- MODULE Loader -------------------------------
(***************************************************************************)
(* The two modes of a firmware that is loaded over its serial port. The    *)
(* normal mode may run a program and never writes the slot; the load mode  *)
(* runs none and writes it, header last. A computer sends commands, one    *)
(* after another and each with a number of its own, and may give any of    *)
(* them up. Power, cable, reset, memory and lines fail at any step.        *)
(*                                                                         *)
(* A place in memory is the set of the values that a read of it may give:  *)
(* one value once an operation has completed, several after a cut.         *)
(***************************************************************************)
EXTENDS Integers, Sequences, TLC

CONSTANTS
    Commands,       \* the commands that the computer gives, numbered from 1
    Faults,         \* the faults of the environment in one run
    Failing,        \* the programs that bring the firmware down at each start
    Prints,         \* TRUE: a program prints lines that look like the firmware's
    Patience,       \* the time that a load mode lasts at most
    Peer,           \* TRUE: someone else sends frames without end
    Cut,            \* "between": what a cut is assumed to leave; "anything"
    Fault           \* "none", or the one fault a broken config selects

ASSUME /\ Commands \in Nat /\ Faults \in Nat /\ Patience \in Nat
       /\ Prints \in BOOLEAN /\ Peer \in BOOLEAN
       /\ Cut \in {"between", "anything"}
       /\ Fault \in {"none", "normal_writes", "header_first",
                     "stop_unsigned", "mark_any_reset",
                     "deadline_renewed", "answer_unsigned",
                     "starts_at_begin", "end_uncounted", "result_unheard"}

(* Two programs of different lengths, in blocks. *)
Programs == {"A", "B"}
Length(p) == IF p = "A" THEN 1 ELSE 2
Blocks == 1..2

ASSUME Failing \subseteq Programs

(* What a read of the header's unit gives, and of a block of the image. *)
HeaderValues == Programs \cup {"none", "foreign"}
BlockValues == Programs \cup {"junk"}

VARIABLES
    header,         \* the header's unit
    image,          \* each block of the image
    mark,           \* the mark: its kind and number, or NoMark
    mode,           \* "down", "normal" or "load"
    cause,          \* why the chip was last reset, as it records it
    number,         \* the number that this start carries, or 0
    engine,         \* the program that runs, or "none"
    seen,           \* the slot's state as this start read it
    step,           \* what the board is in the middle of
    bytes,          \* whose bytes the frame at work brought, or "none"
    want,           \* the blocks taken since begin, or -1 before one
    staged,         \* the program that begin announced, or "none"
    time,           \* the time left until the load mode's deadline
    toBoard, toHost,\* the lines on the wire, in order
    given,          \* the commands given
    command,        \* the present one: its number and the program, or "none"
    awaits,         \* what the computer waits for, or the command's end
    took,           \* whose line the computer acted on last
    published,      \* the command whose load wrote the header last
    barred,         \* the programs that a reported stop keeps from starting
    faults          \* the faults left

memory == <<header, image>>
board == <<mark, mode, cause, number, engine, seen, step, bytes, want, staged, time>>
wire == <<toBoard, toHost>>
host == <<given, command, awaits, took>>
ghosts == <<published, barred>>
vars == <<memory, board, wire, host, ghosts, faults>>

NoMark == [kind |-> "none", number |-> 0]

(***************************************************************************)
(* The memory: the one assumption about it. An operation that completed    *)
(* leaves its target. One that was cut leaves each bit it was changing as  *)
(* it was or as the target has it, and that bit may read either way from   *)
(* then on; a mixture of both is neither a header nor a program's block.   *)
(* An operation that changes no bit leaves no doubt.                       *)
(***************************************************************************)
AfterCut(was, target, mixture, all) ==
    IF Cut = "anything" THEN all
    ELSE IF was = {target} THEN was
    ELSE was \cup {target, mixture}

HeaderAfterCut(target) == AfterCut(header, target, "foreign", HeaderValues)
BlockAfterCut(b, target) == AfterCut(image[b], target, "junk", BlockValues)

(* The operation under way, cut: what it leaves in memory. *)
CutMemory ==
    /\ header' = CASE step \in {"erase", "clear"} -> HeaderAfterCut("none")
                   [] step \in {"publish", "publish_early"} -> HeaderAfterCut(staged)
                   [] OTHER -> header
    /\ image' = IF step = "write"
                THEN [image EXCEPT ![want + 1] = BlockAfterCut(want + 1, bytes)]
                ELSE image

(* The steps in which the memory changes. *)
Writing == step \in {"erase", "clear", "publish", "publish_early", "write"}

(***************************************************************************)
(* Lines.                                                                  *)
(***************************************************************************)
Request(n) == [kind |-> "request", number |-> n, program |-> "none", at |-> 0]
Begin(n, p) == [kind |-> "begin", number |-> n, program |-> p, at |-> 0]
Data(n, p, k) == [kind |-> "data", number |-> n, program |-> p, at |-> k]
End(n) == [kind |-> "end", number |-> n, program |-> "none", at |-> 0]
Clear(n) == [kind |-> "clear", number |-> n, program |-> "none", at |-> 0]

Says(kind, n, what) == [kind |-> kind, number |-> n, what |-> what]
Ready(n) == Says("ready", n, "")
Expects(n, k) == Says("expects", n, ToString(k))
Refuses(n) == Says("refuses", n, "")
Report(n, state) == Says("report", n, state)

(* The console never waits: a line that finds no room is not said. *)
Room == 4
Answer(line) == toHost' = IF Len(toHost) < Room THEN Append(toHost, line) ELSE toHost

Init ==
    /\ \/ header \in {{"none"}, {"foreign"}} /\ image = [b \in Blocks |-> {"junk"}]
       \/ /\ header \in {{"A"}, {"A", "foreign", "none"}}
          /\ image = [b \in Blocks |-> IF b = 1 THEN {"A"} ELSE {"junk"}]
    /\ mark = NoMark /\ mode = "down" /\ cause = "power" /\ number = 0
    /\ engine = "none" /\ seen = "none" /\ step = "idle" /\ bytes = "none"
    /\ want = -1 /\ staged = "none" /\ time = Patience
    /\ toBoard = <<>> /\ toHost = <<>>
    /\ given = 0 /\ command = [number |-> 0, program |-> "none"]
    /\ awaits = "over" /\ took = "own"
    /\ published = 0 /\ barred = {}
    /\ faults = Faults

(***************************************************************************)
(* The board's start. One step, since a start that is cut has done nothing *)
(* that the next one does not do again: the mark is cleared whether or not *)
(* it is taken, and memory keeps nothing else of it.                       *)
(***************************************************************************)
Taken == IF mark # NoMark /\ (cause = "software" \/ Fault = "mark_any_reset")
         THEN mark ELSE NoMark

(* The digest is compared once; a block in doubt may pass it. *)
Runs(p) == p \in header /\ \A b \in 1..Length(p) : p \in image[b]
Fails(p) == \E b \in 1..Length(p) : image[b] # {p}

NormalStart(n) ==
    \E state \in header :
        /\ seen' = state
        /\ \/ state \in Programs /\ Runs(state) /\ engine' = state
           \/ (state \in Programs => Fails(state)) /\ engine' = "none"
        /\ mode' = "normal" /\ number' = n

LoadStart(n) ==
    mode' = "load" /\ number' = n /\ engine' = "none" /\ seen' = "none"

Start ==
    /\ mode = "down"
    /\ mark' = NoMark
    /\ IF Taken.kind = "load" THEN LoadStart(Taken.number)
       ELSE IF Taken.kind = "done" THEN NormalStart(Taken.number)
       ELSE IF cause = "watchdog" THEN LoadStart(0)
       ELSE NormalStart(0)
    /\ IF mode' = "load" /\ number' # 0 THEN Answer(Ready(number'))
       ELSE UNCHANGED toHost
    /\ time' = Patience
    /\ UNCHANGED <<memory, cause, step, bytes, want, staged, toBoard, host, ghosts, faults>>

(* The chip is reset for this reason; what was on its way in may be lost. *)
Resets(why) ==
    /\ mode' = "down" /\ cause' = why /\ number' = 0 /\ engine' = "none"
    /\ seen' = "none" /\ step' = "idle" /\ bytes' = "none"
    /\ want' = -1 /\ staged' = "none" /\ time' = Patience
    /\ toBoard' \in {<<>>, toBoard}

(* The mark stands and the chip is about to be reset. *)
Leave ==
    /\ mode # "down" /\ step = "leave"
    /\ Resets("software")
    /\ UNCHANGED <<memory, mark, toHost, host, ghosts, faults>>

(***************************************************************************)
(* The board reads a line.                                                 *)
(***************************************************************************)
Asked(n) == mark' = [kind |-> "load", number |-> n] /\ step' = "leave"

(* A program runs on until the reset that the request brings. The start    *)
(* that carries the request's number has ended that command: it reports.   *)
NormalRead(line) ==
    /\ IF line.kind = "request" /\ line.number # number
       THEN Asked(line.number) /\ UNCHANGED staged
       ELSE IF line.kind = "begin" /\ Fault = "normal_writes"
       THEN step' = "erase" /\ staged' = line.program /\ UNCHANGED mark
       ELSE UNCHANGED <<mark, step, staged>>
    /\ UNCHANGED <<toHost, want>>

Refused == Answer(Refuses(number)) /\ UNCHANGED <<mark, step, want, staged>>

LoadRead(line) ==
    IF line.kind = "request" THEN
        IF line.number = number
        THEN Answer(Ready(number)) /\ UNCHANGED <<mark, step, want, staged>>
        ELSE Asked(line.number) /\ UNCHANGED <<toHost, want, staged>>
    ELSE IF line.number # number \/ number = 0
    THEN UNCHANGED <<toHost, mark, step, want, staged>>
    ELSE CASE line.kind = "begin" ->
                /\ step' = "erase" /\ want' = -1 /\ staged' = line.program
                /\ UNCHANGED <<toHost, mark>>
           [] line.kind = "clear" ->
                /\ step' = "clear" /\ want' = -1 /\ staged' = "none"
                /\ UNCHANGED <<toHost, mark>>
           [] line.kind = "data" /\ want >= 0 /\ line.at = want + 1
                /\ line.at <= Length(staged) ->
                step' = "write" /\ UNCHANGED <<toHost, mark, want, staged>>
           [] line.kind = "end" /\ want >= 0
                /\ (want = Length(staged) \/ Fault = "end_uncounted") ->
                step' = "publish" /\ UNCHANGED <<toHost, mark, want, staged>>
           [] OTHER -> Refused

(* What the deadline leaves. Beside a peer every line takes its time;      *)
(* without one a whole load is assumed to fit before the deadline, and     *)
(* Early is where it does not.                                             *)
Passes(refused) ==
    time' = IF refused /\ Fault = "deadline_renewed" THEN Patience
            ELSE IF Peer /\ mode = "load" /\ time > 0 THEN time - 1 ELSE time

(* The deadline has come: the board looks at it before each line. *)
Due == mode = "load" /\ number # 0 /\ time = 0

(* From where a load writes its header, its program may run again. *)
MayRunAgain ==
    barred' = IF step' \in {"publish", "publish_early"} THEN barred \ {staged} ELSE barred

Read ==
    /\ mode # "down" /\ step = "idle" /\ toBoard # <<>> /\ ~Due
    /\ toBoard' = Tail(toBoard)
    /\ IF mode = "normal" THEN NormalRead(Head(toBoard)) ELSE LoadRead(Head(toBoard))
    /\ bytes' = IF Head(toBoard).kind = "data" THEN Head(toBoard).program ELSE "none"
    /\ Passes(mode = "load" /\ toHost' = Append(toHost, Refuses(number)))
    /\ MayRunAgain
    /\ UNCHANGED <<memory, mode, cause, number, engine, seen, host, published, faults>>

(***************************************************************************)
(* The load mode's operations complete.                                    *)
(***************************************************************************)
Done == mark' = [kind |-> "done", number |-> number] /\ step' = "leave"

(* The slot is none and the transfer starts. *)
Open == want' = 0 /\ step' = "idle" /\ Answer(Expects(number, 0))

Completes ==
    /\ mode # "down" /\ Writing
    /\ CASE step = "erase" ->
              /\ header' = {"none"} /\ UNCHANGED <<image, mark>>
              /\ IF Fault = "header_first"
                 THEN step' = "publish_early" /\ UNCHANGED <<want, toHost>>
                 ELSE IF mode = "normal"
                 THEN step' = "idle" /\ UNCHANGED <<want, toHost>>
                 ELSE Open
         [] step = "publish_early" ->
              /\ header' = {staged} /\ Open /\ UNCHANGED <<image, mark>>
         [] step = "write" ->
              /\ image' = [image EXCEPT ![want + 1] = {bytes}]
              /\ want' = want + 1 /\ step' = "idle"
              /\ Answer(Expects(number, want + 1)) /\ UNCHANGED <<header, mark>>
         [] step = "publish" ->
              header' = {staged} /\ Done /\ UNCHANGED <<image, want, toHost>>
         [] step = "clear" ->
              header' = {"none"} /\ Done /\ UNCHANGED <<image, want, toHost>>
    /\ published' = IF step \in {"publish", "publish_early"} THEN number ELSE published
    /\ MayRunAgain
    /\ UNCHANGED <<mode, cause, number, engine, seen, bytes, staged, time, toBoard, host, faults>>

(* A load mode that was asked for ends, whatever arrives. *)
Silence ==
    /\ mode = "load" /\ number # 0 /\ step = "idle" /\ time > 0
    /\ toBoard = <<>> /\ toHost = <<>> /\ awaits = "over"
    /\ time' = time - 1
    /\ UNCHANGED <<memory, mark, mode, cause, number, engine, seen, step, bytes,
                   want, staged, wire, host, ghosts, faults>>

Deadline ==
    /\ Due /\ step = "idle"
    /\ Resets("software")
    /\ UNCHANGED <<memory, mark, toHost, host, ghosts, faults>>

(* The firmware says who it is while nobody has read the last report. *)
Reports ==
    /\ mode = "normal" /\ toHost = <<>> /\ awaits # "over"
    /\ Answer(Report(number, seen))
    /\ UNCHANGED <<memory, board, toBoard, host, ghosts, faults>>

(* A program prints what it likes, and knows no command's number. *)
ProgramPrints ==
    /\ Prints /\ engine # "none" /\ toHost = <<>> /\ awaits # "over"
    /\ \E line \in {Ready(0), Refuses(0), Report(0, "none"),
                    Report(0, "A"), Report(0, "B")}
                   \cup {Expects(0, k) : k \in 0..2} : Answer(line)
    /\ UNCHANGED <<memory, board, toBoard, host, ghosts, faults>>

(* A program that brings the firmware down, at each of its starts. *)
FirmwareFails ==
    /\ mode = "normal" /\ engine \in Failing
    /\ Resets("watchdog")
    /\ UNCHANGED <<memory, mark, toHost, host, ghosts, faults>>

(***************************************************************************)
(* The computer.                                                           *)
(***************************************************************************)
Send(line) == toBoard' = Append(toBoard, line)

(* The first frame of a command's work, once its loader is there. *)
First == IF command.program = "none" THEN Clear(command.number)
         ELSE Begin(command.number, command.program)

(* What the first frame is answered by. *)
AwaitsFirst == IF command.program = "none" THEN "result" ELSE "expects 0"

(* A command is given, whatever became of the one before. *)
Give ==
    /\ given < Commands
    /\ given' = given + 1
    /\ \E p \in Programs \cup {"none"} :
        command' = [number |-> given + 1, program |-> p]
    /\ Send(Request(given + 1))
    /\ awaits' = "ready"
    /\ UNCHANGED <<memory, board, toHost, took, ghosts, faults>>

(* The result that the command is after, whatever the computer waits for. *)
Result(line) == line.kind = "report" /\ line.what = command.program

Mine(line) ==
    \/ line.number = command.number
    \/ /\ Fault = "answer_unsigned" /\ line.kind \in {"ready", "expects", "refuses"}
    \/ /\ Fault = "stop_unsigned" /\ command.program = "none"
       /\ line.kind = "report" /\ line.number = 0

Whose(line) == IF line.number = command.number THEN "own"
               ELSE IF line.kind = "report" /\ line.number = 0 THEN "unsigned"
               ELSE "another's"

Acts(line) == took' = Whose(line)

Starts == Send(First) /\ awaits' = AwaitsFirst

(* Every start answers the request: this command's loader by its opening   *)
(* line, the start that ended the command by its report, and any other by  *)
(* a reset into the load mode.                                             *)
StartsOver ==
    IF Fault = "starts_at_begin" /\ awaits # "ready" THEN Starts
    ELSE Send(Request(command.number)) /\ awaits' = "ready"

(* What an answer's offset leads to: the next block, or end. *)
Continues(k) ==
    IF k < Length(command.program)
    THEN /\ Send(Data(command.number, command.program, k + 1))
         /\ awaits' = "expects " \o ToString(k + 1)
    ELSE Send(End(command.number)) /\ awaits' = "result"

Hears ==
    /\ toHost # <<>>
    /\ toHost' = Tail(toHost)
    /\ LET line == Head(toHost) IN
       IF awaits = "over" \/ ~Mine(line) THEN UNCHANGED <<toBoard, awaits, took, barred>>
       ELSE IF Result(line) /\ (Fault = "result_unheard" => awaits = "result") THEN
            /\ Acts(line) /\ awaits' = "over" /\ UNCHANGED toBoard
            /\ barred' = IF command.program = "none" THEN Programs ELSE barred
       ELSE IF awaits = "ready" THEN
            /\ UNCHANGED barred
            /\ IF line.kind = "ready" THEN Acts(line) /\ Starts
               ELSE UNCHANGED <<toBoard, awaits, took>>
       ELSE IF line.kind = "refuses" THEN
            Acts(line) /\ StartsOver /\ UNCHANGED barred
       ELSE IF line.kind = "expects" /\ awaits = "expects " \o line.what THEN
            /\ Acts(line) /\ UNCHANGED barred
            /\ \E k \in 0..2 : line.what = ToString(k) /\ Continues(k)
       ELSE UNCHANGED <<toBoard, awaits, took, barred>>
    /\ UNCHANGED <<memory, board, given, command, published, faults>>

TriesAgain ==
    StartsOver /\ UNCHANGED <<memory, board, toHost, given, command, took, ghosts>>

(* Nothing that the computer waits for can come any more. *)
NoneComes ==
    /\ mode # "down" /\ step = "idle" /\ toBoard = <<>>
    /\ \A i \in 1..Len(toHost) : toHost[i].number # command.number
    /\ ~(awaits = "result" /\ mode = "normal" /\ number = command.number)

TimesOut == awaits # "over" /\ NoneComes /\ TriesAgain /\ UNCHANGED faults

(***************************************************************************)
(* The environment's faults, each at any step. *)
(***************************************************************************)
Spend == faults > 0 /\ faults' = faults - 1

FaultLeaves == UNCHANGED <<host, ghosts>>

(* Power goes, the cable with it: memory without power may keep the mark. *)
PowerLost ==
    /\ Spend /\ CutMemory /\ Resets("power") /\ mark' \in {mark, NoMark}
    /\ toHost' \in {<<>>, toHost} /\ FaultLeaves

(* A hand at the reset button, and the watchdog over a firmware that hangs. *)
ResetByHand ==
    Spend /\ CutMemory /\ Resets("pin") /\ UNCHANGED <<mark, toHost>> /\ FaultLeaves

Hangs ==
    Spend /\ CutMemory /\ Resets("watchdog") /\ UNCHANGED <<mark, toHost>> /\ FaultLeaves

(* The memory reports that an operation failed, and is as after a cut. *)
MemoryFails ==
    /\ Spend /\ mode = "load" /\ Writing /\ CutMemory
    /\ step' = "idle" /\ want' = -1 /\ staged' = "none" /\ Answer(Refuses(number))
    /\ UNCHANGED <<mark, mode, cause, number, engine, seen, bytes, time, toBoard>> /\ FaultLeaves

(* A line is lost or damaged, which its check makes the same. *)
LineLost ==
    /\ Spend
    /\ \/ toBoard # <<>> /\ toBoard' = Tail(toBoard) /\ UNCHANGED toHost
       \/ toHost # <<>> /\ toHost' = Tail(toHost) /\ UNCHANGED toBoard
    /\ UNCHANGED <<memory, board>> /\ FaultLeaves

(* The deadline comes amid a transfer that is slow. *)
Early ==
    /\ Spend /\ mode = "load" /\ number # 0 /\ step = "idle"
    /\ Resets("software") /\ UNCHANGED <<memory, mark, toHost>> /\ FaultLeaves

(* An answer is late: the computer gave up waiting before it came. *)
Late == Spend /\ awaits # "over" /\ TriesAgain

EnvironmentFails ==
    PowerLost \/ ResetByHand \/ Hangs \/ MemoryFails \/ LineLost \/ Early \/ Late

(* Someone else at the port, who has seen the number of the present         *)
(* command and sends its frames, but gives no command of its own.          *)
PeerSends ==
    /\ Peer /\ toBoard = <<>> /\ command.number # 0
    /\ \E line \in {End(command.number), Begin(command.number, "A")} : Send(line)
    /\ UNCHANGED <<memory, board, toHost, host, ghosts, faults>>

Board == Start \/ Leave \/ Read \/ Completes
Firmware == Silence \/ Deadline \/ Reports \/ FirmwareFails

Next == Board \/ Firmware \/ ProgramPrints \/ Give \/ Hears \/ TimesOut
        \/ EnvironmentFails \/ PeerSends

(* Progress assumes that the board and the computer go on, never that a    *)
(* command is given, a fault spent or a peer silent.                       *)
Fairness ==
    /\ WF_vars(Board) /\ WF_vars(Silence) /\ WF_vars(Deadline)
    /\ WF_vars(FirmwareFails) /\ WF_vars(Hears) /\ WF_vars(TimesOut)

Spec == Init /\ [][Next]_vars

(* A report that is due goes out before a program's own lines. *)
FairSpec == Spec /\ Fairness /\ SF_vars(Reports)
ReportsBehindPrints == Spec /\ Fairness /\ WF_vars(Reports)

(***************************************************************************)
(* Safety.                                                                 *)
(***************************************************************************)
TypeOK ==
    /\ header \in (SUBSET HeaderValues) \ {{}}
    /\ image \in [Blocks -> (SUBSET BlockValues) \ {{}}]
    /\ mode \in {"down", "normal", "load"} /\ engine \in Programs \cup {"none"}
    /\ mark.kind \in {"none", "load", "done"} /\ want \in -1..2
    /\ time \in 0..Patience /\ faults \in 0..Faults

(* No image changes under an engine. *)
NoWriteBesideEngine == engine # "none" => ~Writing

(* What runs is a whole program whose every byte reads the same for good. *)
Whole == engine # "none" => \A b \in 1..Length(engine) : image[b] = {engine}

(* A program whose stop was reported runs only once a load of it has come  *)
(* to write its header again.                                              *)
StaysStopped == engine \notin barred

(* The loader answers a request, or a failure of the firmware, and no loss *)
(* of power and no reset by hand.                                          *)
ResetIsNormal == mode = "load" => cause \in {"software", "watchdog"}

(* The computer acts on no line that another command caused, and on none   *)
(* of a loader that a program printed. What a report without a number does *)
(* is StaysStopped's to show.                                              *)
OwnAnswers == took # "another's"

(* A load that was reported had written its header. *)
Loaded == awaits = "over" /\ command.program \in Programs => published = command.number

(***************************************************************************)
(* Progress.                                                               *)
(***************************************************************************)
(* A command that no later one replaces ends in its result, whatever was   *)
(* before it and whatever fails meanwhile. A program that brings the       *)
(* firmware down may do so before its report is read: its command ends     *)
(* once its load has written the header.                                   *)
Ends(n) ==
    (command.number = n /\ awaits # "over") ~>
        \/ command.number # n \/ awaits = "over"
        \/ command.program \in Failing /\ published = n
EveryCommandEnds == \A n \in 1..Commands : Ends(n)

(* A load mode that was asked for ends. *)
LoadModeEnds == (mode = "load" /\ number # 0) ~> (mode # "load")

=============================================================================
