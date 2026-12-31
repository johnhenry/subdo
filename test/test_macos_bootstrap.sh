#!/usr/bin/env bash
# The macOS bootstrap for real: dscl, sudoers and `subdo` as the operator.
# (test_macos_provision.sh only reads its --dry-run.) It creates users, installs
# to /usr/local/bin and writes to /etc/sudoers.d, and puts nothing back. So it
# runs only on a machine of GitHub, which is thrown away afterwards; elsewhere it
# skips itself, whatever SUBDO_ROOT_TESTS says.

set -uo pipefail
cd "$(dirname "$0")/.."
echo "macOS bootstrap with real users"
if [[ "${SUBDO_ROOT_TESTS:-}" != 1 || "$EUID" -ne 0 || "$(uname -s)" != Darwin ]]; then
  echo "  skip: only on a throwaway Mac (see the top of this file)"
  exit 0
fi
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
  echo "  skip: this is not a machine of GitHub (see the top of this file)"
  exit 0
fi
for u in deploy other agent_alice; do
  if id "$u" >/dev/null 2>&1; then echo "  FAIL there is a user $u already; nothing changed"; exit 1; fi
done
if type -P pu.sh >/dev/null || [[ -e /usr/local/bin/pu.sh ]]; then echo "  FAIL there is a pu.sh already; nothing changed"; exit 1; fi

