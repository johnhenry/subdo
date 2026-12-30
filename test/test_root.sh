#!/usr/bin/env bash
# Tests that need real users, real root and real sudo: what an agent can make
# the operator's tools do. They create and delete users and write to
# /etc/sudoers.d, so run them in a throwaway container only, never on a machine
# you use:
#
#   podman run --rm -v "$PWD:/src:ro" debian:13 sh -c \
#     'apt-get -qq update && apt-get -qq install -y sudo >/dev/null &&
#      cp -r /src /subdo && SUBDO_ROOT_TESTS=1 bash /subdo/test/test_root.sh'
#
# Skipped without SUBDO_ROOT_TESTS=1 or without root.

set -uo pipefail
cd "$(dirname "$0")/.."
echo "tests with real users and sudo"
if [[ "${SUBDO_ROOT_TESTS:-}" != 1 || "$EUID" -ne 0 || "$(uname -s)" != Linux ]]; then
  echo "  skip: only in a throwaway container (see the top of this file)"
  exit 0
fi
unset SUDO_USER; export USER=root   # a container has no $USER
export PATH="$PWD/bin:$PATH"

pass=0; fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s  %s\n' "$1" "$2"; fail=$((fail+1)); }
is()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "want [$2] got [$3]"; fi; }
has() { if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1" "no [$2] in [$3]"; fi; }
run() { out="$("$@" 2>&1 </dev/null)"; rc=$?; }
as()  { local u="$1"; shift; runuser -u "$u" -- "$@"; }
new() { bash scripts/new-agent.sh "$@" --shell /bin/bash --no-verify; }
D=/etc/sudoers.d

for u in deploy other; do useradd -m "$u"; done
A=agent_alice; H=/home/$A
run new "$A" --operator deploy
is "bootstrap: exits 0" 0 "$rc"
is "bootstrap: everything in the home is the agent's" "" "$(find "$H" ! -user "$A")"
has "bootstrap: the settings are there" 'export AGENT_NAME="alice"' "$(cat "$H/.profile")"
is "bootstrap: the home is closed" 700 "$(stat -c %a "$H")"

# --- links that the agent put in its home ----------------------------------
# A file that only root may write. trap_: point the agent's name at it.
S=/etc/subdo-canary
canary() { rm -f "$S" /etc/subdo-new; echo "root's" > "$S"; chmod 600 "$S"; }
trap_()  { as "$A" ln -sfn "$S" "$H/$1"; }
same()   { is "$1: root's file is as it was" "root's root 600" "$(cat "$S") $(stat -c '%U %a' "$S")"; }

i=0
for f in plan:.plan project:.project prompt:.pu_prompt agents:AGENTS.md; do
  canary; trap_ "${f#*:}"; i=$((i+1))
  printf 'text %s' "$i" > /tmp/text
  case "${f%%:*}" in plan|project) v="text $i" ;; *) v=/tmp/text ;; esac
  run agent-set "$A" --force-self "${f%%:*}=$v"
  same "agent-set ${f%%:*}"
  is "agent-set ${f%%:*}: the agent has the text" "0 text $i $A 644" "$rc $(as "$A" cat "$H/${f#*:}") $(stat -c '%U %a' "$H/${f#*:}")"
done
canary; trap_ .pu_prompt
printf 'from stdin' | agent-set "$A" --force-self prompt=- >/dev/null 2>&1
same "agent-set prompt=-"
is "agent-set prompt=-: the agent has the text" "from stdin" "$(as "$A" cat "$H/.pu_prompt" 2>&1)"

cp -p "$H/.profile" /tmp/profile
canary; trap_ .profile
run agent-set "$A" --force-self model=m1
same "agent-set model"
as "$A" ln -sfn /etc/subdo-new "$H/.profile"
run agent-set "$A" --force-self model=m1
is "agent-set model: makes no file outside the home" no "$([[ -e /etc/subdo-new ]] && echo "yes, of $(stat -c %U /etc/subdo-new)" || echo no)"
rm -f "$H/.profile" /etc/subdo-new
run agent-set "$A" --force-self model=m2
is "agent-set model: makes a missing .profile" "0 $A" "$rc $(stat -c %U "$H/.profile")"
has "agent-set model: with the value" 'export AGENT_MODEL="m2"' "$(cat "$H/.profile")"

printf 'piped' | agent-set "$A" --force-self model=m3 prompt=- plan=p3 >/dev/null 2>&1
is "agent-set: a piped prompt survives the other fields" 'piped p3 export AGENT_MODEL="m3"' "$(as "$A" cat "$H/.pu_prompt") $(as "$A" cat "$H/.plan") $(grep MODEL "$H/.profile")"
useradd -m admin; echo 'admin ALL=(ALL:ALL) NOPASSWD: ALL' > "$D/admin"
run as admin "$PWD/bin/agent-set" "$A" plan=from-admin
is "agent-set: by an operator who is not root" "0 from-admin" "$rc $(as "$A" cat "$H/.plan")"
rm "$D/admin"
run bash scripts/new-agent.sh agent_whole --operator deploy --shell /bin/bash
has "bootstrap: its own check reads the settings" "login env sets AGENT_NAME" "$out"

canary; trap_ .profile; as "$A" ln -sfn "$S" "$H/.plan"
run new "$A" --operator deploy
same "bootstrap again, .profile"
as "$A" ln -sfn /etc/subdo-new "$H/.profile"
run new "$A" --operator deploy
is "bootstrap again: makes no file outside the home" no "$([[ -e /etc/subdo-new ]] && echo yes || echo no)"
rm -f "$H/.profile" /etc/subdo-new; install -o "$A" -g "$A" /tmp/profile "$H/.profile"
mkdir -p /etc/subdo-dir; echo x > /etc/subdo-dir/agent-ask; chmod 700 /etc/subdo-dir
as "$A" rm -rf "$H/bin"; as "$A" ln -s /etc/subdo-dir "$H/bin"
run new "$A" --operator deploy
is "bootstrap again, ~/bin: nothing in the other directory changes" "agent-ask 700" "$(ls /etc/subdo-dir | xargs) $(stat -c %a /etc/subdo-dir)"
as "$A" rm "$H/bin"; rm -rf /etc/subdo-dir
as "$A" rm -f "$H/.plan"
run new "$A" --operator deploy
is "bootstrap again: fills in what is missing" "0 $A" "$rc $(stat -c %U "$H/.plan")"
echo kept > "$H/.plan"; run new "$A" --operator deploy
is "bootstrap again: leaves what is there" kept "$(cat "$H/.plan")"

run agent-export "$A" /tmp/snap.tar.gz
canary; trap_ .subdo-snapshot.last-restored.json; trap_ .plan
run agent-import "$A" /tmp/snap.tar.gz --force
same "agent-import"
is "agent-import: restores the file, as the agent's" "0 kept $A" "$rc $(as "$A" cat "$H/.plan" 2>&1) $(stat -c %U "$H/.plan")"
is "agent-import: everything in the home is the agent's" "" "$(find "$H" ! -user "$A")"

# --- temporary files -------------------------------------------------------
# Someone else guessed the name. A directory works like a file here, and also
# where the kernel protects links in /tmp.
names=(); pid=$(bash -c 'echo $$'); for ((p=pid; p<pid+3000; p++)); do names+=("/tmp/.new-agent.copied.$p"); done
as other mkdir "${names[@]}"
run new agent_bob --operator deploy
is "bootstrap: a name taken in /tmp does not stop the template" yes "$([[ -f /home/agent_bob/.pu_prompt ]] && echo yes || echo no)"
rm -rf /tmp/.new-agent.copied.*

# --- whose drop-in it is ---------------------------------------------------
rm -f "$D"/agent*
echo "deploy ALL=($A) NOPASSWD: ALL" > "$D/agent-alice"; chmod 440 "$D/agent-alice"
run new alice --operator other
is "bootstrap alice: agent_alice's old drop-in stays" "deploy ALL=($A) NOPASSWD: ALL" "$(cat "$D/agent-alice")"
is "bootstrap alice: gets one of its own" "other ALL=(alice) NOPASSWD: ALL" "$(cat "$D/alice" 2>&1)"
run new "$A" --operator other
is "bootstrap agent_alice: refreshes its old drop-in" "other ALL=($A) NOPASSWD: ALL no" "$(cat "$D/agent-alice") $([[ -e $D/$A ]] && echo yes || echo no)"
rm -f "$D/agent-alice" "$D/alice"

# --- subdo-pause -----------------------------------------------------------
can() { as "$1" sudo -n "${@:3}" -u "$2" /usr/bin/id -un >/dev/null 2>&1 && echo yes || echo no; }
useradd -m boss; echo 'boss ALL=(ALL:ALL) NOPASSWD: ALL' >> /etc/sudoers   # after the includes
sed -e 's/^User_Alias .*/User_Alias AGENT_OPERATORS = other, deploy/' \
    -e 's/^Runas_Alias .*/Runas_Alias AGENTS = agent_alice, agent_bob/' examples/sudoers.d-agents > "$D/agents"
chmod 440 "$D/agents"
run new "$A" --operator deploy
is "before: both operators can" "yes yes" "$(can deploy $A) $(can other $A)"
run subdo-pause "$A" --reason test
paused_out="$out"; paused_rc="$rc"
is "pause: the agent's own operator cannot" no "$(can deploy $A)"
is "pause: an operator of the shared file cannot" no "$(can other $A)"
is "pause: nor with a group" no "$(can other $A -g agents)"
is "pause: nor by number" no "$(can other "#$(id -u $A)")"
is "pause: other agents still work" yes "$(can other agent_bob)"
is "pause: root can" yes "$(sudo -n -u "$A" id -un >/dev/null 2>&1 && echo yes || echo no)"
is "pause: who has a rule after it is named, and the exit code says so" "1 yes" "$paused_rc $(grep -q 'boss' <<<"$paused_out" && echo yes || echo no)"
run subdo-pause --list
has "pause --list" "paused: $A" "$out"
run new "$A" --operator deploy
is "pause: running the bootstrap again does not lift it" "no no" "$(can deploy $A) $(can other $A)"
run subdo-resume "$A"
is "resume" "0 yes yes" "$rc $(can deploy $A) $(can other $A)"
is "resume: leaves no rule behind" "" "$(ls "$D" | grep -v '\.' | grep paused)"
sed -i '/^boss /d' /etc/sudoers
run subdo-pause "$A"
is "pause: exits 0 when nobody is left" "0 no" "$rc $(can other $A)"
run subdo-resume "$A"
rm -f "$D/agent_bob"
run subdo-pause agent_bob
is "pause: an agent that only the shared file names" "0 no" "$rc $(can other agent_bob)"
run subdo-resume agent_bob
is "resume: that agent" "0 yes" "$rc $(can other agent_bob)"
visudo -c >/dev/null 2>&1; is "sudoers is well-formed at the end" 0 "$?"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
