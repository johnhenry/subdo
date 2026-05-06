# Design Decisions

Things this project chose to do, things it chose **not** to do, and why.
This file exists so people forking the repo don't re-litigate decisions
that have already been argued.

The format is borrowed from architecture decision records: state the
**context**, the **decision**, and the **alternatives we rejected**, with
enough rationale to judge whether your situation differs.

---

## D1 — Agents are real Unix users

**Decision:** every agent gets `useradd -m -s /usr/sbin/nologin agent_<name>`.
Identity is a UID; configuration is a home directory; tools are
`~/bin/`; memory is files under `~`.

**Rejected:**

- *Logical "users" inside a runtime daemon.* Faster to scaffold, but you
  re-implement file ownership, audit logs, group membership, ulimit, and
  cgroup integration — all things the kernel already does, correctly.
- *Containers / microVMs as the unit of identity.* Heavier, gives you
  isolation that we mostly don't need at the small N typical of agent
  systems, and breaks the "use the existing tools" thesis. We keep this as
  an *option* in [`examples/23_container_isolation.sh`](../examples/23_container_isolation.sh)
  for when blast-radius matters; we don't make it default.

**When this decision breaks:** at hundreds of agents per host, `/etc/passwd`
management gets awkward and you'll want a shadow user database. At that
scale you also probably want `agentd` (D9), so the Unix-users assumption is
likely to break around the same time the rest of the architecture does.

---

## D2 — `nologin` shell, not bash

**Decision:** agent users have `/usr/sbin/nologin` as their login shell.

**Rejected:** giving agents `/bin/bash` so they can `ssh agent_alice@host`.

**Why:** the conversation flagged this directly. Letting an LLM-controlled
identity attach to an interactive shell makes the agent a **continuously
running process**, which is exactly the model we're avoiding (D5). Agents
are *invoked*; they aren't *logged in*. `subdo` uses `bash -lc` to source
`.profile` regardless of the login shell, so the agent's environment still
loads correctly.

**Side benefit:** `ssh agent_alice@host` from anywhere on the network is
denied by the OS, not by us. One less thing to defend.

---

## D3 — `subdo`, not modified `sudo` or `su`

**Decision:** ship a thin (~180 LOC) wrapper that delegates to `sudo -iu`
(or `su -` when root). Don't patch `sudo`. Don't write a custom PAM module.

**Rejected:**

- *Calling `sudo -E` directly.* Loses the env separation; a buggy caller's
  `LD_PRELOAD` would propagate into the agent.
- *Calling `su -` directly.* No fine-grained policy. Every invocation needs
  the target's password unless you put a NOPASSWD shim in front. So you'd
  end up writing... a wrapper.
- *A new SUID binary.* Reinvents sudo, plus an audit. Sudoers is already
  the right place to express "operator may become these agents."

**Why this matters:** the *only* security boundary we add is the sudoers
drop-in. Everything else is OS standard. That makes the threat model
trivial to communicate: "if your sudoers is sane, subdo is sane."

---

## D4 — Identity is files; tasks are env vars

**Decision:**

- Persistent identity (system prompt, model, role, tools list) → files in
  `$HOME` (`.pu_prompt`, `.profile`, `~/bin/`).
- Per-invocation context (the task, request id, priority) → env vars passed
  with `--env KEY=VAL`.

**Rejected:**

- *Stuffing the prompt into `--prompt "..."` on every call.* Caller-side
  prompts drift; you end up with three slightly-different prompts in three
  cron lines. Putting it in `~/.pu_prompt` and exporting via `.profile` is
  one source of truth.
- *Stuffing the prompt into `AGENT_SYSTEM` directly on the command line.*
  Long strings in env vars show up in `/proc/<pid>/environ`. Loading from a
  file in `.profile` keeps the value readable only by the agent's own UID.
- *A "config service" the agents poll.* Complexity for nothing; the
  filesystem is already a config service with the right ACLs.

**Heuristic:** if the same value would be correct for two consecutive
invocations, it's identity. Put it in `~/`. If it's the *thing the agent
should do this time*, it's a task. Put it in `--env`.

---

## D5 — Agents are invoked, not running

**Decision:** every interaction is a fresh `subdo` call. No long-lived
agent process between invocations. Memory and history live in files
(`~/.pu-history.json`, `~/.memory/...`) so the next invocation can pick
them up.

**Rejected:** a per-agent daemon that holds an LLM session open. Common in
"agent framework" designs.

**Why:** matches how Unix users actually behave (cron jobs aren't logged
in; they fire and exit). Lets you scale agents to whatever the queue/cron
can drive without per-agent memory pressure. Makes every interaction
auditable in one place (`subdo` is the only entry point — see D7).

**Trade-off:** session-style multi-turn work *does* benefit from a held
process. That's where `pi` (D6) earns its keep — its in-process session
state is what you can't get from `pu.sh` filters.

---

## D6 — Two CLIs by default: `pu.sh` for filters, `pi` for sessions

**Decision:** install both. Default to `pu.sh` for stream/filter work;
escalate to `pi` for tasks that genuinely need a multi-turn agent loop
(file edits, test loops, AGENTS.md context).

