# The Cognition ABI

> "Treat AI systems the way Unix treats shells: interchangeable
> implementations behind a stable execution model."

## Why this exists

Earlier in this project's life, examples were written as
`subdo agent_alice pu.sh --pipe "task"`. That's wrong — it bakes a
particular cognition backend (`pu.sh`) into every example, every Makefile,
every cron line. When the user later wants to swap to `pi`, Claude Code, a
local model, or a human, every caller has to change.

The right shape is one level of indirection:

```bash
subdo agent_alice agent-ask "task"
```

Where each agent's `~/bin/agent-think` is a thin wrapper around whichever
cognition backend that agent uses. **Callers don't know or care which
backend is in play.** That's the cognition ABI: a stable execution
contract for cognition, regardless of who's doing the cognising.

This document is the formal spec.

---

## The contract

Any executable named `agent-ask` (or its descendants — see § Variants) MUST:

| Channel | Direction | Meaning |
|---|---|---|
| **stdin** | in | primary content (the data to think about) |
| **argv** | in | task/instruction, optional flags |
| **env vars** | in | identity, capabilities, configuration |
| **stdout** | out | the answer (and only the answer) |
| **stderr** | out | diagnostics, traces, tool activity |
| **exit code** | out | success / typed failure |

…and SHOULD honour the standard environment contract below.

### Invocation forms

```bash
agent-ask                     # prompt comes from stdin
agent-ask "task"              # prompt as positional arg
cat input | agent-ask "task"  # both — task describes what to do with stdin
agent-ask -- "$task"          # the task is text, even if it starts with a dash
agent-ask --json              # structured I/O (optional, see § Optional)
agent-ask --stream            # token streaming (optional)
```

`--` ends the options. Use it for text from outside, such as a mail or an entry
of a queue. An implementation MUST skip it, and MUST NOT let the task become an
option of the program that it starts: put `--` before the text if the program
documents that, else send it on stdin or put an empty line in front.

### Required environment variables

These come from the agent's `~/.profile` (loaded by `subdo`):

| Variable | Required | Meaning |
|---|---|---|
| `AGENT_NAME` | yes | bare name (e.g. `alice`) |
| `HOME` | yes | identity context (`subdo` already sets this) |
| `PATH` | yes | tool discovery (must include `~/bin`) |
| `AGENT_ROLE` | recommended | one-line role description |
| `AGENT_SYSTEM` | recommended | the system prompt as a string |

### Optional environment variables

Backends MAY honour these. Callers MAY rely on them only when the backend
documents support.

| Variable | Meaning |
|---|---|
| `AGENT_MEMORY_DIR` | append-only journal location (default: `~/.memory`) |
| `AGENT_TOOL_DIR` | extra tool directory beyond `~/bin` |
| `AGENT_CAPS` | comma-separated capability allowlist (e.g. `read_logs,send_mail`) |
| `AGENT_MODEL` | model identifier (`gpt-5.5`, `claude-opus-4-7`, `llama-3-70b`, …) |
| `AGENT_TEMPERATURE` | sampling temperature, 0.0–2.0 |
| `AGENT_MAX_TOKENS` | hard cap on response length |
| `AGENT_BUDGET_USD` | cost ceiling for this invocation |
| `AGENT_SESSION` | resumable session id; backend translates natively (pi/claude → `--resume`, pu.sh → `AGENT_HISTORY` file, ds4 → `--kv-disk-dir`); ollama/apfel/llama-cli refuse with exit 2. Set by `agent-ask <id>` (which is just sugar for `AGENT_SESSION=<id> exec agent-ask`). |
| `AGENT_SHARED_DIR` | shared workspace for inter-agent coordination (default: `/var/lib/agents/shared`, mode `2770`, group `agents`). Set by `new-agent.sh`. |

### Exit codes

```
0   success — answer is on stdout
1   reasoning failure — backend ran but couldn't produce a coherent answer
2   tool unavailable — a required tool wasn't on PATH or refused
3   policy denied — caps/sudoers/wrapper rejected the task
4   uncertain — best-effort answer on stdout, low confidence (advisory)
5   incoherent — backend produced output but it didn't pass coherence checks
126 invocation error — bad arguments, malformed env, etc.
127 backend not installed — `agent-ask` exists but the underlying CLI doesn't
```

Code 4 (`uncertain`) is unusual: the answer is still on stdout and the
caller may use it, but the backend is signalling low confidence. Useful
for orchestrators that want a `--strict` mode that treats 4 as failure.

---

## The three cognition tiers

Different backends fit different points on this spectrum. The ABI is the
same for all three — only the implementation behind `agent-ask` differs.

### Tier 1 — Filter cognition

`text → text`. Stateless. Composable into pipes. Cheap. Fast.

Backends: `pu.sh`, raw `curl` to an OpenAI/Anthropic completion endpoint,
local llama-cli, simple shell scripts.

