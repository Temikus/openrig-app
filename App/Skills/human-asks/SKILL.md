---
name: human-asks
description: "Use before asking the person to decide anything: whether to ask at all, and the shape that lets them answer from the Needs You list in one click (summary, context, 2-4 options with consequences, a recommendation)."
metadata:
  cli_surfaces_referenced:
    - queue create
  openrig:
    owner: openrig-app
    version: "1"
    last_verified: "2026-11-27"
    source_evidence: "rig 0.7.22 queue create --help; messaging-the-human skill"
    sibling_skills:
      - messaging-the-human
---

# Human asks

The person reads asks in OpenRig's Needs You list, often between other work. Each ask should be answerable there,
without opening a terminal. This skill covers when to ask, what an ask holds, and where to send it.
`messaging-the-human`, where your seat has it, covers delivery and replies in more depth.

## Ask, or decide alone?

Decide alone when the choice is reversible, inside your brief, and a peer seat would accept either answer. Ask the
person when it's theirs: it spends their money or time, publishes or deletes something, changes scope, or you'd be
guessing at their taste. One ask per decision. Don't ask to report progress; send an update instead.

## The four parts

1. **TL;DR**, in `--summary`: the decision as a question, under 80 characters.
2. **Context**, in `--body-file`: why it matters now, what you checked, and what happens next either way. About
   100–150 words. Needs You shows only the body, so everything the decision needs goes there. Longer material
   (logs, diffs) goes in a file whose path the body gives.
3. **Options**, in `--human-questions-file`: 2–4 options, each a label (75 characters or fewer) that says the
   consequence, such as "Ship today: the fix goes out without the slow test".
4. **Recommendation**: mark one option `"recommended": true`, and say why in one line of the body.

```bash
rig queue create --destination <id>@external --human-intent decision \
  --summary "Ship the login fix today, or wait for the slow test?" \
  --body-file brief.md --human-questions-file questions.json \
  --evidence-ref <path to the proof behind the brief> --verify --json
```

`questions.json`:

```json
[{"id": "ship", "question": "Ship the login fix today?",
  "options": [{"id": "now", "label": "Ship today: the fix goes out without the slow test", "recommended": true},
              {"id": "wait", "label": "Wait a day: the slow test runs overnight first"}]}]
```

`brief.md` ends: "I recommend shipping today: the fast suite covers the changed path, and the slow test has passed on
the last 30 runs."

Send to the registered person: the `address` from `rig gateway human list --json`, which is `<id>@external`. If nobody
is registered, say so to your lead rather than guessing an address. Block your own row on the new ask's id, not on the
person.
