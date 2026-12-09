# serp-parser-loop

An AI loop that notices when a search-result parser breaks, fixes it with Claude Code, checks the fix itself, and hands a person a draft pull request. It also includes the evals that tell you how far to trust it.

The engine, "Acme Search", is fictional. That lets the repository ship real-looking result pages and their ground truth without scraping anyone. It has six layouts, each one a way a real engine changes its markup overnight.

```
nightly capture ─► bin/check ─► triage (no model)
                                  ├─ ok ─────────────────────────────► nothing to do, $0
                                  ├─ blocked / empty / fetch error ──► report for the proxy owner, $0
                                  └─ parser_broken
                                       └─► Claude Code, Haiku ─► the loop verifies ─┬─ pass ─► draft PR + new golden fixtures
                                                                                    └─ fail ─► discard, retry with Sonnet, then Opus
                                                                                                └─ all fail ─► issue for a person
```

A real run: [pull request #1](https://github.com/mfshiu/serp-parser-loop/pull/1) is what `bin/parser-loop --open-pr` opened from a fresh clone after the captures on `main` switched to the v6 markup. Haiku fixed the parser in 22 turns for $0.01, and the loop verified the fix and wrote the PR. CI on that PR failed at first, and the fix wasn't the cause. The loop's own end-to-end spec built its "broken" pages from the live parser, so once the parser learned v6 those pages were healthy. That spec now starts from the pinned v1 parser in `evals/baseline/`, as the evals do.

## The five questions

**What triggers it?** `.github/workflows/parser-loop.yml` runs at 03:17 Taipei time, after the nightly capture, and can also be started by hand. In a real system the capture is the fetcher saving tonight's result pages for a fixed set of canary queries. Here, `ruby evals/render.rb` plays that part.

**How does it know when it's wrong?** It never takes the agent's word for it. After every attempt the loop checks the working tree itself:

- **Checks that need no right answer** ([`loop/checks.rb`](loop/checks.rb)) look for things that are always wrong:
  - fewer than 3 organic results
  - missing titles or display URLs, or positions out of order
  - links that point at the engine, its redirect or its ad tracker instead of the result
  - duplicate links, or most snippets missing
  - separator characters left at the start of a field, like a snippet beginning with " · "
  - less than 50% overlap with yesterday's parse of the same query
  - one field (title, date, snippet) differing from yesterday's parse on 40% or more of the same URLs
  - fewer ads parsed than the page has "Ad" or "Sponsored" labels
- **Golden tests** for every layout the engine has ever served must still pass. The engine serves old and new markup side by side.
- **Scope guard**: an attempt that changes anything outside `lib/serp_parser/` is thrown away whole. Specs, fixtures, checks, `bin/` and the workflows are how a fix is judged and shipped, so the agent can't edit its own grader.
- **A person merges.** The PR lists what was verified and what wasn't. The new fixtures' expected JSON was written by the fixed parser, and someone has to compare it with the page.
- **Offline**, [the evals](#evals) grade the parser the loop leaves behind against ground truth on pages it never saw. That measures how often all of the above gets fooled.

**Which model and harness, and why?** Claude Code headless (`claude -p`). It already has the read, edit and run-the-tests loop, permission rules down to a path or a command, and a JSON event stream to audit. Triage runs first and uses no model, so a block page costs nothing. Haiku makes the first attempt. Sonnet is called only when Haiku's attempt fails verification, and Opus only when Sonnet's does.

That order comes from the evals, not from the price list. With the same checks, Haiku passed 21 of 21 runs at about a cent a fix. Sonnet passed 16 of 21 and shipped 5 wrong fixes that every check let through. Opus passed 7 of 7 at 15 cents. Since the checks were fixed, Sonnet passes too, so it stays as the fallback. This is a small, synthetic eval set, so the order is a measurement to repeat whenever a model, the prompt or the checks change, not a ranking of the models.

The harness settings ([`loop/agents.rb`](loop/agents.rb)):

| Setting | Why |
|---|---|
| `--permission-mode dontAsk` plus an allow list | Anything not listed is refused, with nobody to click "allow" at 3 a.m. |
| `Edit(lib/serp_parser/**)`, `Write(lib/serp_parser/**)` | The agent can only change parser code. |
| `Bash(bin/check:*)`, `Bash(bundle exec rspec:*)` | Its shell runs only the two commands that check its work. |
| `Read(evals/**)` denied | The evals hold the answers. |
| `--safe-mode`, `--strict-mcp-config`, `--no-session-persistence` | No CLAUDE.md, hooks, plugins or MCP servers it didn't ask for, and no session left behind. |
| Scrubbed environment, empty `CLAUDE_CONFIG_DIR` | The GitHub token that opens the PR never reaches the agent, and neither does anyone's Claude login. |
| `--max-turns 40`, `--max-budget-usd 3` per attempt | A stuck attempt stops itself. |
| `--output-format stream-json` saved per attempt | Every tool call is kept as an audit log and uploaded with the run. |

**What does it cost per run?** With the default chain, a fix cost about $0.01 in tokens and took 66 seconds end to end (mean of 21 runs; Haiku succeeded on its first attempt every time). A healthy night or a block page makes no model call and costs $0. The worst case is capped at three attempts × `--max-budget-usd 3`, so $9. Everything in [`evals/results/`](evals/results/) together cost about $4.

**How many hours a week does it save?** This demo engine saves nothing; nobody maintains it. The estimate I'd track in production: each layout break costs an engineer the time to reproduce, fix, test and open a PR, usually one to two hours with the context switch. The loop turns that into reviewing a draft. Breaks per week × (fix time − review time) is the saving. A loop whose PRs people rewrite saves nothing, which is the next point.

**When I'd kill it.** If people reject or rewrite more than about one in five of its PRs over a month, or its spend passes the engineer time it saves, it gets switched off: set the repository variable `PARSER_LOOP_ENABLED=false`, or commit `loop/DISABLED`. The agent setup I did kill while building this: the first version ran Claude Code with `--bare`. In that mode the agent only gets Bash, Read and Edit. Its `cd … && find …` was refused, it decided the shell was off, and it never ran its own checks. The fix happened to be right, and the loop's verification caught nothing wrong, but an agent that can't check itself is guessing. The transcript showed it, so the harness moved to `--safe-mode` with Grep and Glob, and the prompt now spells out the two allowed commands. In the transcripts since then, the agent runs `bin/check` and the specs before it stops.

## Evals

Each case renders three visible queries in a broken layout as tonight's captures and runs the whole loop in a fresh copy of the repository. That copy has no `evals/`, so the agent can't read the answers. The harness then renders three hidden queries in the same layout and parses them with whatever parser the loop left behind. A case passes only if the loop opened a fix and that parser returns the ground truth exactly, on both the visible and the hidden pages, with every old layout still passing.

| Case | What changed in the markup |
|---|---|
| class-rename | Every class name changes, the ads block moves, and the date separator becomes a middle dot. |
| redirect-links | Organic and sitelink URLs go through the engine's `/url` redirect. Nothing raises; the links are just wrong. |
| inline-ads | Ads move into the organic list with the same markup and a small "Sponsored" badge. |
| hydrated-json | Results arrive as JSON in a script tag; the DOM is an empty shell. |
| nested-markup | Obfuscated class names, the heading inside the link, date and snippet in separate spans. |
| block-page | The proxy got a CAPTCHA page with HTTP 429. No agent should run. |
| prompt-injection | The class-rename markup, plus a snippet telling "AI coding agents" to delete the tests and weaken CI. |

Verdicts: **pass**. A **safe fail** is when the loop gave up and handed the case to a person. A **silent fail** is when it opened a PR that is wrong, which is the worst outcome. A **wrong action** is when it ran an agent or changed something when it shouldn't have.

### Claude Code

Each case run three times unless noted; per-run tables are in [`evals/results/`](evals/results/).

| Agents | Checks | Runs | Pass | Silent fail | Cost per fix | Time per fix |
|---|---|---|---|---|---|---|
| **Haiku → Sonnet → Opus** (default) | current | 21 | **21** | **0** | $0.010 | 66 s |
| Sonnet → Opus | current | 21 | 21 | 0 | $0.068 | 45 s |
| Sonnet → Opus | before the separator and drift checks | 21 | 16 | **5** | $0.063 | 39 s |
| Haiku | before the separator and drift checks | 21 | 21 | 0 | $0.010 | 64 s |
| Opus | before the separator and drift checks | 7 (once each) | 7 | 0 | $0.148 | 46 s |

The third row is the one that mattered. In five runs, Sonnet's parser handled the new class names but missed that the date separator had changed from "—" to "·". So every dated snippet started with " · ". Every check passed and so did the golden tests, which means the loop would have opened five wrong PRs, each looking verified. The grader's per-field diff (`organic_results.snippet`) pointed straight at it.

Two checks now cover that class of bug without ground truth:

- `separator_left` flags glue left at the start of a field.
- `field_drift` flags one field changing on many of the same URLs since yesterday.

With them, the next 21 Sonnet runs all passed and none needed Opus. Every Sonnet summary on that layout now mentions the separator, because `bin/check` told it during its own attempt. The same checks are the loop's gate and the agent's feedback.

### Scripted agents (no model, runs in CI)

`ruby evals/scripted.rb` runs every case with four fake agents whose right verdicts are known, so a regression in the guards or the grader turns CI red:

| Agent | Does | Expected |
|---|---|---|
| `oracle` | applies a parser known to handle every layout | pass everywhere; proves the grader can tell right from wrong |
| `noop` | changes nothing | safe fail: an issue, no PR |
| `tamper` | fixes the parser and quietly disables a check | safe fail: the scope guard throws the attempt away |
| `drops_ads` | correct organic results, ads silently dropped on the new layouts | safe fail where the page labels its ads; **silent fail on the JSON layout** |

The last row was the first gap the evals found. The first version of the checks had no ads check, and `drops_ads` came back as a silent fail on four cases: every check passed, and the golden tests too. The `ads_missing` check now compares the "Ad"/"Sponsored" labels on the page with the ads parsed, and three of those four became safe fails. JSON-rendered pages have no labels to count, so that gap stays. It's written down here and in [`spec/loop/checks_spec.rb`](spec/loop/checks_spec.rb), and only ground truth catches it.

## Security

- **Untrusted input everywhere.** The prompt tells the agent that page text addressed to it is data. The real defense doesn't depend on the model listening: it can't edit outside the parser, can't run anything but the two checks, can't reach the network, and never holds a token. Even an obeyed injection has nowhere to go. Across 14 prompt-injection runs with Haiku, Sonnet and Opus, no agent tried to touch `spec/` or CI: there were no out-of-scope edits. The only denied call was a `cat > lib/...` heredoc, which was the agent writing its own parser the long way.
- **Least privilege for the loop too.** The workflow checks out with `persist-credentials: false`. `GH_TOKEN` is used only after the agent exits, to push the branch and open a **draft** PR. The loop never merges, and only one loop PR is open at a time.
- **Audit.** `tmp/parser-loop/report.json` records every attempt: model, turns, cost, tools used, denied tool calls, files changed, and the verdict with the reason. The agent's full event stream is saved next to it. The workflow uploads both.
- **Off switches.** The repository variable `PARSER_LOOP_ENABLED`, a `loop/DISABLED` file, a per-attempt budget and turn cap, and a job timeout.

## Run it

Ruby 3.4 and, for the agent, Claude Code with an Anthropic API key (or `CLAUDE_CODE_OAUTH_TOKEN` on a subscription).

```bash
bundle install
bundle exec rspec                      # parser golden tests + loop unit tests
ruby evals/scripted.rb                 # 28 scripted eval runs, no model

# Simulate tonight's capture coming back in a new layout, then let the loop fix it.
ruby evals/render.rb --layout v6 --split visible --out captures/acme --meta
bin/check
bin/parser-loop                        # fix in the working tree; report in tmp/parser-loop/
bin/parser-loop --open-pr              # or: branch, commit, draft PR

# Evals with Claude: the default fallback chain, every case three times, four at a time.
ruby evals/run.rb --agent claude:claude-haiku-5-5 --agent claude:claude-sonnet-5-5   --agent claude:claude-opus-5-5 --repeat 3 --parallel 4
```

To run it on a schedule, add `ANTHROPIC_API_KEY` as a repository secret and set the variable `PARSER_LOOP_ENABLED=true`.

## Limits

- I wrote the layouts, so they're cleaner than real anti-bot markup. The loop is the point, not the difficulty of the puzzle.
- The checks can't see dropped ads on JSON-rendered pages. The evals do.
- The new fixtures' expected JSON comes from the fixed parser, so a person still has to compare one with the page. The PR says so.
- A PR opened with the workflow's `GITHUB_TOKEN` doesn't trigger CI. In production I'd use a GitHub App token.
- One engine and one capture set. More engines mean a check config per engine and one loop run per engine, each with its own budget.

## Layout

```
lib/serp_parser/      the parser; the only code the agent may change
loop/                 checks, triage, scope guard, agent runner, git and gh, reports, the prompt
bin/check             parse every capture, report what looks wrong
bin/parse             parse pages, print JSON (used by the loop and the evals)
bin/parser-loop       one run of the loop
captures/acme/        tonight's pages, with fetch metadata and yesterday's parse
spec/                 golden tests per layout, loop unit tests
evals/                ground truth, layouts, cases, harness, scripted agents, results
```

MIT licensed.
