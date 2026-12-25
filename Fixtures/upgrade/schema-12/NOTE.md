# schema-12 fixture

A whole store of schema version 12, written by the programs of commline 0.4.0 (commit `c725ed2`), not
by the migrations of the current code.

To make it again:

1. `git archive c725ed2 | tar -x -C <dir>`
2. In `<dir>`, two builds (the last `--product` of one command wins): `swift build -c release --product commline`, then
   `swift build -c release --product commline-service`
3. `python3 Fixtures/upgrade/make-upgrade-store.py <dir>/.build/release <out> --mail-id --grant`
   (the script of the current tree is the one that was used).

Names, ids and tokens are synthetic and belong to a throw-away store.
