# Source origin

Repository: https://github.com/stass/ruby-strata (`strata-datalog` on rubygems.org)

Revision: 3b271d8c8fa7dcc8539677d0f64f3901d9387129 (master, "A block head named by its distance back, not its index (R21, R64)")

Strata is a stratified Datalog engine that runs in the Ruby process that uses it. SMLMicro's formal specifications under `spec/` run on it, and so does the work tracker (`tools/strata-track`). Nothing of it is shipped, and nobody needs it to build firmware.

The import is the committed files of the revision above, made with `git archive` of `lib`, `LICENSE`, `LANGUAGE.md` and `README.md`. The SHA-256 of that archive, as a tar file of those four paths, is `e8fb17a6150d1e02ceef7c957aba18ef36c95db8611f6820baa4bdca97dbd4ff`. Each file sits at the same path under `tools/strata/`.

Left out: `exe/`, `test/`, `docs/`, the gemspec and the Rakefile.

License: MIT, whose text and copyright holder are in `LICENSE`. Each source file names it in its header.

Local changes: none. An update re-imports the whole tree from a newer revision, reruns `make spec` and `tools/track`, and rewrites this file, in one commit.

| File | SHA-256 |
|---|---|
| `LANGUAGE.md` | `e45b88d501642d3d510322e14e52411b5c5fd719b1fe447a0a4fd269f0e9d833` |
| `LICENSE` | `2ef4c5842333fd8ca843444ebb3b7856b93dd7683de649454cbe82a623d5bc1e` |
| `README.md` | `5fe8a7b5191103f30b421eb3101bf7560d6c4405ef5ee1be2aed3e1e18ebdc02` |
| `lib/strata.rb` | `efd8d907ad475b33e7071a7864000cdb12b505b1ae5f5380de8082316baf904f` |
| `lib/strata/checker.rb` | `c68dab2ed43a20e773a67097c4b99810d9756a08bc156518d1a17000ecc640d4` |
| `lib/strata/cli.rb` | `b51a977ed2347b7f31e45a5dd64babf425dfbf103b57f5e5700373ccff3e5c1d` |
| `lib/strata/compile.rb` | `ade7a97f8a5323b994297cf41d22b61d3e4c6eb42396aa791d369812354b7947` |
| `lib/strata/database.rb` | `00d12f9caa37affa55ce7fe79bc6cd7ad2c758090b562a05b9cb7ee5cfca152d` |
| `lib/strata/declarations.rb` | `1f4406682ddf6ad6ad96298d631fdba1387532e2d7ead6bd516fb1a3a20abac6` |
| `lib/strata/errors.rb` | `94fbece86f0ead4a479d49095f22b406b466e9cbb200945f1b364959f684e758` |
| `lib/strata/evaluator.rb` | `7d7ad983ef8a4b3fbd0f0b336983e3e8de9930d5d6f4172cf15618ee74200493` |
| `lib/strata/fact_reader.rb` | `c482b84f571fabdd5c61056cf9c0f60adb8e2f44c703dee0762402b4de4948fa` |
| `lib/strata/findings.rb` | `bd7b589109ed16964005f027b0fc4cd2ff99b102e90d93b619e8e65abebc7d91` |
| `lib/strata/lexer.rb` | `95ec92921e8d650d9c5cd8875e4cf53945396dccccad00bd7d174f036b0a1c40` |
| `lib/strata/memo.rb` | `1705e0364af37c010ba17635c4d8e69011d602d5c85891e3a287f349a1a8f67e` |
| `lib/strata/parser.rb` | `3ac1378ad4be588af380b79fe2eff06891bf484403d9951e7ddf5825e644ca7a` |
| `lib/strata/plan.rb` | `af6eceba831fb48e4f15f57d87d6fb1ea16973f4f877d0803fabeb70509d546a` |
| `lib/strata/program.rb` | `bf57a48686c85c330715a8288ba6529db3b28183cc165349f506d290585903ec` |
| `lib/strata/query.rb` | `bec6eafb1fcc53775d91510c7dcec78b6c106723dfabbc3b6d9903da0d17d2ce` |
| `lib/strata/reading.rb` | `2e35f7598a1255b871a52282c907474087c2ced1d4b312113a2a6824e4a11ee9` |
| `lib/strata/source.rb` | `de199c92d9b16f155c95cfa9a74827538747114c64d7b1a9b02751645f13aeb6` |
| `lib/strata/statements.rb` | `411504e5f4dab4f8d271093a2fdc7298bb6883c3b753ac26a9fe6e60c2c19506` |
| `lib/strata/store.rb` | `2feefdddfa18741ec0605b615289d71c4dd81206188562e0a2aa905d873a8dda` |
| `lib/strata/syntax.rb` | `7b80f8b0e09bbee3a32aa361b6aa620c74e79a9e38328b2d97e5bbcfe44a1f1c` |
| `lib/strata/value.rb` | `6f5b091a96480465f81cade45119fd7e65074214846c9321d6b7bf46d68796e7` |
| `lib/strata/version.rb` | `005f82c6469498f52afb2651831ebbd6c5d146a138ea148b31adff543b683013` |
