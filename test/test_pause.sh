#!/usr/bin/env bash
# Tests for subdo-pause, subdo-resume and the sudoers check of agent-doctor.
#
# They need root and write to /etc/sudoers.d, so everything runs in a user and
# mount namespace (unshare) with an /etc of its own: no root needed, and
# nothing of the real machine is touched. Skipped where that is not possible
# (macOS, or user namespaces switched off).

set -uo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" != --inside ]]; then
  echo "pause/resume tests"
  if ! unshare -rm sh -c 'mount -t tmpfs tmpfs /etc' 2>/dev/null; then
    echo "  skip: no user namespaces here"
    exit 0
  fi
  exec unshare -rm bash "$PWD/test/test_pause.sh" --inside
fi

# ------------------------------------------------------- inside the namespace
# Tools can be links through /etc (Debian: /usr/bin/awk -> /etc/alternatives/awk;
# NixOS: /etc/profiles/per-user on the PATH), so those links are kept.
keep="$(mktemp -d)"
for d in alternatives profiles static; do
  if [[ -e "/etc/$d" ]]; then cp -RP "/etc/$d" "$keep/"; fi
done
mount -t tmpfs tmpfs /etc || exit 1
cp -RP "$keep/." /etc/
rm -rf "$keep"
# Without this, a running nscd answers from the machine's own passwd file.
if [[ -d /run/nscd ]]; then mount -t tmpfs tmpfs /run/nscd; fi
D=/etc/sudoers.d
mkdir -p "$D" /etc/stubs /etc/home
printf 'root:x:0:0::/root:/bin/sh\nagent_alice:x:1000:1000::/etc/home:/bin/sh\n' > /etc/passwd
printf 'root:x:0:\nalices:x:1000:\n' > /etc/group
printf '#!/bin/sh\n[ ! -e /etc/visudo-fails ]\n' > /etc/stubs/visudo
printf '#!/bin/sh\nexit 0\n' > /etc/stubs/logger
# sudo -l -U u: the rule of the pause, and the rules after it from this file.
cat > /etc/stubs/sudo <<'EOF'
#!/bin/sh
[ "$2" = -l ] && [ ! -e /etc/no-list ] || exit 1
[ ! -e /etc/preset ] || echo "Matching Defaults entries for $4: env_reset, $(cat /etc/preset), use_pty"
echo "User $4 may run the following commands on here:"
for f in /etc/sudoers.d/zz-subdo-paused-*; do
  case "${f##*/}" in *.*|*'*') ;; *) sed -n 's/^ALL, !root ALL=\(.*\) !ALL$/    \1 !ALL/p' "$f" ;; esac
