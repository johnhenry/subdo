# Troubleshooting

Common failures and what to do about them. Organised by the error message
or symptom you actually see — Ctrl-F for the string in your terminal.

If you don't see your problem here:

1. Run `bash scripts/check.sh` and look for the first FAIL.
2. Run `bash bin/agent-id <agent>` to see what that agent's environment
   actually contains.
3. Read [docs/INSTALL.md](INSTALL.md) and [docs/GUIDE.md](GUIDE.md) — they
   may answer it.

---

## Install-time

### `cannot create /usr/local/bin`

You ran `./install.sh` without `sudo` (or `sudo` denied).

```bash
sudo ./install.sh
# or, no-root install:
PREFIX=$HOME/.local ./install.sh
```

### `installed: ...` but `subdo: command not found`

`/usr/local/bin` (or your `$PREFIX/bin`) isn't on your `$PATH`. Check:

```bash
echo "$PATH" | tr : '\n' | grep -E 'usr/local/bin|\.local/bin'
```

Add the missing dir to `~/.bashrc` or `~/.zshrc`:

```bash
export PATH="/usr/local/bin:$PATH"        # system install
export PATH="$HOME/.local/bin:$PATH"      # per-user install
```

### `install incomplete — <shim> did not respond to --help`

The shim copy itself is broken (corrupted, or your `bin/` was modified).
Re-clone the repo and re-run install.sh. If it persists, file an issue with
`bash -x bin/<shim> --help 2>&1 | head -30`.

### `macOS detected — bootstrap is Linux-only`

Expected on macOS. Use `scripts/new-agent-macos.sh` (or `agnt new`) — it
provisions a real macOS user via `dscl` + writes the same sudoers drop-in
as the Linux flow.

---

## Sudoers

### `sudo: a password is required` when calling `subdo agent_alice ...`

Your sudoers drop-in isn't installed or doesn't grant your operator user
NOPASSWD access to the agent. Check:

```bash
sudo -ln | grep -E 'NOPASSWD.*agent_'
```

If no output, install the sudoers template:

```bash
sudo install -m 0440 -o root -g root \
  examples/sudoers.d-agents /etc/sudoers.d/agents
sudo visudo -c
```

…and edit it to set `User_Alias AGENT_OPERATORS = your_username, ...` and
`Runas_Alias AGENTS = agent_alice, agent_bob, ...`.

Per-agent drop-ins (one file per agent, more granular) are written
automatically by `scripts/new-agent.sh`.

### `>>> /etc/sudoers.d/agents: syntax error`

`visudo -c` rejected the file. Edit it again, save, and re-validate:

```bash
sudo visudo -f /etc/sudoers.d/agents
sudo visudo -c
```

Common causes: typo in `User_Alias` / `Runas_Alias` (must be ALL CAPS),
trailing whitespace on the policy line, missing `:` after `NOPASSWD`.

### `subdo: refusing to run as nobody`

The agent user exists but has UID 65534 (`nobody`). Something went wrong
with `useradd`. Recreate:

```bash
sudo userdel agent_alice
sudo scripts/new-agent.sh agent_alice
```

---

## Agent setup

### `agent_alice: user not found`

You haven't run `new-agent.sh` for this agent yet, or it failed silently.
Check:

```bash
id agent_alice                           # should print uid/gid info
ls -ld /home/agent_alice                 # should exist, mode 700
bash bin/subdo --list                    # should list it
```

If any of those fail, run `sudo scripts/new-agent.sh agent_alice` and
read the verification block at the end.

### `✗ agent NOT ready: agent_alice` from `new-agent.sh`

The script ran but verification failed. Read the messages above the `✗`
line — they'll say which of these is wrong:

- `subdo --list does NOT see agent_alice` → the user exists but is not in
  the group `agents`, or is in an administrator group (`sudo`, `wheel`,
  `admin`), or the home dir is outside `/home` and `/Users`. A name that
  starts with `agent_` is always listed. Files such as `AGENTS.md` do not
  count: people have them too.
