# Source origin

Repository: https://github.com/stass/strata-track

Revision: 1c464d2f6b6604ab8ad71c88fde76d3474c4338d (main, "An extension names the relations it owns")

strata-track is the core of the work tracker: it reads the facts under `docs/track/`, checks them and prints the views. SMLMicro's `tools/track` runs it on the Strata the tree carries at `tools/strata/`. Nothing of it is shipped.

The import is the committed files of the revision above, made with `git archive` of `lib`, `LICENSE`, `README.md` and `track.dl`. The SHA-256 of that archive, as a tar file of those four paths, is `17d6a4e89a57356ba0a2dd4fc77d8be45a97e33751954ae81aeae404e22903ea`. Each file sits at the same path under `tools/strata-track/`. `lib/track.rb` loads `track.dl` from the directory above `lib/`, so the two stay together.

Left out: `exe/` (`exe/track`, which `tools/track` replaces, and `exe/track-split`, a one-time converter this project does not need), `examples/`, `test/`, `SKILL.md` and the Rakefile.

License: BSD-2-Clause, whose text and copyright holder are in `LICENSE`. Each source file names it in its header.

Local changes: none. An update re-imports the whole tree together with Strata and rewrites both `ORIGIN.md` files in one commit.

| File | SHA-256 |
|---|---|
| `LICENSE` | `cf910deecf0a9135769a6e228f86be100b62cf1526aeff87782c717c408229d2` |
| `README.md` | `17e93c8574c6a6b1599eee93b8b7b4506d64c91adda5d39ec7026378735889ae` |
| `track.dl` | `2ad1aeae47b261e78301a755c5ee81825be1e474ab37207fc5cb15d62a6b55c5` |
| `lib/track.rb` | `1e560088c4714b22f6ea8a58ad36f910a02316b4795aa34be25eb194283c8fad` |
| `lib/track/split.rb` | `be712c6affad8287b96e251d913346ac8ceab622e61dc0fb196fce25f95bdc19` |
