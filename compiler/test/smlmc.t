The smlmc executable: what it prints, on which stream, its exit status,
and the files asm and build write.

  $ ../bin/smlmc.exe 2>/dev/null
  [2]

  $ ../bin/smlmc.exe
  smlmc: missing command
  usage: smlmc COMMAND [ARGUMENT...]
  commands:
    build  compile a program into an image
    kinds  write the C of a firmware's kinds of device
    asm    assemble instruction text into a code section
    dis    print a code section as instruction text
    plan   print the planning report of a firmware build
  [2]

  $ ../bin/smlmc.exe frobnicate x
  smlmc: unknown command
  usage: smlmc COMMAND [ARGUMENT...]
  commands:
    build  compile a program into an image
    kinds  write the C of a firmware's kinds of device
    asm    assemble instruction text into a code section
    dis    print a code section as instruction text
    plan   print the planning report of a firmware build
  [2]

  $ ../bin/smlmc.exe plan firmware.toml
  smlmc plan: not implemented yet: provided by plan item M9d.6
  [2]

The golden program of the VM's bring-up slice, with a comment and blanks,
assembles to its 24 bytes; dis prints it back in the one spelling, on standard
output.

  $ cat > golden.s <<'EOF'
  > ; sum down from three
  > LI r0,3
  > LI r1,0
  > LI   r2, 1
  > ADD r1,r0
  > SUB r0,r2
  > JNZ r0,-6   ; back to the ADD
  > HALT r1
  > EOF
  $ ../bin/smlmc.exe asm golden.s golden.bin
  $ printf '\001\000\003\000\001\001\000\000\001\002\001\000\003\001\000\004\000\002\005\000\372\377\007\001' > expected.bin
  $ cmp golden.bin expected.bin
  $ ../bin/smlmc.exe dis golden.bin 2>/dev/null
  LI r0,3
  LI r1,0
  LI r2,1
  ADD r1,r0
  SUB r0,r2
  JNZ r0,-6
  HALT r1
  $ ../bin/smlmc.exe dis golden.bin > golden.txt
  $ ../bin/smlmc.exe asm golden.txt again.bin
  $ cmp golden.bin again.bin

Refusals go to standard error with status 1, and asm then writes nothing.

  $ printf 'LI r0,3\nHALT r300\n' > bad.s
  $ ../bin/smlmc.exe asm bad.s bad.bin
  smlmc asm: line 2, column 6: out of range: expected a slot, r0 to r255
  [1]
  $ test -e bad.bin
  [1]
  $ printf '\000\042\005\000' > unused.bin
  $ ../bin/smlmc.exe dis unused.bin
  smlmc dis: unused_field_nonzero at PC 1
  [1]
  $ head -c 16777217 /dev/zero > large.bin
  $ ../bin/smlmc.exe dis large.bin
  smlmc dis: code_section_size: the input holds more than 16777216 bytes
  [1]
  $ ../bin/smlmc.exe dis missing.bin
  smlmc dis: cannot read the code: No such file or directory
  [1]
  $ mkfifo pipe.bin
  $ ../bin/smlmc.exe dis pipe.bin
  smlmc dis: cannot read the code: not a regular file
  [1]
  $ ../bin/smlmc.exe asm . out.bin
  smlmc asm: cannot read the source: not a regular file
  [1]
  $ ../bin/smlmc.exe asm golden.s no-such-dir/out.bin
  smlmc: cannot write the output: No such file or directory
  [1]

A file is written whole or not at all, through CODE.partial, which asm
creates only when no such file exists. Output it cannot write is a failure.

  $ touch busy.bin.partial
  $ ../bin/smlmc.exe asm golden.s busy.bin
  smlmc: cannot write CODE: its .partial file exists: remove it
  [1]
  $ test -e busy.bin
  [1]
  $ test -e golden.bin.partial
  [1]
  $ ../bin/smlmc.exe dis golden.bin >&-
  smlmc: cannot write standard output: Bad file descriptor
  [1]

Wrong argument counts get the usage of the command.

  $ ../bin/smlmc.exe asm golden.s
  usage: smlmc asm SOURCE CODE
  [2]
  $ ../bin/smlmc.exe dis
  usage: smlmc dis CODE
  [2]

