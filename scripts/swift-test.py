#!/usr/bin/env python3
"""Runs `swift test` with the given arguments, and names the tests that hang.

A test's own time limit needs a free thread, so it can't end a test that has blocked them all. The job's limit then ends
everything, without a word about which test it was. After three minutes without any news this says which ones are still
running. It ends nothing: a test can be slow and well.
"""
import os
import pty
import re
import select
import subprocess
import sys

QUIET = int(os.environ.get("TEST_QUIET_SECONDS", "180"))
# Behind a pipe the tests keep their last lines to themselves, so they get a terminal.
mine, theirs = pty.openpty()
tests = subprocess.Popen(["swift", "test", *sys.argv[1:]], stdout=theirs, stderr=theirs, stdin=subprocess.DEVNULL,
                         env={**os.environ, "TERM": "dumb"}, start_new_session=True)
os.close(theirs)
running, rest = {}, b""


def show(raw):
    line = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", raw.decode(errors="replace")).rstrip("\r").split("\r")[-1]
    print(line, flush=True)
    if found := re.search(r"Test (?:Case '-\[)?(?!run|Suite|case)(.+?)(?:\]')? (?:with \d+ test cases? )?(started|passed|failed)\b", line):
        running.pop(found[1], None) if found[2] != "started" else running.update({found[1]: True})


while True:
    if not select.select([mine], [], [], QUIET)[0]:
        print(f"No news for {QUIET} seconds. Still running:", *running or ["no test"], sep="\n  ", flush=True)
        continue
    try:
        read = os.read(mine, 65536)
    except OSError:  # The terminal is gone with the last program that had it.
        read = b""
    if not read:
        break
    *lines, rest = (rest + read).split(b"\n")
    for raw in lines:
        show(raw)
if rest:
    show(rest)
sys.exit(tests.wait())
