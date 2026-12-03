# OptiCensus

Every AI on this Mac that can touch your work, whether you allowed it, and
what changed since you last looked. Free and open source (MIT), for macOS 13
or later, Intel and Apple silicon. Pair it with the WorkFlow app and WorkFlow
becomes its console: a task for each item that needs you, decided from your
phone.

## Install

    npm install -g opticensus

The package is the compiled tool and nothing else: no install script, nothing
downloaded at install time. Each release is built from this repository by
GitHub Actions and published with npm provenance, which links the package to
the commit and workflow that built it. Or build it yourself:

    swift build -c release          # .build/release/opticensus
    swift test                      # fixture tests; never scans the real Mac

## Use

    opticensus scan                    # look now; prints what is new or different
    opticensus show [KIND] [-v]        # the register: Needs a Decision, Unexpected, Allowed, Not Allowed
    opticensus diff [--since 2026-03-01]
    opticensus allow ITEM [--until 2027-03-31] [--reason TEXT] [--all]
    opticensus deny ITEM [--reason TEXT]
    opticensus clear ITEM
    opticensus refused [KIND]          # everything refused: by whom, when, why; and how to change it
    opticensus allowed [KIND]          # everything allowed, the same way
    opticensus export [--csv] [-o FILE]
    opticensus reads                   # what it reads and what it never keeps

    opticensus suggest                 # a suggested answer for each undecided item; decides nothing
    opticensus suggest ITEM allow|deny|clear [--until DATE] [--reason TEXT] [--by NAME]
    opticensus suggest --ask COMMAND [--as NAME] [--save]

`ITEM` is the six-character id from `show`, or part of a name or key. Add
`--json` to `scan`, `show` and `diff` for machine-readable output.

The register lives in `~/Library/Application Support/OptiCensus`
(`register.json` for the current state, `events.jsonl` for history). Use
`--store DIR` or `OPTICENSUS_STORE` to keep it elsewhere, and `--fixture DIR` to
scan a fake Mac in a folder instead of this one.

A background scan exists only if you install it:

    opticensus schedule install [--every 60]   # one launch agent, local.opticensus.scan
    opticensus schedule status
    opticensus schedule uninstall

It runs a copy of the tool kept in the store folder and writes one line per
scan to `scan.log` there. Desktop, Documents, Downloads, iCloud folders and
external drives are left alone unless you pass `--protected`, so a scan
never raises a macOS permission prompt.

## Suggestions

A suggestion is an answer someone would give, with its reason. It never
decides: the item stays where it is until a person allows or refuses it.
`show`, the menu-bar app and WorkFlow's decision card all display it, and the
suggested button is filled in.

- **The rules** run at every scan and only repeat what you have already said:
  an item that belongs with something you allowed or refused (Ollama the app,
  `ollama` the running program), or an allowance that is ending on an item
  that has not changed (suggested again for as long). Nothing open to the
  network is ever suggested allowed, and an item that changed since it was
  allowed gets no suggestion: that is the one that wants a look.
- **An assistant**, if you name one. `opticensus suggest --ask 'claude -p' --as Claude`
  hands the command the undecided items on its standard input (what the
  register holds: names, paths, versions; never a key, a prompt or a file)
  and reads back JSON: allow, deny or unsure, with one sentence. `--save`
  asks it at every scan; `suggest --ask off` stops that. Nothing is sent
  anywhere unless you give this command.
- An assistant with a shell can also record one itself:
  `opticensus suggest ITEM deny --reason "..." --by Claude`.

A suggestion is dropped when the item changes or a decision is made.

## The menu-bar app

`scripts/make-app.sh` builds `build/OptiCensus.app`: the register in the menu
bar (Unexpected, Needs a Decision, Allowed, Not Allowed), Allow / Allow Until /
Refuse on each row, "Accept N suggestions", a notification when something
appears, changes, opens to the network or comes back, a scan every hour (left
to the launch agent when `schedule install` has one), Open at Login, and the
"what it reads" page. It uses the same register folder as the command-line
tool, which rides inside the app at `Contents/Helpers/opticensus`.

The build is ad-hoc signed and runs on the Mac that built it. Giving it to
anyone else needs a Developer ID signature and notarisation (the commands are
at the top of the script).

    OptiCensus.app/Contents/MacOS/OptiCensus --window                 # the panel in an ordinary window
    ... --store DIR --fixture DIR                                     # a scratch register and a fake Mac

## WorkFlow as the console

    opticensus workflow connect [--bridge DIR]   # link once; WorkFlow's Agent Bridge must be on
    opticensus workflow connect --team [--project NAME] [--machine NAME]
    opticensus workflow connect --no-document    # skip the register document
    opticensus workflow status | sync | disconnect

