The smlmc executable: what it prints, on which stream, and its exit status.
Every command is a stub; nothing goes to standard output.

  $ ../bin/smlmc.exe 2>/dev/null
  [2]

  $ ../bin/smlmc.exe
  smlmc: missing command
  usage: smlmc COMMAND [ARGUMENT...]
  commands:
    build  compile a program into an image
    asm    assemble instruction text into code units
    dis    print a listing of an image
    plan   print the planning report of a firmware build
  [2]

  $ ../bin/smlmc.exe frobnicate x
  smlmc: unknown command
  usage: smlmc COMMAND [ARGUMENT...]
  commands:
    build  compile a program into an image
    asm    assemble instruction text into code units
    dis    print a listing of an image
    plan   print the planning report of a firmware build
  [2]

  $ ../bin/smlmc.exe build app.toml
  smlmc build: not implemented yet: provided by plan item M4.6
  [2]

  $ ../bin/smlmc.exe asm program.s
  smlmc asm: not implemented yet: provided by plan item M1.3
  [2]

  $ ../bin/smlmc.exe dis app.img
  smlmc dis: not implemented yet: provided by plan item M1.3
  [2]

  $ ../bin/smlmc.exe plan firmware.toml
  smlmc plan: not implemented yet: provided by plan item M9d.6
  [2]
