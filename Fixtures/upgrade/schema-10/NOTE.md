# schema-10 fixture

A whole store of schema version 10, written by the programs of the release tagged `v0.2.0`, not by
the migrations of the current code.

To make it again:

1. `git archive v0.2.0 | tar -x -C <dir>`
2. In `<dir>`, two builds (the last `--product` of one command wins): `swift build -c release --product commline`, then
   `swift build -c release --product commline-service`
3. `python3 Fixtures/upgrade/make-upgrade-store.py <dir>/.build/release <out> --mail-id`
   (the script of the current tree is the one that was used; it is the same file as at `v0.2.0`).

Names, ids and tokens are synthetic and belong to a throw-away store.
