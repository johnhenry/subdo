# subdo

> **`subdo`** — *substitute-do*. Run a command as another user **with that user's full login environment loaded**.
>
> The missing primitive between `sudo` (sterile env) and `su -` (rich env, awkward for one-off commands).

`subdo` was designed for a specific pattern that emerged from [a long brain-storm
on "agents-as-Unix-users"](extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md):

```bash
subdo agent_alice think "summarize /var/log/syslog"           # cheap filter
subdo agent_carla think "refactor src/ to remove duplication" # multi-file work
```

In each line:

- `agent_alice` / `agent_carla` — real Unix users. Their **identity, prompt,
  model, tools, and memory** live in `~agent_*/`.
- `think` — the cognition-ABI entry point in each agent's `~/bin/`. It
  dispatches to whichever backend the agent uses (`pu.sh`, `pi`, Claude
  Code, a local model, a human at the terminal) without callers needing
  to know which. **The system is AI-agnostic by design.**
  See [docs/COGNITION-ABI.md](docs/COGNITION-ABI.md).
- `subdo` — loads the agent's `.profile`, `.bashrc`, `$HOME`, `$PATH`,
  then `exec`s.

That's it. No daemon. No framework. No vendor lock-in. Unix is the agent runtime.

> **Platform:** runs on Linux (production) and macOS (evaluation only — see
> [docs/INSTALL.md § macOS](docs/INSTALL.md#macos--evaluation-only)).
> The shims work on both; the bootstrap (`useradd`, `/etc/sudoers.d`) is Linux.

---

## Why not just `sudo` or `su`?

| | `sudo` | `su -` | **`subdo`** |
|---|---|---|---|
| Loads target's `.profile` / `.bashrc` | ❌ (sanitized) | ✅ | ✅ |
| One-shot command (no interactive shell) | ✅ | ⚠️ via `-c`, fragile quoting | ✅ |
| Per-invocation env injection (`--env K=V`) | partial (`env_keep`) | manual | ✅ first-class |
| Sudoers-gated auth | ✅ | ❌ root or password each time | ✅ (uses `sudo -iu` under the hood for non-root) |
| Intent-revealing name | "do as super-user" | "substitute user" | "**sub**stitute-**do** with full env" |

`subdo` is a thin, intention-revealing wrapper. ~150 lines of bash. No new
auth model — it delegates to `sudo -iu` (or to `su -` if you're already root).

---

## Try it without installing

Don't trust `sudo ./install.sh` from a stranger? Reasonable. From a fresh clone:

```bash
git clone https://github.com/johnhenry/subdo.git && cd subdo

# Read every shim's --help (they don't need to be installed):
for s in bin/subdo*; do echo "=== $s ==="; bash "$s" --help; echo; done

# Walk the included sample agents (no /home/agent_*, no sudo, nothing installed):
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo --list
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo-finger alice
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo-w

# Run the full smoke test (32 tests, 0 deps beyond bash):
bash scripts/check.sh
# → ✓ all checks passed (82 total)
```

If those work, the rest of the install will too.

---

## Prerequisites

- **bash 4+** (macOS ships 3.2 — `brew install bash`)
- **`sudo`** (used by `subdo` for non-root callers)
- **`pu.sh`** — the LLM CLI subdo dispatches to. **Not installed by `install.sh`.**
  ```bash
  sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh && sudo chmod +x /usr/local/bin/pu.sh
  ```
- **An LLM API key** — `OPENAI_API_KEY` or `ANTHROPIC_API_KEY`.
- **Linux** for production (`useradd`, `/etc/sudoers.d`); macOS works for
  evaluation only — see [docs/INSTALL.md § macOS](docs/INSTALL.md#macos--evaluation-only).

Optional: `pi` (heavier agent harness), `jq`, `redis`, `tmux`, GNU `parallel`
— only needed by specific examples; each script tells you what's missing.

---

## Install (Linux, system-wide)

```bash
# 1. Get the source
git clone https://github.com/johnhenry/subdo.git && cd subdo

# 2. Install the binaries (copies 7 scripts to /usr/local/bin, that's it)
sudo ./install.sh
# → "✓ install complete" with a 6-step "next steps" block

# 3. Verify
subdo --version
bash scripts/check.sh           # → ✓ all checks passed (82 total)

# 4. Install the sudoers drop-in (lets non-root operators subdo into agents)
sudo install -m 0440 -o root -g root \
  examples/sudoers.d-agents /etc/sudoers.d/agents
sudo visudo -c
# Edit the file to set User_Alias AGENT_OPERATORS = your_username

# 5. Install pu.sh (separate project — see Prerequisites)
sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh && sudo chmod +x /usr/local/bin/pu.sh

# 6. Create your first agent
sudo scripts/new-agent.sh agent_alice
# → "✓ agent ready: agent_alice"

# 7. Set alice's API key (see "Where do API keys go?" below)
sudo -u agent_alice tee /home/agent_alice/.pu.env <<EOF
OPENAI_API_KEY=sk-your-key-here
EOF
sudo chmod 600 /home/agent_alice/.pu.env

# 8. First call
subdo agent_alice pu.sh "say hello in five words"
```

No-root variant: `PREFIX=$HOME/.local ./install.sh` puts the shims in
`~/.local/bin`. Without sudoers you can't run `new-agent.sh` or use the
`sudo` backend — follow the macOS recipe below instead, which works
identically on Linux when there's no real `agent_*` user to target.

If anything fails, see **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)** —
organised by the literal error string you'll see.

---

## Install (macOS, no root)

```bash
git clone https://github.com/johnhenry/subdo.git && cd subdo

brew install bash jq socat                    # bash 4+, plus what tests need
PREFIX=$HOME/.local ./install.sh              # → 14 shims into ~/.local/bin

# Persistent shell setup (one line — points the shims at a sandbox dir)
echo 'export SUBDO_AGENT_DIR="$HOME/agents-eval"' >> ~/.zshrc

# Pick a backend:
#   A) ollama (local, free, offline) — installs nothing else
brew install --cask ollama && ollama serve &
ollama pull qwen3:0.6b                        # ~520 MB; smallest sensible model
scripts/setup-pi-ollama.sh                    # registers ollama as a pi provider
scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b

#   B) pu.sh (any cloud LLM) — needs an API key
curl -sL https://pu.dev/pu.sh -o ~/.local/bin/pu.sh && chmod +x ~/.local/bin/pu.sh
scripts/new-agent-macos.sh agent_alice --backend pu.sh

# Verify
subdo --list                                  # → agent_alice ...
subdo-finger agent_alice                      # → identity + plan + project

# Run it — subdo auto-selects the `local` backend when SUBDO_AGENT_DIR is
# set and the target isn't a real Unix user. No sudo, no sudoers; the agent's
# .profile is sourced, HOME points at the agent dir, and the command runs
# as you.
subdo agent_alice think "say hi in five words"
```

Two scripts, one per platform:

- **Linux** — `scripts/new-agent.sh`: real Unix user via `useradd`, sudoers
  drop-in, `subdo` defaults to `sudo -iu` (kernel-enforced isolation per agent).
- **macOS** — `scripts/new-agent-macos.sh`: agent dir under
  `$SUBDO_AGENT_DIR`, no new user. `subdo` auto-selects `backend=local` and
  runs as you with the agent's `.profile` sourced (no sudo, no sudoers,
  no kernel isolation between agents).

For production multi-tenant isolation, use Linux. For development,
evaluation, or a single-operator host, the macOS path is fine.

---

## Where do API keys go?

This is the **single most common first-run blocker.** The sudoers template
ships with `env_reset`, which deliberately strips the operator's environment
before launching the agent's shell — so `export OPENAI_API_KEY=…` in your
own shell **will not reach the agent**.

Four options, in order of recommendation:

| Where | How | When to use |
|---|---|---|
| `~agent_*/.pu.env` | `OPENAI_API_KEY=sk-…` (one per line, mode 600) | **Default.** Read automatically by pu.sh; per-agent. |
| `~agent_*/.profile` | `export OPENAI_API_KEY="sk-…"` | When you also use `pi` for the same agent (pi reads env, not `.pu.env`). |
| `--env` per call | `subdo agent_alice --env OPENAI_API_KEY=… pu.sh "…"` | Testing without persisting the key. |
| Secret manager | `export OPENAI_API_KEY="$(vault kv get -field=key …)"` in `.profile` | Production with rotation. |

Full discussion in [docs/INSTALL.md § Where do API keys go?](docs/INSTALL.md#where-do-api-keys-go).

---

## 60-second tour (after install)

```bash
# Inspect alice (real Unix tools work because she's a real Unix user)
finger agent_alice                 # system finger reads ~/.plan
subdo-finger agent_alice           # adds .pu_prompt + AGENTS.md preview
subdo-id agent_alice               # uid, env, tools, callers — debug view
subdo-w                            # status board: every agent + last task

# Run a one-shot filter — caller doesn't name a specific LLM CLI
echo "explain this stack trace" | subdo agent_alice think

# Compose three agents into a pipeline
cat /var/log/syslog \
  | subdo agent_alice think "extract anomalies" \
  | subdo agent_bob   think "summarize"          \
  | subdo agent_judge think "decide if this pages an SRE"

# Use an agent whose `think` is a Tier-3 backend (Claude Code, pi sessions, ...)
subdo agent_carla think "refactor src/ to extract the duplicated retry logic"

# Broadcast to every agent
subdo-wall "what's the most likely cause of the 3am latency spike?"
```

---

## What's in this repo

```
subdo/
├── bin/                 # the shim family — see docs/GUIDE.md § 2.5
│   ├── subdo            # sudo / su -            run as agent w/ login env
│   ├── subdo-finger     # finger(1)              who is this agent, what's its plan
│   ├── subdo-write      # write(1)               one-shot prompt to an agent
│   ├── subdo-wall       # wall(1)                broadcast a prompt to all agents
│   ├── subdo-w          # w(1)                   live status board (last run + plan)
│   ├── subdo-id         # id(1)                  agent's view of itself (env, tools, callers)
│   ├── subdo-last       # last(1)                invocation history (needs audit log)
│   ├── subdo-snapshot   # tar(1)-shaped          capture agent identity to .tar.gz
│   ├── subdo-restore    # tar(1)-shaped          restore from snapshot, sha256-verified
│   ├── subdo-svc        # systemctl-shaped       start/stop/status/logs for long-lived agent workers
│   ├── subdo-pause      # sudoers kill switch    temporarily revoke an agent's sudoers grant
│   ├── subdo-resume     # sudoers kill switch    lift the pause
│   ├── subdo-card       # A2A v1.0 agent card    emit /.well-known/agent-card.json per agent
│   └── subdo-a2a-handler  # A2A v1.0 inbound      per-connection JSON-RPC handler (no daemon, socket-activated)
├── agents/              # sample agent home-dir templates
│   ├── alice/           # log analyst — has its own ~/bin tools
│   ├── bob/             # summarizer
│   └── judge/           # adjudicator (uses bigger model, temp=0)
├── examples/            # 25 numbered orchestration patterns + Makefile + cron + systemd + sudoers
│   ├── 01_pipeline.sh ... 26_federated.sh
│   ├── Makefile         # declarative orchestration (pu.sh + pi)
│   ├── cron.example     # cron + at as the scheduler
│   ├── 15_systemd_unit.service  # one unit, N agents
│   └── sudoers.d-agents # ready-to-install sudoers drop-in
├── scripts/
│   ├── new-agent.sh     # bootstrap: useradd + template + sudoers + verify (✓/✗)
│   └── check.sh         # 82-check full-stack health probe
├── docs/
│   ├── INSTALL.md       # long-form install (every step explained)
│   ├── GUIDE.md         # full agent-orchestration guide (start here once installed)
│   ├── TROUBLESHOOTING.md  # organised by error-string you actually see
│   └── DECISIONS.md     # design rationale: 17 decisions with rejected alternatives
├── test/
│   ├── test_subdo.sh    # 8 tests for subdo
│   ├── test_shims.sh    # 27 tests for the shim family
│   └── test_doclinks.sh # markdown-link lint
├── install.sh
├── uninstall.sh
└── extracted_conversations/...   # the source brainstorm
```

---

## Read next

For a brand-new install, read in this order:

1. **[docs/INSTALL.md](docs/INSTALL.md)** — long-form install with the API-key
   discussion and the no-root evaluation flow.
2. **[docs/GUIDE.md](docs/GUIDE.md)** — the comprehensive guide to using subdo
   + Unix tools + `pu.sh`/`pi` for agent orchestration. Start with §0–2 and §3.
3. **[examples/](examples/)** — copy-paste-able patterns for every common
   multi-agent shape (pipeline, fan-out, queue, watcher, REPL, cache, debate, …).
4. **[docs/DECISIONS.md](docs/DECISIONS.md)** — design rationale: 17 decisions
   with what was rejected and why. Read before forking.
5. **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)** — bookmark; consult
   when something doesn't work.
6. **[the source conversation](extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md)**
   — the original brainstorm this repo crystallises.

---

## Status

Pre-1.0. Tested on Linux (Debian/Ubuntu/Arch) and macOS (zsh + bash users).
35 smoke tests across `test/test_subdo.sh` and `test/test_shims.sh`; 82
cross-cutting checks in `scripts/check.sh`. Examples assume `pu.sh`
(install: `curl -sL pu.dev/pu.sh -o /usr/local/bin/pu.sh && chmod +x …`)
and, where flagged, `pi`. Adapt to whichever versions you have installed
before relying on the patterns in production.

## Uninstall

```bash
sudo ./uninstall.sh           # remove /usr/local/bin/subdo*
sudo ./uninstall.sh --purge   # also LIST (not delete) state dirs
```
