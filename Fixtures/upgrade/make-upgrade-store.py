#!/usr/bin/env python3
"""Writes one upgrade fixture: a whole store made by the code of one revision.

Usage: make-upgrade-store.py <bin-dir> <out-dir> [--mail-id] [--grant] [--start-rule]

<bin-dir> holds the `commline` and `commline-service` built from the revision the fixture is for
(build them from a clean export of that revision, for example `git archive <rev> | tar -x -C <dir>`
followed by `swift build --product commline --product commline-service`). <out-dir> must not exist.
`--mail-id` is for a revision whose `send` takes `--mail-id` (schema 9 and later). `--grant` adds one
read grant, for a revision that has `grant add` (schema 10 and later). `--start-rule` adds a starter
token and one right to start before the mail, for a revision that has `autostart allow` (schema 13 and
later).

The script starts a throw-away service, runs a fixed scenario through real `commline` commands,
stops the service, folds the write-ahead log into the database and writes:

  <out-dir>/store/        the store folder (database file, no socket)
  <out-dir>/tokens/       the token files, one per credential
  <out-dir>/manifest.json what the upgrade test expects to find

The scenario is the same for every revision, so one test can read every fixture: two families,
a head and agents, a rule, a setting, one observer token where the revision has one, five messages
of which two are acknowledged, and a pending message for every recipient that has any.
"""
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time

BIN, OUT = sys.argv[1], sys.argv[2]
WITH_MAIL_ID = "--mail-id" in sys.argv[3:]
WITH_GRANT = "--grant" in sys.argv[3:]
WITH_START_RULE = "--start-rule" in sys.argv[3:]
if os.path.exists(OUT):
    raise SystemExit(f"{OUT} exists")

ROOT = tempfile.mkdtemp(prefix="up-", dir="/tmp")
STORE = f"{ROOT}/store"
TOKENS = f"{ROOT}/tokens"
os.makedirs(TOKENS)


def run(args, token=None, check=True):
    command = [f"{BIN}/commline", "--store", STORE]
    if token:
        command += ["--token-file", f"{TOKENS}/{token}.token"]
    done = subprocess.run(command + args, env={}, capture_output=True, text=True, timeout=30)
    if check and done.returncode != 0:
        raise SystemExit(f"commline {args} failed: {done.stderr}")
    return done


service = subprocess.Popen([f"{BIN}/commline-service", STORE], env={"HOME": ROOT, "PATH": "/usr/bin:/bin"},
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    deadline = time.time() + 15
    while True:
        if run(["owner", "init", "--token-out", f"{TOKENS}/owner.token"], check=False).returncode == 0:
            break
        if time.time() > deadline:
            raise SystemExit("the service did not come up")
        time.sleep(0.1)

    principals = {}
    for family, role, name in [("fam", "head", "lead"), ("fam", "agent", "alice"),
                               ("fam", "agent", "bob"), ("other", "agent", "carol")]:
        created = run(["principal", "create", "--family", family, "--role", role, "--name", name,
                       "--json"], token="owner")
        document = json.loads(created.stdout)
        principal = document.get("id") or document["result"]["id"]
        run(["credential", "issue", principal, "--token-out", f"{TOKENS}/{name}.token"], token="owner")
        principals[name] = principal
    run(["rule", "add", "fam", "other"], token="owner")
    run(["setting", "set", "messaging.wait", "30", "--scope", "global"], token="owner")
    if WITH_GRANT:
        run(["grant", "add", "--reader-principal", principals["lead"], "--target-family", "other"],
            token="owner")
    observer = run(["observer", "issue", "--token-out", f"{TOKENS}/observer.token"], token="owner",
                   check=False).returncode == 0

    if WITH_START_RULE:
        run(["starter", "issue", "--token-out", f"{TOKENS}/starter.token"], token="owner")
        run(["autostart", "allow", "--agent", principals["bob"], "--from-principal", principals["alice"]],
            token="owner")

    def send(sender, recipient, subject, mail_id=None):
        args = ["send", "--to", principals[recipient], "--subject", subject, "--body", f"body of {subject}"]
        if mail_id and WITH_MAIL_ID:
            args += ["--mail-id", mail_id]
        return run(args, token=sender).stdout.strip().splitlines()[-1].split()[-1]

    messages = {}
    messages["m1"] = send("alice", "bob", "first", "11111111-1111-4111-8111-111111111111")
    messages["m2"] = send("alice", "bob", "second", "22222222-2222-4222-8222-222222222222")
    messages["m3"] = send("bob", "alice", "third")
    messages["m4"] = send("lead", "carol", "fourth")
    messages["m5"] = send("alice", "lead", "fifth")
    run(["acknowledge", messages["m1"]], token="bob")
    run(["acknowledge", messages["m3"]], token="alice")
finally:
    service.terminate()
    try:
        service.wait(10)
    except subprocess.TimeoutExpired:
        service.kill()
        service.wait(10)

database = f"{STORE}/commline.sqlite"
connection = sqlite3.connect(database)
version = connection.execute("PRAGMA user_version").fetchone()[0]
connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
connection.close()
for leftover in ("commline.sock", "commline.lock", "commline.sqlite-wal", "commline.sqlite-shm"):
    path = f"{STORE}/{leftover}"
    if os.path.exists(path):
        os.remove(path)

manifest = {
    "schema_version": version,
    "grants": 1 if WITH_GRANT else 0,
    "start_rules": 1 if WITH_START_RULE else 0,
    "principals": principals,
    "observer": observer,
    "messages": messages,
    "acknowledged": ["m1", "m3"],
    "pending": {"bob": ["m2"], "carol": ["m4"], "lead": ["m5"], "alice": []},
    "mail_ids": {"m1": "11111111-1111-4111-8111-111111111111",
                 "m2": "22222222-2222-4222-8222-222222222222"} if WITH_MAIL_ID else {},
    "subjects": {"m1": "first", "m2": "second", "m3": "third", "m4": "fourth", "m5": "fifth"},
}
os.makedirs(OUT)
shutil.copytree(STORE, f"{OUT}/store")
shutil.copytree(TOKENS, f"{OUT}/tokens")
with open(f"{OUT}/manifest.json", "w") as handle:
    json.dump(manifest, handle, indent=2, sort_keys=True)
    handle.write("\n")
shutil.rmtree(ROOT)
print(f"wrote {OUT} at schema {version}")
