---
description: Plan and draft the launch campaign for one idea /decide called go - positioning, copy, social posts and articles under business/launch/<idea>/
argument-hint: "<idea> [status] | <idea> plan | <idea> copy [landing-page|email-sequence|ads|video-scripts|calendar] | <idea> social | <idea> article [topic] | <idea> review"
allowed-tools: Bash(.claude/scripts/business.sh:*), Read, Write, Edit, Glob, Grep, Skill, WebSearch, WebFetch
---

## Result

!`.claude/scripts/business.sh slash launch $1 $2`

## What this is

The last business pipeline: how a **go** idea meets its audience. It runs after
`/decide`, beside `/plan-prd` - one builds the product, this drafts what is said about it.
Per idea, because each go idea launches on its own:

```
business/launch/<idea>/
├── positioning.md        /launch <idea> plan     angle, core benefit, tone - everything below reads it
├── landing-page.md       /launch <idea> copy     one file per deliverable, in this order
├── email-sequence.md
├── ads.md
├── video-scripts.md
├── calendar.md
├── social.md             /launch <idea> social   platform-native posts (content-engine)
├── articles/<slug>.md    /launch <idea> article  long-form pieces (article-writing)
└── review.md             /launch <idea> review   the quality gate over everything above
```

The result prints the idea's verdicts (`verdict_gut` from its brief, `verdict_decided`
from `decide.md`), the inputs the campaign is built on (`positioning_source`, `voice`,
`market_brief`), each deliverable as `present` or `missing` with its date, and `stale`
lines: a file older than an input it was built from.

The arguments were: `$ARGUMENTS`. The first word is the idea, the second the subcommand;
anything after that is a focus (a channel, an article topic).

## Rules, for every mode

- **Only a go idea.** If `verdict_decided` is not `go`, say what it is and stop: a
  `not-yet` needs its evidence first, a `-` needs `/decide`. The user can overrule for a
  waitlist or a smoke test - then write `**Pre-decision draft**` at the top of each file.
- **Build on what exists.** Positioning comes from `positioning_source`, the voice from
  `voice`, the audience and competitors from `market_brief`. A missing input is named,
  not silently replaced: positioning with no brandbook is labelled provisional, copy
  with no voice profile says so at the top.
- **Every claim traces back.** To the idea's brief, the market brief, the brandbook or a
  source the user gives. A number with none of those is cut.
- **Drafts, never sends.** Nothing is posted, scheduled, emailed or submitted to an ad
  platform. Publishing is the user's act.
- Write the file before reporting, with today's date at the top. A re-run revises it in
  place; there is never an `ads-v2.md`.

## mode: launch-pick

No idea named. Show the ideas from the result with their verdicts, and ask which one to
launch. Suggest the top-ranked `go` from `decide.md`.

## mode: launch-status

Show the table from the result, the `stale` lines, and **one** next step:

| Facts | Next step |
|---|---|
| no `positioning` | `/launch <idea> plan` |
| `positioning` stale | `/launch <idea> plan` - re-lock it, then the stale copy |
| a copy file missing | `/launch <idea> copy <the first missing, in order>` |
| no `social` | `/launch <idea> social` |
| everything written, no `review` or `review` older than a deliverable | `/launch <idea> review` |
| everything present and reviewed | done - say what is ready to publish |

## mode: launch-plan

Load `marketing-campaign` and run **Phases 1 and 2** only. Phase 1 reads the market brief
and the idea's brief; research only what they leave open, and say what. Write
`positioning.md`: the core benefit statement, the positioning formula, the campaign
angle, the tone profile (from the voice profile when it exists), the channels, and the
open questions.

**Stop and show the angle.** Every later file is written from it, so the user approves it
before any copy. This is the only stop.

## mode: launch-copy

Needs `positioning.md`; if it is missing, say so and offer `plan`. Load
`marketing-campaign`, **Phase 3**. A type after `copy` writes that one file; no type
writes every missing one in the order above - each layer informs the next, so the
landing page comes first. Ads carry 3-4 variants; the calendar names each piece's
channel, day and dependency.

## mode: launch-social

Needs `positioning.md`. Load `content-engine`; the anchor is the positioning and the
landing page. Write `social.md` with a section per platform. A focus after `social`
narrows it to one platform.

## mode: launch-article

Needs `positioning.md`. Load `article-writing`. The topic after `article` is the brief;
with none, propose three from the positioning and the market brief and ask. Write
`articles/<slug>.md`, the slug kebab-case from the title.

## mode: launch-review

Load `marketing-campaign`, **Phase 4** and its **Quality Gate**. Read every file in the
directory and write `review.md`: each finding with its file and line, cross-channel
mismatches (an ad claim the landing page does not make), and open questions before
anything goes live. Fix nothing silently: list the fixes, and apply them only when the
user says so.

## mode: launch-unknown

Say the subcommands that exist - `status` (or nothing), `plan`, `copy`, `social`,
`article`, `review` - and stop.

## Refuse

- **Never write outside `business/launch/<idea>/`.** Not the brandbook, not the market
  brief, not the idea's brief - those belong to the commands that wrote them.
- **Never publish or send.** No posting tool, no email, no ad account.
- **Never start a task.** A landing page that needs building is a `/plan-prd` task; say
  so, with `landing-page.md` as its source.
