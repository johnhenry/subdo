#!/usr/bin/env bash
# test_backends.sh — agentic-CLI backend dispatch tests for bin/agent-think.
#
# Covers the gap from issue #3: `claude`, `codex`, `copilot`, and
# `cursor-agent` were only exercised by check.sh's parse + --help sweep, so a
# wrong flag name or a bad `exec` line would ship green.
#
# Technique: put a fake `claude`/`codex`/`copilot`/`cursor-agent` on PATH that
# prints its own argv and exits, then assert on the resulting command line.
# None of the four real CLIs need to be installed, and nothing runs as root —
# check.sh's "runnable anywhere, no root" guarantee is preserved.
#
# The most important assertions here are the NEGATIVE ones around
# AGENT_DANGEROUS_AUTO_APPROVE: that switch is the single gate between
# "asks before acting" and "unattended write access", and a regression in it
# fails OPEN. Every backend therefore gets both a with- and a without- case.
set -uo pipefail
cd "$(dirname "$0")/.."

THINK="bin/agent-think"
fail=0
pass=0

# --- fake backend CLIs ----------------------------------------------------
FAKEBIN="$(mktemp -d)"
trap 'rm -rf "$FAKEBIN"' EXIT
for cli in claude codex copilot cursor-agent; do
  cat > "$FAKEBIN/$cli" <<'EOF'
#!/usr/bin/env bash
# Fake agentic CLI: echo the invocation so tests can assert on it.
printf '%s' "${0##*/}"
for a in "$@"; do printf ' [%s]' "$a"; done
printf '\n'
EOF
  chmod +x "$FAKEBIN/$cli"
done

# Run agent-think with the fakes first on PATH. stdin defaults to /dev/null so
# the not-a-tty branch produces an empty body unless a test pipes something.
think() { PATH="$FAKEBIN:$PATH" "$THINK" "$@" </dev/null 2>&1; }
think_stdin() { local input="$1"; shift; printf '%s' "$input" | PATH="$FAKEBIN:$PATH" "$THINK" "$@" 2>&1; }

ok()   { printf '  ok   %s\n' "$1"; ((pass++)); }
bad()  { printf '  FAIL %s\n         %s\n' "$1" "$2"; ((fail++)); }

has() { # desc, needle, output
  if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1" "expected $(printf %q "$2") in: $3"; fi
}
hasnt() { # desc, needle, output
  if [[ "$3" != *"$2"* ]]; then ok "$1"; else bad "$1" "did NOT expect $(printf %q "$2") in: $3"; fi
}
exits() { # desc, expected-code, then command...
  local desc="$1" want="$2"; shift 2
  "$@" >/dev/null 2>&1; local got=$?
  if [[ "$got" == "$want" ]]; then ok "$desc"; else bad "$desc" "exit $got, wanted $want"; fi
}

echo "agent-think agentic-CLI backend dispatch"

# =========================================================================
# claude
# =========================================================================
echo
echo "-- claude --"
out="$(AGENT_BACKEND=claude think 'do the thing')"
has   "claude: print mode (-p)"              "[-p]"            "$out"
has   "claude: task reaches argv"            "[do the thing]"  "$out"
hasnt "claude: NO bypassPermissions by default" "bypassPermissions" "$out"

out="$(AGENT_BACKEND=claude AGENT_DANGEROUS_AUTO_APPROVE=1 think 'go')"
has   "claude: opt-in grants bypassPermissions" "[--permission-mode] [bypassPermissions]" "$out"

out="$(AGENT_BACKEND=claude AGENT_DANGEROUS_AUTO_APPROVE=0 think 'go')"
hasnt "claude: =0 does not grant bypass"     "bypassPermissions" "$out"

out="$(AGENT_BACKEND=claude AGENT_DANGEROUS_AUTO_APPROVE=true think 'go')"
hasnt "claude: non-1 truthy does not grant bypass" "bypassPermissions" "$out"

out="$(AGENT_BACKEND=claude AGENT_MODEL=sonnet AGENT_SYSTEM='be terse' think 'go')"
has   "claude: AGENT_MODEL -> --model"       "[--model] [sonnet]" "$out"
has   "claude: AGENT_SYSTEM -> --append-system-prompt" "[--append-system-prompt] [be terse]" "$out"

out="$(AGENT_BACKEND=claude AGENT_ALLOWED_TOOLS='Read,Grep' AGENT_DISALLOWED_TOOLS='Bash' think 'go')"
has   "claude: --allowedTools"               "[--allowedTools] [Read,Grep]" "$out"
has   "claude: --disallowedTools"            "[--disallowedTools] [Bash]"   "$out"

out="$(AGENT_BACKEND=claude AGENT_BARE=1 think 'go')"
has   "claude: AGENT_BARE -> --bare"         "[--bare]" "$out"
has   "claude: bare implies dontAsk"         "[--permission-mode] [dontAsk]" "$out"

# Sessions: AGENT_SESSION -> --resume, but never clobber an explicit one.
out="$(AGENT_BACKEND=claude AGENT_SESSION=abc123 think 'go')"
has   "claude: AGENT_SESSION -> --resume"    "[--resume] [abc123]" "$out"
for explicit in --resume -r --continue -c; do
  out="$(AGENT_BACKEND=claude AGENT_SESSION=abc123 think "$explicit" 'go')"
  hasnt "claude: argv $explicit suppresses injected --resume" "[--resume] [abc123]" "$out"
done

# =========================================================================
# codex
# =========================================================================
echo
echo "-- codex --"
out="$(AGENT_BACKEND=codex think 'do it')"
has   "codex: uses exec subcommand"          "codex [exec]"  "$out"
has   "codex: defaults to workspace-write"   "[--sandbox] [workspace-write]" "$out"
hasnt "codex: NO danger-full-access by default" "danger-full-access" "$out"
has   "codex: prompt passed after --"        "[--] [do it" "$out"

