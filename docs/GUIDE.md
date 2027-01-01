# A Guide to Agent Orchestration with Unix Tools, `subdo`, and the Cognition ABI

> "Agents are just Unix filters with identity."

This guide walks you from a fresh box to a working multi-agent system,
using `subdo`, a per-agent `agent-ask` wrapper that hides whichever LLM CLI
the agent uses (`pu.sh`, `pi`, Claude Code, a local model, a human at the
terminal), and tools that have shipped with Unix for forty years. It is
opinionated. It is also incremental: every section earns its complexity.

The thesis is simple:

1. **Identity** is a Unix user.
2. **Configuration** is the home directory.
3. **Tools** are programs in `~/bin`.
4. **Memory** is files.
5. **Coordination** is pipes, scheduling, and queues.
6. **Cognition** is any binary that obeys the [cognition ABI](COGNITION-ABI.md).
   Each agent's `~/bin/agent-think` chooses the backend; callers don't care.
7. **Invocation** is `subdo`.

You don't get to skip steps 1–6 by jumping to a framework — you just hide them.

---

## Table of contents

- [0. Mental model](#0-mental-model)
- [1. Set up an agent user](#1-set-up-an-agent-user)
- [2. The `subdo` primitive](#2-the-subdo-primitive)
- [2.5 The shim family](#25-the-shim-family)
- [3. The cognition ABI: `pu.sh` vs `pi` vs Claude Code](#3-the-cognition-abi-pu-sh-vs-pi-vs-claude-code)
- [4. Composition patterns](#4-composition-patterns)
- [5. Scheduling and async](#5-scheduling-and-async)
- [6. Messaging between agents](#6-messaging-between-agents)
- [7. Tools, capabilities, and `$PATH` sandboxing](#7-tools-capabilities-and-path-sandboxing)
- [8. Memory](#8-memory)
- [9. Observability](#9-observability)
- [10. Security & policy](#10-security--policy)
- [11. The hybrid pattern: mixing cognition tiers in one DAG](#11-the-hybrid-pattern-mixing-cognition-tiers-in-one-dag)
- [11.5 The A2A border layer](#115-the-a2a-border-layer)
- [12. When to graduate to `agentd`](#12-when-to-graduate-to-agentd)
- [13. Anti-patterns](#13-anti-patterns)
- [Appendix A — `pu.sh` reference card](#appendix-a--push-reference-card)
- [Appendix B — `pi` reference card](#appendix-b--pi-reference-card)
- [Appendix C — Claude Code reference card](#appendix-c--claude-code-reference-card)
- [Appendix D — recommended reading order](#appendix-d--recommended-reading-order)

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
| `.plan` | one-line "what am I doing" — surfaced by `finger`/`agent-finger` |
| `.project` | longer-running role description |
| `AGENTS.md` | structured doc (read by `pi`; not by `pu.sh`) |
| `bin/` | per-agent toolbox; `.profile` puts it on `$PATH` |
| `.memory/` | append-only state (created by `.profile`) |

Plus one location *outside* the agent's home: **`$AGENT_SHARED_DIR`**
(default `/var/lib/agents/shared`, mode `2770`, group `agents`).
`new-agent.sh` adds every agent to the `agents` group as a **secondary**
membership, so each agent can read/write the shared dir but their own
home stays private (mode `700`, primary group per-agent). Use the shared
dir for inter-agent coordination — drop-files, common caches, audit
trails. Don't put secrets there: anyone in `agents` can read them.

### How `pu.sh` finds its prompt

`pu.sh` reads its system prompt from the **`AGENT_SYSTEM` env var**, not a file
path flag. Long prompts in env vars are awkward, so the convention here is:

```bash
# in ~agent_alice/.profile
[ -f "$HOME/.pu_prompt" ] && export AGENT_SYSTEM="$(cat "$HOME/.pu_prompt")"
```

This keeps the prompt in a normal text file (editable, version-controllable,
viewable with `agent-finger`), while still satisfying pu.sh's env-var contract.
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
cd ~USER; sudo -H -u USER -- /bin/bash -lc 'CMD'     # non-root caller
su - USER -s /bin/bash -c '/bin/bash -lc "CMD"'      # root caller
```

`bash -l` behaves as if the user just logged in. `subdo` starts it itself, by
absolute path (on NixOS from `/run/current-system/sw/bin`), so the account's own
login shell can be `nologin`. That's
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
agent-finger agent_alice                    # introspect identity + plan
echo "summarise this" | agent-chat agent_alice   # synchronous: get her reply
echo "look at the 3am logs" | mail agent_alice   # async: drop a note in her mailbox
```

### Real `finger(1)` integration

Because each agent has a real Unix UID and a real `~/.plan` file,
`finger agent_alice` from the system's own `finger` command Just Works —
no `agent-finger` needed. The conversation called this "Trick 1": the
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

The `agent-*` and `subdo-*` shims exist for one reason: **to let agents
feel like Unix users to the system, and let the system's own
tools-of-last-resort (`finger`, `who`, `id`, `last`, ...) keep working
when the "user" is an LLM.**

The conversation called this out as the entire point — *"Unix already solved
multi-actor systems, just for humans; swap humans for agents and keep the
primitives."* Each shim corresponds to a system command an admin would
already type when investigating a problem.

The family is two namespaces that pair with each other:

- **`subdo`, `subdo-pause`, `subdo-resume`** — touch the auth/sudoers
  layer. These are the privileged ops.
- **`agent-*`** — operate on or as an agent. Read-mostly; never edit
  sudoers; never need root. Verbs read naturally as "agent &lt;verb&gt;"
  and most mirror a Unix command of the same role.

Plus one entry point that's neither — **`agnt`** is a git-style
dispatcher: `agnt foo` looks up `agent-foo` on `$PATH` and exec's it
([D23](DECISIONS.md#d23--agnt-git-style-dispatcher-not-a-monolithic-binary)).
Convenience for tab completion and discovery; doesn't add behavior.

### The shims at a glance (17 binaries + 1 alias)

| Shim | Mirrors | Asks / does |
|---|---|---|
| `subdo`            | `sudo` / `su -`     | "run a command as this agent" |
| `subdo-pause`      | (sudoers kill switch) | "stop letting anyone subdo into this agent, whatever file lets them in; says so if someone still can (reversible)" |
| `subdo-resume`     | (sudoers kill switch) | "lift the pause" |
| `agnt`             | `git(1)` dispatcher | `agnt foo` execs `agent-foo` (discovery + UX) |
| `agent-think`      | (cognition primitive) | the binary every backend implements (the cognition ABI) |
| `agent-ask`        | symlink → `agent-think` | reads as a verb-object: `subdo agent_alice agent-ask "task"` |
| `agent-chat`       | `talk(1)`           | "REPL with this agent" (`--session <id>` for memory) |
| `agent-broadcast`  | `wall(1)`           | "fan a prompt out to every agent" |
| `agent-list`       | `w(1)`              | "what is each agent doing right now?" |
| `agent-finger`     | `finger(1)`         | "who is this agent — plan, project, prompt, last login?" |
| `agent-id`         | `id(1)`             | "what does this agent see — uid, env, tools, callers?" |
| `agent-log`        | `last(1)`           | "what did each agent recently run?" (needs audit log) |
| `agent-export`     | `dump(8)`-shaped    | "snapshot this agent's identity to a tarball" |
| `agent-import`     | `restore(8)`-shaped | "restore from an `agent-export` tarball (sha256-verified)" |
| `agent-service`    | `systemctl` / `launchctl` | "manage this agent's long-lived worker (start/stop/status/logs)" |
| `agent-card`       | (A2A v1.0)          | "publish this agent's `agent-card.json`" |
| `agent-a2a-handler`| (A2A v1.0 inbound)  | per-connection JSON-RPC handler — socket-activated, no daemon (see § 11.5) |
| `agent-doctor`     | (health check)      | OK/WARN/FAIL per agent with actionable `fix:` hints — **first thing to run when something's off** |

For "drop a note in this agent's inbox, no reply expected", just use plain
`mail(1)` — agent users have `/var/mail/<name>` like any Unix account.
Send: `echo "msg" | mail agent_alice`. Read (as the agent): `subdo
agent_alice -- mail`. We removed an earlier `agent-write` because it was
just a worse version of `mail`.

For "drop a note in this agent's inbox, no reply expected", just use plain
`mail(1)` — agent users have `/var/mail/<name>` like any Unix account.
Send: `echo "msg" | mail agent_alice`. Read (as the agent): `subdo
agent_alice -- mail`. We removed an earlier `agent-write` because it was
just a worse version of `mail`.

### Read-only by convention

Everything except `subdo` itself is **read-only or pure-dispatch**. None of
the shims write to an agent's home, mutate state, or change permissions —
they read files, walk `/etc/sudoers.d`, query the audit log, or fan out
through `subdo`. You can run them as a non-privileged user without sudoers
edits.

### Worked examples

`agent-finger` — what's the equivalent of `finger alice` for an agent?

```text
$ agent-finger agent_alice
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
`finger agent_alice` works too. `agent-finger` adds the agent-specific
sections (system prompt, AGENTS.md preview); `finger` gives you the classic
view.

`agent-chat` — `talk user` for synchronous one-shot prompts (you ask,
agent processes, agent's reply prints on stdout):

```bash
echo "explain this stack trace" | agent-chat agent_alice
agent-chat agent_alice <<< "what went wrong with deploy 4f3a?"
cat task.txt | agent-chat agent_alice "format the answer as JSON"
```

For async drop-a-note, use plain `mail` — no wrapper needed:

```bash
echo "look at the 3am logs when you have a minute" | mail agent_alice
subdo agent_alice -- mail            # alice reads her inbox
```

Internally it's `subdo agent_alice agent-ask` — the agent's `~/bin/agent-think`
handles the backend. Having a tool literally named `write` keeps the
metaphor whole: admins reach for the tool whose name describes the act.

`agent-broadcast` — broadcast (the conversation's "send a task to all agents"):

```bash
$ agent-broadcast "What's the most likely cause of the 3am latency spike?"

=== agent_alice ===
… alice's answer …

=== agent_bob ===
… bob's answer …

=== agent_judge ===
… judge's answer …
```

Same shape as `02_fanout_vote.sh` but with no `agent_*` literals in the
caller — `agent-broadcast` discovers the agent set itself. With `--only` you
restrict, with `--jobs` you control concurrency, with `--pipe` you read the
prompt from stdin.

`agent-list` — the live status board:

```text
$ agent-list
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

`agent-id` — the debugger's first stop:

```text
$ agent-id agent_alice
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
inspection. **Note:** `agent-id` is read-only by design — it inspects via
`getent` and filesystem reads, never `exec`s anything as the agent (so it
doesn't show up in audit logs and won't run `.profile` side-effects).

`agent-log` — invocation history (requires `examples/22_audit_wrap.sh`):

```text
$ agent-log -n 5
2026-05-05T18:42:11-07:00 agent_alice    deploy       rc=0    4s  agent_alice pu.sh --pipe ext...
2026-05-05T18:30:01-07:00 agent_bob      deploy       rc=0    2s  agent_bob pu.sh --pipe summ...
2026-05-05T18:15:00-07:00 agent_alice    cron         rc=0    3s  agent_alice pu.sh check the...
2026-05-05T18:14:55-07:00 agent_judge    deploy       rc=1   12s  agent_judge pi -p analyse...
2026-05-05T18:00:00-07:00 agent_alice    cron         rc=0    3s  agent_alice pu.sh check the...
```

`agent-log --failed` shows only non-zero exits; `agent-log --since 1h
agent_alice` filters to one agent and one window. If you haven't installed
the audit wrapper, it tells you which file to install instead of failing
silently.

### Shims I deliberately did NOT build

For honesty about scope:

- **`agent-chat`** — full-duplex chat. `17_tmux_panes.sh` already gives you
  this with a real terminal multiplexer; a shim would be inferior.
- **`subdo-mail`** — `examples/16_mail_inbox.sh` shows the dispatch pattern
  in 30 lines; wrapping it adds nothing.
- **`subdo-ps` / `subdo-top`** — would need a daemon to do well.
  `journalctl -f -u 'agent@*.service'` is the right answer when you're using
  the systemd template (`15_systemd_unit.service`); for cron-driven agents,
  `agent-list` plus tailing `/var/log/agents/` gives you the same view.

### Composition

The shims compose like the system tools they mirror:

```bash
agent-list --quiet | awk '$3 ~ /h|d/ {print $1}' \
  | xargs -n1 agent-finger        # introspect every long-idle agent

agent-log --failed --since 1h | awk '{print $2}' | sort -u \
  | xargs -n1 agent-id            # who recently failed, what do they see?

agent-broadcast --jobs 8 "$URGENT_QUESTION" \
  | tee broadcast.log \
  | subdo agent_judge agent-ask "pick the best answer"
```

This is the payoff for keeping the metaphor disciplined. If you'd built one
god-object `agentctl` instead, every cross-cut would be a flag combination
to remember.

#### Asymmetric pipelines — cheap upstream, smart downstream

The default mental model is "every agent has its own backend, configured
once, used forever." That's right. But the *choice* of backend per agent
in a multi-stage pipeline is itself a design knob worth using.

A two-stage triage → synthesis pipeline gives the upstream agent
narrowly-scoped work: take messy input, emit a clean structured list.
The downstream agent does the actual cognition: synthesize, recommend,
decide. We A/B-tested this on the alice → bob log-triage pipeline:

| alice (triage) | bob (synthesis) | Final answer quality |
|---|---|---|
| `gpt-oss:20b-cloud` | `gpt-oss:120b-cloud` | "Free up RAM and clear disk space to resolve the *ERR: OOM* and *ERR: disk full* errors." |
| `gemma4:e2b` (local 2.3B) | `gpt-oss:20b-cloud` | "Free up memory and delete or archive files to clear disk space, addressing *ERR: OOM* and *ERR: disk full*." |

Indistinguishable, sometimes the cheaper alice is *more specific*. The
takeaway: **put the cheap model where the input is messy, the
expensive model where the judgment lives.** At any real volume, alice
sees 100% of inputs and bob sees only the pre-classified subset, so a
small alice multiplies its savings.

The same shape generalizes — small classifiers gating big models is a
pattern from production ML; here it's just expressed as Unix users with
different `AGENT_MODEL` values, talking through pipes.

### Human coexistence — FAQ

The "agents are Unix users" framing implies questions about how humans
and agents share a host. The honest answers:

**Q: Can a human `subdo` into an agent?**
**A: Yes — that *is* the design.** `subdo` uses `sudo -u` under the hood;
sudoers governs who can. Whoever can `subdo agent_alice` has alice's full
identity for the duration of the call.

**Q: Do agents appear in `who(1)` / `w(1)` / `utmp`?**
**A: No.** They have `nologin` shells, so they're never "logged in" in
the traditional sense. The system's `who` won't see them. Use
`subdo --list` and `agent-list` instead — those *do* surface agents,
because we wrote them to.

**Q: Can agents own files?**
**A: Yes.** Each agent is a real UID. Files an agent writes are owned
by that UID and obey normal permissions. `chown agent_alice:agents file`
gives alice access; `chmod 750` keeps it scoped.

**Q: Can agents `ssh` somewhere?**
**A: Yes — outbound, with caveats.** Put a key in
`~agent_alice/.ssh/id_ed25519` and an `authorized_keys` on the destination
host, and alice can `ssh remote-host`. The federated cognition pattern
(§ 6.6) leans on exactly this. The agent's PATH-shadowing in `~/bin`
(§ 7) controls whether it can.

**Q: Can humans `ssh agent_alice@host`?**
**A: No, by default.** `nologin` shells refuse `ssh` logins. If you
need to (say, for an interactive REPL session), give the agent a real
shell *temporarily* (`sudo chsh -s /bin/bash agent_alice`) — but the
default is "no, that's what `subdo agent_alice` is for from your own
account."

**Q: Can agents leave notes for humans?**
**A: Yes.** `mail operator` from inside `subdo agent_alice ...` works.
Or write to a file the humans watch (`/var/log/agents/alice.findings`).
Or use `mail operator` if you've made operator a notional "agent"
just to receive messages — abuse the metaphor however helps.

**Q: Should I anthropomorphise the agents?**
**A: Up to you.** The system doesn't care whether you call them "agents"
or "service accounts" or "cognitive processes". The Unix abstractions
work either way. The `agent-finger` and `agent-list` UI leans into the
"these are users" metaphor because that's what makes the introspection
intuitive — but the underlying model is just "UID + home + PATH +
sudoers".

**Q: How many agents is too many?**
**A: Hundreds gets awkward.** `/etc/passwd` and sudoers don't love big
numbers. At that scale, you've also outgrown most of this guide and
want some kind of `agentd` (§ 12) for fleet management. For 2–50
agents, the Unix-user model is the lightest thing that works.

---

## 3. The cognition ABI: `pu.sh` vs `pi` vs Claude Code

The system is **AI-agnostic by design**. Callers write
`subdo agent_alice agent-ask "task"`; the agent's `~/bin/agent-think` decides which
LLM CLI handles it. Swapping backends is a one-line change in one file —
no caller rewrites.

The contract that every backend implements is the **cognition ABI**:
`stdin / argv / env → stdout / stderr / exit code`, with optional JSON and
streaming modes. Full spec at [docs/COGNITION-ABI.md](COGNITION-ABI.md);
this section is the picking guide.

### The three cognition tiers

Different backends fit different points on the spectrum. The ABI is the
same for all three.

```
┌─────────────────────────────────────────────────────────────┐
│  Tier 3 — Agentic    "goal → plan + tool use + filesystem"  │
│  Multi-step. Edits files. Runs tests. Retries.              │
│  Backends: Claude Code, pi --continue                       │
├─────────────────────────────────────────────────────────────┤
│  Tier 2 — Interactive  "task + context → output"            │
│  Single invocation, may invoke a few tools.                 │
│  Backends: pi -p, chat CLIs with built-in read/grep/bash    │
├─────────────────────────────────────────────────────────────┤
│  Tier 1 — Filter         "text → text"                      │
│  Stateless, composable into pipes, cheap, fast.             │
│  Backends: pu.sh, raw curl, llama-cli, ollama               │
└─────────────────────────────────────────────────────────────┘
```

### Reference implementations

The default `/usr/local/bin/agent-think` is a system-wide dispatcher that reads
`AGENT_BACKEND` from each agent's `.profile` and forwards to `pu.sh`,
`ollama`, or `pi`. So picking a backend per agent is just:

```bash
# alice does triage on cheap models
sudo sed -i 's/AGENT_BACKEND=.*/AGENT_BACKEND=pu.sh/' ~agent_alice/.profile
# judge runs synthesis on a heavier loop
sudo sed -i 's/AGENT_BACKEND=.*/AGENT_BACKEND=pi/'    ~agent_judge/.profile
```

(Or pass `--backend` to `new-agent.sh` / `new-agent-macos.sh` at create time.)

For agents that want a **different shape of cognition** — not just a
different backend — drop a custom `~/bin/agent-think` to shadow the system
one. [`examples/agent-think/`](../examples/agent-think/) ships ready-to-use variants:

| `agent-think-pu` | Tier 1 | `pu.sh --pipe` | hardcoded pu.sh (matches system default for AGENT_BACKEND=pu.sh) |
| `agent-think-pi` | Tier 2 | `pi -p` | hardcoded pi (matches system default for AGENT_BACKEND=pi) |
| `agent-think-local` | Tier 1 | `llama-cli` / `ollama` / `llamafile` | air-gapped, cost-sensitive (matches system default for AGENT_BACKEND=ollama, plus llama-cli/llamafile) |
| `agent-think-apfel` | Tier 1 | `apfel` (Apple on-device 3B, macOS 26+) | offline + free + zero-config on a recent Mac. Apple Intelligence is gated per-user — for `agent_*` users, run `apfel --serve` in your own session and set `AGENT_APFEL_SERVER=http://127.0.0.1:11434/v1` in the agent's `.profile`. |
| `agent-think-ds4` | Tier 1 | `ds4` (DeepSeek V4 Flash, antirez's Metal engine) | 1M context + disk-persistent KV-cache sessions; needs ≥128GB RAM |
| `agent-think-claude` | Tier 3 | Claude Code (`claude`) | multi-file refactor, test loops |
| `agent-think-human` | — | a real person at the terminal | high-stakes, kill-switch |

Plus **decorators** that wrap any other agent-ask and adjust behavior:

| `agent-think-strict` | promote exit 4 → exit 1 (refuse uncertain) |
| `agent-think-lenient` | accept exit 4, prefix stdout with `[UNCERTAIN] ` |
| `agent-think-budgeted` | enforce per-day call/USD budget from `~/.budget`; exit 3 when exhausted |
| `agent-think-redacted` | regex-strip API keys / tokens / JWTs / (opt) PII from the answer |
| `agent-think-a2a` | dispatch via JSON-RPC to a remote [A2A](https://a2a-protocol.org/) agent (the cognition happens on someone else's box) |

```bash
# Alice gets the budget decorator wrapping the system default
sudo install -m 0755 examples/agent-think/agent-think-budgeted ~agent_alice/bin/agent-ask
# Carla gets the heavier Claude Code backend
sudo install -m 0755 examples/agent-think/agent-think-claude ~agent_carla/bin/agent-ask
```

### Picking a tier — the heuristic

> *Can a smart human do this in one read of the input?* → Tier 1 (`agent-think-pu`).
> *Does the human need to glance at one or two related files?* → Tier 2 (`agent-think-pi`).
> *Does the human need to grep around, run a test, try again, iterate?* → Tier 3 (`agent-think-claude`).

Concretely:

| Task shape | Tier | agent-ask |
|---|:---:|---|
| Stream filter (extract / summarise / classify / format) | 1 | `agent-think-pu` |
| Map step in a map-reduce | 1 | `agent-think-pu` |
| One-shot Q&A with no follow-up | 1 | `agent-think-pu` |
| "Is this log line interesting? yes/no" loops | 1 | `agent-think-pu` |
| Reduce / synthesis where judgment matters | 2 | `agent-think-pi` |
| Anything benefiting from `AGENTS.md` context | 2 | `agent-think-pi` |
| Tasks that read 1–3 files before answering | 2 | `agent-think-pi` |
| Refactor across many files | 3 | `agent-think-claude` |
| Test-driven changes / debugging session | 3 | `agent-think-claude` |
| Long sessions with many tool calls | 3 | `agent-think-claude` |
| Air-gapped / offline / cost-sensitive | 1 | `agent-think-local` |
| Genuinely unsure / kill-switch / ground truth | — | `agent-think-human` |

### Backends at a glance

|  | **`pu.sh`** (Tier 1) | **`pi`** (Tier 2) | **Claude Code** (Tier 3) |
|---|---|---|---|
| Install | `curl -sL pu.dev/pu.sh -o /usr/local/bin/pu.sh` | `curl -fsSL pi.dev/install.sh \| sh` or `npm i -g @mariozechner/pi-coding-agent` | `curl -fsSL claude.ai/install.sh \| bash` or `npm i -g @anthropic-ai/claude-code` |
| Print/pipe flag | `--pipe` (`-p`) | `--print` (`-p`) | `--print` (`-p`) |
| Built-in tools | 7 (read/write/edit/bash/grep/find/ls) | 7 + extensions, skills | rich (Read/Edit/Write/Bash/Grep/Glob + WebFetch + Task/subagents + MCP) |
| Tool allowlist flag | rely on `$PATH` shadowing | `--tools a,b,c` / `--no-builtin-tools` | `--allowedTools` / `--disallowedTools` (camelCase!) |
| Sessions | per-call rolling history | durable, named, branching, `/tree` | per-directory; `--continue`, `--resume` |
| Context auto-load | `AGENT_SYSTEM` env var | `AGENTS.md` walked upward | `CLAUDE.md` walked upward + `~/.claude/CLAUDE.md` |
| Programmatic mode | (none) | `--mode rpc` (JSONL RPC) | `--output-format stream-json` + `--input-format stream-json` |
| Deterministic-CI flag | n/a (already minimal) | `--no-extensions --no-skills ...` | `--bare` (skips plugins / hooks / skills / MCP / auto-context) |
| Permission model | `AGENT_CONFIRM=1` per-tool y/N | y/N or capability allowlist | `--permission-mode {default,acceptEdits,plan,auto,dontAsk,bypassPermissions}` |
| Auth | `OPENAI_API_KEY`, `ANTHROPIC_API_KEY` | provider's SDK env vars | `ANTHROPIC_API_KEY` or `claude auth login` (subscription) |
| MCP support | (none) | via extensions | first-class (`--mcp-config`) |
| Subagents | (none) | (none) | `.claude/agents/<name>.md` |
| Custom slash commands | (none) | (none) | `.claude/commands/<name>.md` |
| Hooks | (none) | (none) | `settings.json` `hooks` key |
| Footprint | ~25 KB shell + curl + awk | npm/pnpm install | native installer or npm |
| Slogan | "compose me" | "extend me" | "let me drive" |
| Best for | filter pipelines, batch, classification | mid-complexity automation, light tool use | open-ended coding, multi-file refactor, test-loops |

All three sit behind a `agent-ask` wrapper. Callers don't care.

Reference cards with the full flag list and recipes for each:
[Appendix A — `pu.sh`](#appendix-a--push-reference-card),
[Appendix B — `pi`](#appendix-b--pi-reference-card),
[Appendix C — Claude Code](#appendix-c--claude-code-reference-card).

### ABI compliance — the contract

Whatever wrapper you put in `~/bin/agent-think`, hold it to:

1. **Reads stdin** when piped to.
2. **Writes the answer to stdout, diagnostics to stderr.**
3. **Exits 0 on success, non-zero on failure.** (Cron, `xargs`, `make`
   depend on this.)
4. **Reads persistent config from files in `$HOME`,** not from giant
   command-line flags.

[`docs/COGNITION-ABI.md`](COGNITION-ABI.md) goes deeper: typed exit codes
(uncertain / blocked / incoherent), structured `--json` mode, capability
env vars, the human-in-the-loop fallback. Read it once when you're about
to swap or write a new wrapper.

### Coexistence — same agent, multiple backends

Nothing prevents an agent from carrying multiple cognition tools. Alice's
`~/bin/agent-think` can be `agent-think-pu` (cheap default) and `~/bin/agent-think-deep` can
be `agent-think-pi` (escalation). Most agents need only one; designs that mix
tiers usually want separate agent identities anyway (alice does cheap
work, alice-deep does heavy work) — that way capability scoping, sudoers
permissions, and audit logs stay clean per tier.

---

## 4. Composition patterns

Each pattern below is also a runnable file in `examples/`. The idea: most
"agent system" features turn out to be a Unix combinator with `subdo` +
`agent-ask` in the middle. Every example below uses `agent-ask` directly — the
agent's chosen backend (`pu.sh`, `pi`, Claude Code, ...) is invisible to
the orchestration layer.

### 4.1 Pipeline — the workhorse  ([`01_pipeline.sh`](../examples/01_pipeline.sh))

```bash
cat /var/log/syslog \
  | subdo agent_alice agent-ask "extract anomalies" \
  | subdo agent_bob agent-ask "summarize"          \
  | subdo agent_judge agent-ask "decide if this pages an SRE"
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
  ( subdo "agent_$a" agent-ask -- "$Q" > "$TMP/$a.txt" ) &
done; wait
cat "$TMP"/*.txt | subdo agent_judge agent-ask "pick the best"
```

(No `--pipe` on the producers because the task is a positional arg, no stdin.
Yes `--pipe` on the judge because it's reading a stream.)

### 4.3 Parallel batch  ([`03_parallel_xargs.sh`](../examples/03_parallel_xargs.sh), [`20_gnu_parallel.sh`](../examples/20_gnu_parallel.sh))

`xargs -P` is the simplest parallelism you'll ever wire up:

```bash
cat tasks.txt | xargs -I{} -P 4 -- subdo agent_alice agent-ask -- "{}"
```

When you need a `--joblog` (durable accounting), `--resume-failed`, or
`--delay` (start-rate throttling), graduate to GNU `parallel`:

```bash
parallel --jobs 4 --joblog j.log --resume-failed --delay 0.5 \
  -- "subdo agent_alice agent-ask -- {}" :::: tasks.txt
```

For *request-rate* throttling (vs `--delay`'s start-rate), see § 4.11.

### 4.4 Reactive watcher  ([`04_watcher_inotify.sh`](../examples/04_watcher_inotify.sh))

```bash
while inotifywait -qq -e modify "$FILE"; do
  subdo agent_alice agent-ask "scan latest changes" < "$FILE"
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
  subdo agent_bob agent-ask "summarize" < "$1" > "$1.sum"
' _ {}
cat chunk_*.sum | subdo agent_judge agent-ask "merge into one coherent report"
```

This is the canonical hybrid shape: cheap CLI for the embarrassingly-parallel
half, capable CLI for the synthesis.

### 4.7 Diff two agents  ([`12_diff_agents.sh`](../examples/12_diff_agents.sh))

```bash
diff <(subdo agent_a agent-ask -- "$P") <(subdo agent_b agent-ask -- "$P")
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

### 4.9 Heavy task with `pi`  ([`13_agentic_task.sh`](../examples/13_agentic_task.sh))

```bash
subdo agent_alice agent-ask "Refactor src/ to extract duplicated retry logic; run tests after each change."
```

`pi` will read files, run the test suite, edit, retry. `subdo` only contributes
identity + env. The pattern is identical to `pu.sh` invocations; only the binary
and the *kind of task* change.

### 4.10 Structured I/O with `jq`  ([`18_jq_structured.sh`](../examples/18_jq_structured.sh))

When agents need to talk to each other in a machine-readable format, ask each
one to emit JSON, then route with `jq`:

```bash
findings=$(... | subdo agent_alice agent-ask \
   'Return ONLY a JSON array of {timestamp, kind, snippet}. No prose.')
echo "$findings" \
  | jq -c '[.[] | select(.kind | test("error|fatal"; "i"))]' \
  | subdo agent_judge agent-ask \
      'Receive a JSON array; return ONLY {"page": bool, "summary": "..."}.'
```

Pin "ONLY JSON, no prose" in `~/.pu_prompt` and the constraint follows the
agent across every call without re-prompting.

### 4.11 Rate limiting  ([`14_rate_limit.sh`](../examples/14_rate_limit.sh))

Cheapest possible API budget: a `sleep` between calls.

```bash
while IFS= read -r task; do
  subdo agent_alice agent-ask -- "$task" </dev/null   # or it reads the other tasks
  sleep 1
done < tasks.txt
```

For burstier shapes, GNU parallel's `--delay` (§ 4.3) is better; for true
request-per-window enforcement, run a token bucket (`pv -L`) in front of the
loop.

### 4.12 Declarative orchestration with `make`  ([`Makefile`](../examples/Makefile))

```makefile
report.txt: summary.txt
	subdo agent_judge agent-ask "Read $< and produce an exec-ready incident report"
summary.txt: anomalies.txt
	subdo agent_bob agent-ask "Summarize" < $< > $@
anomalies.txt: $(LOG)
	subdo agent_alice agent-ask "Extract anomalies" < $< > $@
```

`make report` only re-runs stages whose inputs changed. Cheap stages run
`pu.sh`; the synthesis step runs `pi`. You just wrote a DAG runner with cache
invalidation in 9 lines.

---

## 5. Scheduling and async

### 5.1 Cron — recurring agents  ([`cron.example`](../examples/cron.example))

```cron
*/10 * * * * subdo agent_alice agent-ask "check the last 10m of /var/log/syslog" >> /var/log/agents/alice.log 2>&1
0    9 * * * subdo agent_judge agent-ask "produce a 1-page report from /var/log/agents/brief.log" > /var/reports/$(date +\%F).md
```

Use the user-cron of whoever has sudo rights to `subdo` the target agent.
Quick triage tasks are a pu.sh fit; the daily synthesis benefits from `pi`.

### 5.2 `at` — one-shots

```bash
echo 'subdo agent_alice agent-ask "deep-dive on the 4am spike"' | at 04:30
```

### 5.3 Redis queue  ([`05_queue_redis.sh`](../examples/05_queue_redis.sh))

When you need durability across worker restarts, push a queue in front:

```bash
# producer
redis-cli LPUSH agent_alice_queue "summarise yesterday's syslog"
# worker (one per agent, run under systemd — see 15_systemd_unit.service)
while task=$(redis-cli BRPOP agent_alice_queue 0 | tail -n1); do
  subdo agent_alice agent-ask -- "$task"
done
```

For at-least-once semantics use `BRPOPLPUSH` onto a `processing` list and
delete on completion.

### 5.4 systemd template unit  ([`15_systemd_unit.service`](../examples/15_systemd_unit.service))

A single `agent@.service` template lets you `systemctl start agent@alice`,
`agent@bob`, `agent@judge`. You get logs in journald, restart-on-failure,
`MemoryMax=`, `CPUQuota=`. This is the answer to "what runs the queue worker?"

### 5.5 Worker lifecycle — when do you need a long-lived worker?

The previous four subsections give four shapes of execution. The
practical question is **when each is the right shape**. A decision tree:

```
Is there a queue/FIFO/event source feeding tasks to this agent?
  ├─ NO  → cron (5.1) or `at` (5.2) for scheduled.
  │       Manual `subdo agent_alice agent-ask` for ad-hoc.
  │       No long-lived worker needed.
  └─ YES → drain the source with a long-lived worker:
            Redis queue worker (5.3)  → durable across restarts
            FIFO reader (06_fifo)     → in-memory, low latency
            mail drainer (16_mail)    → operator-friendly inbox
          Run it under systemd (5.4) so:
            - it restarts on crash
            - it has resource caps (MemoryMax, CPUQuota)
            - logs land in journald
            - you can manage it with one command (agent-service, below)
```

**`bin/agent-service`** is the management layer — a thin wrapper around
`systemctl` for the `agent@.service` template:

```bash
sudo agent-service enable agent_alice && sudo agent-service start agent_alice
agent-service status agent_alice
agent-service logs   agent_alice -n 100 -f
sudo agent-service restart agent_alice
sudo agent-service stop agent_alice
agent-service list                   # all agent@*.service units, with state
sudo agent-service pause agent_alice --reason "investigating an anomaly"
sudo agent-service resume agent_alice
```

It's not a daemon — just a CLI that frontends `systemctl` and
`journalctl` for the agent template. (Linux only; on macOS it prints a
clear "use launchctl directly" message.) See
[DECISIONS D9 + D20](DECISIONS.md) for why we don't build a real
`agentd`.

**Heuristic:**

- 0–3 long-lived workers → `systemctl` directly is fine; `agent-service` is
  a small ergonomic win.
- 4+ workers, or you find yourself writing wrapper scripts to query
  state across them → `agent-service list` and `agent-service status` start
  paying for themselves; install it.
- 50+ workers, or cross-host → you've outgrown this section; see § 12
  (graduating to `agentd`).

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
  body=$(formail -I "")
  printf "%s\n" "$body" | subdo agent_alice agent-ask "answer this inbox message"
' < /var/mail/agent_alice
```

You get a real persistent inbox for free; `mail` was designed for exactly
this. Survives reboots, doesn't require both ends running simultaneously.

### 6.2 `agent-chat` and plain `mail(1)` — sync vs async

For "ask the agent something and want her answer right now," use
`agent-chat` (talk(1) UX, synchronous):

```bash
echo "explain this stack trace" | agent-chat agent_alice
agent-chat agent_alice <<< "what went wrong with deploy 4f3a?"
```

It's a thin wrapper around `subdo agent_X agent-ask ...`. The wait is real —
control returns when the agent finishes.

For an actual back-and-forth — type, wait, type again, with the agent
remembering the last few turns — pass `--session <id>`:

```bash
agent-chat agent_alice --session sess-42       # interactive REPL
echo "follow-up" | agent-chat agent_alice --session sess-42  # one stateful turn
```

Each turn dispatches through `agent-ask`, which sets
`AGENT_SESSION` and execs `agent-ask`. The backend handles storage
natively (`pi --resume`, `claude --resume`, `pu.sh AGENT_HISTORY`, ds4
KV-cache dir). Backends without sessions (ollama, apfel, llama-cli)
refuse with exit 2; for those, switch backend or use plain `agent-chat`.

For "drop a note in the agent's inbox, no reply expected" — that's
literally what `mail(1)` is for. Don't write a wrapper:

```bash
echo "look at the 3am logs when you have time" | mail agent_alice
subdo agent_alice -- mail   # alice reads her inbox via the standard tool
```

An earlier `agent-write` shim tried to be `write(1)` for agents but the
substrate (file inbox vs TTY) made it actually `mail`-shaped — at which
point you might as well just use `mail`. The shim got removed; the
metaphor stays in `agent-chat` (synchronous) + `mail` (async).

### 6.3 FIFOs for streaming  ([`06_fifo_messaging.sh`](../examples/06_fifo_messaging.sh))

```bash
mkfifo -m 0600 /tmp/agent_alice_in
# reader (long-running)
while IFS= read -r line; do subdo agent_alice agent-ask -- "$line" </dev/null; done < /tmp/agent_alice_in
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

### 6.6 Federated cognition over SSH  ([`26_federated.sh`](../examples/26_federated.sh))

Local `subdo` works on one host. SSH gives you remote execution. Compose
them:

```bash
ssh ops@gpu-host -- subdo agent_alice agent-ask "extract anomalies"
```

That's the entire federation protocol. No daemon, no service mesh, no
cross-host trust to design — SSH already solved it.

**Quote what you did not write yourself.** `ssh` joins its arguments with
spaces, and the login shell on the other host runs the result as a command
line. The quotes in the line above are gone by then. That is fine for these
plain words, but `$(...)`, `;` or a backtick in the text would run on the other
host as the SSH user. For text from a variable, a file, a mail or an agent, use
`examples/26_federated.sh`, which quotes the task for the other shell (not for
csh and tcsh). Data on standard input is not affected.

**Trust model.** The *remote* host's sudoers governs what runs there;
nothing on the calling host changes. API keys live on the remote
(`~agent_alice/.pu.env` on that host) and never traverse your network —
your call only carries the prompt. Audit logs land on the remote.

**What this gives you:**

- Agents on machines closer to the data (fast log triage near the syslog source)
- Per-host quota / rate-limit isolation (each host's API key is its own)
- Cost spreading across accounts
- Cross-org cooperation without a central plane

**What this does NOT give you:**

- Capability delegation (the remote operator already has the auth)
- Trust beyond what SSH already gives you (so harden SSH normally —
  key-only auth, fail2ban, jump-host architecture)
- A scheduler — that's still cron / Redis / your shell

**Pipelines compose across hosts:**

```bash
cat /var/log/syslog \
  | ssh alice-host -- subdo agent_alice agent-ask "extract anomalies"  \
  | ssh judge-host -- subdo agent_judge agent-ask "decide if we page"
```

`examples/26_federated.sh` wraps this with `BatchMode=yes` (no password
prompts, fail fast), quotes for the remote shell, and a `REMOTE=` env var so the call sites stay clean.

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

Two orthogonal questions live here. **What kind** of memory is this? And
**how** do you store it? Most agent systems conflate them. We don't.

### 8.0 Memory classes — *what kind*

The conversation called out four classes, all worth keeping separate:

| Class | What it holds | Lifetime | Example dir |
|---|---|---|---|
| **episodic** | recent interactions (this session, this hour) | minutes–hours | `~/.memory/episodic/` |
| **semantic** | facts and durable knowledge the agent has learned | persistent | `~/.memory/semantic/` |
| **scratch** | this turn's working notes | seconds | `~/.memory/scratch/` (or `/tmp`) |
| **world-state** | external observations (file mtimes, ticket statuses, …) | poll-driven | `~/.memory/world/` |

These are *different in kind*. Pruning episodic memory is fine; pruning
semantic memory loses what the agent learned. World-state can be
recomputed from external systems; semantic memory cannot.

A reasonable default agent layout:

```
~agent_alice/.memory/
  episodic/2026-05-07.log        # today's interactions
  episodic/2026-05-06.log        # yesterday's
  semantic/runbooks.md           # things alice has learned that should persist
  semantic/known-issues.jsonl    # facts: each line a {when, what, why}
  scratch/                       # gitignored; cleared by cron daily
  world/syslog-watermark         # last-seen line offset
  world/ticket-state.json        # cached external state
```

You don't have to use all four. Most filter agents only need *episodic*
(scrollback for the past hour). Synthesis agents typically want *episodic
+ semantic*. World-state shows up whenever the agent's job is "react to
something that changed."

### 8.1 — *how* to store it: tiers of complexity

Three storage tiers, in order of complexity. Each works for any of the
classes above; pick the cheapest one that handles your access pattern.

#### Tier 1 — flat files, append-only

```bash
subdo agent_alice agent-ask -- "$task" \
  | tee -a ~agent_alice/.memory/episodic/$(date +%F).log
```

To "recall," prepend it:

```bash
{ tail -n 50 ~agent_alice/.memory/episodic/$(date +%F).log; cat $new_input; } \
  | subdo agent_alice agent-ask "use the prior context to..."
```

This is sufficient for surprisingly many systems. The conversation called it
"RAG using Unix text tools" — `grep`/`awk` over your own logs replaces a
vector DB for any task where the query keywords actually appear in the
corpus.

`pu.sh` also writes its own rolling history to `$AGENT_HISTORY` (default
`.pu-history.json`) and event JSONL to `$AGENT_LOG`. Pin those under `$HOME`
in `.profile` so they survive across working directories.

#### Tier 2 — structured JSONL

```bash
echo "{\"t\":\"$(date -Iseconds)\",\"input\":$(jq -Rs . <<<"$IN"),\"output\":$(jq -Rs . <<<"$OUT")}" \
  >> ~agent_alice/.memory/episodic/journal.jsonl
```

Now `jq` is your query engine. Compose with `tail`, `grep`, `head`.

#### Tier 3 — vector store

Only when keyword retrieval (Tier 1/2) demonstrably fails. By the time you
know you need this, you'll know which embedding model and which store; the
right answer in 2026 isn't the right answer next year.

For tasks where `pi` is doing the work, `pi`'s own session/context machinery
handles a lot of this — don't double-implement memory if `pi` is already
maintaining a session for the same agent.

### 8.2 Common-case patterns

| Need | Class | Tier |
|---|---|---|
| "What did alice say in the last hour?" | episodic | 1 (flat file) |
| "What does alice know about runbook X?" | semantic | 1 or 2 |
| "Show every error we've seen this month, structured" | episodic | 2 (JSONL + jq) |
| "Find similar incidents from past years" | episodic + semantic | 3 (vector store) |
| "Has /etc/foo changed since last poll?" | world-state | 1 (single mtime file) |

When in doubt: start at episodic + flat file. You'll *know* when that
isn't enough.

---

## 9. Observability

Every layer of the stack already produces logs. Concentrate, don't reinvent.

```bash
# stdout/stderr capture per invocation
subdo agent_alice agent-ask "..." 2> >(logger -t agent_alice -p user.warn) \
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
# (Linux; for a task from a variable, use 19_script_replay.sh, which quotes it)
script -q --timing=./alice.timing -c 'subdo agent_alice agent-ask "long task"' ./alice.script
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

`install.sh` keeps the wrapper: it puts the new `subdo` at
`/usr/local/bin/subdo-real` and says so. What needs your attention comes last in its
output, with the command to run:

- **A warning that the wrapper has old code:** before the fix of
  GHSA-vc4p-jwjg-7jcp it wrote text of the caller into the log without escaping it.
  Replace it with the command shown. Changes of your own in it get lost.
- **A note that it differs** from the wrapper of this version: replace it, unless
  the differences are yours.
- **A note that calls are not logged:** `subdo` is the plain program, but
  `subdo-real` is still there. Versions before this one replaced the wrapper without
  a message. The command shown puts it back.

It stops and changes nothing if `subdo` is something that it does not know, or a
wrapper that starts another program than `subdo-real` in the same folder. A wrapper of
your own is kept if it starts the program through the line
`SUBDO_REAL="${SUBDO_REAL:-/usr/local/bin/subdo-real}"`. After a stop, the earlier
`agent-log` is still there: do not use `agent-log --since` until `install.sh` has
succeeded.

Do not repeat the `mv` above while the wrapper is in place: it would put the wrapper
where the program is. After an update, make one call and look for it with `agent-log`.

The wrapper writes with the rights of the person who calls `subdo`. So everybody
whose calls are to be logged needs write access to the log, for example through a
group of the operators, and nobody else does: whoever can write to it can also add
false lines or remove lines. Do not give it to the agents. A call by somebody
without that access is only in syslog.

```bash
sudo mkdir -p /var/log/agents; sudo touch /var/log/agents/audit.jsonl
sudo chown root:operators /var/log/agents/audit.jsonl    # your group of operators
sudo chmod 0660 /var/log/agents/audit.jsonl
```

They also need to be able to enter `/var/log/agents` (`x` for them).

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

## 11. The hybrid pattern: mixing cognition tiers in one DAG

The three tiers (filter / interactive / agentic — see § 3) are a
**layering**, not a competition. Real workflows use all three. The
question is *where in the DAG* each tier belongs, not which one to pick.

The canonical shape: **wide-and-cheap on the parallel branches,
narrow-and-careful on the joins.**

```
            ┌──────────────────────┐
            │  Tier 1 (filter)     │
            │  hundreds/min        │
            │  deterministic       │
input ────► ├──────────────────────┤ ──► partial answers
            │  alice / bob /       │
            │  carla — same shape  │
            └──────────────────────┘
                        │
                        ▼ (the join)
            ┌──────────────────────┐
            │  Tier 2 (interactive)│
            │  judgment, synthesis │
            │  judge               │
            └──────────────────────┘
                        │
                        ▼ (when justified)
            ┌──────────────────────┐
            │  Tier 3 (agentic)    │
            │  edit files, run     │
            │  tests, retry        │
            │  carla / a remediator│
            └──────────────────────┘
```

There are two ways to wire this up. Pick the one that fits:

### Pattern 11.1 — Different agents per tier

Most often the right answer. Each agent's `~/bin/agent-think` is a different
backend; the orchestrator routes by agent identity.

```bash
# alice and bob: agent-think-pu (Tier 1, filter)
# judge:        agent-think-pi (Tier 2, interactive)
# carla:        agent-think-claude (Tier 3, agentic — for the remediation step)

cat /var/log/syslog \
  | subdo agent_alice agent-ask "extract anomalies"       \  # Tier 1
  | subdo agent_bob   agent-ask "summarise"               \  # Tier 1
  | subdo agent_judge agent-ask "decide if this pages"       # Tier 2

# Then, only when judge says "page":
subdo agent_carla agent-ask "investigate and propose a patch"  # Tier 3
```

Pros: capability scoping per agent (carla can edit files, alice can't);
audit logs cleanly separated; sudoers permissions per agent.
Cons: more agent users to manage.

### Pattern 11.2 — One agent, multiple `agent-ask-*` tools

When the work is sequential within one identity, install variant
wrappers in the same `~/bin`:

```
~agent_alice/bin/
  agent-ask           # default — agent-think-pu (Tier 1)
  agent-ask-deep      # escalation — agent-think-pi (Tier 2)
  agent-ask-act       # remediation — agent-think-claude (Tier 3)
```

Then orchestration calls `subdo agent_alice agent-ask-deep "..."` when
escalating. Same UID, same `.profile`, three different cognition profiles
on `$PATH`.

Pros: one agent identity to manage; shared memory dir; shared sudoers.
Cons: capability scoping is weaker (alice's UID inherits whatever Tier 3
can do).

### When in doubt

Default to **Pattern 11.1** — separate agents per tier. The capability
isolation pays off the first time a Tier 3 agent does something the Tier
1 agent shouldn't have been able to do.

See [`08_chunked_map.sh`](../examples/08_chunked_map.sh) (cheap parallel
map, capable reduce) and [`Makefile`](../examples/Makefile) (filters
build artifacts, interactive does synthesis) for the canonical shapes.

---

## 11.5 The A2A border layer

[A2A](https://a2a-protocol.org/) is a JSON-RPC-over-HTTP protocol for
agent-to-agent communication, backed by Google + 50 partners under the
Linux Foundation. We **do not adopt A2A as the internal protocol** —
the cognition ABI + the shim family already solve the same problem with
strictly better properties for our use case (transparency, no N²
connections, no daemon, composable in shell, Unix-native).

We **do adopt A2A as a thin border layer** — three pieces, each
optional, each useful independently. None of them require a daemon.

### Why the border layer is opt-in

The ABI / shim family is for *internal* cognition: callers know our
agents, our agents trust each other, and `subdo` is the entry point.

A2A is the right shape when we cross a trust boundary:
- We want our agents to call out to a Salesforce / Atlassian agent
- A peer team's agents (running their own framework) want to call into ours
- We want to publish a machine-readable agent descriptor for outside discovery

If none of those apply, you don't need any of this.

### 11.5.1 Outbound — agent cards (cheap, always-on)

`bin/agent-card` emits an A2A v1.0 agent-card JSON for any agent on
the host. The card formalises what `agent-finger` shows informally —
identity, version, provider, capabilities, the skills inferred from
`~/bin/`, security schemes.

```bash
# To stdout
agent-card alice --pretty

# Generate cards for every agent into the RFC-8615 well-known layout:
agent-card --publish /var/www/a2a/
# → /var/www/a2a/alice/.well-known/agent-card.json
# → /var/www/a2a/bob/.well-known/agent-card.json
# → /var/www/a2a/judge/.well-known/agent-card.json
```

Then a static-file webserver (any of nginx / caddy / lighttpd / a 5-line
Python `http.server`) serves them. External A2A clients discover our
agents by GET-ing `https://your-host/agents/alice/.well-known/agent-card.json`.

We are not running an A2A *server* — we're publishing static documents.
**No daemon. No running process. The card is generated at request time
or pre-rendered to a file.**

The cards are honest: until path 2 is enabled, `capabilities.streaming`
and `pushNotifications` are `false` and `url` is whatever you pass via
`--endpoint` (or null if absent). When path 2 lands, flip them.

### 11.5.2 Outbound — call external A2A agents (`agent-think-a2a`)

`examples/agent-think/agent-think-a2a` is a cognition-ABI implementation that
dispatches to a remote A2A agent over HTTP/JSON-RPC. Install it as
`~agent_alice/bin/agent-ask` and alice's "thoughts" run on someone else's
box:

```bash
# Configure once, in alice's .profile or ~/.a2a.target
export THINK_A2A_TARGET="https://salesforce.example.com/agents/data-analyst/"

# Now alice transparently uses the remote agent:
subdo agent_alice agent-ask "extract anomalies from $(cat logs.txt)"
```

The wrapper handles A2A discovery (fetches `/.well-known/agent-card.json`
to learn the endpoint), bearer-token auth from `~/.a2a.token`, and
maps cognition-ABI exit codes correctly. It composes with
`agent-think-strict`, `agent-think-budgeted`, `agent-think-redacted`. **No daemon.**

### 11.5.3 Inbound — accept A2A calls into our agents (Unix socket, `agent-a2a-handler`)

Path 2: let the outside world call *into* our agents. We deliberately
chose **a Unix-domain socket + systemd socket activation** rather than
a long-running HTTP server:

| | HTTP A2A server | Our Unix-socket A2A (chosen) |
|---|---|---|
| Daemon required | yes (for SSE / sessions) | **no** — socket-activated, per-connection |
| Auth | OAuth / API key / mTLS | **filesystem perms** (`chmod 0660`) |
| Port / firewall / TLS | yes | none |
| Aligned with D5 | ❌ "agents are running" | ✅ "agents are invoked" |
| Cross-host | works | doesn't (by design — see below) |

The pieces:

- `bin/agent-a2a-handler` — Python script, ~140 lines. Reads one
  JSON-RPC request from stdin, runs `agent-ask <agent>`, writes one
  JSON-RPC response to stdout, exits.
- `examples/a2a/agent-a2a@.socket` — systemd template. Holds
  `/run/agent/<bare>.sock` from boot. `Accept=yes` means systemd
  spawns a fresh handler instance per connection.
- `examples/a2a/agent-a2a@.service` — the unit that runs per
  connection, with `MemoryMax`, `CPUQuota`, `PrivateTmp`,
  `ProtectSystem` caps.

```bash
# Install
sudo install -m 0644 examples/a2a/agent-a2a@.{socket,service} /etc/systemd/system/
sudo systemctl daemon-reload

# Enable per agent
sudo systemctl enable --now agent-a2a@alice.socket
sudo systemctl enable --now agent-a2a@bob.socket

# Local peer agents speak directly to the socket:
echo '{"jsonrpc":"2.0","id":1,"method":"message/send",
       "params":{"message":{"role":"user","messageId":"m",
                            "parts":[{"type":"text","text":"hello"}]}}}' \
  | sudo -u agent_bob socat - UNIX-CONNECT:/run/agent/alice.sock
```

For external (cross-host) HTTP A2A clients, put nginx or caddy in front
with `proxy_pass http://unix:/run/agent/<agent>.sock;`. Full example
in [`examples/a2a/README.md`](../examples/a2a/README.md).

### What's NOT supported (and why we chose not to)

The handler implements only `message/send` (synchronous). It politely
declines:

- `message/stream` — SSE needs a daemon to hold the connection open
  across many writes; we don't have one.
- `tasks/get` / `tasks/list` / `tasks/cancel` / `tasks/resubscribe` —
  task lifecycle needs persistent state across connections; that
  needs a daemon too.
- Push notifications — same reason.

If you find yourself needing those, you've outgrown this section and
want a real A2A server (and probably a real `agentd`). See § 12 for
the indicators.

### When NOT to reach for the A2A border

- **Internal cognition.** Use the cognition ABI directly
  (`subdo agent_alice agent-ask`). A2A would be a downgrade in
  transparency and would replace pipes with HTTP for no benefit.
- **Single-host federation.** Use SSH (`examples/26_federated.sh`).
  Simpler, already works, no protocol to design around.
- **You don't have a real outside agent to talk to.** Build only
  what you need; A2A interop is dead code if nothing's at the other
  end.

### When the A2A border IS the right move

- You want to publish a machine-readable agent descriptor for the
  outside world. → `agent-card --publish` (cheap, do it now).
- You need to call an external A2A agent. → `agent-think-a2a` per agent.
- An external system needs to call your agent. → `agent-a2a-handler`
  + the systemd socket template.

---

## 12. When to graduate to `agentd`

You'll know it's time when you start writing the same shell glue twice:

- A central place to look up "what agents exist and what are they doing"
  (when `subdo --list` + `agent-finger` stops scaling).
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

Then every `subdo agent_alice agent-ask ...` call gets the right prompt and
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

## Appendix C — Claude Code reference card

[Claude Code](https://claude.ai/code) (the `claude` CLI) is Anthropic's
agentic coding harness — Tier 3 in the cognition-ABI taxonomy. It's the
heaviest of the three backends in scope and capability. Memorise these
before wiring it into a `agent-think-claude` for an agent.

### Install

```bash
# Native installer (macOS / Linux)
curl -fsSL https://claude.ai/install.sh | bash

# Or via npm
npm install -g @anthropic-ai/claude-code

# Or via Homebrew (macOS)
brew install --cask claude-code
```

The native installer puts `claude` in `~/.local/bin/` by default. There
is no `PI_INSTALL_DIR`-style env override; if you need a per-Unix-user
install, use the npm path under `sudo -u agent_alice`.

### Auth

```bash
# Option 1 — API key (good for unattended / CI / per-agent)
export ANTHROPIC_API_KEY=sk-ant-...

# Option 2 — Claude.ai subscription (interactive, one-time)
claude auth login
```

For `subdo`-driven agents, prefer Option 1 in the agent's `~/.pu.env` or
`~/.profile` (see [INSTALL.md § Where do API keys go?](INSTALL.md#where-do-api-keys-go)).

### Invocation forms

```bash
claude                              # interactive TUI session (default)
claude -p "task"                    # one-shot print mode (the cognition-ABI shape)
claude -p < input.txt               # one-shot, prompt from stdin
claude --output-format json -p "task"   # full response as JSON
claude --output-format stream-json -p "task"  # NDJSON event stream
claude -h | -v
```

The mode you'll use under `subdo` is `-p`. It's Claude Code's analogue of
`pu.sh --pipe` and `pi -p`, but with the full agentic loop intact:

```bash
subdo agent_carla claude -p "investigate the auth-failure spike and propose a patch"
```

…or, more idiomatically, install `examples/agent-think/agent-think-claude` as carla's
`~/bin/agent-think` and write `subdo agent_carla agent-ask "..."`.

### Sessions

```bash
claude -c | --continue            # resume the most recent session in $PWD
claude -r | --resume              # picker over previous sessions
claude --resume <id-or-name>      # resume by id/name
```

Session state lives in `~/.claude.json` (state) and `.claude/` directories
under each working dir. There is no built-in "export this session as HTML"
equivalent to `pi --export`.

### Models, providers, thinking

```bash
claude --model claude-opus-4-7
claude --model opus               # alias
claude --model sonnet             # alias

# Set as default via env
export ANTHROPIC_MODEL=claude-sonnet-4-6
```

Other model knobs live in `settings.json` (per-user or per-project) — see
*Settings files* below.

### Tools (built-in + restriction)

Built-ins include: `Read`, `Edit`, `Write`, `Bash`, `Grep`, `Glob`,
`WebFetch`, `WebSearch`, `Task` (subagents), `TodoWrite`, plus any MCP
tools you've configured.

Tool gating uses **camelCase** flag names (this is the most common
copy-paste error people hit):

```bash
claude --allowedTools Read,Grep,Glob -p "..."        # allowlist
claude --disallowedTools Bash,Edit,Write -p "..."   # denylist
```

`--allowedTools` is a positive allow-list; what's not on it is denied.

### Permission modes

`--permission-mode` controls how tool calls are gated at runtime. Valid
values:

| Mode | Behaviour |
|---|---|
| `default` | (default) prompt y/N on every dangerous call |
| `acceptEdits` | auto-approve edits to files in working dir |
| `plan` | plan-only mode — produce a plan, do not execute |
| `auto` | auto-approve everything (use only in sandbox) |
| `dontAsk` | non-interactive; tools run if allowlisted, fail otherwise |
| `bypassPermissions` | maximum-trust mode (audit logging matters most here) |

For `subdo`-driven agents, `dontAsk` paired with `--allowedTools` is
usually the right shape: deterministic, scoped, fail-fast.

### Context loading — the `CLAUDE.md` convention

On startup, Claude Code walks **upward** from `$PWD` collecting every
`CLAUDE.md` it finds, plus `~/.claude/CLAUDE.md` (global memory). All of
them are concatenated and prepended to the system prompt automatically.

```
~agent_carla/
  .claude/CLAUDE.md            # global memory for carla (always-on)
  CLAUDE.md                    # picked up because $PWD = ~agent_carla
~/projects/payments/
  CLAUDE.md                    # picked up only when carla cd's here
  .claude/agents/refactor.md   # subagent definition (see below)
```

To turn it off (for one-shot benchmarks or deterministic CI):
`claude --bare -p "..."` (see *Deterministic invocation* below).

### System-prompt overrides

```bash
claude --system-prompt "$(cat ~/.claude_prompt)"      # replace defaults entirely
claude --append-system-prompt "$(cat ~/.house_rules)" # add on top
```

For `subdo` agents, prefer `--append-system-prompt` so the `CLAUDE.md`
chain still composes (when not in `--bare` mode).

### Settings files

Three layers, project-local wins:

- `~/.claude/settings.json` — per-user defaults
- `.claude/settings.json` — project (committed)
- `.claude/settings.local.json` — project (gitignored)

For `subdo` agents, `~agent_carla/.claude/settings.json` *is* the
per-agent settings — Claude Code resolves it relative to `$HOME`.

### Subagents, slash commands, hooks

These are Claude Code's three extension points beyond the built-in tools:

```
.claude/
  agents/<name>.md         # define a named subagent invocable by Task
  commands/<name>.md       # define /name custom slash command
  settings.json            # contains "hooks": { ... } for lifecycle hooks
```

Subagents in particular are a Claude Code superpower: a single `claude`
session can `Task("refactor")` to spawn a subordinate session with its
own system prompt and tool scope. This is overkill for filter work and
exactly right for multi-step coding tasks.

### MCP (Model Context Protocol)

Claude Code is MCP-first. Configure servers per-project or per-user:

```bash
claude --mcp-config ./mcp.json -p "..."
```

…or in `settings.json`:

```json
{ "mcpServers": { "name": { "command": "...", "args": [...] } } }
```

Inside a session: `/mcp` lists configured servers and their tools.

### Deterministic invocation: `--bare`

The single most useful flag for cron / CI / pipelines:

```bash
claude --bare -p "$TASK"
```

`--bare` skips:
- plugin discovery
- hook execution
- skill auto-loading
- MCP server auto-connect
- `CLAUDE.md` walk

…leaving you with `Read`, `Edit`, `Bash` and whatever you pass via
`--allowedTools` / `--mcp-config` explicitly. Nothing surprises you.

```bash
# Recommended unattended invocation under subdo:
subdo agent_carla claude \
  --bare -p \
  --append-system-prompt "$AGENT_SYSTEM" \
  --allowedTools Read,Grep,Glob \
  --permission-mode dontAsk \
  "$TASK"
```

`examples/agent-think/agent-think-claude` honours `AGENT_BARE=1` to do exactly this.

### Environment variables

| Variable | Purpose |
|---|---|
| `ANTHROPIC_API_KEY` | provider auth (alternative: `claude auth login`) |
| `ANTHROPIC_MODEL` | default model (overridden by `--model`) |
| `CLAUDE_CODE_SKIP_PROMPT_HISTORY` | disable session persistence |
| `CLAUDE_CODE_DEBUG_LOGS_DIR` | where debug logs land |
| `DISABLE_AUTOUPDATER` | freeze the binary version |
| `DISABLE_UPDATES` | same idea, broader |
| `CLAUDE_CODE_USE_POWERSHELL_TOOL` | Windows-only |
| `USE_BUILTIN_RIPGREP` | Grep tool implementation choice |
| `VISUAL` / `EDITOR` | external editor for in-session edits |

### Differences from `pu.sh` and `pi` worth holding in your head

| | `pu.sh` | `pi` | **Claude Code** |
|---|---|---|---|
| Pipe / print flag | `--pipe` (`-p`) | `--print` (`-p`) | `--print` (`-p`) |
| Tool gating | `$PATH` shadowing | `--tools a,b,c` (hyphenated) | `--allowedTools A,B,C` (**camelCase**) |
| Deterministic CI flag | n/a | `--no-extensions --no-skills ...` | `--bare` |
| Programmatic mode | (none) | `--mode rpc` (JSONL RPC) | `--output-format stream-json` + `--input-format stream-json` |
| Context auto-load | env var | `AGENTS.md` walk | `CLAUDE.md` walk |
| Subagents | (none) | (none) | `.claude/agents/<name>.md` |
| Custom slash cmds | (none) | (none) | `.claude/commands/<name>.md` |
| Session export | (n/a) | `--export sess.json out.html` | (none — sessions live in `~/.claude.json`) |

The two paper-cuts to internalise:

1. **`--allowedTools` is camelCase.** `pi`'s `--tools` is hyphenated.
   Don't muscle-memory `--allowed-tools` into Claude Code — it's an
   error.
2. **`-p` collision is now three-way.** `pu.sh -p` = `--pipe`,
   `pi -p` = `--print`, `claude -p` = `--print`. They all do roughly
   the same thing but the long-form names differ. When in doubt, write
   the long form.

### Recipes

**One-shot under `subdo` (the most common form):**

```bash
subdo agent_carla claude -p "summarise this session's failures" < session.log
```

**Resume yesterday's session:**

```bash
subdo agent_carla claude -c -p "continue where we left off; what's still failing?"
```

**Plan-only (no edits, no shell, just a plan):**

```bash
subdo agent_carla claude --permission-mode plan -p \
  "How would you refactor src/auth.ts to remove the duplicated retry logic?"
```

**Deterministic CI invocation (no surprises from settings.json / plugins):**

```bash
subdo agent_carla claude \
  --bare -p \
  --append-system-prompt "$(cat ~/.claude_prompt)" \
  --allowedTools Read,Grep,Glob,Bash \
  --permission-mode dontAsk \
  --model sonnet \
  "$TASK"
```

**Streaming JSON for an orchestrator:**

```bash
echo "$REQUEST" | subdo agent_carla claude --output-format stream-json -p \
  | while IFS= read -r line; do
      jq -r '. | select(.type=="assistant") | .text // empty' <<<"$line"
    done
```

**MCP server configured per-agent:**

```bash
# In ~agent_carla/.claude/settings.json:
# { "mcpServers": { "logs": { "command": "log-mcp-server" } } }
subdo agent_carla claude -p "use the logs MCP to find errors in the last 24h"
```

---

## Appendix D — recommended reading order

1. This guide § 0–2 (mental model + setup)
2. `examples/01_pipeline.sh`
3. This guide § 3 (CLI choice) and § 4 (composition)
4. `examples/Makefile` and `examples/cron.example`
5. This guide § 7 (tools / `$PATH` sandboxing) — the under-appreciated win
6. `examples/05_queue_redis.sh` and `examples/15_systemd_unit.service`
7. `examples/13_agentic_task.sh` — see what changes when capability matters
8. This guide § 10 (security) and § 11 (hybrid)
9. The original brainstorm at
   [`extracted_conversations/.../LLM-based Unix Users.md`](../extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md)
   — it's worth reading end-to-end after you've used the patterns.