When to use: extraction, summarisation, classification, translation,
formatting, "is this interesting? yes/no". Anything a smart human could do
in one read.

```bash
cat logs.txt | subdo agent_alice agent-ask "extract anomalies"
```

### Tier 2 — Interactive cognition

`task + context → output`. The backend may invoke a few tools, hold a
short session, but each invocation is self-contained.

Backends: `pi`, chat CLIs with built-in `read`/`grep`/`bash` tools.

When to use: multi-file lookups, sessions that benefit from a few tool
calls but don't need a true agent loop, lightweight automation.

```bash
subdo agent_alice agent-ask "summarise yesterday's incident from /var/log/audit"
```

### Tier 3 — Agentic cognition

`goal → plan + tool use + filesystem actions`. The backend may run for
minutes, edit files, execute tests, retry on failure.

Backends: Claude Code, full `pi` sessions with `--continue`, custom agent
runtimes.

When to use: refactoring, debugging across many files, tasks that need
the loop "try, observe, adjust" to converge.

```bash
subdo agent_alice agent-ask "investigate today's auth failures and propose a patch"
```

The same `agent-ask` invocation can dispatch to any tier — alice's
`~/bin/agent-think` is simply different from bob's. Callers stay clean.

---

## Reference implementations

Canonical wrappers in [`examples/agent-think/`](../examples/agent-think/):

| File | Tier | Backend | Sessions |
|---|---|---|---|
| [`agent-think-pu`](../examples/agent-think/agent-think-pu) | 1 (filter) | `pu.sh --pipe` | yes (`AGENT_HISTORY`) |
| [`agent-think-pi`](../examples/agent-think/agent-think-pi) | 2 (interactive) | `pi -p` | yes (`--resume <id>`) |
| [`agent-think-claude`](../examples/agent-think/agent-think-claude) | 3 (agentic) | Claude Code (`claude`) | yes (`--resume <id>`) |
| [`agent-think-apfel`](../examples/agent-think/agent-think-apfel) | 1 (filter) | `apfel` — Apple on-device 3B (macOS 26 + Apple Silicon) | no |
| [`agent-think-ds4`](../examples/agent-think/agent-think-ds4) | 1 (filter) | `ds4` — DeepSeek V4 Flash via antirez's Metal engine, 1M context | yes (`--kv-disk-dir`) |
| [`agent-think-local`](../examples/agent-think/agent-think-local) | 1 (filter) | `llama-cli` (or any local CLI) | no |
| [`agent-think-human`](../examples/agent-think/agent-think-human) | — | a real person at the terminal | n/a |

Plus two **decorators** that wrap any other agent-ask and adjust how exit
code 4 (`uncertain`) is handled:

