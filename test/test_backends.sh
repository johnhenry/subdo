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
for cli in claude codex copilot cursor-agent ollama apfel ds4 llama-cli llamafile pi pu.sh; do
  cat > "$FAKEBIN/$cli" <<'EOF'
#!/usr/bin/env bash
# Fake agentic CLI: echo the invocation so tests can assert on it.
printf '%s' "${0##*/}"
for a in "$@"; do printf ' [%s]' "$a"; done
printf '\n'
EOF
  chmod +x "$FAKEBIN/$cli"
done
# Fake curl for apfel's server mode: reply with the user message it was sent.
cat > "$FAKEBIN/curl" <<'EOF'
#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do [[ "$1" == -d ]] && payload="$2"; shift; done
jq -c '{choices:[{message:{content:.messages[1].content}}]}' <<<"$payload"
EOF
chmod +x "$FAKEBIN/curl"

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
# Exact match on the final prompt argument. The separator belongs only between
# two non-empty parts: a task with empty-but-not-a-tty stdin (systemd, cron,
# pipelines) must arrive as the bare task, with no trailing "---" (issue #5).
last_arg() { # desc, wanted prompt, output — the prompt is every fake's last [arg]
  if [[ "$3" == *" [$2]" ]]; then ok "$1"
  else bad "$1" "expected last arg $(printf %q "[$2]") in: $(printf %q "$3")"; fi
}
export AGENT_MODEL=m LOCAL_MODEL=m   # ollama and llama-cli/llamafile need one
for b in codex copilot cursor-agent apfel ds4 llamafile; do
  out="$(AGENT_BACKEND=$b think 'TASK')"
  last_arg "$b: argv-only, empty stdin -> bare task" "TASK" "$out"

  out="$(AGENT_BACKEND=$b think_stdin 'CONTEXT' 'TASK')"
  last_arg "$b: argv+stdin merged with --- separator" "TASK"$'\n\n---\n'"CONTEXT" "$out"

  out="$(AGENT_BACKEND=$b think_stdin 'CONTEXT')"
  last_arg "$b: stdin-only prompt" "CONTEXT" "$out"
done

# ollama prefixes the system prompt; llama-cli has flags after the prompt.
export AGENT_SYSTEM=S
both="TASK"$'\n\n---\n'"CONTEXT"
for want in "TASK" "$both" "CONTEXT"; do
  case "$want" in
    TASK)    args=(TASK); input="" ;;
    CONTEXT) args=();     input="CONTEXT" ;;
    *)       args=(TASK); input="CONTEXT" ;;
  esac
  label="$(printf %q "$want")"
  out="$(AGENT_BACKEND=ollama think_stdin "$input" ${args[@]+"${args[@]}"})"
  last_arg "ollama: prompt is exactly $label" "S"$'\n\n'"$want" "$out"
  out="$(AGENT_BACKEND=llama-cli think_stdin "$input" ${args[@]+"${args[@]}"})"
  has "llama-cli: prompt is exactly $label" "[-p] [$want] [-n]" "$out"
done
unset AGENT_SYSTEM

# apfel server mode sends the prompt as JSON; the fake curl echoes the
# payload's user message back as the model's reply.
if command -v jq >/dev/null 2>&1; then
  export AGENT_APFEL_SERVER=http://127.0.0.1:9/v1
  out="$(AGENT_BACKEND=apfel think 'TASK')"
  [[ "$out" == "TASK" ]] && ok "apfel server: argv-only, empty stdin -> bare task" \
    || bad "apfel server: argv-only, empty stdin -> bare task" "got: $(printf %q "$out")"
  out="$(AGENT_BACKEND=apfel think_stdin 'CONTEXT' 'TASK')"
  [[ "$out" == "$both" ]] && ok "apfel server: argv+stdin merged with --- separator" \
    || bad "apfel server: argv+stdin merged with --- separator" "got: $(printf %q "$out")"
  exits "apfel server: empty input -> exit 126" 126 \
    env AGENT_BACKEND=apfel PATH="$FAKEBIN:$PATH" "$THINK" </dev/null
  unset AGENT_APFEL_SERVER
else
  echo "  skip apfel server mode (no jq)"
fi
unset AGENT_MODEL LOCAL_MODEL

# Empty argv AND empty stdin is an invocation error, not a silent no-op.
for b in codex copilot cursor-agent; do
  exits "$b: empty input -> exit 126" 126 \
    env AGENT_BACKEND=$b PATH="$FAKEBIN:$PATH" "$THINK" </dev/null
done

