# RP2040 port

The port's design is [docs/design/23-rp2040.md](../../../docs/design/23-rp2040.md); how to build and run it is in [docs/howto.md](../../../docs/howto.md), "RP2040 firmware" and "KB2040 by hand".

## Where the board may be attached

- **Silicon before B2:** on a root port of the host, or on a hub port with no busy device beside it. On a busy bus such a chip can fail to leave bus reset (erratum RP2040-E5), and its boot ROM's USB loader has no workaround, so the firmware enables none either.
- **Every silicon revision:** not behind a VL805 host controller, such as a Raspberry Pi 4's. The chip's USB controller can hang on certain bus errors there (erratum RP2040-E15); TinyUSB's workaround is turned off, since it costs a fifth of the bandwidth on every other host.
- **One at a time:** `picotool` and the board commands act on the one RP2040 attached to the host.
- **With nothing wired to its pins, for `make board`:** its case of every user pin drives all 20, high and low.

`picotool save -r 0x0 0x20 rom.bin` reads the boot ROM's version from byte 0x13: 3 is B2.