| File | What it does |
|---|---|
| [`agent-think-strict`](../examples/agent-think/agent-think-strict) | promote exit 4 → exit 1 (refuse uncertain answers) |
| [`agent-think-lenient`](../examples/agent-think/agent-think-lenient) | accept exit 4, prefix stdout with `[UNCERTAIN] ` |
| [`agent-think-budgeted`](../examples/agent-think/agent-think-budgeted) | enforce per-day call/USD budget from `~/.budget`; exit 3 when exhausted |
| [`agent-think-redacted`](../examples/agent-think/agent-think-redacted) | regex-strip API keys / tokens / JWTs / (opt) PII from the answer before emitting |
| [`agent-think-a2a`](../examples/agent-think/agent-think-a2a) | dispatch the call to a remote [A2A v1.0](https://a2a-protocol.org/) agent over JSON-RPC; reads the target's `/.well-known/agent-card.json` for endpoint discovery |

```bash
# An orchestrator that should never act on a low-confidence answer:
THINK_REAL=$HOME/bin/agent-think-pu  agent-think-strict "$TASK"

# A pipeline that should keep flowing but mark uncertainty visibly:
THINK_REAL=$HOME/bin/agent-think-pu  agent-think-lenient "$TASK" | downstream-tool
```

Decorators compose: `agent-think-strict` of `agent-think-budgeted` of `agent-think-pu` is a
totally legitimate stack. Each layer obeys the ABI; together they are
still ABI-compliant.

Install the right one into each agent's `~/bin/agent-think`:

```bash
# Alice does cheap filter work
sudo install -m 0755 examples/agent-think/agent-think-pu ~agent_alice/bin/agent-ask

# Judge does heavier synthesis
sudo install -m 0755 examples/agent-think/agent-think-pi ~agent_judge/bin/agent-ask

# Carla does multi-file refactors
sudo install -m 0755 examples/agent-think/agent-think-claude ~agent_carla/bin/agent-ask
```

Now:

```bash
subdo agent_alice agent-ask "extract anomalies"   # → runs pu.sh --pipe
subdo agent_judge agent-ask "synthesise findings" # → runs pi -p
subdo agent_carla agent-ask "refactor src/"       # → runs claude
```

…all three lines are the same shape. The agent's identity decides the
backend, not the caller.

---

## Variants

The ABI permits variant binaries with the same contract but different
opinions. Convention: `agent-ask-<flavour>`.

```bash
agent-ask-filter       # explicit Tier 1
agent-ask-chat         # explicit Tier 2
agent-ask-agent        # explicit Tier 3
agent-think-strict       # treats exit 4 (uncertain) as failure
agent-ask-cached       # wraps think with content-addressed caching
agent-think-budgeted     # wraps think with AGENT_BUDGET_USD enforcement
```

A wrapper is itself ABI-compliant — `agent-ask-cached` reads the same env,
takes the same input, emits the same output. They compose.

---

## Optional: structured mode

Backends MAY advertise structured I/O via `--json`:

Input:
```json
{"task": "summarise", "files": ["logs.txt"]}
```

Output:
```json
{
  "answer": "...",
  "confidence": 0.83,
  "tools_used": ["read", "grep"],
  "tokens": {"in": 1244, "out": 320}
}
```

`stderr` may carry an event stream when `--stream` is set. The exact
schema is backend-specific; use `--json --schema` to introspect.

This is genuinely optional. A pure-filter `agent-think-pu` need not implement
it; a `agent-think-claude` driven by an orchestrator probably should.

---

## Future direction: capability manifests (deferred)

Today, an agent's capabilities are whatever's in `~/bin/` plus whatever
the backend's built-in tools expose. That's *coarse* — it can't say
"alice may read `/var/log/*` but not write" or "alice may call the email
API up to 10 times per hour."

A capability manifest at `~/.caps.json` could close that gap. The shape
this project would adopt, *if and when* PATH-based capabilities (D15)
prove insufficient:

```json
{
  "version": 1,
  "agent": "alice",
  "fs": {
    "read":   ["/var/log/*", "$HOME/**"],
    "write":  ["$HOME/**"],
    "execute": ["$HOME/bin/*", "/usr/bin/grep", "/usr/bin/awk"]
  },
  "network": {
    "allow_hosts": ["api.internal.example.com:443"],
    "rate_per_minute": 60
  },
  "tools": {
    "send-email": { "rate_per_hour": 10, "approval": "wrapper" },
    "kubectl":    { "denied": true }
  },
  "budget": {
    "daily_usd": 5.00,
    "daily_calls": 200
  },
  "delegation": {
    "may_subdo_into": [],
    "may_be_subdoed_by": ["operator", "deploy"]
  }
}
```

A wrapper (`agent-ask-capped`?) would parse this on each invocation, refuse
operations outside the manifest with exit 3 (`policy_denied`), and emit
a structured stderr line per refusal so the audit log captures it.

**Why this is deferred:**

- PATH shadowing + sudoers covers ~90% of what manifests would do, with
  zero new infrastructure.
- The remaining 10% (network rate-limits, fine-grained file ACLs) is
  better solved by Linux primitives (cgroups, nftables, seccomp) than by
  a userspace JSON parser.
- A real capability system is research-grade work — see
  [DECISIONS.md "Deferred"](DECISIONS.md#decisions-deferred) on capability tokens.

The manifest format is documented here so we have a target if the
PATH-based model ever stops scaling — and so anyone designing a richer
policy layer can start from a sketch instead of a blank page.

---

## What the ABI deliberately does NOT specify

Per [DECISIONS.md D18](DECISIONS.md), the ABI is execution-focused, not
intelligence-focused. It does not standardise:

- prompt format
- model API
- token semantics
- reasoning loops
- agent state machines
- tool calling protocol
- memory representation

Those change every six months. Keeping them out of the ABI lets backends
evolve while the contract stays put — exactly the property that made
POSIX outlive 40 years of OS churn.

---

## The deep idea

Unix already solved identity, permissions, execution, composition. This
project extends that solved foundation to **cognition** — without coupling
cognition to any particular implementation.

| Unix | Cognition |
|---|---|
| shell | `agent-ask` |
| executable | tool in `~/bin` |
| user | agent |
| stdin/stdout | cognition stream |
| `$PATH` | tool discovery |
| home dir | memory + context |
| exit codes | typed cognition states |

That table is the whole insight. Everything else in this repo follows
from it.

---

## See also

- [`docs/GUIDE.md` § 3](GUIDE.md#3-the-cognition-abi-pu-sh-vs-pi-vs-claude-code) — pick a tier
- [`docs/DECISIONS.md` D18, D19](DECISIONS.md) — design rationale
- [`examples/agent-think/`](../examples/agent-think/) — reference implementations
- [`examples/agent-think/README.md`](../examples/agent-think/README.md) — install guide
