# `agent-think` — cognition ABI reference implementations

These wrappers implement the [cognition ABI](../../docs/COGNITION-ABI.md):
the same shape (`stdin/argv/env → stdout/stderr/exit`), different backends.
Drop the right one into each agent's `~/bin/agent-think` and every caller writes:

```bash
subdo agent_alice agent-ask "task"
```

— without naming any particular CLI. (`agent-ask` is a system-installed
symlink to `agent-think`; either name reaches the same primitive. See
DECISIONS D25.) Swap the backend in one place; every call site stays the
same.

## Quick install

```bash
# Pick a backend per agent and install into ~agent_*/bin/agent-think:
sudo install -m 0755 agent-think-pu     ~agent_alice/bin/agent-think     # cheap filter
sudo install -m 0755 agent-think-pi     ~agent_judge/bin/agent-think     # synthesis
sudo install -m 0755 agent-think-claude ~agent_carla/bin/agent-think     # refactor
sudo chown agent_alice:agent_alice ~agent_alice/bin/agent-think
sudo chown agent_judge:agent_judge ~agent_judge/bin/agent-think
sudo chown agent_carla:agent_carla ~agent_carla/bin/agent-think
```

Each agent's `.profile` puts `~/bin` first on `$PATH`, so
`subdo <agent> agent-think ...` resolves to the override automatically.
If you want `subdo <agent> agent-ask ...` (the alias name) to also resolve
to the agent's override, add a per-agent symlink:

```bash
sudo -u agent_alice ln -sf agent-think ~agent_alice/bin/agent-ask
```

Most deployments don't bother — pick one canonical name in your scripts.

## The backends at a glance

### Tier-aligned variants

| File | Tier | Backend | Use when |
|---|---|---|---|
| [`agent-think-pu`](agent-think-pu) | 1 (filter) | `pu.sh --pipe` | Default. Cheap, fast, composable. Pipelines, batch, summaries. |
| [`agent-think-pi`](agent-think-pi) | 2 (interactive) | `pi -p` | Need AGENTS.md context, lightweight tool use, sessions. |
| [`agent-think-claude`](agent-think-claude) | 3 (agentic) | `claude -p` | Multi-file refactors, test-loops, anything needing the agent loop. |
| [`agent-think-local`](agent-think-local) | 1 (filter) | `llama-cli` / `ollama` / `llamafile` | Air-gapped, cost-sensitive, or unreliable network. |
| [`agent-think-apfel`](agent-think-apfel) | 1 (filter) | `apfel` (Apple on-device, macOS 26+) | Free, offline, zero-config on a recent Mac. |
| [`agent-think-ds4`](agent-think-ds4) | 1 (filter) | `ds4` (DeepSeek V4 Flash, antirez's Metal engine) | 1M-token context + native session resume. ≥128GB RAM. |
| [`agent-think-human`](agent-think-human) | — | A real person at the terminal | High-stakes, kill-switch, ground-truth generation. |

### Decorators (wrap any other variant)

| File | What it does |
|---|---|
| [`agent-think-strict`](agent-think-strict) | promote exit 4 → exit 1 (refuse uncertain answers) |
| [`agent-think-lenient`](agent-think-lenient) | accept exit 4, prefix stdout with `[UNCERTAIN] ` |
| [`agent-think-budgeted`](agent-think-budgeted) | enforce per-day call/USD budget from `~/.budget`; exit 3 when exhausted |
| [`agent-think-redacted`](agent-think-redacted) | regex-strip API keys / tokens / JWTs / (opt) PII from the answer |
| [`agent-think-a2a`](agent-think-a2a) | dispatch the call to a remote A2A v1.0 agent over JSON-RPC |

Decorators set `THINK_REAL` to whichever backend they wrap, e.g.
`THINK_REAL=$HOME/bin/agent-think-pu agent-think-strict "$TASK"`.

## Verifying ABI compliance

```bash
# Every wrapper should respond to --help with exit 0:
for t in agent-think-*; do
  printf '%-22s ' "$t"
  if bash "$t" --help >/dev/null 2>&1; then echo OK; else echo FAIL; fi
done

# Every wrapper accepts "task" via argv:
echo "" | agent-think-pu "say hello"

# ...and via stdin alone:
echo "say hello" | agent-think-pu

# Backends fail with exit 127 when not installed (useful diagnostic):
PATH=/usr/bin agent-think-claude "task"     # → exit 127
```

## Writing your own

The ABI is dirt-simple. Minimum viable `agent-think`:

```bash
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in -h|--help) echo "USAGE: agent-think [task]"; exit 0 ;; esac
[[ "${1:-}" != -- ]] || shift        # what follows is the task
[[ $# -eq 0 ]] || set -- -- "$*"     # it is text, not an option of your program
exec your-favourite-llm-cli "$@"
```

If your program does not know `--`, start the text with an empty line, as
`agent-think-pu` does.

The reference implementations add: `--help`, missing-backend detection
with hints, env-var translation to backend-native flags (`AGENT_SESSION`,
`AGENT_MODEL`, `AGENT_SYSTEM`...), optional streaming / JSON modes.
Copy `agent-think-pu` as your starting point.

## See also

- [`docs/COGNITION-ABI.md`](../../docs/COGNITION-ABI.md) — the full spec
- [`docs/DECISIONS.md` D18, D19, D25](../../docs/DECISIONS.md) — design rationale
- [`docs/GUIDE.md` § 3](../../docs/GUIDE.md) — picking a tier