out="$(AGENT_BACKEND=codex AGENT_DANGEROUS_AUTO_APPROVE=1 think 'go')"
has   "codex: opt-in -> danger-full-access"  "[--sandbox] [danger-full-access]" "$out"

out="$(AGENT_BACKEND=codex AGENT_CODEX_SANDBOX=read-only think 'go')"
has   "codex: AGENT_CODEX_SANDBOX honored"   "[--sandbox] [read-only]" "$out"

out="$(AGENT_BACKEND=codex AGENT_CODEX_SANDBOX=read-only AGENT_DANGEROUS_AUTO_APPROVE=1 think 'go')"
has   "codex: auto-approve overrides sandbox setting" "[--sandbox] [danger-full-access]" "$out"

out="$(AGENT_BACKEND=codex AGENT_MODEL=o4 AGENT_SYSTEM='sys' think 'go')"
has   "codex: AGENT_MODEL -> --model"        "[--model] [o4]"          "$out"
has   "codex: AGENT_SYSTEM -> --instructions" "[--instructions] [sys]" "$out"

# Sessions switch the whole subcommand: `codex resume <id>` not `codex exec`.
out="$(AGENT_BACKEND=codex AGENT_SESSION=sess7 think 'go')"
has   "codex: AGENT_SESSION -> resume subcommand" "codex [resume] [sess7]" "$out"
hasnt "codex: resume replaces exec"          "codex [exec]" "$out"

# =========================================================================
# copilot
# =========================================================================
echo
echo "-- copilot --"
out="$(AGENT_BACKEND=copilot think 'do it')"
has   "copilot: uses exec subcommand"        "copilot [exec]" "$out"
hasnt "copilot: NO autopilot by default"     "autopilot"      "$out"
has   "copilot: prompt passed after --"      "[--] [do it"    "$out"

out="$(AGENT_BACKEND=copilot AGENT_DANGEROUS_AUTO_APPROVE=1 think 'go')"
has   "copilot: opt-in -> --autopilot"       "[--autopilot]"  "$out"

out="$(AGENT_BACKEND=copilot AGENT_MODEL=gpt5 AGENT_SYSTEM=sys AGENT_SESSION=s9 think 'go')"
has   "copilot: AGENT_MODEL -> --model"      "[--model] [gpt5]"  "$out"
has   "copilot: AGENT_SYSTEM -> --system"    "[--system] [sys]"  "$out"
has   "copilot: AGENT_SESSION -> --resume"   "[--resume] [s9]"   "$out"

# =========================================================================
# cursor-agent
# =========================================================================
echo
echo "-- cursor-agent --"
out="$(AGENT_BACKEND=cursor-agent think 'do it')"
has   "cursor-agent: print mode (-p)"        "[-p]"        "$out"
hasnt "cursor-agent: NO auto-approve by default" "auto-approve" "$out"
has   "cursor-agent: prompt is last arg"     "[do it"      "$out"

out="$(AGENT_BACKEND=cursor-agent AGENT_DANGEROUS_AUTO_APPROVE=1 think 'go')"
has   "cursor-agent: opt-in -> --auto-approve" "[--auto-approve]" "$out"

out="$(AGENT_BACKEND=cursor-agent AGENT_MODEL=m1 AGENT_SYSTEM=sys AGENT_SESSION=s1 think 'go')"
has   "cursor-agent: AGENT_MODEL -> --model"  "[--model] [m1]"          "$out"
has   "cursor-agent: AGENT_SYSTEM -> --system-prompt" "[--system-prompt] [sys]" "$out"
has   "cursor-agent: AGENT_SESSION -> --resume" "[--resume] [s1]"       "$out"

# =========================================================================
# Prompt assembly (argv + stdin) and empty-input handling
# =========================================================================
echo
echo "-- prompt assembly --"
# NOTE: these assert containment, not exact equality, because a task with
# EMPTY-but-not-a-tty stdin currently yields a dangling "\n\n---\n" suffix
# (`${task:+$task$'\n\n---\n'}$body` appends the separator even when $body is
# empty). That affects 7 sites in agent-think, including backends outside this
# issue's scope, so it is filed separately rather than fixed here.
for b in codex copilot cursor-agent; do
  out="$(AGENT_BACKEND=$b think_stdin 'CONTEXT' 'TASK')"
  has "$b: argv+stdin merged with --- separator" "[TASK"$'\n\n---\n'"CONTEXT]" "$out"

  out="$(AGENT_BACKEND=$b think_stdin 'CONTEXT')"
  has "$b: stdin-only prompt" "[CONTEXT]" "$out"

  # Empty argv AND empty stdin is an invocation error, not a silent no-op.
  exits "$b: empty input -> exit 126" 126 \
    env AGENT_BACKEND=$b PATH="$FAKEBIN:$PATH" "$THINK" </dev/null
done

# =========================================================================
# Missing backend binary -> exit 127 with an install hint
# =========================================================================
echo
echo "-- backend not installed --"
EMPTYBIN="$(mktemp -d)"
for b in claude codex copilot cursor-agent; do
  # PATH with neither the fakes nor any real CLI; keep coreutils for the script.
  out="$(AGENT_BACKEND=$b PATH="$EMPTYBIN:/usr/bin:/bin" "$THINK" 'go' </dev/null 2>&1)"; rc=$?
  if [[ "$rc" == 127 ]]; then ok "$b: missing binary -> exit 127"
  else bad "$b: missing binary -> exit 127" "exit $rc"; fi
  has "$b: missing binary names an install path" "not on PATH" "$out"
done
rm -rf "$EMPTYBIN"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