build refuses a program with the diagnostic of the stage that refused it,
the source path escaped, status 1, and writes nothing.

  $ printf %s 'fun main () = 1 + true' > 'bad'"$(printf '\033')"'.sml'
  $ ../bin/smlmc.exe build bad*.sml bad.smlb
  smlmc build: bad\027.sml:1:15: type mismatch in the argument of an application: expected int * int, found int * bool
  [1]
  $ test -e bad.smlb -o -e bad.smlb.partial
  [1]

With no smlm-verify beside smlmc, build says so with status 2 and leaves
no image, nor a partial one.

  $ ../bin/smlmc.exe build end_to_end/sum_loop.sml sum.smlb
  smlmc build: cannot run smlm-verify from smlmc's directory: No such file or directory
  [2]
  $ test -e sum.smlb -o -e sum.smlb.partial
  [1]

A verifier that refuses what smlmc wrote (spawn_stub.exe, copied beside a
copy of smlmc) makes it an internal error, status 3, and the files are
removed.

  $ mkdir tools
  $ cp ../bin/smlmc.exe tools/smlmc
  $ cp spawn_stub.exe tools/smlm-verify
  $ tools/smlmc build end_to_end/sum_loop.sml sum.smlb
  smlmc build: internal error: the verifier refused the image: branch_target, function 0, pc 2
  [3]
  $ test -e sum.smlb -o -e sum.smlb.partial
  [1]

A listing is left only beside an image the verifier admitted: when it
refuses, the listing goes too.

  $ tools/smlmc build --listing sum.lst end_to_end/sum_loop.sml sum.smlb
  smlmc build: internal error: the verifier refused the image: branch_target, function 0, pc 2
  [3]
  $ test -e sum.lst -o -e sum.lst.partial -o -e sum.smlb -o -e sum.smlb.partial
  [1]

A listing whose partial file exists stops the build before the verifier
runs, names the output by its role, and leaves neither the image nor its
partial; the partial file that was there stays.

  $ touch sum.lst.partial
  $ tools/smlmc build end_to_end/sum_loop.sml sum.smlb --listing sum.lst
  smlmc: cannot write LISTING: its .partial file exists: remove it
  [1]
  $ test -e sum.smlb -o -e sum.smlb.partial
  [1]
  $ rm sum.lst.partial

Outputs that are one file spelled two ways, or one output that is
another's partial file, are refused before the verifier runs (status 2),
and nothing is left behind.

  $ tools/smlmc build --listing ./k end_to_end/sum_loop.sml k
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ mkdir b
  $ tools/smlmc build --listing b/x end_to_end/sum_loop.sml b/x.partial
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ tools/smlmc build --listing b/y.partial end_to_end/sum_loop.sml b/y
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ ls b
  $ test -e k -o -e k.partial
  [1]

An output that is the manifest, spelled another way or a hard link to it, or
a manifest that is an output's partial file, is refused as well: the manifest
stays as it was.

  $ printf '[app]\nmax_message_bytes = 64\n[[process]]\nname = "p"\nentry = "main"\nstart = 1\non_fault = "stop"\nstack_bytes = 1024\nheap_space_bytes = 1024\nscratch_bytes = 0\n' > m.toml
  $ cp m.toml m.orig
  $ cp end_to_end/sum_loop.sml m.sml
  $ tools/smlmc build ./m.toml m.sml m.toml
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ ln m.toml m.link
  $ tools/smlmc build m.toml m.sml m.link
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ cp m.toml n.partial
  $ tools/smlmc build n.partial m.sml n
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ cmp m.toml m.orig
  $ cmp n.partial m.orig
  $ rm m.* n.partial

An output that is the source, spelled alike, spelled another way or a
hard link to it, a source that is a symbolic link to an output, or a
source that is an output's partial file, is refused
before anything is written (status 2): the source stays as it was.

  $ cp end_to_end/sum_loop.sml s.sml
  $ cp s.sml s.orig
  $ tools/smlmc build s.sml s.sml
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ tools/smlmc build --listing ./s.sml s.sml s.smlb
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ ln s.sml s.link
  $ tools/smlmc build s.sml s.link
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ ln -s s.sml s.symlink
  $ tools/smlmc build s.symlink s.sml
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ cp s.sml x.partial
  $ tools/smlmc build x.partial x
  smlmc build: two of KINDS, MANIFEST, SOURCE, IMAGE, LISTING and PLACES name the same file, or one names another's .partial file
  [2]
  $ cmp s.sml s.orig
  $ cmp x.partial s.orig
  $ ls s.* x*
  s.link
  s.orig
  s.sml
  s.symlink
  x.partial