pass=0; fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s  %s\n' "$1" "$2"; fail=$((fail+1)); }
is()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "want [$2] got [$3]"; fi; }
has() { if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1" "no [$2] in [$3]"; fi; }
by()  { local who="$1"; shift; (cd / && sudo -H -u "$who" -- "$@"); }

export PATH="/usr/local/bin:$PATH"
bash install.sh >/dev/null; is "install.sh" 0 "$?"

# A fresh Mac without any agent. Exit 1 is right where a tool needs one.
is  "no agents yet" "" "$(subdo --list)"
for t in "0 subdo --list" "0 agent-list" "0 agent-list --quiet" "0 agent-finger --all" "1 agent-card --all" "1 agent-broadcast hello" \
         "1 agent-doctor" "1 agent-id nobody_here" "1 agent-log" "0 agnt --help" "0 agnt --list"; do
  set -- $t; want=$1; shift; f="/usr/local/bin/$1"; shift
  out="$(/bin/bash "$f" "$@" 2>&1 </dev/null)"; rc=$?
  is "without agents: ${f##*/} $*" "$want 0" "$rc $(grep -c 'unbound variable\|syntax error\|command not found' <<<"$out")"
done
out="$(/bin/bash examples/25_heartbeat.sh 2>&1 </dev/null)"; is "without agents: the heartbeat" "0 " "$? $out"
printf '#!/bin/sh\necho "pu.sh stand-in"\n' > /usr/local/bin/pu.sh; chmod 755 /usr/local/bin/pu.sh
n=650
for u in deploy other; do   # below the numbers that the bootstrap picks
  dscl . -create "/Users/$u"; dscl . -create "/Users/$u" UniqueID "$n"; n=$((n+1))
  dscl . -create "/Users/$u" PrimaryGroupID 20
  dscl . -create "/Users/$u" UserShell /bin/bash
  dscl . -create "/Users/$u" NFSHomeDirectory "/Users/$u"
  install -d -m 700 -o "$u" -g staff "/Users/$u"
done

A=agent_alice; H=/Users/$A
new() { out="$(/bin/bash scripts/new-agent-macos.sh "$A" --operator deploy 2>&1 </dev/null)"; rc=$?; }
new; first="$out"
is  "bootstrap: the agent is ready" 0 "$rc"
printf '%s\n' "$first" | sed 's/^/       | /'
is  "the user: its number is in the range" yes "$(n="$(id -u "$A")"; ((n >= 700 && n < 1000)) && echo yes || echo no)"
is  "the user: hidden from the login window" 1 "$(dscl . -read "$H" IsHidden | awk '{print $2}')"
is  "the user: in the group agents" yes "$(id -Gn "$A" | tr ' ' '\n' | grep -qx agents && echo yes || echo no)"
is  "the home and all in it are the agent's" "" "$(find "$H" ! -user "$A")"
is  "the shared folder" "root agents 2770" "$(stat -f '%Su %Sg %Mp%Lp' /var/lib/agents/shared)"
is  "the agent can write there" yes "$(by "$A" touch /var/lib/agents/shared/x && echo yes || echo no)"
has "the settings are there" 'export AGENT_NAME="alice"' "$(cat "$H/.profile")"
is  "sudoers: the rule" "deploy ALL=($A) NOPASSWD: ALL" "$(cat "/etc/sudoers.d/$A")"
is  "sudoers: owner and mode" "root wheel 440" "$(stat -f '%Su %Sg %Lp' "/etc/sudoers.d/$A")"
visudo -c >/dev/null 2>&1; is "sudoers is well-formed" 0 "$?"

is  "subdo: runs as the agent, in its home" "$A $H" "$(by deploy subdo "$A" sh -c 'echo $(id -un) $(pwd)' </dev/null 2>&1)"
is  "subdo: ~/.profile is read" alice "$(by deploy subdo "$A" printenv AGENT_NAME </dev/null 2>&1)"
is  "subdo: arguments" "a b|\$HOME|*" "$(by deploy subdo "$A" sh -c 'IFS="|"; echo "$*"' sh 'a b' '$HOME' '*' </dev/null 2>&1)"
is  "subdo: stdin" "in put" "$(echo 'in put' | by deploy subdo "$A" cat 2>&1)"
by deploy subdo "$A" sh -c 'exit 37' </dev/null >/dev/null 2>&1; is "subdo: exit code" 37 "$?"
is  "subdo: finds the backend" "pu.sh stand-in" "$(by deploy subdo "$A" pu.sh </dev/null 2>&1)"
by other sudo -n -u "$A" true </dev/null >/dev/null 2>&1; is "another user has no rule" 1 "$?"
# A person with files that agents have too, in an open home.
by other sh -c 'cd; chmod 755 .; echo "rules for coding assistants" > AGENTS.md; echo "a holiday" > .plan'
is  "subdo --list: the agent, not a person with AGENTS.md and .plan" "$A	$H" "$(by deploy subdo --list 2>&1)"
is  "agent-broadcast: talks to the agent only" "=== $A ===" "$(by deploy agent-broadcast hello 2>&1 </dev/null | grep '^===')"
has "agent-finger" "$A" "$(by deploy agent-finger "$A" 2>&1)"

/bin/bash bin/agent-set "$A" --force-self model=m1 plan="my own" >/dev/null 2>&1 </dev/null; is "agent-set, with the bash of macOS" 0 "$?"
is  "agent-set: the agent has the values" "m1 my own" "$(by deploy subdo "$A" sh -c 'echo "$AGENT_MODEL $(cat ~/.plan)"' </dev/null 2>&1)"
new
is  "bootstrap again: exits 0" 0 "$rc"
has "bootstrap again: refreshes" "exists, refreshing" "$out"
is  "bootstrap again: leaves what is there" "my own" "$(cat "$H/.plan")"

# NOT ready, without the checks at the end: another pause has the number.
printf 'ALL, !root ALL=(agent_gone, #%s : ALL) !ALL\n' "$(id -u "$A")" > /etc/sudoers.d/zz-subdo-paused-agent_gone
chmod 440 /etc/sudoers.d/zz-subdo-paused-agent_gone
out="$(/bin/bash scripts/new-agent-macos.sh "$A" --operator deploy --no-verify 2>&1 </dev/null)"; rc=$?
is  "bootstrap --no-verify, the number is in another pause: NOT ready" "1 yes yes" "$rc $(grep -q 'pause of agent_gone refuses' <<<"$out" && echo yes || echo no) $(grep -q 'NOT ready' <<<"$out" && echo yes || echo no)"
rm /etc/sudoers.d/zz-subdo-paused-agent_gone

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
