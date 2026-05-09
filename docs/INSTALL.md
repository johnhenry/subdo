# Installing subdo

This is the long-form install. The README's quick-tour assumes everything
on this page; come here when something doesn't work or you want to know
exactly what's happening.

> **TL;DR:** `sudo ./install.sh` copies 7 scripts to `/usr/local/bin/` and
> verifies they all respond to `--help`. That's it. The rest of this doc is
> about prerequisites, API keys, sudoers, agent users, and platform notes.

## Table of contents

- [Platform support](#platform-support)
- [Prerequisites](#prerequisites)
- [Try without installing anything](#try-without-installing-anything)
- [Step-by-step install](#step-by-step-install)
  - [Linux](#linux)
  - [macOS](#macos)
- [Where do API keys go?](#where-do-api-keys-go)
- [Uninstall](#uninstall)
- [Verifying the install worked](#verifying-the-install-worked)

---

## Platform support

| Component | Linux | macOS | Notes |
|---|:---:|:---:|---|
| `subdo` (run-as-agent)        | ✅ | ✅ | Backends: `sudo -iu` (Linux default), `su -` (Linux as root), `local` (auto-selected on macOS when `SUBDO_AGENT_DIR` is set). |
| `subdo-finger`/`-w`/`-id`/`-last`/`-write`/`-wall` | ✅ | ✅ | Read-only or pure dispatch; honor `SUBDO_AGENT_DIR` for portable evaluation. |
| `scripts/new-agent.sh`        | ✅ | ❌ | Linux bootstrap: `useradd` + sudoers + verify. The script detects macOS and points at the macOS bootstrap. |
| `scripts/new-agent-macos.sh`  | ❌ | ✅ | macOS bootstrap: agent dir under `$SUBDO_AGENT_DIR`, no real user, no sudoers. |
| `scripts/setup-pi-ollama.sh`  | ✅ | ✅ | Registers an `ollama` provider in pi's `models.json`; pure jq + `ollama list`. |
| `examples/15_systemd_unit.service`     | ✅ | ❌ | systemd is Linux-only; macOS uses launchd. |
| `examples/04_watcher_inotify.sh`       | ✅ | ⚠️  | `inotifywait` is Linux; the script auto-detects `fswatch` on macOS. |
| `examples/16_mail_inbox.sh`            | ✅ | ⚠️  | Needs `formail` (procmail/mblaze); install via Homebrew. |
| `examples/22_audit_wrap.sh`            | ✅ | ✅ | Pure bash + `logger`; works on both. |
| `examples/23_container_isolation.sh`   | ✅ | ⚠️  | `systemd-run` and `nspawn` are Linux-only; the `docker`/`podman` modes work on macOS. |
| Production / multi-user                | ✅ | ❌ | macOS user management is built around interactive accounts. |

**Bottom line:** evaluate on either platform, deploy on Linux.

---

## Prerequisites

### Always required

- **bash 4 or newer.** macOS ships bash 3.2; install a newer one with
  `brew install bash` (the scripts then work, even though `/bin/bash` is
  still 3.2 — the `#!/usr/bin/env bash` shebang will pick up the newer one
  if it's earlier on `$PATH`).
- **`sudo`.** Used by `subdo` for non-root callers. (If you use `doas`,
  `subdo` will need a small patch — see [DECISIONS.md § D3](DECISIONS.md).)
- **An LLM CLI.** At minimum `pu.sh`; optionally `pi`. Both are *separate*
  from this repo and not installed by `install.sh` — see next section.
- **An LLM API key.** `OPENAI_API_KEY` or `ANTHROPIC_API_KEY`, depending
  on which provider you're using.

### Linux production install also needs

- **`useradd`, `getent`, `chown`, `visudo`** — present on every mainstream
  Linux distro.
- **A directory under `/etc/sudoers.d/`.** Some hardened distros disable
  the `#includedir /etc/sudoers.d` line in `/etc/sudoers`; check with
  `sudo grep -n includedir /etc/sudoers`.

### Optional

- **`pi`** (`@mariozechner/pi-coding-agent`) — for tasks that need a real
  agent loop (multi-step file edits, AGENTS.md-aware sessions). Install
  with `curl -fsSL https://pi.dev/install.sh | sh` or `npm i -g`.
- **`jq`, `redis`, `formail`, `inotifywait`/`fswatch`, GNU `parallel`,
  `rlwrap`, `tmux`** — only needed by specific examples. The scripts that
  use them check at runtime and tell you what's missing.

### Installing `pu.sh`

```bash
sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh
sudo chmod +x /usr/local/bin/pu.sh

# verify
pu.sh --version
```

For per-agent installs (so each agent's `~/bin/pu.sh` shadows the system
one), see [docs/GUIDE.md § Appendix A](GUIDE.md#appendix-a--push-reference-card).

---

## Step-by-step install

The two paths share `install.sh` (it copies the same 14 shims either way),
but they diverge sharply on agent creation: Linux uses real Unix users +
sudoers; macOS uses a directory-based sandbox with no privileged steps.
Pick the section for your OS.

### Linux

Real Unix users, sudoers-gated, kernel-enforced isolation between agents.
This is the production path.

```bash
# 1. Get the source
git clone https://github.com/johnhenry/subdo.git && cd subdo

# 2. Install the binaries (system-wide; copies 14 shims into /usr/local/bin)
sudo ./install.sh

# 3. Confirm
subdo --version && subdo --help
bash scripts/check.sh                     # → ✓ all checks passed

# 4. Install the sudoers drop-in (lets non-root operators subdo into agents)
sudo install -m 0440 -o root -g root \
  examples/sudoers.d-agents /etc/sudoers.d/agents
sudo visudo -c
# Edit /etc/sudoers.d/agents to set User_Alias AGENT_OPERATORS = your_username

# 5. Install pu.sh (separate project — the LLM CLI subdo dispatches to)
sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh
sudo chmod +x /usr/local/bin/pu.sh

# 6. Create your first agent (real Unix user via useradd, plus sudoers)
sudo scripts/new-agent.sh agent_alice     # → ✓ agent ready: agent_alice

# 7. Set the API key — see "Where do API keys go?" below
sudo -u agent_alice tee /home/agent_alice/.pu.env <<'EOF'
OPENAI_API_KEY=sk-your-key-here
EOF
sudo chmod 600 /home/agent_alice/.pu.env

# 8. First call (subdo defaults to backend=sudo → sudo -iu agent_alice)
subdo agent_alice pu.sh "hello"
```

**No-root variant.** If you can't `sudo` (corporate laptop, shared host):
`PREFIX=$HOME/.local ./install.sh` puts the shims in `~/.local/bin`. You
won't be able to run `scripts/new-agent.sh` (needs root) or use the `sudo`
backend (needs sudoers). For development, follow the macOS recipe below —
it works identically on Linux when there's no real `agent_*` user to
target.

### macOS

No `useradd`, no sudoers, no root. `subdo` auto-selects the `local`
backend, which runs the agent as you with its `.profile` sourced and
`HOME` pointed at the agent dir. Single-operator only — there's no
kernel-level boundary between agents on macOS.

```bash
# 1. Get the source + prereqs
git clone https://github.com/johnhenry/subdo.git && cd subdo
brew install bash jq socat                # bash 4+, jq for setup-pi-ollama, socat for tests

# 2. Install (no sudo, drops 14 shims into ~/.local/bin)
PREFIX=$HOME/.local ./install.sh

# 3. Confirm
subdo --version && subdo --help
bash scripts/check.sh                     # → ✓ all checks passed

# 4. Persistent shell setup — point the shims at a sandbox dir
echo 'export SUBDO_AGENT_DIR="$HOME/agents-eval"' >> ~/.zshrc
exec zsh                                  # reload, or open a new terminal

# 5. Pick ONE backend:

#    A) Ollama — local, free, offline, no API key.
brew install --cask ollama && ollama serve &
ollama pull qwen3:0.6b                    # ~520 MB; smallest sane choice
scripts/setup-pi-ollama.sh                # also exposes installed models to pi
scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b

#    B) pu.sh — any cloud LLM, requires API key.
curl -sL https://pu.dev/pu.sh -o ~/.local/bin/pu.sh && chmod +x ~/.local/bin/pu.sh
scripts/new-agent-macos.sh agent_alice --backend pu.sh
echo 'OPENAI_API_KEY=sk-…' > ~/agents-eval/agent_alice/.pu.env
chmod 600 ~/agents-eval/agent_alice/.pu.env

#    C) pi — heavier agent loop with sessions / AGENTS.md awareness.
npm i -g @mariozechner/pi-coding-agent
scripts/setup-pi-ollama.sh                # to use local models via pi
scripts/new-agent-macos.sh agent_alice --backend pi --model ollama/qwen3:0.6b

# 6. First call (subdo auto-selects backend=local — no sudo)
subdo agent_alice think "say hi in five words"
```

**What each new script does:**

- `scripts/new-agent-macos.sh` — counterpart to the Linux `new-agent.sh`,
  but creates an agent under `$SUBDO_AGENT_DIR` (default `~/agents-eval/`)
  instead of via `useradd`. Picks a `~/bin/think` dispatcher per
  `--backend` and patches `AGENT_MODEL` / `BACKEND` / `LOCAL_MODEL` into
  the agent's `.profile`. Idempotent; `--force` to overwrite.
- `scripts/setup-pi-ollama.sh` — discovers your installed ollama models
  via `ollama list` and writes an `ollama` provider entry into pi's
  `~/.pi/agent/models.json`. Idempotent; backs up before writing;
  supports `--print` and `--dry-run`.

**What doesn't work on macOS** (and what to use instead):

| Linux feature | macOS substitute |
|---|---|
| `scripts/new-agent.sh` (useradd + sudoers) | `scripts/new-agent-macos.sh` |
| `subdo` `sudo`/`su` backends | `subdo` `local` backend (auto-selected) |
| `examples/15_systemd_unit.service` | launchd plist (not shipped) |
| `examples/04_watcher_inotify.sh` | auto-detects `fswatch` (`brew install fswatch`) |
| `examples/16_mail_inbox.sh` | needs `formail` (`brew install mblaze`) |
| Per-agent uid sandboxing | None — single operator, no boundary between agents |

For OS-enforced isolation between agents, deploy on Linux. A $5/month VPS
is enough — the whole stack runs in 32 MB of RAM.

If anything in either path fails, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

---

## Where do API keys go?

This is the single biggest gotcha for first-time users. **Do not put your
API key in the operator's environment** — the sudoers template enables
`env_reset`, which strips it before the agent's shell starts.

The right place depends on your security model:

### Option A — `~agent_*/.pu.env` (recommended)

`pu.sh` reads `~/.pu.env` automatically. Create it owned and readable
*only* by the agent:

```bash
sudo -u agent_alice tee /home/agent_alice/.pu.env <<'EOF'
OPENAI_API_KEY=sk-xxxxxxxxxxxx
EOF
sudo chmod 600 /home/agent_alice/.pu.env
sudo chown agent_alice:agent_alice /home/agent_alice/.pu.env
```

**Pros:** narrowly scoped — only the agent (and root) can read it. Survives
across invocations. Per-agent, so different agents can hold different keys.
**Cons:** key is on disk. (It is anyway — every API key ends up on disk
somewhere.)

### Option B — `~agent_*/.profile` exports

Add to `~agent_alice/.profile`:

```bash
export OPENAI_API_KEY="sk-xxxxxxxxxxxx"
```

**Pros:** loaded by every `subdo` invocation (including with `pi`, not just
`pu.sh`). One source of truth.
**Cons:** appears in `subdo agent_alice env`, which is convenient when
debugging but means anyone who can `subdo` into the agent can extract the
key. (They could anyway, by running the agent — but env makes it trivial.)

### Option C — per-invocation `--env`

For one-off invocations or testing without persisting the key:

```bash
subdo agent_alice --env OPENAI_API_KEY="sk-xxx" pu.sh "hello"
```

**Pros:** key never lives on the agent's disk.
**Cons:** appears in `/proc/<pid>/environ` (readable by root and the
operator). Not for long-lived agents.

### Option D — secret manager

For production, fetch the key from your secret manager in `~agent_alice/.profile`:

```bash
export OPENAI_API_KEY="$(vault kv get -field=key secret/openai)"
```

The agent's `~/bin` can include a `vault` wrapper that's allowlisted to
just the keys it needs (see [examples/21_allowlist_wrapper.sh](../examples/21_allowlist_wrapper.sh)).

**Recommendation:** start with Option A. Move to Option D when you have
more than a handful of agents or any production traffic.

---

## Try without installing anything

You don't need to install anything to evaluate the shims. From the cloned
repo:

```bash
# What does subdo --dry-run do? (no agent needed, no sudo needed)
bash bin/subdo --dry-run $USER -- env

# Read the help for every shim:
for s in bin/subdo*; do echo "=== $s ==="; bash "$s" --help; echo; done

# Inspect the included sample agents (treats agents/ as if it were /home):
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo --list
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo-finger alice
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo-w
SUBDO_AGENT_DIR="$PWD/agents" bash bin/subdo-id alice

# Run the test suite — 32 tests, no root, no LLM API keys
bash scripts/check.sh
```

This is the fastest way to convince yourself the tool is real before
committing to a full install.

---

## Uninstall

```bash
sudo ./uninstall.sh           # remove /usr/local/bin/subdo*
sudo ./uninstall.sh --purge   # also LISTS (does not delete) state dirs
```

The uninstall is deliberately conservative: it removes only the binaries
the install copied. State (`/home/agent_*`, `/etc/sudoers.d/agent-*`,
`/var/log/agents/`) stays put, even with `--purge` — the script lists what
to remove and lets you decide.

To remove every agent user (destructive — read first):

```bash
for u in $(getent passwd | awk -F: '$1 ~ /^agent_/ {print $1}'); do
    sudo userdel -r "$u"
    sudo rm -f "/etc/sudoers.d/agent-${u#agent_}"
done
```

---

## Verifying the install worked

Three escalating levels of confidence:

```bash
# Level 1 — binaries are there and respond
subdo --version
subdo --help

# Level 2 — full smoke test (no LLM calls)
bash scripts/check.sh
# Expect: ✓ all checks passed (82 total)

# Level 3 — end-to-end (needs API key + an installed agent)
sudo scripts/new-agent.sh agent_test
sudo -u agent_test sh -c 'echo OPENAI_API_KEY=sk-xxx > ~/.pu.env && chmod 600 ~/.pu.env'
subdo agent_test pu.sh "say hello in five words"
# Expect: pu.sh's response on stdout
sudo userdel -r agent_test
sudo rm -f /etc/sudoers.d/agent-test
```

If level 1 fails, the install didn't run. If level 2 fails, something is
wrong with this machine's environment — check
[TROUBLESHOOTING.md](TROUBLESHOOTING.md). If level 3 fails, the issue is
either sudoers or your API key — see *Where do API keys go?* above.
