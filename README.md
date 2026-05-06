# subdo

> **`subdo`** — *substitute-do*. Run a command as another user **with that user's full login environment loaded**.
>
> The missing primitive between `sudo` (sterile env) and `su -` (rich env, awkward for one-off commands).

`subdo` was designed for a specific pattern that emerged from [a long brain-storm
on "agents-as-Unix-users"](extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md):

```bash
subdo agent_alice pu.sh --pipe "summarize /var/log/syslog"   # cheap filter
subdo agent_alice pi    "investigate today's auth failures"  # heavy lift
```

In each line:

- `agent_alice` — a real Unix user. Her **identity, prompt, model, tools, and
  memory** all live in `~agent_alice/`.
- `pu.sh` / `pi` — the LLM CLI. `pu.sh` is the lightweight filter (~400
  lines of POSIX shell, 7 built-in tools, `--pipe` mode); `pi` is the heavier
  agent harness for tasks that genuinely need multi-step reasoning, file
  edits, and test loops.
- `subdo` — loads alice's `.profile`, `.bashrc`, `$HOME`, `$PATH`, then `exec`s.

That's it. No daemon. No framework. No vendor lock-in. Unix is the agent runtime.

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

## Install

```bash
git clone <this-repo> subdo && cd subdo
sudo ./install.sh                       # → /usr/local/bin/subdo, subdo-finger
# or:  PREFIX=$HOME/.local ./install.sh   (no sudo needed)
```

Permissions: for `subdo alice <cmd>` to work as a non-root user, your sudoers
must permit `sudo -iu alice` for the calling user. Use the ready-made
template:

```bash
sudo install -m 0440 -o root -g root \
  examples/sudoers.d-agents /etc/sudoers.d/agents
sudo visudo -c
```

The template includes `env_reset`, `log_input,log_output`, and a tightened
`secure_path` for the `subdo` binary. See
[examples/sudoers.d-agents](examples/sudoers.d-agents) for the full file
and [docs/GUIDE.md § 10](docs/GUIDE.md#10-security--policy) for the why.

## 60-second tour

```bash
# 1. Make an agent (one command — handles useradd, template, perms, sudoers)
sudo scripts/new-agent.sh agent_alice
# or do it manually:
#   sudo useradd -m -s /usr/sbin/nologin agent_alice
#   sudo cp -r agents/alice/. ~agent_alice/
#   sudo chown -R agent_alice:agent_alice ~agent_alice/

# 2. Confirm her identity loads
subdo agent_alice env | grep AGENT_
# AGENT_NAME=alice
# AGENT_ROLE=log-analyst
# ...

# 3. Inspect like she's a real user (because she is)
subdo-finger agent_alice

# 4. Run a one-shot filter task (note: --pipe whenever stdin is piped)
echo "explain this stack trace" | subdo agent_alice pu.sh --pipe

# 5. Compose
cat /var/log/syslog \
  | subdo agent_alice pu.sh --pipe "extract anomalies" \
  | subdo agent_bob   pu.sh --pipe "summarize"          \
  | subdo agent_judge pu.sh --pipe "decide if this pages an SRE"

# 6. Reach for pi when the task itself is agentic
subdo agent_alice pi "refactor src/ to extract the duplicated retry logic"
```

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
│   └── subdo-last       # last(1)                invocation history (needs audit log)
├── agents/              # sample agent home-dir templates
│   ├── alice/           # log analyst — has its own ~/bin tools
│   ├── bob/             # summarizer
│   └── judge/           # adjudicator (uses bigger model, temp=0)
├── examples/            # 15 orchestration patterns from the conversation
│   ├── 01_pipeline.sh           # multi-agent pipe
│   ├── 02_fanout_vote.sh        # ensemble + judge
│   ├── 03_parallel_xargs.sh     # batched parallelism
│   ├── 04_watcher_inotify.sh    # event-driven (reactive) agents
│   ├── 05_queue_redis.sh        # durable async queue
│   ├── 06_fifo_messaging.sh     # zero-deps inbox via mkfifo
│   ├── 07_rag_lite.sh           # RAG-without-a-vector-DB (grep is the retriever)
│   ├── 08_chunked_map.sh        # split + map + reduce on large files
│   ├── 09_chain_of_thought.sh   # externalised CoT (each step = a file)
│   ├── 10_cache.sh              # content-addressed LLM cache
│   ├── 11_rlwrap_repl.sh        # interactive readline shell per agent
│   ├── 12_diff_agents.sh        # diff two agents' answers to the same prompt
│   ├── 13_pi_heavy_task.sh      # pi for tasks that need multi-step reasoning
│   ├── 14_rate_limit.sh         # sleep-throttled dispatch (cheap API budgeting)
│   ├── 15_systemd_unit.service  # systemd template — one unit, N agents
│   ├── 16_mail_inbox.sh         # mail(1) as durable async inbox
│   ├── 17_tmux_panes.sh         # one tmux pane per agent (live observability)
│   ├── 18_jq_structured.sh      # JSON I/O between agents via jq
│   ├── 19_script_replay.sh      # capture session with script(1), replay later
│   ├── 20_gnu_parallel.sh       # GNU parallel: --joblog, --resume, --delay
│   ├── 21_allowlist_wrapper.sh  # the cheapest possible policy engine
│   ├── 22_audit_wrap.sh         # subdo wrapper that logs every invocation centrally
│   ├── 23_container_isolation.sh # systemd-run / nspawn / docker isolation
│   ├── 24_debate.sh             # multi-round deliberation (vs single-shot voting)
│   ├── 25_heartbeat.sh          # detect stale agents via .agent_last_run
│   ├── Makefile                 # declarative orchestration (pu.sh + pi)
│   └── cron.example             # cron + at as the scheduler
├── scripts/
│   └── new-agent.sh             # bootstrap: useradd + template + sudoers + verify
├── docs/
│   ├── GUIDE.md         # the full agent-orchestration guide (start here)
│   └── DECISIONS.md     # design rationale: what we chose and what we rejected
├── test/
│   ├── test_subdo.sh    # smoke tests for subdo (8 tests)
│   └── test_shims.sh    # smoke tests for the shim family (24 tests)
├── install.sh
├── uninstall.sh
└── extracted_conversations/...   # the source brainstorm
```

## Read next

- **[docs/GUIDE.md](docs/GUIDE.md)** — the comprehensive guide to using subdo
  + Unix tools + `pu.sh`/`pi` for agent orchestration. Start there.
- **[docs/DECISIONS.md](docs/DECISIONS.md)** — design rationale: 17 decisions
  with what was rejected and why. Read before forking.
- **[examples/](examples/)** — copy-paste-able patterns for every common
  multi-agent shape (pipeline, fan-out, queue, watcher, REPL, cache, ...).
- **[the source conversation](extracted_conversations/chatgpt_69faa76b-ac6c-83e8-8863-b146ff0b841a/LLM-based%20Unix%20Users.md)**
  — the original brainstorm this repo crystallises.

## Status

Pre-1.0. Tested on Linux (Debian/Ubuntu/Arch) and macOS (zsh + bash users).
The core `subdo` script has 8 smoke tests in `test/`. Examples assume `pu.sh`
(install: `curl -sL pu.dev/pu.sh -o /usr/local/bin/pu.sh && chmod +x …`) and,
where flagged, `pi`. Adapt to whichever versions you have installed before
relying on the patterns in production.