# =========================================================================
# The task is text: it must never become an option of the backend
# =========================================================================
echo
echo "-- a task that starts with a dash --"
export AGENT_MODEL=m LOCAL_MODEL=m
nl=$'\n'
is() { if [[ "$3" == "$2" ]]; then ok "$1"; else bad "$1" "wanted $(printf %q "$2"), got $(printf %q "$3")"; fi; }
F="[-p] [--no-extensions] [--no-skills] [--no-prompt-templates] [--no-themes] [--no-context-files] [--model] [m]"
# The system-wide program, and the templates that an agent can have as its own.
through() { # program, backend, task...
  local p="$1" b="$2"; shift 2
  AGENT_BACKEND="$b" BACKEND="$b" PATH="$FAKEBIN:$PATH" "$p" "$@" </dev/null 2>&1
}
for t in "--settings={}" "-c" "--session=x" "@file" "-" "--"; do
  case "$t" in -*|@*) p="$nl$t" ;; esac
  for form in system template; do
    # The templates add the line --- also when stdin is empty.
    e=""; [[ $form == system ]] || e="$nl$nl---$nl"
    prog() { if [[ $form == system ]]; then echo "$THINK"; else echo "examples/agent-think/agent-think-$1"; fi; }
    is "claude ($form): $t"  "claude [-p] [--model] [m] [--] [$t]" "$(through "$(prog claude)" claude -- "$t")"
    is "pi ($form): $t"      "pi $F [$p]"                 "$(through "$(prog pi)" pi -- "$t")"
    is "pu.sh ($form): $t"   "pu.sh [--pipe] [$p]"        "$(through "$(prog pu)" pu.sh -- "$t")"
    is "apfel ($form): $t"   "apfel [--] [$t$e]"            "$(through "$(prog apfel)" apfel -- "$t")"
    is "ds4 ($form): $t"     "ds4 [-p] [$t$e]"              "$(through "$(prog ds4)" ds4 -- "$t")"
    has "llama-cli ($form): $t" "[-p] [$t$e] [-n]"          "$(through "$(prog local)" llama-cli -- "$t")"
  done
  has "codex: $t"            "[--] [$t]"                  "$(through "$THINK" codex -- "$t")"
  has "copilot: $t"          "[--] [$t]"                  "$(through "$THINK" copilot -- "$t")"
  is  "cursor-agent: $t"     "cursor-agent [-p] [--model] [m] [$p]" "$(through "$THINK" cursor-agent -- "$t")"
done
# Without `--`, only the options of agent-think itself count.
for b in claude pi pu.sh codex cursor-agent; do
  out="$(AGENT_BACKEND=$b think "--permission-mode=bypassPermissions")"
  hasnt "$b: an unknown option is text, also without --" " [--permission-mode=bypassPermissions]" "${out/\[--\] \[--perm/[--] TEXT[--perm}"
done
is "ollama: a system prompt that starts with a dash" "ollama [run] [--hidethinking] [m] [$nl- be nice$nl${nl}x]" \
  "$(AGENT_SYSTEM="- be nice" through "$THINK" ollama x | sed 's/ollama \[run\] \[m\]/ollama [run] [--hidethinking] [m]/')"
is "claude: --resume takes the id, the rest is text" "claude [-p] [--model] [m] [--resume] [id1] [--] [do it]" "$(through "$THINK" claude --resume id1 do it)"
is "claude: no text, no --"     "claude [-p] [--model] [m]" "$(through "$THINK" claude)"
is "claude: a session"          "claude [-p] [--model] [m] [--resume] [s1] [--] [x]" "$(through "$THINK" claude --session s1 -- x)"
is "ds4: -p stands before the text, not before an option" "ds4 [--kv-disk-dir] [$FAKEBIN/kv/s1] [-p] [x]" "$(AGENT_DS4_KV_DIR="$FAKEBIN/kv" through "$THINK" ds4 --session s1 x)"
for b in claude pi codex pu.sh; do
  exits "$b: a session id that starts with a dash is refused" 2 env AGENT_BACKEND=$b AGENT_SESSION=--x PATH="$FAKEBIN:$PATH" "$THINK" x
done
for t in claude pi; do
  exits "$t (template): a session id that starts with a dash is refused" 2 env AGENT_SESSION=--x PATH="$FAKEBIN:$PATH" "examples/agent-think/agent-think-$t" x
done
id="telegram:-100123"   # a dash inside is fine
has "claude: the id $id"            "[--resume] [$id] [--] [x]" "$(AGENT_SESSION="$id" through "$THINK" claude x)"
has "pi: the id $id"                "[--resume] [$id] [x]"      "$(AGENT_SESSION="$id" through "$THINK" pi x)"
has "claude (template): the id $id" "[--resume] [$id] [--] [x]" "$(AGENT_SESSION="$id" through examples/agent-think/agent-think-claude claude x)"
has "pi (template): the id $id"     "[--resume] [$id] [x]"      "$(AGENT_SESSION="$id" through examples/agent-think/agent-think-pi pi x)"
is  "pu.sh: the id $id"             "pu.sh [--pipe] [x]"        "$(HOME="$FAKEBIN/home" AGENT_SESSION="$id" through "$THINK" pu.sh x)"
exits "pu.sh: a session id with a slash is refused" 2 env AGENT_BACKEND=pu.sh AGENT_SESSION=../x PATH="$FAKEBIN:$PATH" "$THINK" x
unset AGENT_MODEL LOCAL_MODEL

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
