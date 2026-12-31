# subdo

> **`subdo`** — *substitute-do*. Run a command as another user **with that user's full login environment loaded**.
>
> The missing primitive between `sudo` (sterile env) and `su -` (rich env, awkward for one-off commands).

`subdo` was designed for a specific pattern that emerged from [a long brain-storm
on "agents-as-Unix-users"](extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md):

```bash
subdo agent_alice agent-ask "summarize /var/log/syslog"           # cheap filter
subdo agent_carla agent-ask "refactor src/ to remove duplication" # multi-file work
```

In each line:

- `agent_alice` / `agent_carla` — real Unix users. Their **identity, prompt,
  model, tools, and memory** live in `~agent_*/`.
- `agent-ask` — the cognition-ABI entry point in each agent's `~/bin/`. It
  dispatches to whichever backend the agent uses (`pu.sh`, `pi`, Claude
  Code, `ollama`, `apfel`, `ds4`, a local model, a human at the terminal)
  without callers needing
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
| Sudoers-gated auth | ✅ | ❌ root or password each time | ✅ (uses `sudo -u` under the hood for non-root) |
| Intent-revealing name | "do as super-user" | "substitute user" | "**sub**stitute-**do** with full env" |

`subdo` is a thin, intention-revealing wrapper. ~150 lines of bash. No new
auth model — it delegates to `sudo -u` (or to `su -` if you're already root).

---

## Try it without installing

Don't trust `sudo ./install.sh` from a stranger? Reasonable. From a fresh clone:

```bash
git clone https://github.com/johnhenry/subdo.git && cd subdo

# Read every shim's --help (they don't need to be installed):
for s in bin/subdo*; do echo "=== $s ==="; bash "$s" --help; echo; done

# See what subdo would run, without running it:
bash bin/subdo --dry-run "$USER" -- env

# Run the full smoke test (0 deps beyond bash, no root):
bash scripts/check.sh
# → ✓ all checks passed (124 total)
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

# 2. Install the binaries (copies 17 binaries (+1 alias) to /usr/local/bin, that's it)
sudo ./install.sh
# → "✓ install complete" with a 6-step "next steps" block

# 3. Verify
subdo --version
bash scripts/check.sh           # → ✓ all checks passed (122 total)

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

**On NixOS**, declare the agents in the system configuration instead: see
[docs/INSTALL.md § NixOS](docs/INSTALL.md#nixos).

## Install (macOS)

Same security model as Linux — real Unix users via `dscl`, sudoers-gated
via `/etc/sudoers.d/`. The only difference is the bootstrap tool.

```bash
# 1. Get the source
git clone https://github.com/johnhenry/subdo.git && cd subdo

# 2. Prereqs (bash 4+ for the scripts; jq + socat for tests + setup-pi-ollama)
brew install bash jq socat

# 3. Install (system-wide; copies 17 binaries (+1 alias) into /usr/local/bin)
sudo ./install.sh

# 4. Install pu.sh (the LLM CLI subdo dispatches to)
sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh && sudo chmod +x /usr/local/bin/pu.sh

# 5. (Optional) wire pi → local ollama
brew install --cask ollama && ollama serve &
ollama pull qwen3:0.6b
scripts/setup-pi-ollama.sh

# 6. Create your first agent — real macOS user, hidden from login window,
#    sudoers drop-in granting you NOPASSWD subdo into it
sudo scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b

# 7. First call (subdo defaults to sudo -u, same as Linux)
subdo agent_alice agent-ask "say hi in five words"
```

Per-user (no-root) install: `PREFIX=$HOME/.local ./install.sh` for the
shims only. Running agents still needs real Unix users and a sudoers
drop-in — use the bootstrap script for your platform below.

Two scripts, one per platform — same security model:

- **Linux** — `sudo scripts/new-agent.sh agent_alice`: `useradd`, sudoers drop-in.
- **macOS** — `sudo scripts/new-agent-macos.sh agent_alice`: `dscl` user, sudoers drop-in.

Both end with `subdo agent_alice ...` working via `sudo -u`. The
operator-to-agent boundary is kernel-enforced on both platforms.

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
agent-finger agent_alice           # adds .pu_prompt + AGENTS.md preview
agent-id agent_alice               # uid, env, tools, callers — debug view
agent-list                            # status board: every agent + last task

# Run a one-shot filter — caller doesn't name a specific LLM CLI
echo "explain this stack trace" | subdo agent_alice agent-ask

# Compose three agents into a pipeline
cat /var/log/syslog \
  | subdo agent_alice agent-ask "extract anomalies" \
  | subdo agent_bob   agent-ask "summarize"          \
  | subdo agent_judge agent-ask "decide if this pages an SRE"

# Use an agent whose `agent-ask` is a Tier-3 backend (Claude Code, pi sessions, ...)
subdo agent_carla agent-ask "refactor src/ to extract the duplicated retry logic"

# Broadcast to every agent
agent-broadcast "what's the most likely cause of the 3am latency spike?"
```

---

## What's in this repo

```
subdo/
├── bin/                 # the shim family (17 binaries + 1 alias) — see docs/GUIDE.md § 2.5
│   ├── subdo            # sudo / su -            run a command as an agent w/ login env
│   ├── agnt             # git(1)-style dispatcher  `agnt foo` execs `agent-foo`
│   ├── agent-think      # cognition ABI primitive  the binary every backend implements
│   ├── agent-ask        # symlink → agent-think    reads as a verb-object ("subdo alice ask X")
│   ├── agent-chat       # talk(1)                  REPL with --session; sync exchange
│   │   # for async, just use plain mail(1)         echo msg | mail agent_alice
│   ├── agent-broadcast  # wall(1)                  fan a prompt out to many agents
│   ├── agent-list       # w(1)                     live status board (last run + plan)
│   ├── agent-finger     # finger(1)                who is this agent, what's its plan
│   ├── agent-id         # id(1)                    agent's view of itself (env, tools, callers)
│   ├── agent-log        # last(1)                  invocation history (needs audit log)
│   ├── agent-export     # dump(8)-shaped           capture agent identity to .tar.gz
│   ├── agent-import     # restore(8)-shaped        restore from snapshot, sha256-verified
│   ├── agent-service    # systemctl/launchctl      start/stop/status/logs for long-lived workers
│   ├── agent-card       # A2A v1.0 agent card      emit /.well-known/agent-card.json per agent
│   ├── agent-a2a-handler # A2A v1.0 inbound        per-connection JSON-RPC handler (socket-activated, no daemon)
│   ├── agent-doctor     # health check             OK/WARN/FAIL per agent w/ actionable `fix:` hints
│   ├── subdo-pause      # sudoers kill switch      temporarily revoke an agent's sudoers grant
│   └── subdo-resume     # sudoers kill switch      lift the pause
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
├── flake.nix, nix/      # NixOS module (programs.subdo), package and VM test
├── test/
│   ├── test_subdo.sh    # tests for subdo
│   ├── test_run.sh      # subdo with real users and sudo; throwaway container only
│   ├── test_helpers.sh  # install/uninstall/new-agent/check smoke tests
│   ├── test_pause.sh    # subdo-pause/resume in a user namespace (Linux)
│   ├── test_root.sh     # what an agent can make the root tools do; throwaway container only
│   ├── test_macos_bootstrap.sh  # the macOS bootstrap for real; throwaway Mac only (CI)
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
Smoke tests in `test/test_subdo.sh` and `test/test_helpers.sh`; 124
cross-cutting checks in `scripts/check.sh`. Examples assume `pu.sh`
(install: `curl -sL pu.dev/pu.sh -o /usr/local/bin/pu.sh && chmod +x …`)
and, where flagged, `pi`. Adapt to whichever versions you have installed
before relying on the patterns in production.

## Uninstall

```bash
sudo ./uninstall.sh           # remove /usr/local/bin/subdo*
sudo ./uninstall.sh --purge   # also LIST (not delete) state dirs
```
