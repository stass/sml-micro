# control-loop: origin

- **Source**: ours, no outside source. Two cascaded proportional-integral
  controllers with anti-windup, the usual structure of a motor drive, over a
  first-order model of the motor.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `control_loop.sml`: quantities are `int` with 16 fraction bits, their
  products taken in `i64`. The state of a tick is an immutable record the
  loop passes along.
- `control_loop.c`: the state is a struct changed in place. A product is
  shifted right arithmetically, which rounds as the SMLMicro program's
  `div` does.

## Sizes and check value

- Harness: unit iteration, check 48040.
- Problem size: 2,000 ticks: a ramp to 100 units of speed, a hold with a
  load for 200 ticks, a ramp down through zero and a hold at -50. Each
  controller is at its limit for some ticks.
- The check value is a checksum of the speed at each tick.
- Iterations: `iterations` in `control_loop.sml`, the first argument of
  `control_loop.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