Once linked, every item that needs a person becomes a task in an
"OptiCensus" project in [WorkFlow](https://www.opticell-limited.com/workflow),
on the Mac and the phone. With WorkFlow 6.1 or later each task carries one
decision card: **Allow**, **Allow until** a date, or **Refuse** with a
reason, and answering it closes the task. Older WorkFlow versions get two
cards instead, **Allow** and **Refuse**: tap Apply on one. Or reply on the
task, with a reason:

    allow, because we use it for client work
    allow until 2027-03-31, trial
    deny, not ours

The next scan (or `opticensus workflow sync`) records the decision and says
so on the task. Cards lapse after seven days in WorkFlow; an undecided task
gets a fresh pair. A change to an open item is posted as a comment;
an allowed item that changes gets a new task. Decisions made with `allow` and
`deny` here close their task too. It goes through WorkFlow's Agent Bridge
folder only (command files in, receipts and a snapshot out), so WorkFlow
needs no add-on and has to be running for tasks to appear.

Around the tasks:

- **Set up in one step.** The first sync creates the project (if it is not
  there) and two smart lists: *OptiCensus: needs a decision* and
  *OptiCensus: unexpected*.
- **Urgent items in My Day.** A model server open to the network, or
  something you refused that is back, is high priority, due today and in My
  Day.
- **Reviews before an allowance ends.** For `allow until 2027-03-31`, a
  *Review* task appears a week before, due on that date, with *Keep
  allowing* and *Refuse* cards (or reply `allow until` a new date).
- **The register as a document.** *OptiCensus AI register.csv* sits in the
  project's documents, and gets a new version whenever an item or a decision
  changes: the answer for a client or an auditor, with its history.
- **Several Macs, one console.** Share the project in WorkFlow with your
  team. On each Mac (WorkFlow with its Agent Bridge on, and OptiCensus), run
  `opticensus workflow connect --team --project "<the shared project>"`.
  Every task and card names its Mac, each Mac files its own register
  document, and anyone in the project can decide. A decision applies to that
  Mac only.

A card closes its task by itself. After a typed reply, WorkFlow holds
OptiCensus's "mark done" for your OK when its Ask-before setting says so; to
let it close those too, set
WorkFlow → Settings → Agent Bridge → Briefs, Check-ins & Approvals →
OptiCensus → Ask before: Nothing (the entry appears after its first task).

## What it looks at

Installed apps, running processes, launch agents and crontab, MCP
configuration (Claude Code, Claude desktop, Cursor, VS Code, Windsurf,
Gemini, Codex), listening ports, command-line assistants on the PATH, names
of AI keys in shell start-up files, Chromium browser extensions, Claude Code
plugins (and the MCP servers, language servers and hooks they bring), what
assistants may do without asking (Claude Code permission rules and default
mode, Codex approval policy and sandbox mode, Gemini auto-accept), hooks
that run commands on assistant events, and the assistants writing into
WorkFlow through its Agent Bridge (from WorkFlow 6.1, whose command history
names the sender).
`opticensus reads` prints the exact wording shown to the owner.

It keeps names, paths, versions and hashes. Arguments, scripts and
permission lists are stored only as a hash, so a change is noticed without
the content being kept. The test `testNothingSecretIsKept` plants keys and
prompts in every source and fails if one reaches the register, the history
or an export; `testAssistantSettingsAreFound` does the same for permission
rules and hook commands.

## How it decides what to say

- **new**: never seen before.
- **changed**: what the item is or can do is different (another MCP command,
  an edited launch-agent script). An allowed item goes back to Needs a Decision.
- **updated**: an ordinary version change. Recorded; an allowance stands.
- **exposed**: a model server is listening beyond this Mac.
- **back**: something marked not allowed is present again.
- **gone**: an allowed item unseen for 30 days (running state is exempt).

The tool never allows or denies anything by itself.

## Layout

- `Sources/OptiCensusCore/Sources.swift`: one small type per source.
- `Sources/OptiCensusCore/Signatures.swift`: what counts as AI. A
  `signatures.json` in the store folder replaces the built-in list.
- `Sources/OptiCensusCore/Engine.swift`: folding a scan into the register.
- `Sources/OptiCensusCore/Suggest.swift`: suggested answers (rules, an assistant).
- `Sources/OptiCensusBar`: the menu-bar app.
- `Sources/OptiCensusCore/Product.swift`: the name, in one place.
- `Tests/OptiCensusCoreTests`: a fake Mac built in a temporary folder.

## Known gaps

- The signature list was written from memory; most bundle ids are unchecked.
- A launch agent is recognised by its label and the names in its command.
  A job that starts AI from inside a plainly named script is missed.
- MCP servers that arrive through Claude Code plugins or claude.ai
  connectors are not read; nor are an assistant's pre-approved commands
  (`~/.claude/settings.json`).
- Keys kept in `.env` files or loose text files, and a proxy that forwards
  to a model server on an unlisted port, are not found.
- Safari and editor extensions, and network traffic, are out of scope for now.
