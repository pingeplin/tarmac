---
name: tarmac
description: "Use this skill whenever you work inside Tarmac (TARMAC_TERM_ID is set) or are about to run any `tarmac` command, when you want to start another agent session or command beside this terminal, when a file is worth showing the user as a card on the board, or when you write a page, chart or summary for the user to see on the board. Tarmac is the terminal cockpit you may be running in: a board of live cards beside your terminal. Run `tarmac skill` first; it prints the current guide."
---

# Tarmac

Tarmac is a terminal-first macOS cockpit: an infinite board of live cards
beside your terminal. Its command line is `tarmac`.

```sh
tarmac skill         # print the guide for coding agents
tarmac open <path>   # show a file as a live card on the board
```

**Run `tarmac skill` and follow its output when you work inside Tarmac
(`TARMAC_TERM_ID` is set), and before you run any other `tarmac` command or
write a file for the board.** The guide always matches the installed `tarmac`.
This file does not change with it, so it holds no rule.

If `tarmac` is not found, or exits non-zero, continue your task. Tarmac may
not be running, and that is never a reason to stop.
