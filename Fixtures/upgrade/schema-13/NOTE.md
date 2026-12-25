# schema-13 fixture

A whole store of schema version 13, written by the programs built from commit `984c814`, not by the
migrations of the current code.

To make it again:

1. `git archive 984c814 | tar -x -C <dir>`
2. In `<dir>`, two builds (the last `--product` of one command wins): `swift build -c release --product commline`, then
   `swift build -c release --product commline-service`
3. `python3 Fixtures/upgrade/make-upgrade-store.py <dir>/.build/release <out> --mail-id --grant --start-rule`
   (the script of the current tree is the one that was used).

The store holds one right to start (`bob`, by the letters of `alice`) made before the mail, so that
mail stored before schema 14 waits under a live rule.

Names, ids and tokens are synthetic and belong to a throw-away store.
