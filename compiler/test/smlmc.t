The smlmc executable: what it prints, on which stream, its exit status,
and the files asm writes.

  $ ../bin/smlmc.exe 2>/dev/null
  [2]

  $ ../bin/smlmc.exe
  smlmc: missing command
  usage: smlmc COMMAND [ARGUMENT...]
  commands:
    build  compile a program into an image
    asm    assemble instruction text into a code section
    dis    print a code section as instruction text
    plan   print the planning report of a firmware build
  [2]

  $ ../bin/smlmc.exe frobnicate x
  smlmc: unknown command
  usage: smlmc COMMAND [ARGUMENT...]
  commands:
    build  compile a program into an image
    asm    assemble instruction text into a code section
    dis    print a code section as instruction text
    plan   print the planning report of a firmware build
  [2]

  $ ../bin/smlmc.exe build app.toml
  smlmc build: not implemented yet: provided by plan item M4.6
  [2]

  $ ../bin/smlmc.exe plan firmware.toml
  smlmc plan: not implemented yet: provided by plan item M9d.6
  [2]

The golden program of design section 9, with a comment and blanks, assembles
to its 22 bytes; dis prints it back in the one spelling, on standard output.

  $ cat > golden.s <<'EOF'
  > ; sum down from three
  > LI r0,3
  > LI r1,0
  > LI   r2, 1
  > ADD r1,r0
  > SUB r0,r2
  > JNZ r0,-4   ; back to the ADD
  > HALT r1
  > EOF
  $ ../bin/smlmc.exe asm golden.s golden.bin
  $ printf '\000\001\003\000\020\001\000\000\040\001\001\000\020\003\002\004\000\005\374\377\020\007' > expected.bin
  $ cmp golden.bin expected.bin
  $ ../bin/smlmc.exe dis golden.bin 2>/dev/null
  LI r0,3
  LI r1,0
  LI r2,1
  ADD r1,r0
  SUB r0,r2
  JNZ r0,-4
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
  $ printf '\000\377\020\003\000\007' > redundant.bin
  $ ../bin/smlmc.exe dis redundant.bin
  smlmc dis: redundant_prefix at PC 0
  [1]
  $ printf '\000' > half.bin
  $ ../bin/smlmc.exe dis half.bin
  smlmc dis: code_section_size: the input is not a whole number of 2-byte code units, or holds more than 16777216 units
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
  smlmc: cannot write the output: its .partial file exists: remove it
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
