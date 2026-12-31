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
are *invoked*; they aren't *logged in*. `subdo` starts `bash -lc` itself, not
through the login shell (as `sudo -i` would), and that reads `.profile`, so the agent's environment still
loads correctly.

**Side benefit:** `ssh agent_alice@host` from anywhere on the network is
denied by the OS, not by us. One less thing to defend.

---

## D3 — `subdo`, not modified `sudo` or `su`

**Decision:** ship a thin (~180 LOC) wrapper that delegates to `sudo -u`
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

## D6 — Three cognition tiers, not two CLIs (superseded by D18, D19)

**Original decision:** install both `pu.sh` (filter) and `pi` (interactive),
default to `pu.sh`, escalate to `pi`.

**Superseded by D18 (cognition ABI) and D19 (`agent-ask` indirection).**
The original framing leaked the backend choice into every caller. Current
position: any number of cognition backends sit behind a uniform `agent-ask`
wrapper in each agent's `~/bin`. Three tiers (filter / interactive /
agentic) describe the *shape* of the work, not which binary handles it.

The original D6 reasoning (don't pick "just pi" or "just pu.sh") still
holds — but the right way to honour it is now: pick the right tier per
*agent*, install the matching `agent-ask-*` wrapper, and let callers stay
uniform.

See [`docs/COGNITION-ABI.md`](COGNITION-ABI.md) and § 3 of GUIDE.md.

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

**Decision:** `agent-finger`, `-write`, `-wall`, `-w`, `-id`, `-last`
either dispatch through `subdo` or read filesystem state. None of them
modify an agent's home, change permissions, or write to system files.

**Why:** keeps the privilege model simple — only `subdo` itself needs the
sudoers drop-in. The shims work for any user who can read the agent home
dirs (typically the same operator who can `subdo` into them, but not
necessarily).

**Concrete consequence:** `agent-id` deliberately uses `getent` and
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

## D10 — Separate scripts, not folded subcommands

**Decision:** the shim family is N separate executables (currently 17 +
1 alias: `subdo`, `subdo-pause`, `subdo-resume`, `agent-finger`,
`agent-id`, `agent-list`, `agent-log`, `agent-chat`, `agent-broadcast`,
`agent-export`, `agent-import`, `agent-service`, `agent-card`,
`agent-a2a-handler`, `agent-doctor`, `agent-think`, `agent-ask` [symlink
→ `agent-think`]). Not a single binary with internal subcommands.

**Rejected:** folding the shims into one binary with `git`/`docker`/
`kubectl`-style internal dispatch.

**Why:**

- The shims mirror **separate Unix tools**: `finger`, `w`, `id`, `last`
  are all their own binaries. The metaphor demands the same.
- Tab-completion. `agent-<TAB>` lists every shim from `$PATH` for free;
  internal subcommand dispatch would have to be hand-rolled.
- Each shim can be installed/removed independently. Audit-conscious
  sites can drop any one and keep the rest.
- `subdo` itself stays trivially small — no dispatch table, no plugin
  loader.
- **Per-agent override surface stays free.** Folding the shims into one
  binary would break the cognition-ABI promise that an agent can drop
  `~/bin/agent-think` to shadow the system implementation
  (D15/D18/D19). Separate binaries on `$PATH` preserve it.

**The git-style dispatcher we DID add:** `agnt` (D23) gives operators
the `git foo` UX — `agnt foo` execs `agent-foo` — without merging
behavior. The shims remain independent files; discovery and tab
completion get cleaner.

**Trade-off:** many `man` pages instead of one. We have zero `man` pages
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
- *Just syslog.* Fine for streaming to an SIEM, terrible for `agent-log`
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
turns it into a stale-agent report; `agent-list` surfaces it interactively.

**What this measures:** "agent has been invoked." Not "agent is healthy"
(LLM API errors don't show up here). For health you also want
`agent-log --failed --since 1h`. The two together are "are we trying?
are we succeeding?" — different questions, deliberately separate signals.

---

## D18 — The cognition ABI is the AI-agnosticism boundary

**Decision:** define a thin, stable execution contract — the
[cognition ABI](COGNITION-ABI.md) — that any backend (LLM CLI, local
model, human) can implement. The ABI is what's stable; the backend is
what's interchangeable.

**The ABI:** `stdin / argv / env → stdout / stderr / exit code`, with
optional `--json` and `--stream` modes. Typed exit codes for `success /
reasoning_failure / tool_unavailable / policy_denied / uncertain /
incoherent`. Required env: `AGENT_NAME`, `HOME`, `PATH`. Recommended:
`AGENT_ROLE`, `AGENT_SYSTEM`. Optional: capability/budget/model knobs.

**Rejected:**

- *Standardise the prompt format / tool-calling protocol / model API.*
  Those change every six months; baking them into the ABI would defeat
  its purpose.
- *Per-backend wrapper libraries.* "import openai_agent" couples your
  caller to a vendor. Shell + env is the universal interface.
- *gRPC / OpenAPI / MCP as the contract.* Heavyweight and incomplete for
  the simple cases. Stay shell-native; reach for richer protocols only
  inside specific backends if they need them.

**Why this matters:** the conversation called this out directly — *"using
`pi` in the examples accidentally blurred an important boundary; `pi`
should be viewed as one possible cognition backend, not the architecture."*
The ABI is the boundary that lets every example be backend-agnostic.

This decision **supersedes D6** and is the parent of D19.

---

## D19 — `agent-ask` indirection, not direct CLI invocation

**Decision:** every agent has a `~/bin/agent-think` (an executable on its
`$PATH`) that satisfies the cognition ABI by exec'ing some specific
backend. Callers always write `subdo <agent> agent-ask "..."` — never
`subdo <agent> pu.sh ...` or `subdo <agent> pi -p ...`.

**Reference implementations** in [`examples/agent-think/`](../examples/agent-think/):
`agent-think-pu`, `agent-think-pi`, `agent-think-claude`, `agent-think-local`, `agent-think-human`.
Operators install the right one into each agent.

**Rejected:**

- *Caller picks the CLI.* Bakes a backend choice into every Makefile,
  cron line, and pipeline. When the agent's identity should drive the
  choice (it should — the agent is the policy boundary), the caller
  shouldn't.
- *A symlink farm (`/usr/local/bin/agent-think → /usr/local/bin/pu.sh`).*
  Global, not per-agent. Doesn't allow alice to use `agent-think-pu` while
  carla uses `agent-think-claude` in the same DAG.
- *An env var (`COGNITION_BACKEND=pu.sh`).* Fragile — easy to forget,
  invisible in process listing, and doesn't compose with sudoers'
  `env_reset`.

**Why files-on-PATH:** the agent's `.profile` already puts `~/bin` first.
`which agent-ask` and `ls ~/bin/` are the introspection commands. Both `pu.sh`
and `pi` resolve their internal `bash` tools through the same `$PATH`,
so per-agent shadowing is enforcement everywhere.

**Side effect:** the same agent identity can carry `agent-ask`, `think-deep`,
`agent-ask-act`, etc. — variants in `~/bin/` map to different cognition
tiers without spawning new agents. See § 11 of GUIDE.md.

---

## D20 — `agentd`, when it lands, is systemd-shaped, not Kubernetes-shaped

**Decision:** if and when `agentd` is built (D9 still defers it), it is a
**control plane** for identity / messaging / observability / policy —
not a runtime that owns LLM cognition.

**The line:**

| `agentd` does | `agentd` does NOT |
|---|---|
| Identity registry (`agentctl list`) | Embed the LLM runtime |
| Task queueing / routing | Interpret prompts |
| Event stream / observability | Replace the shell |
| Policy enforcement & quotas | Hide subdo behind RPC |
| Multi-agent workflows | "AI Kubernetes" |

The invariant from D7 holds: `subdo <agent> agent-ask` remains the only
thing that actually *executes* as an agent. `agentd` decides which
`subdo` to call next; it doesn't replace it.

**Rejected:**

- *`agentd` as the LLM runtime.* Becomes opaque framework soup. Hard to
  debug, hard to audit, hard to swap models.
- *`agentd` as the only entry point.* Forces every cron line, every
  shell pipeline, every operator's muscle memory through an RPC layer
  for no benefit when running locally.
- *Kubernetes-style declarative cognition.* Premature. Imperative
  `subdo` calls compose; declarative cognition needs convergence
  semantics nobody has worked out yet.

**Inspiration:** `systemd` succeeded by adding supervision/coordination
on top of an existing process model — without replacing execution
semantics. The conversation's framing: *"good agentd should do the
same."*

This decision **scopes** D9 (no agentd yet); when D9's deferral is
lifted, D20 is the spec.

---

## D21 — Keep the name "agent", honestly

**Decision:** the noun for "named identity that performs cognition on
demand" remains **"agent"** throughout this project's docs and tooling.

The source conversation flagged this as worth questioning ("maybe
'agent' is the wrong abstraction — too anthropomorphic"). We
considered alternatives:

| Term | Pro | Con |
|---|---|---|
| **agent** *(chosen)* | matches industry vocabulary; carries "named identity that performs cognition" intuition | anthropomorphic; risks overpromising what the thing actually does |
| service account | accurate to the Unix model | undersells the cognitive role |
| cognitive process | Lisp/Plan9 flavour | emphasises ephemerality (wrong — we want continuity via UID + memory) |
| persona | captures prompt + role intuition | misses tools and capabilities |
| actor | clean systems-y | conflates with Erlang's actor model (which we explicitly aren't) |
| delegate | clean | implies hierarchy that doesn't exist |
| operator | overloaded in Unix already | confusing |
| worker | matches queue-worker patterns | too industrial; misses cognition |

**Why "agent" wins on the merits, not just by default:**

- It's the term operators reach for when they read the code. `agent-finger
  agent_alice` reads as "look up alice the agent" — natural English,
  natural shell.
- The anthropomorphism is *useful*: it makes per-agent reasoning
  intuitive ("alice is the log analyst; she escalates to judge"). The
  alternatives are cleaner but harder to think with.
- The risk of overpromising is mitigated by the rest of the docs being
  honest about what's actually underneath: a Unix UID, a `~/.profile`,
  a `~/bin/agent-think`, and sudoers. Anyone who reads
  [GUIDE.md § 0–2](GUIDE.md#0-mental-model) sees the mechanism in 20
  minutes.
- The naming question matters because "naming shapes architecture" — true.
  But the architecture here is shaped by D1 (UID), D4 (files-vs-env),
  D7 (single entry point), and D18 (cognition ABI). The noun in the
  docs is a UX choice, not a design constraint.

**Rejected (with reasoning):**

- *"Cognitive process" / "reasoning context".* These foreground the
  computation and hide the identity. Our model is identity-first
  (a Unix user owns memory, files, tools, sudoers — that's what makes
  the system tractable). "Process" buries that.
- *"Persona".* Right for the prompt-engineering layer; wrong for the
  operating-system layer. A persona doesn't `chmod` files.
- *Coining a new term.* Considered, dismissed. New vocabulary costs
  more than it saves; readers would have to learn a word that doesn't
  appear in any other agent system.

**When to revisit:** if the project ever grows a class of entities that
*aren't* named identities (e.g. ephemeral one-shot computations with no
persistent home dir), we'd want a separate noun for those. Today every
"agent" satisfies the noun honestly — has a UID, a home dir, lifecycle.

---

## D22 — Shared `agents` group + `/var/lib/agents/shared`, default-on

**Decision.** Every agent created by `new-agent.sh` (or its macOS
counterpart) joins the `agents` Unix group as a *secondary* membership.
A shared workspace lives at `/var/lib/agents/shared`, mode `2770`,
owned `root:agents` — the setgid bit ensures new files inherit the
group. Each agent's `.profile` exports `AGENT_SHARED_DIR=...` so
patterns and `~/bin/agent-think` overrides find it without hard-coding.

**Why default-on.** Inter-agent coordination is common enough
(drop-files, shared caches, common audit) that opt-in re-invents the
same dir per deployment. We pay the consistency cost once.

**Why secondary group, not primary.** Primary stays per-agent so default
`umask 022` files remain agent-private. Anything an agent wants to share
is an explicit `chmod g+w` or a deliberate write into `$AGENT_SHARED_DIR`.
The default is still isolation; sharing requires intent.

**Trust model in the shared dir.** Anyone in `agents` can read and
write *anyone else's* files there. This is by design — it's the
coordination boundary, not a privacy boundary. Don't put secrets
there. A compromised agent can corrupt the shared workspace, but
not other agents' homes (still mode `700`, owner per-agent).

**When to revisit.** If multiple isolated cohorts ever need to live
on the same host (`agents-prod` vs `agents-eval`), promote
`AGENT_SHARED_DIR` and the group name to env-overridable variables
(`SUBDO_GROUP`, `SUBDO_SHARED_DIR`).

---

## D23 — `agnt`: a git-style dispatcher, not a monolithic CLI

**Decision.** `agnt <sub>` looks up `agent-<sub>` on `PATH` and execs
it. That's the entire program. No internal subcommand registry, no
generated help except a listing of every `agent-*` on `PATH`. Mirrors
how `git foo` dispatches to `git-foo`.

**Why a dispatcher and not a single binary with internal subcommands.**
Folding `agent-chat`, `agent-finger`, `agent-ask`, etc. into one
binary breaks the cognition-ABI override surface (D15/D18/D19): an
agent could no longer drop a custom `~/bin/agent-think` to shadow the
system implementation. That override is the entire point of the
per-agent extension model and is what makes "AI-agnostic by design"
hold. The dispatcher pattern preserves it for free — `~/bin` is still
first on `PATH` at agent login, so `agnt think` still resolves to the
agent's override when one exists.

**Why the name `agnt` instead of `agent`.** Conflict with at least one
other CLI in common use (cursor-agent ships a `~/.local/bin/agent`
symlink). `agnt` is unambiguous, four characters, and easy to type.

**Why not fold into `subdo`.** `subdo` is a general "run as another
user with their login env" tool that pre-existed the agent layer and
has uses beyond agents (eval flows, sandbox shells). Keeping `agnt`
separate preserves `subdo`'s generality.

**Trade-offs.**
- The listing in `agnt --list` and `agnt --help` includes any foreign
  `agent-*` on `PATH` (e.g. cursor-agent's `agent-browser`). This is
  honest — `PATH` is shared — and also a feature, not a bug: if a
  user ships their own `agent-mything`, `agnt` discovers it.
- One extra binary in `install.sh` (17 instead of 16). The shims stay;
  `agnt` is purely additive.

---

## D24 — `agnt` subcommands vs `agnt-*` sister binaries (superseded by D25)

**Original decision (rejected):** `agnt foo` for subdo-independent
verbs, `agnt-foo` (hyphen) for subdo-coupled wrappers — the binary
name signals the dependency.

**Why it was rejected:** the UX bifurcation cost (two invocation
shapes for similar-feeling operations, split tab completion) outweighed
the architectural-honesty benefit. Most users care about *what a verb
does*, not *which layer it lives in*; subdo will be present on any
real deployment, and `agnt doctor` already surfaces missing
dependencies. Superseded by **D25**.

---

## D25 — `agnt` is one-tier subcommands; cognition primitive is aliased

**Decision.** Every verb is an `agnt <sub>` subcommand. There are no
"sister tools." If a subcommand needs subdo to do its job, it calls
subdo internally and fails with a clear error when subdo is absent.

**The cognition primitive has two names by design:**

- `agent-think` — the real binary. The cognition ABI implementation.
  This is what `~/bin/agent-think` overrides shadow (D15/D18/D19).
- `agent-ask` — a symlink to `agent-think`. Same binary, same ABI,
  different reading. Use whichever phrasing fits the context: writing
  pipelines, `subdo agent_alice agent-ask "task"` reads as a
  verb-object; talking about the cognition primitive in docs,
  `agent-think` is the honest name.

**Why an alias and not a separate user-facing wrapper:**
- A wrapper would have meant two binaries with overlapping names —
  the user couldn't know whether `agent-ask` was the primitive or the
  wrapper. Confusing.
- The shorthand it would have given (`subdo agent_alice agent-ask "task"`)
  saves three tokens over `subdo agent_alice agent-ask "task"`. Not
  worth a second binary.
- `subdo` already has a clean role as "switch user, run X." Reusing
  it for one-shot cognition is honest: cognition isn't special, it's
  just running `agent-ask` as the right user.

**Concrete consequences:**

- `agent-chat` (REPL) and `agent-broadcast` (fan-out) remain genuine
  wrappers — they have non-trivial logic (interactive loop, parallel
  fan-out) that warrants a dedicated binary.
- `agent-a2a-handler` is a daemon-y handler invoked by socket
  activation; it stays as a binary too.
- `agent-think-session` was removed earlier; sessions live as
  `agent-think --session <id>` (or `agent-ask --session <id>`, same).
- One per-agent override surface: `~/bin/agent-think` shadows the
  primitive. If an agent wants `~/bin/agent-ask` to also resolve to
  their override, they `ln -s agent-think ~/bin/agent-ask` once;
  most won't bother since the override mechanism is rarely used.
- `bin/agent-ask` is shipped as a git-tracked symlink (mode `120000`);
  `install.sh` also recreates it at `$PREFIX/bin/` from the `ALIASES`
  array, so deployments are correct even on filesystems that don't
  preserve symlinks at checkout time (e.g. Windows NTFS without
  Developer Mode — irrelevant for subdo itself, since it requires
  Linux/macOS to function, but matters for contributors browsing the
  source tree on other platforms).

**When this might be revisited:** if the verbosity of
`subdo agent_X agent-ask "task"` becomes painful in scripts, we
could add a thin `agent-ask <agent> [task]` wrapper that auto-subdos.
Not today — the verbosity is a feature (it's honest about the
user-switching) and `subdo` is already the universal "as another
user" verb.

---

## Decisions deferred

These were considered and explicitly **postponed** rather than rejected:

- **`agentd`** (D9, scoped by D20). Build it when the indicators in guide
  §12 fire.
- **Ephemeral agent instances** (`alice/task-1729` as children of `alice`).
  Resolves the tension between long-lived Unix users and dynamic LLM
  workloads. Today: only the long-lived form.
- **Reproducibility / agent snapshots** — `(prompt hash, backend version,
  memory hash, capability set)` as a single tarball you can checkpoint
  and restore. Important for "why did alice answer differently
  yesterday?" but speculative until we have a concrete use case.
- **Resource accounting.** `AGENT_BUDGET_USD`, `AGENT_MAX_TOKENS` are in
  the ABI as optional but no enforcement layer. Cron-based wrappers can
  cap; daemon-level enforcement waits for D9.
- **Federated cognition.** `ssh agenthost subdo alice agent-ask` works today
  in principle (it's just SSH). A real federation protocol — capability
  delegation, identity assertion, cross-host trust — is much bigger and
  not on the path.
- **Capability tokens.** OAuth-for-cognition. Strictly more powerful than
  the current PATH-based model (D15). Wait until PATH-shadowing is
  demonstrably insufficient.
- **Vector-store memory.** Tier 3 in guide §8. Wait until grep-over-files
  demonstrably fails.
- **Container-by-default isolation.** [`23_container_isolation.sh`](../examples/23_container_isolation.sh)
  exists; making it the default needs a real threat model first.
- **A `--local` no-root mode** for evaluating `subdo` on a laptop without
  sudoers. Genuine usability gap; not built because it touches D1, D3, and
  D7 simultaneously.
- **Pseudo-TTY for an `agent-write`-style notify** so it'd feel exactly
  like `write(1)`. Now doubly moot: (a) the original conversation
  flagged this as v2 / "advanced" and the FIFO/tmux patterns cover the
  use case; (b) the `agent-write` shim itself was later removed —
  `mail(1)` already does async perfectly (`echo "msg" | mail
  agent_alice` then `subdo agent_alice -- mail`), and `agent-chat`
  covers the synchronous case. So there's no `agent-write` left for
  this PTY work to attach to.