- `subdo --dry-run failed` → the operator user can't `sudo -u agent_alice`.
  Sudoers is wrong. Run `sudo -ln` to confirm.
- `login env did NOT set AGENT_NAME` → the template didn't get copied or
  `.profile` is broken. Check `cat /home/agent_alice/.profile`.

### `subdo agent_alice env` shows none of `AGENT_NAME`, `PI_*`, `PATH=~/bin:...`

`.profile` isn't being sourced. Check:

```bash
ls -la /home/agent_alice/.profile
sudo -u agent_alice cat /home/agent_alice/.profile
```

If `.profile` exists but `subdo agent_alice env` still doesn't show its
exports: bash is using `.bash_profile` instead. Either rename `.profile`
to `.bash_profile` or symlink them.

---

## API keys

### `pu.sh: error: missing API key for provider X`

You haven't set `OPENAI_API_KEY` / `ANTHROPIC_API_KEY` for the agent. See
[INSTALL.md § Where do API keys go?](INSTALL.md#where-do-api-keys-go)
for the four options. The fastest path:

```bash
sudo -u agent_alice tee /home/agent_alice/.pu.env <<EOF
OPENAI_API_KEY=sk-your-key-here
EOF
sudo chmod 600 /home/agent_alice/.pu.env
sudo chown agent_alice:agent_alice /home/agent_alice/.pu.env
```

### `OPENAI_API_KEY` is set in my shell, but the agent still doesn't see it

The sudoers template includes `Defaults!/usr/local/bin/subdo env_reset`,
which strips your env on purpose (to prevent the operator's shell from
leaking variables into the agent). This is by design.

Put the key where the **agent** can read it (its `~/.pu.env` or
`~/.profile`), not where the operator can read it.

### The agent sees variables of my shell

Your sudoers have `Defaults !env_reset`, so sudo keeps them, and `subdo` does
not clear them either. Remove that line; `env_reset` is sudo's default.

### My API key shows up in `subdo agent_alice env` output

That's expected if it's exported from `.profile`. If you don't want this:

- Use `~/.pu.env` instead (only `pu.sh` reads it; not visible in env).
- Or use `--env OPENAI_API_KEY=...` per-invocation.

---

## Pipelines and `--pipe`

### `pu.sh` hangs in a pipeline

You forgot `--pipe`. Without it, `pu.sh` assumes interactive mode and
emits status decoration on stderr while running, which interleaves with
`xargs`/`jq`/parsers downstream. Always use:

```bash
cat data | subdo agent_alice pu.sh --pipe "task"
```

### Garbled output in a `subdo | subdo | subdo` chain

Same issue. Each stage that consumes stdin needs `--pipe`. Stages that
take a positional task (no stdin) don't need it.

### `pi`'s `-p` and `pu.sh`'s `--pipe` aren't the same flag

They're spelled the same (`-p`) but mean different things:
- `pu.sh -p` / `--pipe` — read stdin, suppress decoration
- `pi -p` / `--print` — one-shot mode, print answer and exit

If you're confused, use the long form (`--pipe` vs `--print`).

---

## Permissions and isolation

### `sudo` asks for a password after an update of subdo

`subdo` now starts bash itself instead of going through the agent's login shell
(so that agents can keep `nologin`), and the command that sudo sees is another
one. Rules with `ALL` as the command, such as those the bootstrap scripts
write, still match. A rule that allowed only the old command line
(`/bin/bash -c bash -lc ...`) does not. Look at the new one with
`subdo agent_alice --dry-run -- <command>`, run as the operator: root gets the
`su` command line instead.

### `--shell sh` or `--shell fish` breaks an argument with a line break

`subdo` quotes the arguments for bash, which writes a line break or a tab as
`$'...'`. Other shells do not all read that. Leave out `--shell`, or pass such
text on stdin.

### `Permission denied` writing to `/var/log/agents/...`

You haven't created the log dir, or it's not writable by the agent.

```bash
sudo install -m 0750 -o root -g agents -d /var/log/agents
sudo touch /var/log/agents/alice.log
sudo chown agent_alice:agents /var/log/agents/alice.log
```

For the per-agent systemd unit (`examples/15_systemd_unit.service`),
`ExecStartPre` already does this on first run.

### `sudo -u agent_alice <wrapper>: command not found`

The wrapper isn't in `~agent_alice/bin/`, or `~/bin` isn't on
`agent_alice`'s `PATH`. Check:

```bash
sudo ls -la /home/agent_alice/bin/
subdo agent_alice bash -lc 'echo $PATH'
# Should start with /home/agent_alice/bin:
```

If `~/bin` isn't on `$PATH`, your `.profile` is missing the
`export PATH="$HOME/bin:$PATH"` line.

### `chown: invalid user: 'agent_alice:agent_alice'`

Group `agent_alice` doesn't exist. `useradd -m` creates one by default;
something stripped it. Recreate:

```bash
sudo groupadd agent_alice
sudo usermod -g agent_alice agent_alice
```

---

## Examples

### `inotifywait: command not found`

Linux: `sudo apt install inotify-tools` (or your distro's equivalent).
macOS: use `examples/04_watcher_inotify.sh`'s `fswatch` fallback —
`brew install fswatch`.

### `formail: command not found`

Linux: `sudo apt install procmail`.
macOS: `brew install procmail` (or use mblaze: `brew install mblaze`).

### `mail: no spool` for `examples/16_mail_inbox.sh`

Your MTA isn't configured. The example assumes a working local mail
delivery. Cheapest fix on a Linux dev box:

```bash
sudo apt install postfix    # choose "local only"
echo "test" | mail agent_alice
ls /var/mail/agent_alice
```

If you don't want a real MTA, use the FIFO pattern
(`examples/06_fifo_messaging.sh`) instead — same UX, no deps.

### `redis-cli: connection refused`

Start redis: `sudo systemctl start redis` or `redis-server --daemonize yes`.
For docker: `docker run -d -p 6379:6379 redis`.

### `parallel: command not found`

Linux: `sudo apt install parallel`. macOS: `brew install parallel`.
Substitute `xargs -P N` for simpler cases (see
`examples/03_parallel_xargs.sh`).

---

## Tests

### `bash scripts/check.sh` reports failures after a fresh clone

Run each suite individually to localise the failure:

```bash
bash test/test_subdo.sh     # subdo's own behaviour
bash test/test_helpers.sh   # install/uninstall/new-agent/check
```

Then run the failing suite with `-x`:

```bash
bash -x test/test_subdo.sh 2>&1 | grep -E 'FAIL|^\+ check' | head -40
```

Most-likely causes:

- bash too old (`bash --version` should report 4.0+)
- `getent` not present (you're on macOS — that's fine, the shims fall back
  to scanning `/Users` directly)
- a stale `~/.cache/subdo/` from a prior install

### Tests pass locally but fail in CI

Likely `$PATH` differences. CI sandboxes often start with a minimal `PATH`.
Add to your CI step:

```yaml
- run: PATH="$HOME/.local/bin:$PATH" bash scripts/check.sh
```

---

## When in doubt

- `agent-id <agent>` — agent's view of itself (uid, env, tools, callers)
- `agent-list` — every agent, last-run, current plan
- `subdo --debug <agent> -- <cmd>` — show the resolved sudo invocation
  before running it
- `subdo --dry-run <agent> -- <cmd>` — print the invocation, do nothing
- `bash -x bin/subdo <agent> -- <cmd>` — full trace if all else fails

If a real bug, file an issue with the output of
`bash scripts/check.sh 2>&1 | tail -50` and `subdo --version`.