done
[ ! -e /etc/still ] || sed -n "s/^$4 /    /p" /etc/still
EOF
chmod +x /etc/stubs/*
PATH="/etc/stubs:$PATH"
unset SUDO_USER

pass=0; fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s  %s\n' "$1" "$2"; fail=$((fail+1)); }
# is DESC WANT GOT
is()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "want [$2] got [$3]"; fi; }
has() { if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1" "no [$2] in [$3]"; fi; }

reset() { rm -rf "$D"; mkdir "$D"; rm -f /etc/visudo-fails /etc/still /etc/no-list /etc/preset; }
rule()  { printf 'deploy ALL=(%s) NOPASSWD: ALL\n' "$2" > "$D/$1"; }  # what new-agent.sh writes
# The files sudo reads, without the rule of the pause: it skips names with a dot.
active() { (cd "$D" && ls | grep -v '\.' | grep -v '^zz-subdo-paused-' | tr '\n' ' '); }
denied() { (cd "$D" && ls | sed -n 's/^zz-subdo-paused-\([^.]*\)$/\1/p' | tr '\n' ' '); }
run() { out="$("$@" 2>&1)"; rc=$?; }

# The name that this file relies on is the one the bootstrap writes.
has "new-agent.sh names the drop-in after the user" 'drop="/etc/sudoers.d/$USER"' "$(cat scripts/new-agent.sh)"

reset; rule agent_alice agent_alice; rule agent_bob agent_bob
run bin/subdo-pause agent_alice --reason "a test"
is  "pause: exits 0" 0 "$rc"
is  "pause: the drop-in is gone for sudo, others stay" "agent_bob " "$(active)"
has "pause: the note has the reason" "reason: a test" "$(cat "$D/agent_alice.paused.txt" 2>&1)"
is  "pause: a rule refuses everyone but root" "ALL, !root ALL=(agent_alice, #1000 : ALL) !ALL" "$(grep -v '^#' "$D/zz-subdo-paused-agent_alice" 2>&1)"
is  "pause: with the mode that sudo wants" 440 "$(stat -c %a "$D/zz-subdo-paused-agent_alice" 2>&1)"
run bin/subdo-pause --list
is  "pause --list: one agent" 1 "$(grep -c '^paused: agent_alice' <<<"$out")"
run bin/subdo-pause agent_alice
is  "pause twice: exits 0" 0 "$rc"
has "pause twice: says so" "already paused" "$out"
run bin/agent-doctor --no-color agent_alice
has "doctor: sees the pause" "paused: a rule refuses every operator" "$out"
run bin/subdo-resume agent_alice
is  "resume: exits 0" 0 "$rc"
is  "resume: the drop-in is back, the rule is gone" "agent_alice agent_bob " "$(active)$(denied)"
is  "resume: with its content" "deploy ALL=(agent_alice) NOPASSWD: ALL" "$(cat "$D/agent_alice")"
is  "resume: the note is lifted" 1 "$(ls "$D" | grep -c '^agent_alice\.paused\.lifted-')"
run bin/subdo-resume agent_alice
has "resume twice: says so" "is not paused" "$out"
chmod 0440 "$D/agent_alice"
run bin/agent-doctor --no-color agent_alice
has "doctor: finds the drop-in" "sudoers: /etc/sudoers.d/agent_alice (mode=440)" "$out"
run bin/subdo-pause alice
is  "pause: the bare name still works" "agent_bob " "$(active)"

reset; rule agent-alice agent_alice
run bin/subdo-pause agent_alice
is  "legacy name: paused" "0 " "$rc $(active)"
run bin/subdo-pause --list
has "legacy name: listed" "paused: agent_alice" "$out"
run bin/subdo-resume agent_alice
is  "legacy name: resumed" "0 agent-alice " "$rc $(active)"
chmod 0440 "$D/agent-alice"
run bin/agent-doctor --no-color agent_alice
has "legacy name: doctor finds it" "sudoers: /etc/sudoers.d/agent-alice (mode=440)" "$out"

reset; rule agent-alice agent_alice; rule agent_alice agent_alice
run bin/subdo-pause agent_alice
is  "both names: both paused" "0 " "$rc $(active)"
run bin/subdo-resume agent_alice
is  "both names: both resumed" "0 agent-alice agent_alice " "$rc $(active)"

reset; rule alice alice; rule agent_alice agent_alice; rule agent-alice agent_alice
run bin/subdo-pause alice
is  "plain user: only its own drop-in" "0 agent-alice agent_alice " "$rc $(active)"
run bin/subdo-resume alice
is  "plain user: resumed" "0 agent-alice agent_alice alice " "$rc $(active)"

reset; rule agent-alice alice   # new-agent.sh alice, with the legacy file there
run bin/subdo-pause agent_alice
is  "legacy name for the plain user: not agent_alice's" "0 agent-alice agent_alice " "$rc $(active)$(denied)"
run bin/subdo-pause alice
is  "legacy name for the plain user: paused as alice" "0 " "$rc $(active)"

reset; rule agent-alice AGENTS
run bin/subdo-pause agent_alice
is  "legacy name with an alias: paused by the rule alone" "0 agent-alice agent_alice " "$rc $(active)$(denied)"
rm -f "$D"/zz*; mv "$D/agent-alice" "$D/agent-alice.disabled"; echo then > "$D/agent-alice.paused.txt"
run bin/subdo-resume agent_alice
is  "legacy name with an alias, paused by an earlier version: stays off, exits 1" "1 " "$rc $(active)"
has "legacy name with an alias, paused by an earlier version: says what to do" "sudo mv /etc/sudoers.d/agent-alice.disabled" "$out"
is  "legacy name with an alias, paused by an earlier version: keeps the note" then "$(cat "$D/agent-alice.paused.txt")"
reset; rule agent-alice.disabled agent_alice; echo then > "$D/agent-alice.paused.txt"
run bin/subdo-resume agent_alice
is  "legacy name, paused by an earlier version: resumed" "0 agent-alice " "$rc $(active)"
reset; rule agent_alice.disabled agent_alice
run bin/subdo-resume agent_alice
is  "switched off by hand: stays off" "1 " "$rc $(active)"
run bin/subdo-pause --list
has "switched off by hand: is not listed as paused" "no agents paused" "$out"
rule agent_alice agent_alice
run bin/subdo-pause agent_alice
is  "switched off by hand, next to an active one: the rule alone, both stay" "0 agent_alice agent_alice yes" "$rc $(active)$(denied)$([[ -f $D/agent_alice.disabled ]] && echo yes || echo no)"

# agent_alice and a user called agent-alice, whose drop-in has the legacy name.
reset; rule agent_alice agent_alice; rule agent-alice agent-alice
run bin/subdo-pause agent_alice
is  "agent-alice next to agent_alice: pausing agent_alice" "0 agent-alice " "$rc $(active)"
run bin/subdo-resume agent_alice
is  "agent-alice next to agent_alice: resuming agent_alice" "0 agent-alice agent_alice " "$rc $(active)"
run bin/subdo-pause agent-alice
is  "agent-alice next to agent_alice: pausing agent-alice" "0 agent_alice " "$rc $(active)"
run bin/subdo-resume agent_alice
is  "agent-alice next to agent_alice: resuming the other one" "0 agent_alice " "$rc $(active)"
run bin/subdo-pause agent_alice
run bin/subdo-resume agent-alice
is  "agent-alice next to agent_alice: resuming agent-alice" "0 agent-alice " "$rc $(active)"

# Other ways to name the agent in a rule. In here it has the uid and gid 1000.
for spec in '#1000' '"agent_alice"' '#1000 : ALL'; do
  reset; rule agent-alice "$spec"
  run bin/subdo-pause agent_alice
  is  "legacy name, rule for ($spec): paused" "0 " "$rc $(active)"
  run bin/subdo-resume agent_alice
  is  "legacy name, rule for ($spec): resumed" "0 agent-alice " "$rc $(active)"
done
for spec in '%alices' '%#1000' 'agent_bob, #1000 : ALL' '#1' '%wheel' '%#1' '"agent_bob"'; do
  reset; rule agent-alice "$spec"
  run bin/subdo-pause agent_alice
  is  "legacy name, rule for ($spec): left alone" "0 agent-alice agent_alice " "$rc $(active)$(denied)"
done

reset; rule agent-alice somebody
run bin/subdo-pause agent_alice
is  "legacy name for another user: left alone" "0 agent-alice agent_alice " "$rc $(active)$(denied)"
reset; printf '# (agent_alice)\ndeploy ALL=(somebody) NOPASSWD: ALL  # not (agent_alice)\n' > "$D/agent-alice"
run bin/subdo-pause agent_alice
is  "legacy name: a comment is not a rule" "0 agent-alice agent_alice " "$rc $(active)$(denied)"
reset; printf 'Runas_Alias MINE = agent_bob, \\\n  agent_alice\ndeploy ALL=(MINE) NOPASSWD: ALL\n' > "$D/agent-alice"
run bin/subdo-pause agent_alice
is  "legacy name, alias that names the agent: paused by the rule alone" "0 agent-alice agent_alice " "$rc $(active)$(denied)"
reset; printf 'Runas_Alias MINE = agent-alice\ndeploy ALL=(MINE) NOPASSWD: ALL\n' > "$D/agent-alice"
run bin/subdo-pause agent_alice
is  "legacy name, alias that names someone else: left alone" "0 agent-alice agent_alice " "$rc $(active)$(denied)"

# Running the bootstrap again while the agent is paused writes a new file.
reset; rule agent_alice agent_alice
run bin/subdo-pause agent_alice
printf 'newer ALL=(agent_alice) NOPASSWD: ALL\n' > "$D/agent_alice"
run bin/subdo-pause --list
is  "active again: still paused by the rule" "agent_alice paused: agent_alice" "$(denied)$(cut -d' ' -f1-2 <<<"$out")"
run bin/subdo-resume agent_alice
has "active again: resume keeps the newer file" "newer" "$(cat "$D/agent_alice")"
run bin/subdo-pause agent_alice
is  "active again: pause does pause, by the rule" "0 agent_alice agent_alice " "$rc $(active)$(denied)"
has "active again: the newer rule is kept" "newer" "$(cat "$D/agent_alice")"
reset; rule agent_alice agent_alice; old="$(cat "$D/agent_alice")"
run bin/subdo-pause agent_alice
printf 'newer ALL=(agent_alice) NOPASSWD: ALL\n' > "$D/agent_alice"
run bin/subdo-pause agent_alice
is  "active again, paused again: still paused, and neither rule is lost" "0 agent_alice $old newer" "$rc $(denied)$(cat "$D/agent_alice.disabled") $(cut -d' ' -f1 "$D/agent_alice")"

# Paused by an earlier version, which only renamed the file.
reset; rule agent_alice.disabled agent_alice; echo then > "$D/agent_alice.paused.txt"; rule agent_alice agent_alice
run bin/subdo-pause --list
has "old pause, active again: --list says so" "NOT in effect" "$out"
old="$(cat "$D/agent_alice.disabled")"; printf 'newer ALL=(agent_alice) NOPASSWD: ALL\n' > "$D/agent_alice"
run bin/subdo-pause agent_alice --reason again
is  "old pause, active again: paused by the rule, and neither rule is lost" "0 agent_alice $old newer" "$rc $(denied)$(cat "$D/agent_alice.disabled") $(cut -d' ' -f1 "$D/agent_alice")"
has "old pause, active again: the note is the new one" "again" "$(cat "$D/agent_alice.paused.txt")"
rm -f "$D/agent_alice" "$D"/zz*
run bin/subdo-pause agent_alice
is  "old pause: pausing again adds the rule" "0 agent_alice " "$rc $(denied)"
run bin/subdo-resume agent_alice
is  "old pause: resumed" "0 agent_alice " "$rc $(active)$(denied)"

reset; rule agent_alice agent_alice; echo 'boss (agent_alice) NOPASSWD: ALL' > /etc/still
printf 'boss:x:7:7::/:/bin/sh\n' >> /etc/passwd
run bin/subdo-pause agent_alice
is  "someone can still get in: exits 1, paused all the same" "1 agent_alice " "$rc $(denied)"
has "someone can still get in: names them" "sudo still lets these users in: boss" "$out"

# Rules that sudo reads after ours, as sudo -l shows them: any command counts.
later() {  # later WANT-RC RULE
  reset; rule agent_alice agent_alice; echo "boss $2" > /etc/still
  run bin/subdo-pause agent_alice
  is "a later rule $2: exits $1" "$1 agent_alice " "$rc $(denied)"
}
later 1 '(agent_alice) NOPASSWD: /usr/bin/id'
later 1 '(ALL) NOPASSWD: /usr/bin/id'
later 1 '(ALL : ALL) NOPASSWD: ALL, !/bin/sh'
later 1 '(root, Agent_Alice) /usr/bin/id'
later 1 '(#1000) !/bin/sh, /usr/bin/id'
later 1 '(%alices) /usr/bin/id'
later 1 '(+netgroup) /usr/bin/id'
later 1 '(ALL, !root) /usr/bin/id'
later 1 'something that nobody understands'
later 0 '(root) NOPASSWD: ALL'
for v in agent_alice '\#1000' ALL '"agent_alice"'; do
  reset; rule agent_alice agent_alice; echo 'boss (root) NOPASSWD: /usr/bin/id' > /etc/still; echo "runas_default=$v" > /etc/preset
  run bin/subdo-pause agent_alice; is "a later rule, runas_default=$v: exits 1" 1 "$rc"
done
reset; rule agent_alice agent_alice; echo 'boss (root) NOPASSWD: /usr/bin/id' > /etc/still; echo "runas_default=root" > /etc/preset
run bin/subdo-pause agent_alice; is "a later rule, runas_default=root: exits 0" 0 "$rc"
echo 'twin:x:1000:9::/:/bin/sh' >> /etc/passwd; printf 'twins:x:9:\n' >> /etc/group
later 1 '(twin) /usr/bin/id'
later 1 '(%twins) /usr/bin/id'
later 1 '(ALL, !twin) /usr/bin/id'
later 0 '(ALL, !#1000) /usr/bin/id'
sed -i '/^twin:/d' /etc/passwd
later 0 '(agent_bob, %wheel, #1001 : ALL) ALL'
later 0 '(ALL, !agent_alice) ALL'
later 0 '(agent_alice) NOPASSWD: !/bin/sh, !/bin/bash'
reset; rule agent_alice agent_alice; touch /etc/no-list
run bin/subdo-pause agent_alice
is  "sudo shows nothing: exits 1, paused all the same" "1 agent_alice " "$rc $(denied)"
has "sudo shows nothing: says so" "cannot tell whether sudo still lets these users in: boss" "$out"

# A file is renamed only if all its rules are for this agent.
printf 'admin:x:8:8::/:/bin/sh\n' >> /etc/passwd
reset; printf 'admin ALL=(ALL:ALL) NOPASSWD: ALL\n' > "$D/admin"
run bin/subdo-pause admin
is  "an administrator's own file: kept" "0 admin admin " "$rc $(active)$(denied)"
has "an administrator's own file: says so" "kept   : /etc/sudoers.d/admin" "$out"
run bin/subdo-resume admin
is  "an administrator's own file: resumed" "0 admin " "$rc $(active)$(denied)"
file() {  # file WANT-ACTIVE DESC LINES
  reset; printf "$3\n" > "$D/agent_alice"
  run bin/subdo-pause agent_alice
  is "$2: $([[ -n "$1" ]] && echo kept || echo renamed)" "0 $1agent_alice " "$rc $(active)$(denied)"
}
a='deploy ALL=(agent_alice) NOPASSWD: ALL'
file ''             "two rules for this agent"   "$a\n# a note\n%%ops ALL = (agent_alice : ALL) NOPASSWD: SETENV: /bin/a, /bin/b"
file 'agent_alice ' "a rule for another agent"   "$a\ndeploy ALL=(agent_bob) NOPASSWD: ALL"
file 'agent_alice ' "both agents in one rule"    "deploy ALL=(agent_alice, agent_bob) NOPASSWD: ALL"
file 'agent_alice ' "a second part for root"     "deploy ALL=(agent_alice) /bin/a, (root) /bin/b"
file 'agent_alice ' "a first part for root"      "deploy ALL=/bin/a, (agent_alice) /bin/b"
file 'agent_alice ' "a second host for root"     "deploy h1=(agent_alice) ALL : h2=ALL"
file 'agent_alice ' "a rule over two lines"      "$a\ndeploy ALL=(agent_alice) /bin/a, \\\\\n (root) /bin/b"
file 'agent_alice ' "a Defaults line"            "Defaults:admin !authenticate\n$a"
file 'agent_alice ' "an include"                 "$a\n#include /etc/sudoers.d/agents"

reset; rule agents agent_alice
run bin/subdo-pause agent_alice
is  "only the shared file: paused" "0 agents agent_alice " "$rc $(active)$(denied)"
run bin/subdo-pause agent_alice
has "only the shared file: twice" "already paused" "$out"
run bin/subdo-resume agent_alice
is  "only the shared file: resumed" "0 agents " "$rc $(active)$(denied)"

reset; rule agent_alice agent_alice; touch /etc/visudo-fails
run bin/subdo-pause agent_alice
is  "visudo refuses: rolled back" "1 agent_alice " "$rc $(ls "$D" | tr '\n' ' ')"

reset; rule agents agent_bob; rule alice_backup somebody
run bin/subdo-pause agent_carla
is  "no drop-in: exits 1" 1 "$rc"
has "no drop-in: names the file" "/etc/sudoers.d/agent_carla" "$out"
run bin/subdo-pause alice_backup
is  "a file with rules for someone else is left alone" "1 agents alice_backup " "$rc $(active)"
for name in ../sudoers agent_alice.disabled "a b" "" 1000 1003 0; do
  run bin/subdo-pause "$name"
  is "refuses the name '$name'" "2 agents alice_backup " "$rc $(active)"
done

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
