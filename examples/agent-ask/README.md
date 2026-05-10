# `agent-ask` — cognition ABI reference implementations

These five wrappers all implement the [cognition ABI](../../docs/COGNITION-ABI.md):
the same shape (`stdin/argv/env → stdout/stderr/exit`), different backends.
Drop the right one into each agent's `~/bin/agent-ask` and every caller writes:

```bash
subdo agent_alice agent-ask "task"
```

— without naming any particular CLI. Swap the backend in one place; every
call site stays the same.

## Quick install

```bash
# Pick a backend per agent and install:
sudo install -m 0755 agent-ask-pu     ~agent_alice/bin/agent-ask     # cheap filter
sudo install -m 0755 agent-ask-pi     ~agent_judge/bin/agent-ask     # synthesis
sudo install -m 0755 agent-ask-claude ~agent_carla/bin/agent-ask     # refactor
sudo chown agent_alice:agent_alice ~agent_alice/bin/agent-ask
sudo chown agent_judge:agent_judge ~agent_judge/bin/agent-ask
sudo chown agent_carla:agent_carla ~agent_carla/bin/agent-ask
```

Each agent's `.profile` already puts `~/bin` first on `$PATH`, so
`subdo <agent> agent-ask ...` resolves to the right binary automatically.

## The five backends at a glance

| File | Tier | Backend | Use when |
|---|---|---|---|
| [`agent-ask-pu`](agent-ask-pu) | 1 (filter) | `pu.sh --pipe` | Default. Cheap, fast, composable. Pipelines, batch, summaries. |
| [`agent-ask-pi`](agent-ask-pi) | 2 (interactive) | `pi -p` | Need AGENTS.md context, lightweight tool use, sessions. |
| [`agent-ask-claude`](agent-ask-claude) | 3 (agentic) | `claude -p` | Multi-file refactors, test-loops, anything needing the agent loop. |
| [`agent-ask-local`](agent-ask-local) | 1 (filter) | llama-cli / ollama / llamafile | Air-gapped, cost-sensitive, or when network is unreliable. |
| [`agent-ask-human`](agent-ask-human) | — | A real person at the terminal | High-stakes, kill-switch, ground-truth generation. |

## Verifying ABI compliance

```bash
# Every wrapper should respond to --help with exit 0:
for t in think-*; do
  printf '%-15s ' "$t"
  if bash "$t" --help >/dev/null 2>&1; then echo OK; else echo FAIL; fi
done

# Every wrapper should accept "task" via argv:
echo "" | agent-ask-pu "say hello"

# Every wrapper should accept the prompt via stdin (with no argv):
echo "say hello" | agent-ask-pu

# Every wrapper should fail with exit 127 if the backend isn't installed:
PATH=/usr/bin agent-ask-claude "task"     # → exit 127, useful error message
```

## Writing your own

The ABI is dirt-simple. Minimum viable `agent-ask`:

```bash
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in -h|--help) echo "USAGE: think [task]"; exit 0 ;; esac
exec your-favourite-llm-cli "$@"
```

The reference implementations add: `--help`, missing-backend detection
with hints, env-var translation to backend-native flags, optional
streaming/JSON modes. Copy `agent-ask-pu` as your starting point.

## See also

- [`docs/COGNITION-ABI.md`](../../docs/COGNITION-ABI.md) — the full spec
- [`docs/DECISIONS.md` D18, D19](../../docs/DECISIONS.md) — design rationale
- [`docs/GUIDE.md` § 3](../../docs/GUIDE.md) — picking a tier
