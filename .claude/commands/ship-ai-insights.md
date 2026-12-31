---
description: Commit and push the current work, build it on Codemagic for TestFlight, monitor to completion, fix and retry on failure.
argument-hint: "[optional commit message]"
allowed-tools: Bash, Read, Edit, Write, Grep, Glob, WebFetch
---

# /ship-ai-insights — build the current branch for TestFlight

Follow "Shipping a build" in `CLAUDE.md` for the branch that is checked out, from the commit up to the confirmed
TestFlight build number. Do not switch branches. Use `$ARGUMENTS` as the commit message when it is given.

Starting a build is not the end of the task: watch it to a final state and report the outcome.
