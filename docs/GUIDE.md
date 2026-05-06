# A Guide to Agent Orchestration with Unix Tools, `subdo`, `pu.sh`, and `pi`

> "Agents are just Unix filters with identity."

This guide walks you from a fresh box to a working multi-agent system, using
`subdo`, the `pu.sh` LLM filter, the `pi` agent harness for heavy lifting, and
tools that have shipped with Unix for forty years. It is opinionated. It is
also incremental: every section earns its complexity.

The thesis is simple:

1. **Identity** is a Unix user.
2. **Configuration** is the home directory.
3. **Tools** are programs in `~/bin`.
4. **Memory** is files.
5. **Coordination** is pipes, scheduling, and queues.
6. **Intelligence** is an LLM CLI — `pu.sh` for filters, `pi` for sessions.
7. **Invocation** is `subdo`.

You don't get to skip steps 1–6 by jumping to a framework — you just hide them.

---

## Table of contents

- [0. Mental model](#0-mental-model)
- [1. Set up an agent user](#1-set-up-an-agent-user)
- [2. The `subdo` primitive](#2-the-subdo-primitive)
- [2.5 The shim family](#25-the-shim-family)
- [3. Choose your CLI: `pu.sh` vs `pi`](#3-choose-your-cli-push-vs-pi)
- [4. Composition patterns](#4-composition-patterns)
- [5. Scheduling and async](#5-scheduling-and-async)
- [6. Messaging between agents](#6-messaging-between-agents)
- [7. Tools, capabilities, and `$PATH` sandboxing](#7-tools-capabilities-and-path-sandboxing)
- [8. Memory](#8-memory)
- [9. Observability](#9-observability)
- [10. Security & policy](#10-security--policy)
- [11. The hybrid pattern: `pu.sh` for filters, `pi` for power](#11-the-hybrid-pattern-push-for-filters-pi-for-power)
- [12. When to graduate to `agentd`](#12-when-to-graduate-to-agentd)
- [13. Anti-patterns](#13-anti-patterns)
- [Appendix A — `pu.sh` reference card](#appendix-a--push-reference-card)
- [Appendix B — `pi` reference card](#appendix-b--pi-reference-card)
- [Appendix C — recommended reading order](#appendix-c--recommended-reading-order)

---

## 0. Mental model

Three layers, top-down:

```
┌────────────────────────────────────────┐
│  Behaviour: pipelines, schedules, ...  │   ← shell, cron, make, redis
├────────────────────────────────────────┤
│  Invocation: subdo <agent> <cli> ...   │   ← this is the load-bearing line
├────────────────────────────────────────┤
│  Identity:   Unix user + home dir      │   ← useradd, /home/agent_*/, .profile
└────────────────────────────────────────┘
```

`subdo` lives at the boundary between **identity** and **behaviour**. It does
one thing: load a user's full login environment, then `exec` your command.
Everything above it composes; everything below it is operating-system standard.

**Three rules to keep this clean.**

> 1. *No agent is invoked except through `subdo`.*
>    Anything else (cron, FIFO reader, Makefile, REPL) eventually calls `subdo`.
>
> 2. *Identity is files, not flags.*
>    If two invocations need different state, that's two agent users — not two
>    `--prompt` flags.
>
> 3. *The CLI is a function.*
>    Stdin in, stdout out, exit code is success/failure. If you want a daemon,
>    that's a different layer (see § 12).

---

## 1. Set up an agent user

Each agent gets a real Unix account. This is where the conversation pushed back
on the literal "agents-as-shell-users" interpretation: don't give them a login
shell, but **do** give them a home directory.

The fast path — `scripts/new-agent.sh` does all of this idempotently and
writes the sudoers drop-in for you:

```bash
sudo scripts/new-agent.sh agent_alice
# ...prints the verification subdo --dry-run output
```

The longhand, if you want to see what's happening:

```bash
sudo useradd -m -s /usr/sbin/nologin agent_alice    # -m home, nologin shell
sudo cp -r agents/alice/. /home/agent_alice/        # template dotfiles
sudo chown -R agent_alice:agent_alice /home/agent_alice
sudo chmod 700 /home/agent_alice                    # private home
# then add the sudoers drop-in from § 10.2
```

`new-agent.sh` is also re-runnable: it won't clobber existing dotfiles, but
it *will* re-fix permissions and refresh the sudoers entry. Useful when you
edit a template and want to ship the diff to all running agents.

`/home/agent_alice/` now contains:

| File | Role |
|---|---|
| `.profile` | identity: env vars (`AGENT_NAME`, `AGENT_MODEL`, `AGENT_SYSTEM`, `PATH`) |
| `.pu_prompt` | system prompt (loaded into `AGENT_SYSTEM` at login — see below) |
| `.plan` | one-line "what am I doing" — surfaced by `finger`/`subdo-finger` |
| `.project` | longer-running role description |
| `AGENTS.md` | structured doc (read by `pi`; not by `pu.sh`) |
| `bin/` | per-agent toolbox; `.profile` puts it on `$PATH` |
| `.memory/` | append-only state (created by `.profile`) |

### How `pu.sh` finds its prompt

`pu.sh` reads its system prompt from the **`AGENT_SYSTEM` env var**, not a file
path flag. Long prompts in env vars are awkward, so the convention here is:

```bash
# in ~agent_alice/.profile
[ -f "$HOME/.pu_prompt" ] && export AGENT_SYSTEM="$(cat "$HOME/.pu_prompt")"
```

This keeps the prompt in a normal text file (editable, version-controllable,
viewable with `subdo-finger`), while still satisfying pu.sh's env-var contract.
The same trick works for any future config knob pu.sh adds.

`pi` follows a different convention — it reads `AGENTS.md` and per-repo
context files automatically. Both can coexist in the same agent home dir.

**Why `.profile` and not env-vars on the command line?** Because identity is
*persistent*. Tasks come and go on the command line:

```bash
subdo agent_alice --env TASK="audit /etc/sudoers" pu.sh "$TASK"   # ephemeral
```

…but `AGENT_NAME=alice`, `AGENT_MODEL=gpt-5.5`, `AGENT_SYSTEM=...` belong in
`~/.profile`. The conversation called this *"env = request, files = identity"*;
it's the cleanest separation in the system.

---

## 2. The `subdo` primitive

`subdo`'s entire job:

```bash
subdo <user> [--env K=V ...] [--debug|--dry-run] -- <command...>
```

**Semantics.** `subdo USER CMD` is approximately:

```bash
sudo -iu USER -- bash -lc 'CMD'        # non-root caller
su  -    USER -c 'bash -lc "CMD"'      # root caller
```

`-i` / `-` makes the target shell behave as if the user just logged in. That's
what loads `.profile`, `.bash_profile`, `.bashrc`, and the resulting
`AGENT_NAME`, `PATH`, `AGENT_MODEL`, `AGENT_SYSTEM` are visible to your
command.

**What you get for free:**

| Want | You get |
|---|---|
| `$HOME` correct | `/home/agent_alice` |
| `$USER` correct | `agent_alice` |
| `pu.sh` finds its prompt | because `.profile` did `export AGENT_SYSTEM="$(cat ~/.pu_prompt)"` |
| `pi` finds its `AGENTS.md` | because `pi` is started in `$HOME` |
| Per-agent tools win | because `~/bin` is first on `$PATH` |
| Filesystem permissions | UID-based; agent can only touch its own files |
| Resource caps (cgroups, ulimit) | per-UID; configure once in `/etc/security/limits.d/` |

**What `subdo` deliberately does not do:**

- It does not know what an LLM is. It exec's *your* command.
- It does not handle messaging, queueing, scheduling, memory, policy, or
  multi-agent routing. Those are separate, smaller layers (next sections).
- It does not start a daemon. If `subdo` exits, there's nothing left running.

This minimalism is the point. The conversation was emphatic: *resist the urge
to make `subdo` an agent runtime; if you do, it becomes a worse one.*

### Useful invocations

```bash
subdo agent_alice env                       # what does her shell look like?
subdo agent_alice --debug pwd               # show the resolved sudo command
subdo agent_alice which pu.sh               # is her ~/bin shadowing system pu.sh?
subdo agent_alice --env TASK="x" pu.sh "$TASK"  # ephemeral task injection
subdo --list                                # all agents on this box
subdo-finger agent_alice                    # introspect identity + plan
echo "summarise this" | subdo-write agent_alice  # one-shot notification UX
```

### Real `finger(1)` integration

Because each agent has a real Unix UID and a real `~/.plan` file,
`finger agent_alice` from the system's own `finger` command Just Works —
no `subdo-finger` needed. The conversation called this "Trick 1": the
existing tool reads the existing file. The only setup is making sure the
agent's `~/.plan` exists, which the template already does.

If you want `finger` to surface the *system prompt* as well, symlink:

```bash
sudo ln -sf .pu_prompt /home/agent_alice/.project
```

Now `finger agent_alice` shows both `Plan:` and `Project:` blocks pulled
straight from the agent's home dir. Works from any host that can `finger`
to yours, including over the network if you're brave enough to run fingerd.

---

## 2.5 The shim family

The `subdo-*` shims exist for one reason: **to let agents feel like Unix
users to the system, and let the system's own tools-of-last-resort
(`finger`, `who`, `id`, `last`, ...) keep working when the "user" is an LLM.**

The conversation called this out as the entire point — *"Unix already solved
multi-actor systems, just for humans; swap humans for agents and keep the
primitives."* Each shim corresponds to a system command an admin would
already type when investigating a problem.

| Shim | Mirrors | Asks |
|---|---|---|
| `subdo`            | `sudo` / `su -` | "run a command as this agent" |
| `subdo-finger`     | `finger(1)`     | "who is this agent and what is it doing?" |
| `subdo-write`      | `write(1)`      | "send this agent a one-shot message" |
| `subdo-wall`       | `wall(1)`       | "broadcast this prompt to every agent" |
| `subdo-w`          | `w(1)`          | "what is each agent doing right now?" |
| `subdo-id`         | `id(1)`         | "what does this agent see — uid, env, tools, callers?" |
| `subdo-last`       | `last(1)`       | "what did each agent recently run?" |

### Read-only by convention

Everything except `subdo` itself is **read-only or pure-dispatch**. None of
the shims write to an agent's home, mutate state, or change permissions —
they read files, walk `/etc/sudoers.d`, query the audit log, or fan out
through `subdo`. You can run them as a non-privileged user without sudoers
edits.

### Worked examples

`subdo-finger` — what's the equivalent of `finger alice` for an agent?

```text
$ subdo-finger agent_alice
Login:   agent_alice
Home:    /home/agent_alice
Last:    2026-05-05T18:42:11-07:00

Plan:
  Watching /var/log/syslog for anomaly patterns.
  Currently focused on: timeout spikes, OOM kills, repeated auth failures.

Project:
  Long-running role: first-pass triage of system logs before they reach a
  human SRE. Hand off anything that looks like a security incident to
  agent_judge.

System prompt (~/.pu_prompt):
  You are Alice, a careful log-analysis assistant.
  ...
```

Bonus: because each agent's `~/.plan` is a real file, the system's *own*
`finger agent_alice` works too. `subdo-finger` adds the agent-specific
sections (system prompt, AGENTS.md preview); `finger` gives you the classic
view.

`subdo-write` — `write user` for one-shot prompts:

```bash
echo "explain this stack trace" | subdo-write agent_alice
subdo-write agent_alice <<< "what went wrong with deploy 4f3a?"
cat task.txt | subdo-write agent_alice "format the answer as JSON"
```

Internally it's `subdo agent_alice pu.sh --pipe`. Having a tool literally
named `write` keeps the metaphor whole — admins reach for the tool whose
name describes the act.

`subdo-wall` — broadcast (the conversation's "send a task to all agents"):

```bash
$ subdo-wall "What's the most likely cause of the 3am latency spike?"

=== agent_alice ===
… alice's answer …

=== agent_bob ===
… bob's answer …

=== agent_judge ===
… judge's answer …
```

Same shape as `02_fanout_vote.sh` but with no `agent_*` literals in the
caller — `subdo-wall` discovers the agent set itself. With `--only` you
restrict, with `--jobs` you control concurrency, with `--pipe` you read the
prompt from stdin.

`subdo-w` — the live status board:

```text
$ subdo-w
USER               LAST                 IDLE     PLAN
agent_alice        2026-05-05T18:42:11  3m       Watching /var/log/syslog for anomaly patterns.
  last task: {"t":"2026-05-05T18:42:11-07:00","caller":"deploy","agent":"agent_alice","rc":0,"dur":4,"argv":[...]}
agent_bob          2026-05-05T18:30:01  15m      Summarizing alice's findings into 5-bullet briefs.
agent_judge        2026-05-05T17:15:22  ~1h      (no .plan)
```

Shows `LAST` (heartbeat from `~/.agent_last_run`), `IDLE` (humanised), the
first line of `~/.plan`, and — if `examples/22_audit_wrap.sh` is installed
as `subdo` — the most recent invocation from the audit log. `--since 1h`
filters; `--quiet` gives one line per agent for piping.

`subdo-id` — the debugger's first stop:

```text
$ subdo-id agent_alice
Agent:   agent_alice
Home:    /home/agent_alice
UID/GID: 2001/2001
Groups:  agent_alice agents

Identity (from /home/agent_alice/.profile):
  AGENT_NAME="alice"
  AGENT_ROLE="log-analyst"
  AGENT_MODEL="${AGENT_MODEL:-gpt-5.5}"
  ...

Tools available (~/bin):
  grep-errors
  notify-judge
  summarize-window

Callers permitted to `subdo agent_alice` (from /etc/sudoers.d):
  operator
  deploy
```

Every "why doesn't this agent see X?" question gets answered by one of those
four blocks. Use `--short` for one-line scripts, `--json` for programmatic
inspection. **Note:** `subdo-id` is read-only by design — it inspects via
`getent` and filesystem reads, never `exec`s anything as the agent (so it
doesn't show up in audit logs and won't run `.profile` side-effects).

`subdo-last` — invocation history (requires `examples/22_audit_wrap.sh`):

```text
$ subdo-last -n 5
2026-05-05T18:42:11-07:00 agent_alice    deploy       rc=0    4s  agent_alice pu.sh --pipe ext...
2026-05-05T18:30:01-07:00 agent_bob      deploy       rc=0    2s  agent_bob pu.sh --pipe summ...
2026-05-05T18:15:00-07:00 agent_alice    cron         rc=0    3s  agent_alice pu.sh check the...
2026-05-05T18:14:55-07:00 agent_judge    deploy       rc=1   12s  agent_judge pi -p analyse...
2026-05-05T18:00:00-07:00 agent_alice    cron         rc=0    3s  agent_alice pu.sh check the...
```

`subdo-last --failed` shows only non-zero exits; `subdo-last --since 1h
agent_alice` filters to one agent and one window. If you haven't installed
the audit wrapper, it tells you which file to install instead of failing
silently.

### Shims I deliberately did NOT build

For honesty about scope:

- **`subdo-talk`** — full-duplex chat. `17_tmux_panes.sh` already gives you
  this with a real terminal multiplexer; a shim would be inferior.
- **`subdo-mail`** — `examples/16_mail_inbox.sh` shows the dispatch pattern
  in 30 lines; wrapping it adds nothing.
- **`subdo-ps` / `subdo-top`** — would need a daemon to do well.
  `journalctl -f -u 'agent@*.service'` is the right answer when you're using
  the systemd template (`15_systemd_unit.service`); for cron-driven agents,
  `subdo-w` plus tailing `/var/log/agents/` gives you the same view.

### Composition

The shims compose like the system tools they mirror:

```bash
subdo-w --quiet | awk '$3 ~ /h|d/ {print $1}' \
  | xargs -n1 subdo-finger        # introspect every long-idle agent

subdo-last --failed --since 1h | awk '{print $2}' | sort -u \
  | xargs -n1 subdo-id            # who recently failed, what do they see?

subdo-wall --jobs 8 "$URGENT_QUESTION" \
  | tee broadcast.log \
  | subdo agent_judge pu.sh --pipe "pick the best answer"
```

This is the payoff for keeping the metaphor disciplined. If you'd built one
god-object `agentctl` instead, every cross-cut would be a flag combination
to remember.

---

## 3. Choose your CLI: `pu.sh` vs `pi`

Two CLIs, two roles.

**`pu.sh`** is a portable agent harness in ~400 lines of POSIX shell. It has 7
built-in tools (`read`, `write`, `edit`, `bash`, `grep`, `find`, `ls`),
multi-turn loops, JSONL event logging, pipe mode, and cost tracking. It's
small enough to read end-to-end, easy to compose with other Unix tools, and
deliberately does not try to manage long sessions, package ecosystems, or
in-repo conventions like `AGENTS.md`.

**`pi`** is the heavier coding-agent harness. It loads `AGENTS.md` and per-repo
context, manages durable sessions, exposes RPC / JSON modes for programmatic
use, and supports a wider plugin/skill surface. It's what you reach for when
the task itself is agentic — multiple turns, file edits across many sources,
test loops.

| | **`pu.sh`** | **`pi`** |
|---|---|---|
| Built-in tools | 7 (read/write/edit/bash/grep/find/ls) | richer + extensible |
| Sessions | per-call (rolling history file) | durable, named |
| Context bootstrap | `AGENT_SYSTEM` env var | `AGENTS.md`, repo conventions |
| Pipe-friendly | yes (`--pipe`) | yes, less ergonomic |
| Footprint | curl + awk, no deps | full install |
| Best for | filter-style stages, batch work | multi-step coding tasks, long sessions |
| Slogan | "compose me" | "extend me" |

### When to use which

Reach for `pu.sh` when the task fits a **single text-in / text-out call**:

- "extract anomalies from this log"
- "summarise this into 5 bullets"
- "classify each line as interesting / not"
- "format this JSON as a markdown table"

These are filters. They compose into pipelines (§ 4.1). They run hundreds per
minute. They're cheap and predictable. `pu.sh` is exactly the right shape.

Reach for `pi` when the task itself **needs the agent loop**:

- "refactor `src/` to extract this duplication, then run the tests"
- "drive a long debugging session across these five files"
- "investigate yesterday's incident, read the relevant code, propose a patch"
- "use the AGENTS.md conventions in this repo"

These need state, tool use, and repeated turns. Forcing them into a `pu.sh`
filter wastes the harness `pi` is built for.

The two coexist on the same agent: same Unix user, same `.profile`, same
`~/bin`. Only the binary at the end of the `subdo` line differs.

### Per-CLI contract (so the rest of the guide composes)

Whatever CLI you put after `subdo`, hold it to:

1. **Reads stdin** when piped to. (`pu.sh` requires `--pipe` to do this
   cleanly; see Appendix A.)
2. **Writes the answer to stdout, diagnostics to stderr.**
3. **Exit 0 on success, non-zero on failure.** (Cron, `xargs`, `make` all rely
   on this.)
4. **Reads its persistent config from files in `$HOME`,** not from giant
   command-line flags.

If a tool violates these, write a one-line wrapper in each agent's `~/bin`
that fixes it.

---

## 4. Composition patterns

Each pattern below is also a runnable file in `examples/`. The idea: most
"agent system" features turn out to be a Unix combinator with `subdo` +
`pu.sh`/`pi` in the middle.

### 4.1 Pipeline — the workhorse  ([`01_pipeline.sh`](../examples/01_pipeline.sh))

```bash
cat /var/log/syslog \
  | subdo agent_alice pu.sh --pipe "extract anomalies" \
  | subdo agent_bob   pu.sh --pipe "summarize"          \
  | subdo agent_judge pu.sh --pipe "decide if this pages an SRE"
```

Each `subdo` is its own login env, its own UID, its own audit trail. There is
no shared mutable state. This is the single most powerful shape in the whole
guide.

> ⚠️ **`--pipe` is not optional when stdin is involved.** Without it, `pu.sh`
> assumes interactive mode and emits status decoration (`[pu] checking...`)
> on stderr while still running, which is fine for terminals but breaks
> downstream parsing. `--pipe` (or `-p`) suppresses chatter and gives a clean
> answer on stdout.

### 4.2 Fan-out + judge  ([`02_fanout_vote.sh`](../examples/02_fanout_vote.sh))

Three agents, same question, judge picks. Ensemble reasoning with no library:

```bash
for a in alice bob carla; do
  ( subdo "agent_$a" pu.sh "$Q" > "$TMP/$a.txt" ) &
done; wait
cat "$TMP"/*.txt | subdo agent_judge pu.sh --pipe "pick the best"
```

(No `--pipe` on the producers because the task is a positional arg, no stdin.
Yes `--pipe` on the judge because it's reading a stream.)

### 4.3 Parallel batch  ([`03_parallel_xargs.sh`](../examples/03_parallel_xargs.sh), [`20_gnu_parallel.sh`](../examples/20_gnu_parallel.sh))

`xargs -P` is the simplest parallelism you'll ever wire up:

```bash
cat tasks.txt | xargs -I{} -P 4 -- subdo agent_alice pu.sh "{}"
```

When you need a `--joblog` (durable accounting), `--resume-failed`, or
`--delay` (start-rate throttling), graduate to GNU `parallel`:

```bash
parallel --jobs 4 --joblog j.log --resume-failed --delay 0.5 \
  -- "subdo agent_alice pu.sh {}" :::: tasks.txt
```

For *request-rate* throttling (vs `--delay`'s start-rate), see § 4.11.

### 4.4 Reactive watcher  ([`04_watcher_inotify.sh`](../examples/04_watcher_inotify.sh))

```bash
while inotifywait -qq -e modify "$FILE"; do
  subdo agent_alice pu.sh --pipe "scan latest changes" < "$FILE"
done
```

This is the cheapest event-driven agent you can build. macOS: swap
`inotifywait` for `fswatch -o`.

### 4.5 Externalised chain-of-thought  ([`09_chain_of_thought.sh`](../examples/09_chain_of_thought.sh))

Don't ask one model "think step by step." Ask one model to *list* the steps,
write each step's answer to a file, then ask a second model to merge.
Intermediate state on disk = inspectable, resumable, cacheable. Every step is
a `pu.sh --pipe` call; if a step needs file edits or tool use, swap that one
step to `pi`.

### 4.6 Map-reduce on big files  ([`08_chunked_map.sh`](../examples/08_chunked_map.sh))

Cheap parallel **map** with `pu.sh --pipe`; richer **reduce** with `pi`:

```bash
split -l 1000 big.txt chunk_
ls chunk_* | xargs -P 4 -I{} bash -c '
  subdo agent_bob pu.sh --pipe "summarize" < "$1" > "$1.sum"
' _ {}
cat chunk_*.sum | subdo agent_judge pi "merge into one coherent report"
```

This is the canonical hybrid shape: cheap CLI for the embarrassingly-parallel
half, capable CLI for the synthesis.

### 4.7 Diff two agents  ([`12_diff_agents.sh`](../examples/12_diff_agents.sh))

```bash
diff <(subdo agent_a pu.sh "$P") <(subdo agent_b pu.sh "$P")
```

Killer move when iterating on `.pu_prompt`. `process substitution` is
underused.

### 4.8 Multi-round debate  ([`24_debate.sh`](../examples/24_debate.sh))

`02_fanout_vote.sh` is one round: N agents propose in parallel, judge picks.
Debate runs R rounds: each agent sees the others' previous-round proposals
and revises. After R rounds the judge synthesises.

```bash
examples/24_debate.sh "Should we roll back deploy 4f3a?" 3 agent_alice agent_bob agent_carla
```

This is the topology that makes ensembles actually disagree productively
instead of all-confidently-wrong. Cost scales linearly with rounds; use 2–3.

### 4.9 Heavy task with `pi`  ([`13_pi_heavy_task.sh`](../examples/13_pi_heavy_task.sh))

```bash
subdo agent_alice pi "Refactor src/ to extract duplicated retry logic; run tests after each change."
```

`pi` will read files, run the test suite, edit, retry. `subdo` only contributes
identity + env. The pattern is identical to `pu.sh` invocations; only the binary
and the *kind of task* change.

### 4.10 Structured I/O with `jq`  ([`18_jq_structured.sh`](../examples/18_jq_structured.sh))

When agents need to talk to each other in a machine-readable format, ask each
one to emit JSON, then route with `jq`:

```bash
findings=$(... | subdo agent_alice pu.sh --pipe \
   'Return ONLY a JSON array of {timestamp, kind, snippet}. No prose.')
echo "$findings" \
  | jq -c '[.[] | select(.kind | test("error|fatal"; "i"))]' \
  | subdo agent_judge pu.sh --pipe \
      'Receive a JSON array; return ONLY {"page": bool, "summary": "..."}.'
```

Pin "ONLY JSON, no prose" in `~/.pu_prompt` and the constraint follows the
agent across every call without re-prompting.

### 4.11 Rate limiting  ([`14_rate_limit.sh`](../examples/14_rate_limit.sh))

Cheapest possible API budget: a `sleep` between calls.

```bash
while IFS= read -r task; do
  subdo agent_alice pu.sh "$task"
  sleep 1
done < tasks.txt
```

For burstier shapes, GNU parallel's `--delay` (§ 4.3) is better; for true
request-per-window enforcement, run a token bucket (`pv -L`) in front of the
loop.

### 4.12 Declarative orchestration with `make`  ([`Makefile`](../examples/Makefile))

```makefile
report.txt: summary.txt
	subdo agent_judge pi "Read $< and produce an exec-ready incident report"
summary.txt: anomalies.txt
	subdo agent_bob pu.sh --pipe "Summarize" < $< > $@
anomalies.txt: $(LOG)
	subdo agent_alice pu.sh --pipe "Extract anomalies" < $< > $@
```

`make report` only re-runs stages whose inputs changed. Cheap stages run
`pu.sh`; the synthesis step runs `pi`. You just wrote a DAG runner with cache
invalidation in 9 lines.

---

## 5. Scheduling and async

### 5.1 Cron — recurring agents  ([`cron.example`](../examples/cron.example))

```cron
*/10 * * * * subdo agent_alice pu.sh "check the last 10m of /var/log/syslog" >> /var/log/agents/alice.log 2>&1
0    9 * * * subdo agent_judge pi "produce a 1-page report from /var/log/agents/brief.log" > /var/reports/$(date +\%F).md
```

Use the user-cron of whoever has sudo rights to `subdo` the target agent.
Quick triage tasks are a pu.sh fit; the daily synthesis benefits from `pi`.

### 5.2 `at` — one-shots

```bash
echo 'subdo agent_alice pi "deep-dive on the 4am spike"' | at 04:30
```

### 5.3 Redis queue  ([`05_queue_redis.sh`](../examples/05_queue_redis.sh))

When you need durability across worker restarts, push a queue in front:

```bash
# producer
redis-cli LPUSH agent_alice_queue "summarise yesterday's syslog"
# worker (one per agent, run under systemd — see 15_systemd_unit.service)
while task=$(redis-cli BRPOP agent_alice_queue 0 | tail -n1); do
  subdo agent_alice pu.sh "$task"
done
```

For at-least-once semantics use `BRPOPLPUSH` onto a `processing` list and
delete on completion.

### 5.4 systemd template unit  ([`15_systemd_unit.service`](../examples/15_systemd_unit.service))

A single `agent@.service` template lets you `systemctl start agent@alice`,
`agent@bob`, `agent@judge`. You get logs in journald, restart-on-failure,
`MemoryMax=`, `CPUQuota=`. This is the answer to "what runs the queue worker?"

---

## 6. Messaging between agents

The conversation pointed at the obvious old tools: `write`, `talk`, `wall`,
`mail`, `finger`. Most of those are TTY-centric and don't suit non-interactive
agents. The two patterns that *do* survive:

### 6.1 `mail` for async, persistent inboxes  ([`16_mail_inbox.sh`](../examples/16_mail_inbox.sh))

```bash
# producer (anywhere on the host)
echo "summarise yesterday's syslog" | mail -s "task" agent_alice
# drainer (long-running, see 16_mail_inbox.sh)
formail -s sh -c '
  body=$(formail -I "" | sed "1,/^$/d")
  echo "$body" | subdo agent_alice pu.sh --pipe "answer this inbox message"
' < /var/mail/agent_alice
```

You get a real persistent inbox for free; `mail` was designed for exactly
this. Survives reboots, doesn't require both ends running simultaneously.

### 6.2 `subdo-write` — the one-shot notification shim

The `write(1)` UX from the early conversation, ported to agents:

```bash
echo "explain this stack trace" | subdo-write agent_alice
subdo-write agent_alice <<< "what went wrong with deploy 4f3a?"
```

It's a thin wrapper around `subdo agent pu.sh --pipe`, but having a tool
literally named `subdo-write` keeps the Unix metaphor (`finger` /
`subdo-finger`, `write` / `subdo-write`) intact.

### 6.3 FIFOs for streaming  ([`06_fifo_messaging.sh`](../examples/06_fifo_messaging.sh))

```bash
mkfifo -m 0600 /tmp/agent_alice_in
# reader (long-running)
while IFS= read -r line; do subdo agent_alice pu.sh "$line"; done < /tmp/agent_alice_in
# writer (any process)
echo "what's wrong with /var/log/foo?" > /tmp/agent_alice_in
```

This is exactly what `write agent_alice` would feel like, minus the TTY.

### 6.4 `tmux` panes — observability + interactive control  ([`17_tmux_panes.sh`](../examples/17_tmux_panes.sh))

One pane per agent, all in a single detachable session:

```bash
examples/17_tmux_panes.sh agent_alice agent_bob agent_judge
# C-b d to detach, `tmux attach -t agents` to come back
```

Each pane is a real interactive `pu.sh` session running as that agent's UID.
You can watch live, type into any pane, copy from any pane. This is the
closest you'll get to "agents as logged-in users you can `talk` to."

### 6.5 Cross-agent pipelines beat point-to-point messaging

If you find yourself wiring up `mail`/FIFOs between every pair of agents,
you've drifted away from the Unix philosophy. Almost always, replacing
`alice → mail → bob` with a literal pipe `alice | bob` is simpler, faster,
and easier to debug.

---

## 7. Tools, capabilities, and `$PATH` sandboxing

This is the most under-appreciated trick in the whole stack — and it gets
extra teeth with `pu.sh` because `pu.sh`'s built-in `bash` tool inherits the
agent's `$PATH`.

```bash
# In ~agent_alice/.profile
export PATH="$HOME/bin:$PATH"
```

Now `~/bin/grep-errors` shadows whatever `grep-errors` would have meant
elsewhere. Each agent gets a **toolbox**:

```
~agent_alice/bin/
  grep-errors          # alice's preset filter
  summarize-window     # tail wrapper
  notify-judge         # FIFO sender
~agent_bob/bin/
  bullet-fmt
  truncate-to-200
```

Three things this gives you that frameworks call "tool use":

1. **Capability scope.** Alice's `.pu_prompt` can confidently say "use
   `notify-judge` to escalate" because it's literally on her `$PATH`. Bob
   doesn't have it.
2. **Auditability.** What can alice do? `subdo agent_alice ls ~/bin`. Done.
3. **No tool registry.** No JSON schema, no MCP server, no manifest. Just
   files. `chmod -x` to revoke; `cp` to grant.

The conversation summarised it well: *"You get capability control without a
framework."*

### Wrapping dangerous commands  ([`21_allowlist_wrapper.sh`](../examples/21_allowlist_wrapper.sh))

When an agent needs `curl`, don't expose raw `curl`. Put a wrapper:

```bash
# ~agent_alice/bin/curl
#!/usr/bin/env bash
case "$1" in
  https://api.internal.example.com/*) exec /usr/bin/curl "$@" ;;
  *) echo "blocked: $1" >&2; exit 1 ;;
esac
```

The agent's `$PATH` finds your `curl` first — and so does `pu.sh`'s `bash`
tool when the model decides to call out. No policy engine, no tool mediator.
Just files and shadowing.

`21_allowlist_wrapper.sh` generalises this: one script you symlink into each
agent's `~/bin/` under whatever name you want to gate (`curl`, `psql`, `gh`,
…). The case-arms are your policy. *That is the whole policy engine.*

---

## 8. Memory

Three tiers, in order of complexity:

### 8.1 Tier 1 — flat files, append-only

```bash
subdo agent_alice pu.sh "$task" \
  | tee -a ~agent_alice/.memory/$(date +%F).log
```

To "recall," prepend it:

```bash
{ tail -n 50 ~agent_alice/.memory/$(date +%F).log; cat $new_input; } \
  | subdo agent_alice pu.sh --pipe "use the prior context to..."
```

This is sufficient for surprisingly many systems. The conversation called it
"RAG using Unix text tools" — `grep`/`awk` over your own logs replaces a
vector DB for any task where the query keywords actually appear in the
corpus.

`pu.sh` also writes its own rolling history to `$AGENT_HISTORY` (default
`.pu-history.json`) and event JSONL to `$AGENT_LOG`. Pin those under `$HOME`
in `.profile` so they survive across working directories.

### 8.2 Tier 2 — structured JSONL

```bash
echo "{\"t\":\"$(date -Iseconds)\",\"input\":$(jq -Rs . <<<"$IN"),\"output\":$(jq -Rs . <<<"$OUT")}" \
  >> ~agent_alice/.memory/journal.jsonl
```

Now `jq` is your query engine. Compose with `tail`, `grep`, `head`.

### 8.3 Tier 3 — vector store

Only when keyword retrieval (Tier 1/2) demonstrably fails. By the time you
know you need this, you'll know which embedding model and which store; the
right answer in 2026 isn't the right answer next year.

For tasks where `pi` is doing the work, `pi`'s own session/context machinery
handles a lot of this — don't double-implement memory if `pi` is already
maintaining a session for the same agent.

---

## 9. Observability

Every layer of the stack already produces logs. Concentrate, don't reinvent.

```bash
# stdout/stderr capture per invocation
subdo agent_alice pu.sh --pipe "..." 2> >(logger -t agent_alice -p user.warn) \
                                     >  >(tee -a /var/log/agents/alice.out)
```

```bash
# audit trail of *who ran what*
journalctl _SYSTEMD_UNIT=agent@alice.service --since "1 hour ago"
```

```bash
# pu.sh's per-call event log
jq . < ~agent_alice/.pu-events.jsonl | tail -n 50
```

```bash
# session capture (replayable) — see 19_script_replay.sh
script -q -t 2>./alice.timing ./alice.script \
  subdo agent_alice pu.sh "long task"
scriptreplay ./alice.timing ./alice.script
```

Three rules:

1. **Stamp every output line with the agent name.** `logger -t agent_alice`
   is one flag.
2. **Keep raw inputs.** Diffing yesterday's input vs today's is how you
   diagnose flaky LLM behaviour.
3. **Don't merge agent logs into one file.** One file per agent, then
   `multitail` or `lnav` for a unified view. It keeps grep tractable.

### Central audit trail  ([`22_audit_wrap.sh`](../examples/22_audit_wrap.sh))

The three rules above describe per-agent logs. Sometimes you also want
*one stream* of "every agent invocation, ever" — the answer to "what ran
between 03:00 and 04:00 last night?". The cheapest way: wrap `subdo`
itself.

```bash
sudo mv /usr/local/bin/subdo /usr/local/bin/subdo-real
sudo install -m 0755 examples/22_audit_wrap.sh /usr/local/bin/subdo
```

Now every call lands as a JSONL line in `/var/log/agents/audit.jsonl`
(`{caller, agent, rc, dur, argv}`) and as a `subdo`-tagged syslog message,
and the user-facing CLI is unchanged.

### Heartbeat / stale-agent detection  ([`25_heartbeat.sh`](../examples/25_heartbeat.sh))

Each agent's `.profile` writes `~/.agent_last_run`. That gives you a free
liveness probe — any agent that hasn't run in a while either has nothing to
do, or its scheduler died:

```bash
examples/25_heartbeat.sh 3600        # alert on agents idle > 1h
*/5 * * * * examples/25_heartbeat.sh 3600 || mail -s "stale agents" oncall@…
```

---

## 10. Security & policy

### 10.1 What `subdo` itself enforces

Nothing. It delegates to `sudo`. That's a feature: there's exactly one place
to write your policy.

### 10.2 sudoers, the only auth you need

```sudoers
# /etc/sudoers.d/agents
# Operator can become any agent, no password (because operator's *own* shell
# is already authenticated). Agents cannot become each other.
operator ALL=(agent_alice,agent_bob,agent_judge) NOPASSWD: ALL

# Don't preserve env from the caller — agents must rely on their own .profile.
# subdo passes --env explicitly so this is safe.
Defaults!/usr/local/bin/subdo  env_reset

# Audit every agent invocation to syslog.
Defaults log_input, log_output, !syslog
```

### 10.3 Per-agent capability boundary

Use UNIX permissions, not policy engines:

- `chmod 700 /home/agent_*` — agents can't read each other.
- Each agent's `~/bin` exposes only the wrappers you want them to call.
  Both `pu.sh`'s built-in `bash` tool and `pi`'s shell tool resolve through
  this `$PATH`, so shadowing is enforcement.
- Place secrets under group ownership and add only the agents that need them.
- `ulimit` / cgroups / systemd's `MemoryMax`, `CPUQuota` cap blast radius.

For stronger isolation (per-call cgroup, namespace, or full container) without
abandoning the `subdo` contract, see
[`23_container_isolation.sh`](../examples/23_container_isolation.sh) — three
modes (`systemd-run`, `nspawn`, `docker`/`podman`) with the same identity +
env-loading semantics on top.

### 10.4 Things to refuse

Drawing from the conversation's "❌ what doesn't work":

- **Don't give agents an interactive shell.** `nologin` is right.
- **Don't `sudo -E`** through `subdo`. It defeats the env separation.
- **Don't trust raw shell strings from the LLM as commands.** Wrap a small
  set of known commands (§ 7) and refuse the rest. With `pu.sh`, set
  `AGENT_CONFIRM=1` for interactive y/N gating during development.
- **Don't put long prompts or secrets in env vars on the command line.** They
  show up in `/proc/*/environ`. `AGENT_SYSTEM` set once in `.profile` is fine
  because only the agent's own UID can read its `~/.profile`.

---

## 11. The hybrid pattern: `pu.sh` for filters, `pi` for power

The two CLIs aren't competitors — they're a **layering**. The same agent
identity uses both, and `subdo` doesn't care which:

```bash
# Cheap filter — hundreds per minute, deterministic, composes in pipes.
subdo agent_alice pu.sh --pipe "is this log line interesting? yes/no"

# Heavy lifting — minutes per call, opens files, runs tests, edits source.
subdo agent_alice pi "investigate today's auth failures and propose a patch"
```

Same UID. Same `~/bin`. Same `.profile`. Two binaries.

**Heuristic for choosing per task:**

> *Can a smart human do this in one read of the input?* → `pu.sh`.
> *Does the human need to grep around, run a test, and try again?* → `pi`.

Concretely, the boundary tends to fall here:

| Task shape | CLI |
|---|---|
| Stream filter (extract / summarise / classify / format) | `pu.sh --pipe` |
| Map step in a map-reduce | `pu.sh --pipe` |
| One-shot question with no follow-up | `pu.sh` |
| Reduce / synthesis step where judgment matters | `pi` |
| Anything that should read >1 file before answering | `pi` |
| Anything that should run tests / commands and react | `pi` |
| Long debugging or refactoring sessions | `pi` |

The hybrid almost always means: **`pu.sh` for the wide, parallel parts of
your DAG; `pi` for the narrow, careful parts.** See
[`08_chunked_map.sh`](../examples/08_chunked_map.sh) and the
[`Makefile`](../examples/Makefile) for the canonical shapes.

---

## 12. When to graduate to `agentd`

You'll know it's time when you start writing the same shell glue twice:

- A central place to look up "what agents exist and what are they doing"
  (when `subdo --list` + `subdo-finger` stops scaling).
- Cross-agent state (a shared task ledger, request/response correlation).
- Centralised policy that's *more* than what sudoers can express
  (rate limits per LLM model; per-agent token budgets; cost accounting that
  spans both `pu.sh` event logs and `pi` sessions).
- Routing that's content-aware ("send anything mentioning `auth` to alice").
- Tracing that spans many `subdo` calls.

Until then, every `agentd` you build is competing with a 200-line shell
script. The shell script wins more often than you'd think.

When you do build it, the *invariant* from the conversation should hold:

> `subdo <agent> <command>` remains the only way to actually execute as an
> agent. `agentd` is the layer that *decides* what `subdo` to call next
> (and whether the command at the end is `pu.sh` or `pi`).

That's the difference between an orchestrator and a god-object.

---

## 13. Anti-patterns

A handful of things to refuse, with the reasoning:

| Anti-pattern | Why it bites |
|---|---|
| Putting the system prompt in `--prompt "..."` on every call | Prompts drift between callers. Put it in `~/.pu_prompt`, load into `AGENT_SYSTEM` from `.profile`. |
| Forgetting `--pipe` in pu.sh pipelines | Status decoration on stderr, partial buffering, and downstream parsers break in surprising ways. |
| Running agents as the same UID with `--user` flags | Loses filesystem isolation, audit, ulimit, the whole point. |
| One Redis queue for all agents, dispatched by content | You're rebuilding `agentd`. Either commit to it (§ 12) or use one queue per agent. |
| Stuffing JSON tool definitions into env vars | Files. Always files for anything > one line. |
| Long-running shell process per agent that holds an LLM session open | `subdo` is for invocation, not session management. Keep sessions inside `pi` if you need them. |
| Deep pipelines (>4 stages) with no caching | One transient failure costs you the whole pipeline. Materialise to disk between stages (§ 4.5, § 4.9). |
| Letting an agent invoke `subdo` itself | Tempting, but agents-spawning-agents through `subdo` becomes uncontrollable fast. Have a top-level orchestrator (script, Makefile, agentd) make those decisions. |
| Reaching for `pi` to run a one-line summariser | Pays the agent-loop overhead and warms the bigger model for nothing. `pu.sh --pipe` is the right shape. |
| Forcing `pu.sh` to drive a multi-file refactor | You'll end up with brittle scripted `bash`-tool calls reproducing what `pi` does natively. Use `pi`. |

---

## Appendix A — `pu.sh` reference card

`pu.sh` is the lightweight CLI you'll reach for most. Memorise these.

### Install

```bash
curl -sL pu.dev/pu.sh -o /usr/local/bin/pu.sh && chmod +x /usr/local/bin/pu.sh
```

(Per-agent install: drop into `~agent_alice/bin/pu.sh` instead.)

### Invocation forms

```bash
pu.sh "task"                    # one-shot, task as positional arg
pu.sh                           # interactive REPL (TTY only)
cat data | pu.sh --pipe "task"  # pipe in stdin, clean stdout
pu.sh --cost                    # show running cost
pu.sh --version
pu.sh --help
```

### The `--pipe` flag is load-bearing

Without `--pipe` (or `-p`):
- pu.sh assumes a TTY and emits `[pu] checking ...` decoration on stderr
- spinners, colours, prompts for confirmation
- fine for humans, painful for `xargs` / `jq` / downstream filters

With `--pipe`:
- silent stderr by default
- only the model's final answer goes to stdout
- safe to chain: `... | pu.sh --pipe "..." | ...`

### Config — env vars (and `~/.pu.env`)

```
OPENAI_API_KEY        provider key
ANTHROPIC_API_KEY     provider key
AGENT_PROVIDER        openai | anthropic
AGENT_MODEL           gpt-5.5 | claude-opus-4-7 | ...
AGENT_SYSTEM          system prompt (string — load with $(cat ~/.pu_prompt))
AGENT_EFFORT          minimal | low | medium | high | xhigh | max
AGENT_MAX_STEPS       default 100
AGENT_MAX_TOKENS      default 4096
AGENT_LOG             JSONL event log (default ./.pu-events.jsonl)
AGENT_HISTORY         conversation history (default ./.pu-history.json)
AGENT_CONFIRM         1 = prompt y/N before each tool call
AGENT_VERBOSE         1 = show extra debug
AGENT_CONTEXT_LIMIT   token budget; auto-compaction kicks in past this
```

The recommended pattern for an agent user: keep the prompt in `~/.pu_prompt`,
load it in `~/.profile`:

```bash
[ -f "$HOME/.pu_prompt" ] && export AGENT_SYSTEM="$(cat "$HOME/.pu_prompt")"
export AGENT_LOG="$HOME/.pu-events.jsonl"
export AGENT_HISTORY="$HOME/.pu-history.json"
```

Then every `subdo agent_alice pu.sh ...` call gets the right prompt and
writes its event log under alice's home, no matter what the working directory
is.

### Built-in tools (so you don't shadow them by accident)

`bash`, `read`, `write`, `edit`, `grep`, `find`, `ls` — these are pu.sh's own
tool calls. The model decides when to invoke them; they aren't shell commands
you call. To restrict any of them, intercept the underlying *system* command
via `$PATH` (§ 7) — that's the right layer.

---

## Appendix B — `pi` reference card

`pi` (the [pi-mono coding agent](https://github.com/badlogic/pi-mono)) is the
heavier of the two CLIs. Memorise these before you start using it inside
`subdo`.

### Install

```bash
curl -fsSL https://pi.dev/install.sh | sh
# or:
npm  install -g @mariozechner/pi-coding-agent
pnpm add    -g @mariozechner/pi-coding-agent
```

Per-agent install (so an agent's `~/bin/pi` shadows the system one):

```bash
sudo -u agent_alice bash -lc '
  PI_INSTALL_DIR="$HOME/bin" curl -fsSL https://pi.dev/install.sh | sh
'
```

### Invocation forms

```bash
pi                        # interactive TUI session (default)
pi -p "task"              # one-shot print mode: do task, print answer, exit
pi -p < input.txt         # one-shot, prompt from stdin
pi --mode json "task"     # JSON-lines event stream on stdout
pi --mode rpc             # JSONL RPC over stdin/stdout (programmatic driver)
pi --export sess.json out.html   # export a saved session as HTML
pi -h | -v
```

The mode you'll use most under `subdo` is `-p`. It is `pi`'s analogue of
`pu.sh --pipe` but with the full agent loop intact:

```bash
subdo agent_alice pi -p "investigate today's auth failures and propose a patch"
```

### Sessions (the feature `pu.sh` deliberately doesn't have)

```bash
pi -c                     # continue most recent session
pi -r                     # interactive picker over previous sessions
pi --session ID           # attach a specific session by id or path
pi --fork ID              # branch from an existing session into a new one
pi --no-session           # ephemeral, do not save (matches pu.sh's default shape)
pi --session-dir DIR      # override storage location
```

In-session slash commands worth knowing:

```
/session    — current session id, message count, tokens, cost
/tree       — navigate the session as a branching tree (fold/search)
/fork       — branch from a previous user message
/clone      — duplicate the active branch to a new session file
/new        — start a fresh session
/name X     — set a display name
```

For `subdo`-driven agents, set `--session-dir` to a path under `$HOME` so each
agent's sessions land alongside its other state. Add to `~/.profile`:

```bash
export PI_CODING_AGENT_SESSION_DIR="$HOME/.pi/sessions"
```

### Models, providers, thinking

```bash
pi --provider anthropic --model claude-opus-4-7
pi --model 'gpt-5.5:thinking=high'      # ":thinking" inline modifier
pi --thinking high                       # off | minimal | low | medium | high | xhigh
pi --models 'claude-opus-4-7,gpt-5.5'    # cycle with Ctrl+P in TUI
pi --list-models                         # introspect what's available
```

Provider auth is whatever the provider's SDK expects, e.g.
`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`. `pi` reads them at startup.

### Tools (built-in + restriction)

Built-ins, mirroring pu.sh: `read`, `bash`, `edit`, `write`, `grep`, `find`,
`ls`. Same `$PATH` story as § 7 — when `pi`'s `bash` tool resolves a command
name, it goes through the agent's `~/bin` first.

```bash
pi --tools read,grep,ls -p "..."   # allowlist: only let pi use these three
pi --no-builtin-tools -p "..."     # disable built-ins (use only --skill / -e)
pi --no-tools -p "..."             # text-only, like pu.sh without bash access
```

### Context loading — the `AGENTS.md` convention

This is the big difference from `pu.sh`. On startup, `pi` walks **upward**
from the working directory, concatenating every `AGENTS.md` (or `CLAUDE.md`)
it finds, plus a global one at `~/.pi/agent/AGENTS.md`. All of them are
prepended to the system prompt automatically.

For a `subdo`-launched agent, that means each agent can carry per-repo and
per-agent context without you wiring anything up:

```
~agent_alice/
  .pi/agent/AGENTS.md        # always-on for alice
  AGENTS.md                  # picked up because $PWD is alice's home
~/projects/payments/
  AGENTS.md                  # picked up only when alice runs from this dir
```

To turn it off (e.g. for a one-shot benchmark): `pi --no-context-files -p "..."`.

### System-prompt overrides

```bash
pi --system-prompt "$(cat ~/.pi_prompt)"        # replace defaults entirely
pi --append-system-prompt "$(cat ~/.house_rules)" # add on top
```

For a `subdo` agent, prefer `--append-system-prompt` and let the AGENTS.md
chain provide the bulk — that way per-repo context still composes.

### Extensions, skills, themes, prompt templates

```bash
pi -e ./my-extension.ts         # load a TS extension (repeatable)
pi --skill ./my-skill           # load a skill bundle (repeatable)
pi --prompt-template ./tpl.md   # load a named template (repeatable)
pi --theme ./dark.json          # custom theme (TUI only)
```

Each has a corresponding `--no-*` to disable discovery: `--no-extensions`,
`--no-skills`, `--no-prompt-templates`, `--no-themes`. Combine `--no-*` with
explicit loads to bypass `settings.json` and ship a deterministic invocation
— exactly what you want from cron and CI.

### Packages

```bash
pi install <npm|git|github|ssh-source> [-l]   # -l = project-local (.pi/...)
pi remove  <source> [-l]
pi update  [source|self|extensions]
pi list
pi config
```

The agent's `~/.profile` can pin extensions/skills the agent depends on:

```bash
# inside ~/.profile, conditional bootstrap
[ -d "$HOME/.pi/extensions/log-tools" ] || pi install log-tools
```

### Environment variables

| Variable | Purpose |
|---|---|
| `PI_CODING_AGENT_DIR` | config dir (default `~/.pi/agent`) |
| `PI_CODING_AGENT_SESSION_DIR` | where session files live |
| `PI_PACKAGE_DIR` | package install dir |
| `PI_OFFLINE` | disable startup network ops (helpful in cron) |
| `PI_SKIP_VERSION_CHECK` | skip update poll on every start |
| `PI_TELEMETRY` | `0` to opt out of install/update telemetry |
| `PI_CACHE_RETENTION` | `long` for extended prompt-cache TTL |
| `VISUAL` / `EDITOR` | external editor for in-session `Ctrl+G` |
| `ANTHROPIC_API_KEY` (etc.) | provider auth |

### Settings files

- `~/.pi/agent/settings.json` — per-user defaults
- `.pi/settings.json` — project-level overrides (closest one to `$PWD` wins)

For `subdo` agents the per-user file under `~agent_alice/.pi/agent/settings.json`
*is* the per-agent settings, because pi resolves it relative to `$HOME`.

### Differences from `pu.sh` worth holding in your head

| | `pu.sh` | `pi` |
|---|---|---|
| Pipe flag | `--pipe` (`-p`) | `--print` (`-p`) — same letter, different word |
| System prompt source | `AGENT_SYSTEM` env var | `AGENTS.md` chain + `--system-prompt` / `--append-system-prompt` |
| Sessions | rolling history file (`.pu-history.json`) | named, branching, resumable; first-class |
| Programmatic mode | (none) | `--mode rpc` (JSONL RPC) and `--mode json` (event stream) |
| Tool allowlist flag | (rely on `$PATH` shadowing) | `--tools a,b,c`, `--no-builtin-tools`, `--no-tools` |
| Disable context auto-load | n/a | `--no-context-files` |
| Per-call config | env vars only | env vars *or* per-flag overrides |

The `-p` collision is the single biggest paper-cut; muscle memory will betray
you. When in doubt: read it as "**p**ipe / **p**rint — same idea, different
tool".

### Recipes

**One-shot under subdo (the most common form):**

```bash
subdo agent_alice pi -p "summarise this session's failures" < session.log
```

**Resume yesterday's session for the same agent:**

```bash
subdo agent_alice pi -c -p "continue where we left off; what's still failing?"
```

**Programmatic driver from a Makefile / orchestrator:**

```bash
subdo agent_alice pi --mode rpc < requests.jsonl > responses.jsonl
```

**Deterministic CI invocation (no surprises from settings.json):**

```bash
subdo agent_alice pi -p \
  --no-extensions --no-skills --no-prompt-templates --no-themes \
  --no-context-files \
  --append-system-prompt "$(cat ~/.pi_prompt)" \
  --tools read,grep,ls,bash \
  "$TASK"
```

**Export a session for a human review:**

```bash
subdo agent_alice pi --export ~/.pi/sessions/abc123.json /tmp/review.html
```

---

## Appendix C — recommended reading order

1. This guide § 0–2 (mental model + setup)
2. `examples/01_pipeline.sh`
3. This guide § 3 (CLI choice) and § 4 (composition)
4. `examples/Makefile` and `examples/cron.example`
5. This guide § 7 (tools / `$PATH` sandboxing) — the under-appreciated win
6. `examples/05_queue_redis.sh` and `examples/15_systemd_unit.service`
7. `examples/13_pi_heavy_task.sh` — see what changes when capability matters
8. This guide § 10 (security) and § 11 (hybrid)
9. The original brainstorm at
   [`extracted_conversations/.../LLM-based Unix Users.md`](../extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md)
   — it's worth reading end-to-end after you've used the patterns.
