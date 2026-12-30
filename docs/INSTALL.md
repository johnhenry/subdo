# Installing subdo

This is the long-form install. The README's quick-tour assumes everything
on this page; come here when something doesn't work or you want to know
exactly what's happening.

> **TL;DR:** `sudo ./install.sh` copies 17 binaries (+1 alias) to `/usr/local/bin/` and
> verifies they all respond to `--help`. That's it. The rest of this doc is
> about prerequisites, API keys, sudoers, agent users, and platform notes.

## Table of contents

- [Platform support](#platform-support)
- [Prerequisites](#prerequisites)
- [Try without installing anything](#try-without-installing-anything)
- [Step-by-step install](#step-by-step-install)
  - [Linux](#linux)
  - [NixOS](#nixos)
  - [macOS](#macos)
- [Where do API keys go?](#where-do-api-keys-go)
- [Uninstall](#uninstall)
- [Verifying the install worked](#verifying-the-install-worked)

---

## Platform support

| Component | Linux | macOS | Notes |
|---|:---:|:---:|---|
| `subdo` (run-as-agent)        | ✅ | ✅ | Backends: `sudo -iu` (default), `su -` (when root). |
| `agent-finger`/`-w`/`-id`/`-last`/`-write`/`-wall` | ✅ | ✅ | Read-only or pure dispatch over real Unix users. |
| `scripts/new-agent.sh`        | ✅ | ❌ | Linux bootstrap: `useradd` + sudoers + verify. The script detects macOS and points at the macOS bootstrap. |
| `programs.subdo` NixOS module | ✅ | ❌ | NixOS only: agents declared in the system configuration. See [NixOS](#nixos). |
| `scripts/new-agent-macos.sh`  | ❌ | ✅ | macOS bootstrap: `dscl` + sudoers + verify. Same shape as Linux. |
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

The two paths share `install.sh` (it copies the same 17 binaries +1 alias
either way), but they diverge sharply on agent creation: Linux uses real
Unix users + sudoers; macOS uses a directory-based sandbox with no
privileged steps. Pick the section for your OS.

### Linux

Real Unix users, sudoers-gated, kernel-enforced isolation between agents.
This is the production path.

```bash
# 1. Get the source
git clone https://github.com/johnhenry/subdo.git && cd subdo

# 2. Install the binaries (system-wide; copies 17 binaries (+1 alias) into /usr/local/bin)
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

### NixOS

`useradd` and `/etc/sudoers.d` do not fit NixOS, so agents are declared in
the system configuration instead. The repository is a flake with a module:

```nix
{
  inputs.subdo.url = "github:johnhenry/subdo";

  outputs = { nixpkgs, subdo, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        subdo.nixosModules.default
        {
          programs.subdo = {
            enable = true;
            agents = {
              agent_alice.operator = "deploy";
              agent_bob = { operator = "deploy"; backend = "ollama"; };
            };
          };
        }
      ];
    };
  };
}
```

Each agent takes the options of `scripts/new-agent.sh`: `operator`, `backend`,
`model`, `template` and `shell`. `operator` has no default; `null` writes no
sudo rule. The module creates what the script creates: the user with a group of
its own (`subdo-<agent>`) and a home with mode 700, the `agents` group,
`/var/lib/agents/shared`, the files of the template, and one sudo rule per agent,
`<operator> ALL=(<agent>) NOPASSWD: ALL`.

Names. An operator can do everything as the agent, so the agent has to be a new
account, and the module refuses anything else:

- A name whose user is declared anywhere else in the configuration, by you or by
  NixOS (`root`, `nobody`, `sshd`, ...). This also means that you cannot add to
  the agent's account through `users.users.<agent>`.
- An agent that `users.groups.<group>.members` puts in a group other than
  `agents`.
- A name that a service with `DynamicUser` would use.
- A name that already exists on the machine without being an agent: made with
  `useradd`, known through LDAP, or declared until now. The configuration builds,
  but switching to it stops before anything is changed. `NIXOS_NO_CHECK=1` skips
  this check. If you remove that user to reuse the name, remove its home and
  other files too: NixOS gives the name its old uid again.
- An operator that is not declared in `users.users`, or that is itself an agent.
- A name longer than 25 characters.

You get a warning if `security.sudo.extraRules` or `nix.settings.trusted-users`
names the agent. Rules in `security.sudo.extraConfig` are not looked at.

The name of an existing group (`wheel`, `docker`) is fine. The agent's own group
is `subdo-wheel`, so it gets nothing from rules or files for `wheel`.

What is different from the script:

- **The agent's group is `subdo-<agent>`**, not `<agent>`, for the reason above.
- **The login shell is bash, not `nologin`.** `sudo -i`, which subdo uses, runs
  the command through the login shell, and `nologin` refuses it. The account
  has no password, and sshd is told to refuse agents (`DenyUsers`).
- **The declared settings win.** At boot, and when the configuration changes,
  a service that runs as the agent copies template files that are missing and
  sets `AGENT_BACKEND`, `AGENT_MODEL`, `AGENT_NAME`, `AGENT_PROVIDER` and
  `AGENT_SHARED_DIR` in `~/.profile`. Everything else in the home is left
  alone. A change made with `agent-set` to one of these lasts until then.
- **`subdo-pause` does not work**, since there is no `/etc/sudoers.d` file to
  rename; it says so and stops. To pause an agent, set `operator = null` and
  rebuild. `agent-new` does not work either, and `agent-doctor` and `agent-id`
  do not see the sudo rules.
- **Removing an agent** from the configuration removes the user and its sudo
  rule. Its home directory stays, and so do its running processes, including
  its user session (`systemd --user`) if it has one. After the switch the name
  is gone, so stop them by uid, which the home still shows:

  ```bash
  uid=$(stat -c %u /home/agent_alice)
  sudo loginctl terminate-user "$uid"   # an error here means: no session
  sudo pkill -KILL -u "$uid"
  ```

API keys go in the agent's home, as below, never in the configuration: that
ends up in the Nix store, which every user can read. The backends' own commands
(`pu.sh`, `ollama`, ...) are not installed by the module.

`nix flake check` builds the package and runs the tests in `nix/`: which
configurations are refused (`test-eval.nix`), and two virtual machines that check
the users, the exact sudo rules and who can reach whom (`test.nix`), and agents
with names that already mean something (`test-names.nix`).

### macOS

Same security model as Linux — real Unix users via `dscl`, sudoers
drop-ins under `/etc/sudoers.d/`, `subdo` defaults to `sudo -iu`. Only
the bootstrap differs: `dscl` instead of `useradd`.

```bash
# 1. Get the source + prereqs
git clone https://github.com/johnhenry/subdo.git && cd subdo
brew install bash jq socat                # bash 4+, jq for setup-pi-ollama, socat for tests

# 2. Install the binaries (system-wide; copies 17 binaries (+1 alias) into /usr/local/bin)
sudo ./install.sh

# 3. Confirm
subdo --version && subdo --help
bash scripts/check.sh                     # → ✓ all checks passed

# 4. Install pu.sh (separate project — the LLM CLI subdo dispatches to)
sudo curl -sL https://pu.dev/pu.sh -o /usr/local/bin/pu.sh && sudo chmod +x /usr/local/bin/pu.sh

# 5. (Optional) wire pi → local ollama
brew install --cask ollama && ollama serve &
ollama pull qwen3:0.6b                    # ~520 MB; smallest sane choice
scripts/setup-pi-ollama.sh                # registers ollama as a pi provider

# 6. Create your first agent — real macOS user (UID 700-999, IsHidden=1,
#    locked password), sudoers drop-in granting you NOPASSWD subdo into it
sudo scripts/new-agent-macos.sh agent_alice --backend ollama --model qwen3:0.6b

# 7. Set the API key (only if backend=pu.sh; ollama needs none)
sudo -u agent_alice tee /Users/agent_alice/.pu.env <<'EOF'
OPENAI_API_KEY=sk-your-key-here
EOF
sudo chmod 600 /Users/agent_alice/.pu.env

# 8. First call — subdo defaults to sudo -iu, same as Linux
subdo agent_alice agent-ask "say hi in five words"
```

<!-- The `local` backend / SUBDO_AGENT_DIR eval flow was retired. Agents are
     real Unix users on both platforms; use the bootstrap scripts above. -->


**What each macOS-specific script does:**

- `scripts/new-agent-macos.sh` — counterpart to the Linux `new-agent.sh`.
  Creates a real macOS user via `dscl`, mode-750 home under `/Users/<name>/`,
  picks a `~/bin/agent-think` dispatcher per `--backend`, and writes
  `/etc/sudoers.d/<name>`. Idempotent.
- `scripts/setup-pi-ollama.sh` — discovers your installed ollama models
  via `ollama list` and writes an `ollama` provider entry into pi's
  `~/.pi/agent/models.json`. Cross-platform (Linux + macOS).

**Linux-only features and macOS substitutes:**

| Linux feature | macOS substitute |
|---|---|
| `scripts/new-agent.sh` (useradd) | `scripts/new-agent-macos.sh` (dscl) |
| `examples/15_systemd_unit.service` | launchd plist (not shipped) |
| `examples/04_watcher_inotify.sh` | auto-detects `fswatch` (`brew install fswatch`) |
| `examples/16_mail_inbox.sh` | needs `formail` (`brew install mblaze`) |

If anything in either path fails, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

---

## ollama Cloud (no code change required)

ollama 0.9+ can route specific tags to ollama's hosted infrastructure
instead of running locally. Useful when you want frontier models without
the hardware. The `bin/agent-ask` dispatcher doesn't need to know — it's
still `ollama run <model>` either way; the `:cloud` tag does the routing.

```bash
# 1. One-time auth (opens browser, links your ollama account)
ollama signin

# 2. Use a -cloud tag like any other model
ollama run gpt-oss:20b-cloud "say hi" --hidethinking

# 3. Wire an agent to it (idempotent re-bootstrap, only patches .profile)
sudo bash scripts/new-agent-macos.sh agent_bob \
  --backend ollama --model gpt-oss:20b-cloud --template agents/bob
```

Available cloud tags as of writing:

| Tag | Effective params | Best for |
|---|---|---|
| `gpt-oss:20b-cloud` | 20B | fast triage, cheap synthesis |
| `gpt-oss:120b-cloud` | 120B | strong synthesis |
| `gemma4:31b-cloud` | 31B | balanced, Google |
| `deepseek-v3.1:671b-cloud` | 671B | reasoning-heavy |
| `kimi-k2:1t-cloud` | 1T | top tier |

Mixing local and cloud across agents in one pipeline works — see
[GUIDE.md § Composition](GUIDE.md#asymmetric-pipelines-cheap-upstream-smart-downstream)
for the asymmetric pattern (local 2.3B for triage → cloud 20B for synthesis
got the same final-answer quality as cloud-on-both-ends in our tests).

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

# Run the test suite — no root required (--dry-run paths only)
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
the install copied. State (`/home/agent_*`, `/etc/sudoers.d/agent_*`,
`/var/log/agents/`) stays put, even with `--purge` — the script lists what
to remove and lets you decide.

To remove every agent user (destructive — read first):

```bash
for u in $(getent passwd | awk -F: '$1 ~ /^agent_/ {print $1}'); do
    sudo userdel -r "$u"
    sudo rm -f "/etc/sudoers.d/$u" "/etc/sudoers.d/agent-${u#agent_}" "/etc/sudoers.d/zz-subdo-paused-$u"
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
# Expect: ✓ all checks passed (122 total)

# Level 3 — end-to-end (needs API key + an installed agent)
sudo scripts/new-agent.sh agent_test
sudo -u agent_test sh -c 'echo OPENAI_API_KEY=sk-xxx > ~/.pu.env && chmod 600 ~/.pu.env'
subdo agent_test pu.sh "say hello in five words"
# Expect: pu.sh's response on stdout
sudo userdel -r agent_test
sudo rm -f /etc/sudoers.d/agent_test
```

If level 1 fails, the install didn't run. If level 2 fails, something is
wrong with this machine's environment — check
[TROUBLESHOOTING.md](TROUBLESHOOTING.md). If level 3 fails, the issue is
either sudoers or your API key — see *Where do API keys go?* above.
