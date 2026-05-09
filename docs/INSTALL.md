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
- [Step-by-step install](#step-by-step-install)
- [Where do API keys go?](#where-do-api-keys-go)
- [Try without installing anything](#try-without-installing-anything)
- [Per-user (no-root) install](#per-user-no-root-install)
- [macOS — evaluation only](#macos--evaluation-only)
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

```bash
# 1. Get the source
git clone https://github.com/johnhenry/subdo.git
cd subdo

# 2. Install the binaries (system-wide)
sudo ./install.sh
# install.sh copies 7 scripts to /usr/local/bin and verifies each one
# responds to --help. It does nothing else — no daemons, no config writes,
# no network. Override the location with PREFIX=$HOME/.local ./install.sh
# for a per-user install (no sudo needed; remember to add ~/.local/bin to PATH).

# 3. Confirm the install
subdo --version
subdo --help

# 4. Run the smoke tests (recommended)
bash scripts/check.sh
# Should end with: ✓ all checks passed (82 total)

# 5. Install the sudoers drop-in
sudo install -m 0440 -o root -g root \
  examples/sudoers.d-agents /etc/sudoers.d/agents
sudo visudo -c
# (edit /etc/sudoers.d/agents to set the operator users for your host)

# 6. Install pu.sh (the LLM CLI subdo dispatches to)
sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh
sudo chmod +x /usr/local/bin/pu.sh

# 7. Set up your API key — see "Where do API keys go?" below

# 8. Create your first agent
sudo scripts/new-agent.sh agent_alice
# Should end with: ✓ agent ready: agent_alice

# 9. First call
subdo agent_alice pu.sh "hello"
```

If any step fails, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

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

## Per-user (no-root) install

If you can't `sudo` (corporate laptop, shared host) but `~/.local/bin` is
on your `$PATH`:

```bash
PREFIX=$HOME/.local ./install.sh
```

The shims will work, but two things won't:

1. **`subdo agent_alice <cmd>`** — needs sudoers permission to switch UIDs.
   Without sudoers, you can only `subdo` into yourself: `subdo $USER env`.
2. **`scripts/new-agent.sh`** — needs root to `useradd` and write
   `/etc/sudoers.d/`.

For a no-root *development* loop, use `SUBDO_AGENT_DIR` to point at agents
under your home directory:

```bash
mkdir -p ~/dev-agents/alice
cp -r agents/alice/. ~/dev-agents/alice/
export SUBDO_AGENT_DIR=~/dev-agents
subdo --list
subdo-finger alice
```

This is enough to iterate on `.profile` and `.pu_prompt` content. Promote
to a real `useradd`-based agent on a Linux host when you're ready.

---

## macOS — evaluation & single-operator hosts

macOS support is first-class for everything except multi-user isolation.

**What works on macOS:**

- Every shim (`subdo`, `subdo-finger`, `subdo-w`, etc.) — pure shell.
- `subdo agent_alice ...` itself, via the auto-selected `local` backend
  (no sudo, no sudoers, no real Unix user — runs as you with the agent's
  `.profile` sourced and `HOME` pointed at the agent dir).
- `scripts/new-agent-macos.sh` — creates an agent under `$SUBDO_AGENT_DIR`.
- `scripts/setup-pi-ollama.sh` — wires pi up to a local ollama daemon.
- `pu.sh`, `pi`, ollama all run on macOS.
- Most examples (those that don't need Linux-only tools).

**What doesn't:**

- `scripts/new-agent.sh` (the Linux bootstrap) — needs `useradd`,
  `/etc/sudoers.d/`, `chown root:root`. Use `new-agent-macos.sh` instead.
- `examples/15_systemd_unit.service` — systemd is Linux-only.
- `examples/04_watcher_inotify.sh` — auto-detects `fswatch` on macOS.
- `examples/16_mail_inbox.sh` — needs `formail` (`brew install mblaze`).
- **Kernel-level isolation between agents.** macOS runs everything as you;
  there's no per-agent `uid` boundary. For OS-enforced sandboxing per
  agent, deploy on Linux.

**Recommended macOS workflow:**

```bash
# 1. Prereqs (bash 4+, jq for setup-pi-ollama, socat for tests)
brew install bash jq socat

# 2. Per-user install — drops 14 shims into ~/.local/bin
PREFIX=$HOME/.local ./install.sh

# 3. Persistent shell setup (one line)
echo 'export SUBDO_AGENT_DIR="$HOME/agents-eval"' >> ~/.zshrc
exec zsh                # reload, or open a new terminal

# 4. Pick ONE backend.

#    A) Ollama — local, free, no API key, offline.
brew install --cask ollama && ollama serve &
ollama pull qwen3:0.6b                  # ~520 MB; smallest sane choice
scripts/setup-pi-ollama.sh              # exposes installed models to pi too
scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b

#    B) pu.sh — any cloud LLM, requires API key.
curl -sL https://pu.dev/pu.sh -o ~/.local/bin/pu.sh && chmod +x ~/.local/bin/pu.sh
scripts/new-agent-macos.sh agent_alice --backend pu.sh
echo 'OPENAI_API_KEY=sk-…' > ~/agents-eval/agent_alice/.pu.env
chmod 600 ~/agents-eval/agent_alice/.pu.env

#    C) pi — heavier agent loop with sessions / AGENTS.md awareness.
npm i -g @mariozechner/pi-coding-agent
scripts/setup-pi-ollama.sh              # if you want to use local models via pi
scripts/new-agent-macos.sh agent_alice --backend pi --model ollama/qwen3:0.6b

# 5. Verify
subdo --list                            # → agent_alice ...
subdo-finger agent_alice                # full identity card
bash scripts/check.sh                   # 95+ smoke tests

# 6. Run it. subdo auto-selects backend=local when SUBDO_AGENT_DIR is set
#    and the target isn't a real Unix user. The agent's .profile is sourced,
#    $HOME points at the agent dir, and the command runs as you — no sudo,
#    no sudoers.
subdo agent_alice think "say hi in five words"

# 7. For real OS-level multi-user isolation, deploy on Linux (sudoers,
#    real accounts, sudo -iu for kernel-enforced separation).
```

**What each new script does:**

- `scripts/new-agent-macos.sh` — counterpart to `scripts/new-agent.sh`,
  but creates an agent under `$SUBDO_AGENT_DIR` (default `~/agents-eval/`)
  instead of `useradd`. Picks a `~/bin/think` dispatcher per `--backend`
  and patches the agent's `.profile` so `AGENT_MODEL` / `BACKEND` /
  `LOCAL_MODEL` match. Idempotent; `--force` to overwrite.
- `scripts/setup-pi-ollama.sh` — discovers your installed ollama models
  via `ollama list` and writes an `ollama` provider entry into pi's
  `~/.pi/agent/models.json`. After running, `pi --provider ollama --model
  <name>` routes to the local daemon. Idempotent; backs up `models.json`
  before writing; supports `--print` and `--dry-run`.

If you need a Linux box for serious testing, a $5/month VPS is fine — the
whole stack runs in 32 MB of RAM.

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