**Rejected:**

- *Just `pi` everywhere.* Hides the cost of agentic capability behind a
  single command and trains people not to think about whether the task
  needs it. Also: `pi` doesn't compose into pipelines as cleanly as a
  filter that obeys `--pipe`.
- *Just `pu.sh` everywhere.* You'll end up scripting multi-step `bash`-tool
  calls inside `pu.sh` to recreate what `pi` does natively. Worse code,
  same cost.

**Why this works:** identity is the same (D4), so swapping the binary at
the end of `subdo agent_alice <CLI>` doesn't change anything an operator
needs to learn.

---

## D7 — `subdo` is the only entry point

**Decision:** every agent invocation goes through `subdo`. Cron, FIFO
readers, queue workers, Makefiles, REPL wrappers — all of them eventually
exec `subdo`.

**Rejected:** letting orchestrators call `pu.sh`/`pi` directly with
`--user agent_alice` (or similar). It saves a `subdo` call but breaks the
single-entry invariant, which means audit logging needs to be implemented
N times instead of once (see [`22_audit_wrap.sh`](../examples/22_audit_wrap.sh)).

**Side benefit:** `agentd`, when/if it lands (D9), only has to know how to
build `subdo` invocations. It never needs to know about `pu.sh` vs `pi` vs
some-other-CLI internals.

---

## D8 — Read-only shims; mutating belongs to `subdo`

**Decision:** `subdo-finger`, `-write`, `-wall`, `-w`, `-id`, `-last`
either dispatch through `subdo` or read filesystem state. None of them
modify an agent's home, change permissions, or write to system files.

**Why:** keeps the privilege model simple — only `subdo` itself needs the
sudoers drop-in. The shims work for any user who can read the agent home
dirs (typically the same operator who can `subdo` into them, but not
necessarily).

**Concrete consequence:** `subdo-id` deliberately uses `getent` and
filesystem reads instead of `subdo agent_alice id` — that would have
launched a subprocess, executed `.profile`, and shown up in audit logs.
Inspection should be invisible.

---

## D9 — No `agentd` yet

**Decision:** ship `subdo` + Unix tools + composition patterns. Defer the
central daemon.

**Rejected:** building `agentd` first. The conversation actually started
there ("sketch a minimal agentd + write/finger shim prototype") and the
user explicitly course-corrected: *"Let's rethink this, starting with just
subdo."* That instinct held up — by the time you've used `subdo` against
real workloads, you know exactly which `agentd` features you need and
which were speculation.

**Indicators it's time** (from guide §12): cross-agent state, content-aware
routing, per-model token budgets, tracing across many `subdo` calls.

**Invariant when it lands:** `subdo` remains the only thing that actually
becomes an agent. `agentd` is the layer that *decides* what `subdo` to call
next. That keeps the security and audit story stable through the
transition.

---

## D10 — Separate scripts, not `subdo` subcommands

**Decision:** the shim family is seven separate executables (`subdo`,
`subdo-finger`, `subdo-write`, `subdo-wall`, `subdo-w`, `subdo-id`,
`subdo-last`), not a single `subdo` binary with `subdo finger`,
`subdo write`, etc.

**Rejected:** the `git`/`docker`/`kubectl` subcommand pattern.

**Why:**

- The shims mirror **separate Unix tools**: `finger`, `write`, `w`, `id`,
  `last` are all their own binaries. The metaphor demands the same.
- Tab-completion. `subdo-<TAB>` lists every shim; `subdo <TAB>` would have
  to be hand-rolled.
- Each shim can be installed/removed independently. Audit-conscious sites
  can drop `subdo-write` and keep the rest.
- `subdo` itself stays trivially small — no dispatch table, no plugin
  loader.

**Trade-off:** seven `man` pages instead of one. We have zero `man` pages
(D11), so this is moot for now.

---

## D11 — `--help` is the documentation; no man pages

**Decision:** every binary has a thorough `--help`. No `man subdo`.

**Rejected:** writing `mandoc` man pages.

**Why:** the audience for this tool reads `--help` first, source second,
docs third. `man` infrastructure (groff, makewhatis, $MANPATH) is friction
without much payoff for a tool you'll install on a handful of hosts. The
`docs/GUIDE.md` is the long-form documentation; `--help` is the lookup
reference.

**Reverse this if:** you package this for a distribution. Distros expect
man pages. The `--help` text is already structured enough that a `mandoc`
conversion is mostly mechanical.

---

## D12 — JSONL audit log, not structured logging libraries

**Decision:** [`22_audit_wrap.sh`](../examples/22_audit_wrap.sh) writes
one JSONL line per `subdo` invocation, plus a `logger -t subdo` line.
That's it.

**Rejected:**

- *OpenTelemetry / structured logging library.* Belongs in a daemon, not
  a wrapper script. Adds a Python or Go dependency to a bash tool.
- *Just syslog.* Fine for streaming to an SIEM, terrible for `subdo-last`
  (D8) which needs to filter, sort, and tail by agent. JSONL gives both
  for free (`logger` *and* a queryable file).

**When this breaks:** when the audit log itself becomes a bottleneck.
At that point you swap the wrapper for one that ships to your real
log-aggregator; the contract (one JSONL line per invocation) is portable.

---

## D13 — `pu.sh --pipe` is mandatory in pipelines

**Decision:** every example that consumes stdin uses `pu.sh --pipe` (or
`pi -p`).

**Why:** `pu.sh` without `--pipe` emits status decoration on stderr,
spinners, and prompts in interactive style. That's right for terminals but
breaks `xargs`/`jq`/downstream parsers in subtle ways (interleaved
output, partial buffering). `--pipe` suppresses chatter and gives a clean
answer on stdout.

**Why this is the most-violated rule:** the flag looks optional. It isn't.
The guide §13 (anti-patterns) calls this out; the `subdo --help` examples
re-state it. Internalising this saves hours of "why does my pipeline
sometimes deadlock?"

---

## D14 — D-Bus is rejected, mail/FIFO/Redis are accepted

**Decision:** for inter-agent communication, support `mail` (durable
async, [`16_mail_inbox.sh`](../examples/16_mail_inbox.sh)), FIFOs
(streaming, [`06_fifo_messaging.sh`](../examples/06_fifo_messaging.sh)),
and Redis (durable queue,
[`05_queue_redis.sh`](../examples/05_queue_redis.sh)). Don't do D-Bus.

**Why D-Bus was rejected:** the conversation suggested it as a "modern
RPC layer." It is, but: it requires a per-host daemon, the `dbus-send` UX
is hostile, and what you actually want from it (typed methods, async
calls, permission policy) maps poorly to "agent invocation" — every D-Bus
call would just turn around and exec `subdo` anyway. mail + FIFO + Redis
covers async + streaming + durable queueing with zero new daemons.

---

## D15 — Per-agent `~/bin/` is the policy engine

**Decision:** capability scoping is "what's in the agent's `$PATH`."
Wrappers in `~/bin/` shadow system binaries. The "policy" is the case-arms
inside those wrappers (see [`21_allowlist_wrapper.sh`](../examples/21_allowlist_wrapper.sh)).

**Rejected:**

- *MCP-style tool registry.* Schema for the schema. We have files.
- *seccomp / SELinux policy.* Right tool for hostile-agent threat models;
  overkill for agent-system threat models where the agent is your code.
- *A separate tool-mediator daemon.* You'd be writing… `agentd` early.

**Why this works:** both `pu.sh`'s `bash` tool and `pi`'s `bash` tool
resolve commands through `$PATH`. Shadowing is enforcement. There is no
second registry to keep in sync. Adding a capability is `cp`; revoking is
`chmod -x`.

**Heuristic:** if you find yourself building a registry of "tools the
model is allowed to call", you've drifted. The registry is `ls ~/bin`.

---

## D16 — `~/.profile`, not `.bashrc` or `~/.pu.env`

**Decision:** all per-agent env (`AGENT_SYSTEM`, `AGENT_MODEL`,
`AGENT_LOG`, `PATH`) is exported from `~/.profile`.

**Rejected:**

- *`~/.bashrc`.* Sourced for interactive shells; `bash -lc` may or may
  not source it depending on bash version and login flag interactions. Too
  fragile for a contract.
- *`~/.pu.env`.* That's pu.sh's own config file (KEY=VAL pairs). Works,
  but limited to pu.sh — wouldn't pick up a `pi` invocation. `.profile` is
  source-of-truth for *both*.

**Why:** `bash -l` always sources `.profile` (or `.bash_profile` if
present). The `subdo` semantics is "one login per invocation," and login
shells source `.profile`. That's the contract we anchor on.

---

## D17 — Heartbeat is `~/.agent_last_run`, written by `.profile`

**Decision:** liveness probe is "did `.profile` run recently?" That file
is updated on every `subdo` invocation (because every invocation is a
fresh login).

**Rejected:** a separate heartbeat process per agent.

**Why:** zero infrastructure; works whether the agent is invoked from
cron, FIFO, queue, or directly. [`25_heartbeat.sh`](../examples/25_heartbeat.sh)
turns it into a stale-agent report; `subdo-w` surfaces it interactively.

**What this measures:** "agent has been invoked." Not "agent is healthy"
(LLM API errors don't show up here). For health you also want
`subdo-last --failed --since 1h`. The two together are "are we trying?
are we succeeding?" — different questions, deliberately separate signals.

---

## Decisions deferred

These were considered and explicitly **postponed** rather than rejected:

- **`agentd`** (D9). Build it when the indicators in guide §12 fire.
- **Vector-store memory.** Tier 3 in guide §8. Wait until grep-over-files
  demonstrably fails.
- **Container-by-default isolation.** [`23_container_isolation.sh`](../examples/23_container_isolation.sh)
  exists; making it the default needs a real threat model first.
- **A `--local` no-root mode** for evaluating `subdo` on a laptop without
  sudoers. Genuine usability gap; not built because it touches D1, D3, and
  D7 simultaneously.
- **Pseudo-TTY for `subdo-write`** so it feels exactly like `write(1)`.
  The conversation flagged this as v2 / "advanced"; the FIFO and tmux
  patterns cover the use case.
