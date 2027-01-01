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
source test/throwaway.sh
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
can() { as "$1" sudo -n "${@:3}" -u "$2" /usr/bin/id -un >/dev/null 2>&1 && echo yes || echo no; }

for u in deploy other; do useradd -m "$u"; done
A=agent_alice; H=/home/$A
run new "$A" --operator deploy
is "bootstrap: exits 0" 0 "$rc"
is "bootstrap: everything in the home is the agent's" "" "$(find "$H" ! -user "$A")"
has "bootstrap: the settings are there" 'export AGENT_NAME="alice"' "$(cat "$H/.profile")"
has "bootstrap: and the rest of the template's .profile" '.agent_last_run' "$(cat "$H/.profile")"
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
  mode=644; if [[ "$f" == prompt:* ]]; then mode=600; fi
  is "agent-set ${f%%:*}: the agent has the text" "0 text $i $A $mode" "$rc $(as "$A" cat "$H/${f#*:}") $(stat -c '%U %a' "$H/${f#*:}")"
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

# A folder of the template is not open to the group, whatever umask pam sets.
as "$A" rm -rf "$H/bin"; run new "$A" --operator deploy
is "bootstrap: ~/bin is not writable for others" 755 "$(stat -c %a "$H/bin")"
# find fails if the agent deletes a file while it looks.
mkdir /tmp/stub; printf '#!/bin/sh\n/usr/bin/find "$@"\ncase "$*" in *xdev*) exit 1 ;; esac\n' > /tmp/stub/find; chmod +x /tmp/stub/find
PATH="/tmp/stub:$PATH" run new "$A" --operator deploy
is "bootstrap: a file that vanishes does not stop it" 0 "$rc"
rm -r /tmp/stub

run agent-export "$A" /tmp/snap.tar.gz
canary; trap_ .subdo-snapshot.last-restored.json; trap_ .plan
run agent-import "$A" /tmp/snap.tar.gz --force
same "agent-import"
is "agent-import: restores the file, as the agent's" "0 kept $A" "$rc $(as "$A" cat "$H/.plan" 2>&1) $(stat -c %U "$H/.plan")"
is "agent-import: everything in the home is the agent's" "" "$(find "$H" ! -user "$A")"

# --- reading through links -------------------------------------------------
# The same names, now read: nothing of root's file may come out.
SECRET=only-root-reads-this
secret() { rm -f "$S"; printf '%s\n' "$SECRET" "export AGENT_MODEL=$SECRET" "export AGENT_ROLE=$SECRET" "export AGENT_NAME=$SECRET" > "$S"; chmod 600 "$S"; }
hides()  { if [[ "$2" == *"$SECRET"* ]]; then bad "$1" "shows root's file"; else ok "$1"; fi; }
names=(.profile .plan .project .pu_prompt AGENTS.md .agent_last_run)
as "$A" sh -c 'cd && rm -rf /tmp/keep && mkdir /tmp/keep && cp -a . /tmp/keep/'
secret; for f in "${names[@]}"; do as "$A" rm -f "$H/$f"; trap_ "$f"; done
for c in agent-finger agent-card agent-id "agent-doctor --no-color"; do
  run $c "$A"; hides "${c%% *}, links to root's file" "$out"
done
run agent-list --only "$A"; hides "agent-list, links to root's file" "$out"
run agent-list --only "$A" --quiet; hides "agent-list --quiet, links to root's file" "$out"
run agent-export "$A" /tmp/links.tar.gz
hides "agent-export, links to root's file" "$out $(tar -xzOf /tmp/links.tar.gz 2>&1)"
is "agent-export: a link stays a link" "$S" "$(tar -tvzf /tmp/links.tar.gz | sed -n 's/.* \.plan -> //p')"

# A linked directory on the way to an --extra file.
mkdir -p /etc/subdo-dir; echo "$SECRET" > /etc/subdo-dir/file; chmod 600 /etc/subdo-dir/file
as "$A" ln -sfn /etc/subdo-dir "$H/notes"
run agent-export "$A" /tmp/links.tar.gz --extra notes/file
hides "agent-export --extra, below a linked directory" "$out $(tar -xzOf /tmp/links.tar.gz 2>&1)"
is "agent-export: a file the agent cannot read stops it" 1 "$rc"
as "$A" rm "$H/notes"; rm -rf /etc/subdo-dir

# A snapshot with a link in the place of its manifest.
mkdir /tmp/forged; ln -s "$S" /tmp/forged/.subdo-snapshot.manifest.json
tar -czf /tmp/forged.tar.gz -C /tmp/forged .subdo-snapshot.manifest.json
run agent-import "$A" /tmp/forged.tar.gz --force
hides "agent-import, a link as the manifest" "$out $(as "$A" cat "$H/.subdo-snapshot.last-restored.json" 2>&1)"

is "agent-import, a link as the manifest: refused" "yes" "$( ((rc)) && echo yes || echo no)"
rm /tmp/forged/.subdo-snapshot.manifest.json
cp /bin/true /tmp/forged/tool; chmod 4755 /tmp/forged/tool
printf '{"path": "tool", "sha256": "%s", "size": 1}\n' "$(sha256sum < /tmp/forged/tool | cut -d' ' -f1)" > /tmp/forged/.subdo-snapshot.manifest.json
tar -czf /tmp/forged.tar.gz -C /tmp/forged .subdo-snapshot.manifest.json tool
run agent-import "$A" /tmp/forged.tar.gz --force
is "agent-import: no setuid file" "0 $A 755" "$rc $(stat -c '%U %a' "$H/tool" 2>&1)"
as "$A" rm -f "$H/tool"
cp /bin/true /tmp/forged/more; mkdir /tmp/forged/bin; cp /bin/true /tmp/forged/bin/more
tar -czf /tmp/forged.tar.gz -C /tmp/forged .subdo-snapshot.manifest.json tool more bin
run agent-import "$A" /tmp/forged.tar.gz --force
is "agent-import: a file that is not in the manifest is named, not restored" "0 2 yes no" "$rc $(grep -c 'NOT IN THE MANIFEST.*more' <<<"$out") $([[ -e "$H/tool" ]] && echo yes) $([[ -e "$H/more" || -e "$H/bin/more" ]] && echo yes || echo no)"
as "$A" rm -f "$H/tool"
printf '{"files": []}\n' > /tmp/forged/.subdo-snapshot.manifest.json
tar -czf /tmp/forged.tar.gz -C /tmp/forged .subdo-snapshot.manifest.json tool
run agent-import "$A" /tmp/forged.tar.gz --force
is "agent-import: a manifest that names no file is refused" "1 no" "$rc $([[ -e "$H/tool" ]] && echo yes || echo no)"

# The agent swaps the files of its snapshot for links while they are restored.
# It made the snapshot, so "./" in it has its owner and is open to all.
rm -f /tmp/stop
as "$A" sh -c 'mkdir -m 777 /tmp/swap && cd /tmp/swap && mkdir d && chmod 777 d && {
  printf "{\n  \"files\": [\n"
  for n in $(seq 150); do
    echo "mine $n" > d/f$n
    printf "    {\n      \"path\": \"d/f$n\",\n      \"sha256\": \"%s\"\n    },\n" "$(sha256sum d/f$n | cut -d" " -f1)"
  done
  printf "  ]\n}\n"; } > .subdo-snapshot.manifest.json && tar -czf /tmp/swap.tar.gz .'
as "$A" sh -c 'h="$1"; while [ ! -e /tmp/stop ]; do
  set -- "$h"/d/f*; [ -e "$1" ] || continue
  for d in /tmp/tmp.*/d /tmp/tmp.*/*/d; do
    [ -d "$d" ] || continue
    for n in $(seq 150); do [ -L "$d/f$n" ] || ln -sf "$0" "$d/f$n"; done
  done
done 2>/dev/null' "$S" "$H" & swapper=$!
run agent-import "$A" /tmp/swap.tar.gz --force
touch /tmp/stop; wait "$swapper"
is "agent-import: checks the snapshot" yes "$(grep -q '150 ok / 0 mismatched' <<<"$out" && echo yes || echo no)"
is "agent-import, swapped for links meanwhile: no file has root's text" 0 "$(grep -lr "$SECRET" "$H/d" | wc -l)"
is "agent-import, swapped for links meanwhile: the agent's files are there" "0 150" "$rc $(grep -l '^mine' "$H"/d/* | wc -l)"
is "agent-import: leaves nothing in /tmp" "" "$(ls -d /tmp/tmp.* 2>/dev/null)"
printf '{\n"path": "../../../etc/passwd",\n"sha256": "0"\n}\n' > /tmp/swap/.subdo-snapshot.manifest.json
rm /tmp/swap.tar.gz; tar -czf /tmp/swap.tar.gz -C /tmp/swap .subdo-snapshot.manifest.json
run agent-import "$A" /tmp/swap.tar.gz --verify-only
is "agent-import: a path outside the snapshot is refused, unread" "1 yes" "$rc $(grep -q 'outside the snapshot' <<<"$out" && ! grep -q got <<<"$out" && echo yes || echo no)"
rm -rf /tmp/swap /tmp/swap.tar.gz /tmp/stop "$H/d"

# The same commands with the agent's own files.
for f in "${names[@]}"; do as "$A" rm -f "$H/$f"; done
as "$A" cp -a /tmp/keep/. "$H/"; rm -rf /tmp/keep /tmp/forged
as "$A" sh -c 'cd && echo "a plan
line two" > .plan; echo "a project" > .project; echo "a prompt" > .pu_prompt; echo "a rule" > AGENTS.md
  date -Iseconds > .agent_last_run; mkdir -p bin notes; echo "a note" > notes/file
  printf "#!/bin/sh\n# counts the words\n" > bin/count; chmod +x bin/count'
agent-set "$A" --force-self model=m9 >/dev/null 2>&1
run agent-finger "$A"
is "agent-finger: shows the files" 5 "$(grep -cE '^ *(a plan|line two|a prompt|a rule)$|^Last subdo invocation: 20' <<<"$out")"
run agent-card "$A"
has "agent-card: the project" '"description":"a project"' "$out"
has "agent-card: a tool with its comment" '"name":"count","description":"counts the words"' "$out"
run agent-list --only "$A"
has "agent-list: the first line of the plan" " a plan" "$out"
run agent-id "$A"
has "agent-id: the settings" 'AGENT_MODEL="m9"' "$out"
has "agent-id: the tools" "  count" "$out"
run agent-doctor --no-color "$A"
has "agent-doctor: reads the name" 'AGENT_NAME="alice"' "$out"
cp -p "$H/.profile" /tmp/profile
sed -i '/^export AGENT_BACKEND=/d' "$H/.profile"; run agent-doctor --no-color "$A"
has "agent-doctor: no backend: says so" "AGENT_BACKEND not set" "$out"
sed -i '/^export AGENT_NAME=/d' "$H/.profile"; run agent-doctor --no-color "$A"
has "agent-doctor: no name: says so" "AGENT_NAME not set" "$out"
has "agent-doctor: no name: goes on to the end" "sudoers:" "$out"
cp -p /tmp/profile "$H/.profile"
run agent-export "$A" /tmp/snap2.tar.gz --extra notes/file
is "agent-export: exits 0" 0 "$rc"
m="$(tar -xzOf /tmp/snap2.tar.gz .subdo-snapshot.manifest.json)"
has "agent-export: the manifest has the model" '"agent_model": "m9"' "$m"
is "agent-export: the manifest has the files" 5 "$(grep -cE '"path": "(\.plan|\.project|AGENTS\.md|bin/count|notes/file)"' <<<"$m")"
run agent-import "$A" /tmp/snap2.tar.gz --verify-only
is "agent-export: agent-import accepts it" 0 "$rc"
is "agent-export: the owner and mode are kept" "$A 755" "$(mkdir /tmp/x && tar -xpzf /tmp/snap2.tar.gz -C /tmp/x && stat -c '%U %a' /tmp/x/bin/count; rm -rf /tmp/x)"

# --- what others see of an agent -------------------------------------------
# deploy has a rule for the agent, other has none; the home is closed to both.
cd /tmp; tools="$OLDPWD/bin"
echo "deploy ALL=($A) NOPASSWD: ALL" > "$D/$A"; chmod 440 "$D/$A"
run as deploy "$tools/subdo" --list
has "subdo --list, by an operator" "$A	$H" "$out"
is "subdo --list, by an operator: no ordinary users" "" "$(grep -E '^(deploy|other)' <<<"$out")"
run as deploy "$tools/agent-finger" "$A"
is "agent-finger, by an operator: shows the files" 5 "$(grep -cE '^ *(a plan|line two|a prompt|a rule)$|^Last subdo invocation: 20' <<<"$out")"
run as deploy "$tools/agent-id" "$A"
has "agent-id, by an operator: the settings" 'AGENT_MODEL="m9"' "$out"
has "agent-id, by an operator: the tools" "  count" "$out"
run as deploy "$tools/agent-card" "$A"
has "agent-card, by an operator" '"name":"count","description":"counts the words"' "$out"
run as deploy env PATH="$PATH" "$tools/agent-list" --only "$A"
has "agent-list, by an operator" " a plan" "$out"
run as deploy env PATH="$PATH" "$tools/agent-doctor" --no-color "$A"
has "agent-doctor, by an operator" 'AGENT_NAME="alice"' "$out"
run as deploy "$tools/agent-export" "$A" /tmp/by-deploy.tar.gz
is "agent-export, by an operator" "0 deploy 600 6" "$rc $(stat -c '%U %a' /tmp/by-deploy.tar.gz) $(tar -tzf /tmp/by-deploy.tar.gz | grep -cE '^(\.plan|\.project|\.profile|\.pu_prompt|AGENTS\.md|bin/count)$')"
is "agent-export, by root: only root can read it" 600 "$(stat -c %a /tmp/snap2.tar.gz)"
run as other "$tools/agent-export" "$A" /tmp/by-other.tar.gz
is "agent-export, by someone else: refused, and says why" "1 yes no" "$rc $(grep -q "cannot read $H" <<<"$out" && echo yes || echo no) $([[ -e /tmp/by-other.tar.gz ]] && echo yes || echo no)"
all=""; for c in finger id card; do run as other "$tools/agent-$c" "$A"; all+="$out"; done
is "agent-finger, agent-id, agent-card, by someone else: nothing" "" "$(grep -E 'a prompt|a plan|a rule|m9|count' <<<"$all")"
# Refused is not the same as missing.
no="cannot read the home"
run as other "$tools/agent-finger" "$A"
is "agent-finger, refused: says so, not that there is no plan" "yes 0" "$(grep -q "$no" <<<"$out" && echo yes || echo no) $(grep -ci 'no plan' <<<"$out")"
run as other "$tools/agent-id" "$A"
is "agent-id, refused: says so, not that there is nothing" "yes 0" "$(grep -q "$no" <<<"$out" && echo yes || echo no) $(grep -cE 'none — no AGENT|empty — agent' <<<"$out")"
has "agent-id --json, refused: the tools are not known" '"tools":null,' "$(as other "$tools/agent-id" --json "$A" 2>/dev/null)"
run as other "$tools/agent-card" "$A"; has "agent-card, refused: says so" "$no" "$out"
run as other env PATH="$PATH" "$tools/agent-list" --only "$A"
is "agent-list, refused: says so, not that it never ran" "yes 0" "$(grep -q "$no" <<<"$out" && echo yes || echo no) $(grep -cE 'never|no .plan' <<<"$out")"
run as other env PATH="$PATH" "$tools/agent-doctor" --no-color "$A"
is "agent-doctor, refused: says so, not that .profile is missing" "yes 0" "$(grep -q "$no" <<<"$out" && echo yes || echo no) $(grep -c 'profile missing' <<<"$out")"

# An open home with closed files, as on a Mac before the bootstrap runs again.
chmod 755 "$H"; as "$A" chmod 600 "$H/.profile" "$H/.pu_prompt"; rm -f /tmp/by-deploy.tar.gz
run as deploy "$tools/agent-finger" "$A"; has "open home, closed files: agent-finger, by an operator" "a prompt" "$out"
run as deploy "$tools/agent-id" "$A"; has "open home, closed files: agent-id, by an operator" 'AGENT_MODEL="m9"' "$out"
run as deploy "$tools/agent-export" "$A" /tmp/by-deploy.tar.gz
is "open home, closed files: agent-export, by an operator" "0 6" "$rc $(tar -tzf /tmp/by-deploy.tar.gz | grep -cE '^(\.plan|\.project|\.profile|\.pu_prompt|AGENTS\.md|bin/count)$')"
run as other "$tools/agent-export" "$A" /tmp/by-other.tar.gz
is "open home, closed files: agent-export, by someone else: refused" "1 yes no" "$rc $(grep -q "cannot read $H" <<<"$out" && echo yes || echo no) $([[ -e /tmp/by-other.tar.gz ]] && echo yes || echo no)"
run as other "$tools/agent-id" "$A"; has "open home, closed files: agent-id, by someone else: says so" "$no" "$out"
chmod 700 "$H"

# An output file from before, open to others.
as deploy sh -c 'echo old > /tmp/by-deploy.tar.gz; chmod 644 /tmp/by-deploy.tar.gz'; exec 7< /tmp/by-deploy.tar.gz
run as deploy "$tools/agent-export" "$A" /tmp/by-deploy.tar.gz
is "agent-export, the file exists: closed now, and who had it open sees nothing new" "0 600 old yes" "$rc $(stat -c %a /tmp/by-deploy.tar.gz) $(head -c 3 <&7) $(tar -tzf /tmp/by-deploy.tar.gz | grep -x .plan >/dev/null && echo yes || echo no)"
exec 7<&-
run agent-export "$A" /dev/null
is "agent-export to /dev/null: does not put a file in its place" "0 yes" "$rc $([[ -c /dev/null ]] && echo yes || echo no)"
is "agent-export leaves no temporary file" "" "$(ls -A /tmp | grep '^\.agent-export' || true)"

# The heartbeat: the agent can put anything in the place of its file.
beat() {   # through a file: a command that hangs would hold a pipe open
  timeout 25 sudo -H -u "$1" -- env PATH="${2:-}$PATH" bash "$tools/../examples/25_heartbeat.sh" > /tmp/beat 2>&1 </dev/null
  grep -a "	$A	" /tmp/beat | cut -c1-60 | cut -f1,3
}
is "heartbeat, by an operator" OK "$(beat deploy | cut -f1)"
as "$A" sh -c 'cp ~/.agent_last_run ~/last; rm ~/.agent_last_run; mkfifo ~/.agent_last_run'
is "heartbeat, a named pipe: goes on" "STALE	never ran" "$(beat deploy)"
as "$A" ln -sfn /dev/zero "$H/.agent_last_run"
is "heartbeat, a link to /dev/zero: goes on" "STALE	never ran" "$(beat deploy)"
as "$A" sh -c 'rm ~/.agent_last_run; head -c 3000000 /dev/zero | tr "\0" x > ~/.agent_last_run'
is "heartbeat, a big file: only its start" "WARN	unparseable timestamp" "$(beat deploy)"
as "$A" sh -c 'rm ~/.agent_last_run; printf "%s (\033]0;title\007)\n" "$(date -Iseconds)" > ~/.agent_last_run'
is "heartbeat, control characters: not shown" "OK 0" "$(beat deploy | cut -f1) $(LC_ALL=C grep -c $'[\033\007]' /tmp/beat)"
as "$A" sh -c 'printf "2020-01-01 (\033]0;title\007)\n" > ~/.agent_last_run'
is "heartbeat, control characters in an old time: not shown" "STALE 0" "$(beat deploy | cut -f1) $(LC_ALL=C grep -c $'[\033\007]' /tmp/beat)"
as "$A" sh -c 'mv ~/last ~/.agent_last_run'
is "heartbeat, refused: does not say that it never ran" "UNKNOWN" "$(beat other | cut -f1)"
mkdir /tmp/slow; printf '#!/bin/sh\nexec sleep 60\n' > /tmp/slow/sudo; chmod -R 755 /tmp/slow
is "heartbeat, no answer: goes on" "UNKNOWN" "$(beat deploy /tmp/slow: | cut -f1)"
rm -r /tmp/slow /tmp/beat

# Control characters in what the agent wrote do not reach the terminal.
ctl() { LC_ALL=C grep -c $'[\033\007]' <<<"$1"; }
as "$A" sh -c 'cp ~/.project ~/project; printf "words\033]0;title\007\n" > ~/.project
  t="$HOME/bin/$(printf "a\"b\033]0;c\007")"; printf "#!/bin/sh\n# does \033[2J things\n" > "$t"; chmod 755 "$t"'
run as deploy "$tools/agent-id" "$A"; is "agent-id: no control characters from the name of a tool" "1 0" "$(grep -c '^  a"b' <<<"$out") $(ctl "$out")"
is "agent-id --json: well-formed with such a name" yes "$(as deploy "$tools/agent-id" --json "$A" 2>/dev/null | python3 -c 'import json,sys; print("yes" if any(t.startswith("a\"b") for t in json.load(sys.stdin)["tools"]) else "no")' 2>&1 | tail -1)"
is "agent-card: well-formed, no control characters" "words]0;title" "$(as deploy "$tools/agent-card" "$A" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["description"])' 2>&1 | tail -1)"
run agent-export "$A" /tmp/ctl.tar.gz; run agent-import "$A" /tmp/ctl.tar.gz --force
is "agent-import: no control characters from the names of files" "yes 0" "$(grep -q '+ bin/a' <<<"$out" && echo yes || echo no) $(ctl "$out")"
as "$A" sh -c 'mv ~/project ~/.project; rm ~/bin/a*b*'; rm /tmp/ctl.tar.gz

# A link to a file that the agent may not read: sudo did not refuse.
echo secret > /root/closed; mkdir -m 755 /tmp/open; echo secret > /tmp/open/closed; chmod 600 /tmp/open/closed
for target in /root/closed /tmp/open/closed; do
  as "$A" sh -c 'mv ~/.profile ~/profile; mv ~/.pu_prompt ~/prompt; ln -s "$1" ~/.profile; ln -s "$1" ~/.pu_prompt' sh "$target"
  run as deploy "$tools/agent-id" "$A"
  is "agent-id, .profile is a link to $target: says why, and shows the tools" "yes 0 1" "$(grep -q 'the agent itself cannot' <<<"$out" && echo yes || echo no) $(grep -c 'sudo refuses' <<<"$out") $(grep -c '^  count$' <<<"$out")"
  run as deploy "$tools/agent-finger" "$A"
  is "agent-finger, .pu_prompt is such a link: says why, and shows the rest" "yes 0 1" "$(grep -q 'the agent itself cannot' <<<"$out" && echo yes || echo no) $(grep -c 'sudo refuses\|secret' <<<"$out") $(grep -c '^  a rule$' <<<"$out")"
  run agent-doctor --no-color "$A"; has "agent-doctor, by root, such a link: says why" "the agent itself cannot" "$out"
  as "$A" sh -c 'mv -f ~/profile ~/.profile; mv -f ~/prompt ~/.pu_prompt'
done
rm -r /root/closed /tmp/open

run env -u USER -u SUDO_USER "$tools/agent-export" "$A" /tmp/nouser.tar.gz
is "agent-export works without USER (cron)" "0 root" "$rc $(tar -xzOf /tmp/nouser.tar.gz .subdo-snapshot.manifest.json | sed -n 's/.*"operator": "\(.*\)".*/\1/p')"
rm -f /tmp/nouser.tar.gz
is "agent-export to /dev/stdout: the snapshot, nothing else" "0 yes" "$(timeout 20 "$tools/agent-export" "$A" /dev/stdout 2>/dev/null | tar -tzf - > /tmp/o 2>/dev/null; echo "${PIPESTATUS[*]}" | tr -d ' ' | sed 's/^0*$/0/') $(grep -qx .plan /tmp/o && echo yes || echo no)"

# Stopped while tar writes, which here takes its time.
mkdir /tmp/slow; printf '#!/bin/sh\ncase " $* " in *" -czf "*) touch /tmp/slow/now; sleep 2;; esac\nexec %s "$@"\n' "$(type -P tar)" > /tmp/slow/tar; chmod 755 /tmp/slow/tar
before="$(ls -A /tmp)"
for sig in TERM INT HUP; do
  rm -f /tmp/slow/now
  python3 -c 'import os,signal,sys
for s in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM): signal.signal(s, signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])' env PATH="/tmp/slow:$PATH" bash "$tools/agent-export" "$A" /tmp/stopped.tar.gz >/dev/null 2>&1 &
  pid=$!; for _ in $(seq 100); do [[ -e /tmp/slow/now ]] && break; sleep 0.1; done
  kill -"$sig" "$pid"; wait "$pid" 2>/dev/null; rc=$?; sleep 3
  is "agent-export stopped by $sig: leaves nothing" "yes" "$( ((rc > 128)) && [[ "$(ls -A /tmp)" == "$before" ]] && echo yes || echo "no: $rc $(diff <(echo "$before") <(ls -A /tmp) | tail -n +2 | xargs)")"
done
rm -r /tmp/slow; rm -f /tmp/.agent-export.* /tmp/o

# A person in the group agents is no agent.
admin=sudo; getent group sudo >/dev/null || admin=wheel
useradd -m -G "agents,$admin" boss; chmod 700 /home/boss
is "subdo --list: not an administrator in the group agents" "$A" "$(as deploy "$tools/subdo" --list | cut -f1 | grep -xE "$A|boss")"
userdel -r boss 2>/dev/null

# By what the bootstrap makes, not by files that people have too.
listed() { "$@" | cut -f1 | grep -xE 'zoe|oldie|agent_old|reader' | xargs; }
(cd "$OLDPWD"; new zoe --operator deploy; new oldie --operator deploy; new agent_old --operator deploy) >/dev/null 2>&1
for u in oldie agent_old; do gpasswd -d "$u" agents >/dev/null; done   # as before that group
useradd -m reader; chmod 755 /home/reader
as reader sh -c 'echo "rules for coding assistants" > ~/AGENTS.md; echo "a holiday" > ~/.plan'
is "subdo --list: agents, new and old, not a person with AGENTS.md and .plan" "agent_old oldie zoe" "$(listed "$tools/subdo" --list)"
is "subdo --list, by an operator: an old agent with a closed home by its name" "agent_old zoe" "$(listed as deploy "$tools/subdo" --list)"
run timeout 120 env PATH="$PATH" "$tools/agent-broadcast" hello
is "agent-broadcast: talks to the agents, not to that person" "1 1 1 0" "$(for u in zoe oldie agent_old reader; do grep -c "^=== $u ===" <<<"$out"; done | xargs)"
for u in zoe oldie agent_old reader; do userdel -r "$u" 2>/dev/null; rm -f "$D/$u"; done
cd "$OLDPWD"; rm -f "$D/$A" /tmp/by-deploy.tar.gz
chmod 644 "$H/.profile"; run agent-export "$A" /tmp/snap3.tar.gz; run agent-import "$A" /tmp/snap3.tar.gz --force
is "agent-import: what can hold a key is for the agent only" "0 600 600 755" "$rc $(stat -c %a "$H/.profile" "$H/.pu_prompt" "$H/bin/count" | xargs)"

# --- the macOS bootstrap, with stand-ins for uname and dscl ----------------
# On a Mac everybody is in the group staff, and so is the agent.
for g in staff wheel; do getent group $g >/dev/null || groupadd $g; done
useradd -N -g staff colleague
mkdir -m 755 /Users /tmp/mac
printf '#!/bin/sh\necho Darwin\n' > /tmp/mac/uname
cat > /tmp/mac/dscl <<'S'
#!/bin/bash
shift; name="${2##*/}"
case "$1 $2 $3" in
  "-read /Groups/"*" GroupMembership") echo "GroupMembership: $(getent group "$name" | cut -d: -f4 | tr , ' ')" ;;
  "-read /Groups/"*)  getent group "$name" >/dev/null ;;
  "-read /Users/"*)   echo "UserShell: /bin/bash" ;;
  "-list /Groups"*)   getent group | awk -F: '{ print $1, $3 }' ;;
  "-list /Users"*)    getent passwd | awk -F: '{ print $1, $3 }' ;;
  "-create /Groups/"*" PrimaryGroupID") groupadd -g "$4" "$name" ;;
  "-create /Users/"*" UniqueID") useradd -M -N -g staff -d "/Users/$name" -s /bin/bash -u "$4" "$name" 2>/dev/null ;;
  "-append /Groups/"*) usermod -aG "$name" "$4" ;;
esac
S
chmod 755 /tmp/mac/*
mac() { PATH="/tmp/mac:$PATH" bash scripts/new-agent-macos.sh agent_mac --operator deploy --no-verify; }
M=/Users/agent_mac
reads() { as "$1" cat "$M/$2" >/dev/null 2>&1 && echo yes || echo no; }
run mac
is "macOS bootstrap: a closed home, and closed files for keys" "0 700 600 600 644 755" "$rc $(stat -c %a $M $M/.profile $M/.pu_prompt $M/AGENTS.md $M/bin | xargs)"
is "macOS bootstrap: a colleague in staff cannot read it" "no no" "$(reads colleague .profile) $(reads colleague .plan)"
# As earlier versions left it.
as agent_mac sh -c 'cd; chmod 750 .; echo KEY=1 > .pu.env; echo notes > notes; mkdir d; echo x > d/.profile
  chmod 644 .profile .pu_prompt .pu.env notes d/.profile; rm .plan; ln -s notes .env'
echo "root's" > "$S"; chmod 644 "$S"; as agent_mac ln -sfn "$S" $M/.pi_prompt
is "macOS, before: a colleague can" "yes yes" "$(reads colleague .profile) $(reads colleague .pu.env)"
run mac
is "macOS bootstrap again: closes the home and the files for keys" "0 700 600 600 600" "$rc $(stat -c %a $M $M/.profile $M/.pu_prompt $M/.pu.env | xargs)"
is "macOS bootstrap again: and says so" 3 "$(grep -c 'closed to others' <<<"$out")"
is "macOS bootstrap again: follows no link, touches nothing else" "644 644 644" "$(stat -c %a "$S" $M/notes $M/d/.profile | xargs)"
is "macOS bootstrap again: a colleague cannot read it" "no no" "$(reads colleague .profile) $(reads colleague .pu.env)"
run mac; is "macOS bootstrap, a third time: nothing left to close" "0 0" "$rc $(grep -c 'closed to others' <<<"$out")"
useradd -N -g staff -G agents -u 501 -d /Users/person person; install -d -m 700 -o person /Users/person
is "macOS, subdo --list: the agent, not a person in the group agents" agent_mac "$(as colleague "$PWD/bin/subdo" --list | cut -f1 | grep -xE 'agent_mac|person')"
userdel person
run env PATH="/tmp/mac:$PWD/bin:$PATH" agent-doctor --no-color agent_mac
has "agent-doctor: a closed home is right" "[ OK ]   mode=700" "$out"
chmod 750 $M; run env PATH="/tmp/mac:$PWD/bin:$PATH" agent-doctor --no-color agent_mac
has "agent-doctor: a home open to staff is not" "[WARN]   mode=750 (expected 700): others can read this home (group staff)" "$out"
has "agent-doctor: says how to close it" "sudo -H -u agent_mac chmod 700 $M" "$out"
rm -rf /Users /tmp/mac "$D/agent_mac"; userdel agent_mac

# --- subdo --list, agent-list, agent-doctor: odd homes ----------------------
useradd -m slow; install -m 644 /tmp/profile /home/slow/.profile; touch /home/slow/.pu_prompt; chmod 755 /home/slow
mkdir -p /tmp/stub; mkfifo /tmp/stub/pipe
# As if the file became a named pipe just before grep opened it.
printf '#!/bin/sh\ncase "$*" in *slow/.profile*) exec cat /tmp/stub/pipe ;; esac\nexec /usr/bin/grep "$@"\n' > /tmp/stub/grep; chmod +x /tmp/stub/grep
PATH="/tmp/stub:$PATH" run timeout 20 subdo --list
is "subdo --list: a named pipe in place of .profile does not stop it" "0 $A" "$rc $(cut -f1 <<<"$out" | grep -x "$A")"
rm -r /tmp/stub; userdel -r slow 2>/dev/null
useradd -m old; useradd -m -G agents old-ie
run agent-doctor --no-color old
has "agent-doctor: the whole name counts" "subdo --list does not see 'old'" "$out"
userdel -r old 2>/dev/null; userdel -r old-ie 2>/dev/null
printf '2026-01-01T00:00:00+00:00\t9\nagent_forged\tnow\t0s\n' > "$H/.agent_last_run"
run agent-list --quiet --only "$A"
is "agent-list --quiet: one row with three fields" "1 3" "$(wc -l <<<"$out") $(head -n1 <<<"$out" | awk -F'\t' '{print NF}')"

# --- a snapshot: every name, and what is not in it --------------------------
odd=$'odd\nna\tme "q" \\n back\\slash \x01\x7f \xc3\xbc'
as "$A" sh -c 'echo odd > "$1"' sh "$H/bin/$odd"; as "$A" ln -s /etc/hostname "$H/bin/link"
as "$A" ln -sfn /root/closed "$H/.pi_prompt"
run agent-export "$A" /tmp/odd.tar.gz --extra not-here
is "agent-export: exits 0" 0 "$rc"
has "agent-export: says what is missing" ".pi_prompt (a link" "$out"
has "agent-export: also what was asked for" "not-here (not there)" "$out"
has "agent-export: and the links" "links     : 1," "$out"
as "$A" rm -f "$H/.pi_prompt" "$H/bin/link" "$H/bin/$odd"
n="$(tar -xzOf /tmp/odd.tar.gz .subdo-snapshot.manifest.json | grep -c '"path"')"
run agent-import "$A" /tmp/odd.tar.gz --verify-only
is "agent-import: checks every file, also with an odd name" "0 yes" "$rc $(grep -q "  $n ok / 0 mismatched" <<<"$out" && echo yes || echo "$out")"
run agent-import "$A" /tmp/odd.tar.gz
is "agent-import: restores that file" odd "$(cat "$H/bin/$odd" 2>&1)"
rm -f "$H/bin/$odd"
run agent-export "$A" /tmp/full.tar.gz; hides_missing="$(grep -c 'not everything' <<<"$out")"
is "agent-export: no such message if all is there" 0 "$hides_missing"
# A file that was changed in the snapshot, and one with an unescaped name as before.
rm -rf /tmp/un; mkdir /tmp/un; tar -C /tmp/un -xzf /tmp/full.tar.gz; echo changed >> /tmp/un/.plan
tar -C /tmp/un -czf /tmp/changed.tar.gz .; run agent-import "$A" /tmp/changed.tar.gz --verify-only
is "agent-import: a changed file is refused" "1 yes" "$rc $(grep -q 'HASH     .plan' <<<"$out" && echo yes || echo "$out")"
rm -rf /tmp/un; mkdir /tmp/un; echo x > '/tmp/un/a "b\t'; h="$(sha256sum < '/tmp/un/a "b\t' | cut -d' ' -f1)"
printf '{\n  "files": [\n    {"path": "%s", "sha256": "%s", "size": 2}\n  ]\n}\n' 'a "b\t' "$h" > /tmp/un/.subdo-snapshot.manifest.json
tar -C /tmp/un -czf /tmp/before.tar.gz .; run agent-import "$A" /tmp/before.tar.gz --verify-only
is "agent-import: a snapshot of an earlier version" "0 yes" "$rc $(grep -q '1 ok / 0' <<<"$out" && echo yes || echo "$out")"
rm -rf /tmp/un

# --- the audit log: a line in it is text, not a command --------------------
install -d -m 755 /tmp/log; install -m 666 /dev/null /tmp/log/audit.jsonl
as deploy sh -c 'cat >> /tmp/log/audit.jsonl' <<'L'
{"t":"2026-12-31T00:00:00$(id -un > /tmp/log/ran)","caller":"deploy","agent":"x","rc":0,"dur":1,"argv":["x"]}
{"t":"2026-12-31T00:00:00`id -un > /tmp/log/ran`","caller":"deploy","agent":"x","rc":0,"dur":1,"argv":["x"]}
L
SUBDO_AUDIT=/tmp/log/audit.jsonl SUBDO_REAL=/bin/true bash examples/22_audit_wrap.sh $'a"}\n{"t":"0$(id -un > /tmp/log/ran)' $'word\033[2J' 2>/dev/null
SUBDO_AUDIT=/tmp/log/audit.jsonl SUBDO_REAL=/bin/true bash examples/22_audit_wrap.sh agent_ok hello 2>/dev/null
run env SUBDO_AUDIT=/tmp/log/audit.jsonl bash bin/agent-log --since 1h
is "agent-log --since: runs nothing from the log" "0 no" "$rc $([[ -e /tmp/log/ran ]] && echo "ran as $(cat /tmp/log/ran)" || echo no)"
has "agent-log --since: shows the calls" "agent_ok hello" "$out"
is "the audit wrapper: each call is one well-formed line" "a}\" x|b\\ c" "$(SUBDO_AUDIT=/tmp/log/two SUBDO_REAL=/bin/true bash examples/22_audit_wrap.sh $'a}"\nx' 'b\ c'; SUBDO_AUDIT=/tmp/log/two SUBDO_REAL=/bin/true bash examples/22_audit_wrap.sh; python3 -c 'import json; print("|".join(sum((json.loads(l)["argv"] for l in open("/tmp/log/two")), [])))' 2>&1 | tail -1)"
is "agent-log: no control characters" 0 "$(LC_ALL=C grep -c $'\033' <<<"$out")"
rm -r /tmp/log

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
is "bootstrap agent_alice: says which rule goes" "0 1" "$rc $(grep -A1 'these rules go' <<<"$out" | grep -cxF "      deploy ALL=($A) NOPASSWD: ALL")"
run new "$A" --operator other
is "bootstrap agent_alice: and nothing if none goes" 0 "$(grep -c 'these rules go' <<<"$out")"
rm -f "$D/$A"; run new agent-alice --operator other
is "bootstrap agent-alice: agent_alice's old drop-in stays, and it says so" "other ALL=($A) NOPASSWD: ALL yes" "$(cat "$D/agent-alice") $(grep -q 'is not only for agent-alice' <<<"$out" && echo yes || echo no)"
is "bootstrap agent-alice: exits not 0" yes "$( ((rc)) && echo yes || echo no)"
printf '# not (alice)\ndeploy ALL=(%s) NOPASSWD: ALL\n' "$A" > "$D/agent-alice"
run new alice --operator other
is "bootstrap alice: a comment is not a rule" "# not (alice)" "$(head -n1 "$D/agent-alice")"
echo 'deploy ALL=(%agents) NOPASSWD: ALL' > "$D/agent-alice"
run new "$A" --operator other
is "bootstrap: a rule for a group is not replaced" 'deploy ALL=(%agents) NOPASSWD: ALL' "$(cat "$D/agent-alice")"
for rules in 'deploy ALL=(%agents) NOPASSWD: ALL' "Defaults:deploy !requiretty|deploy ALL=($A) NOPASSWD: ALL" "Runas_Alias OLD = $A|deploy ALL=(OLD) NOPASSWD: ALL"; do
  rm -f "$D/$A"; tr '|' '\n' <<<"$rules" > "$D/agent-alice"
  run new "$A" --operator other
  is "bootstrap: an old file with '$rules' is marked, and it exits 1" "1 yes yes yes" "$rc $(grep -q "^  ! sudoers: $D/agent-alice stays" <<<"$out" && echo yes || echo no) $(grep -q 'sudo -l -U' <<<"$out" && echo yes || echo no) $(can deploy $A)"
done
rm -f "$D/agent-alice" "$D/alice" "$D/$A"

echo 'admin ALL=(ALL:ALL) NOPASSWD: ALL' > "$D/admin"; chmod 440 "$D/admin"
run new admin --operator admin
is "bootstrap: an administrator's own rule is not replaced" "yes admin ALL=(ALL:ALL) NOPASSWD: ALL" "$( ((rc)) && echo yes || echo no) $(cat "$D/admin")"
is "bootstrap: and works" yes "$(as admin sudo -n id >/dev/null 2>&1 && echo yes || echo no)"
run subdo-pause admin
is "pause: an administrator keeps sudo" "0 yes" "$rc $(as admin sudo -n id >/dev/null 2>&1 && echo yes || echo no)"
run subdo-resume admin; rm -f "$D/admin"
printf '%s\n' "deploy ALL=($A) NOPASSWD: ALL" 'deploy ALL=(agent_bob) NOPASSWD: ALL' > "$D/$A"; chmod 440 "$D/$A"
run new "$A" --operator other
is "bootstrap: a file that is for another agent too is not replaced" "yes 2" "$( ((rc)) && echo yes || echo no) $(grep -c ^deploy "$D/$A")"
run new "$A" --operator deploy
is "bootstrap: with the rule there already: the others are marked, and it exits 1" "1 2 yes" "$rc $(grep -c ^deploy "$D/$A") $(grep -q "^  ! sudoers: $D/$A stays" <<<"$out" && echo yes || echo no)"
rm -f "$D/$A"

# A pause by an earlier version, which only renamed the file, and one of ours.
for f in "$A" agent-alice; do
  rule="deploy ALL=($A) NOPASSWD: ALL"
  echo "$rule" > "$D/$f.disabled"; chmod 440 "$D/$f.disabled"; echo then > "$D/$f.paused.txt"
  run new "$A" --operator deploy
  is "bootstrap, paused by an earlier version ($f): stops, and stays paused" "1 yes no" "$rc $(grep -q "Resume first: sudo subdo-resume $A" <<<"$out" && echo yes || echo no) $(can deploy $A)"
  run bash scripts/new-agent.sh "$A" --no-sudoers
  is "bootstrap --no-sudoers, paused by an earlier version ($f): says so" "0 yes" "$rc $(grep -q "is paused ($D/$f.disabled)" <<<"$out" && echo yes || echo no)"
  run subdo-resume "$A"
  is "resume, paused by an earlier version ($f)" "0 yes" "$rc $(can deploy $A)"
  rm -f "$D/$f"*
done
echo 'deploy ALL=(agent_alice) NOPASSWD: ALL' > "$D/agent-alice.disabled"; echo then > "$D/agent-alice.paused.txt"
run new alice --operator deploy
is "bootstrap: a pause of agent_alice does not stop alice" 0 "$rc"
rm -f "$D"/agent-alice* "$D/alice"

# --- a folder in /etc/skel with the name of a file of the template ----------
mkdir -p /etc/skel/.plan; echo x > /etc/skel/.plan/x; before="$(ls /tmp)"
run new agent_skel --operator deploy
is "bootstrap: a folder in /etc/skel does not stop it, the template's file is used" "0 yes" "$rc $([[ -f /home/agent_skel/.plan ]] && echo yes || echo no)"
is "bootstrap: and /etc/skel stays as it is" x "$(cat /etc/skel/.plan/x)"
run bash scripts/new-agent.sh agent_bad --operator deploy --shell 'a:b' --no-verify
is "bootstrap: useradd fails: leaves nothing in /tmp" "yes" "$( ((rc)) && [[ "$(ls /tmp)" == "$before" ]] && echo yes || echo no)"
rm -r /etc/skel/.plan; userdel -r agent_skel 2>/dev/null; rm -f "$D/agent_skel"

# --- the number of a deleted agent that is still paused --------------------
run new agent_gone --operator deploy; n="$(id -u agent_gone)"
run subdo-pause agent_gone; userdel -r agent_gone 2>/dev/null; rm -f "$D"/agent_gone*
useradd -m -u "$n" -s /bin/bash agent_new
run new agent_new --operator deploy
is "bootstrap: the pause of a deleted agent with the same number is named" "1 yes no" "$rc $(grep -q 'pause of agent_gone refuses agent_new too.*subdo-pause --list' <<<"$out" && echo yes || echo no) $(can deploy agent_new)"
run subdo-resume agent_gone; run new agent_new --operator deploy
is "bootstrap: and works when that is lifted" "0 yes" "$rc $(can deploy agent_new)"
userdel -r agent_new 2>/dev/null; rm -f "$D"/agent_new* "$D"/*gone*

# --- a rule that somebody switched off by hand -----------------------------
useradd -m dora   # and no agent_dora, whom the short name would mean
echo 'dora ALL=(ALL) NOPASSWD: ALL' > "$D/dora.disabled"; chmod 440 "$D/dora.disabled"
isroot() { as dora sudo -n id >/dev/null 2>&1 && echo yes || echo no; }
run subdo-resume dora
is "resume: does not switch on what somebody switched off" "1 no" "$rc $(isroot)"
run subdo-pause dora; run subdo-resume dora
is "resume: nor after a pause" "0 no yes" "$rc $(isroot) $([[ -f $D/dora.disabled ]] && echo yes || echo no)"
echo then > "$D/dora.paused.txt"; run subdo-resume dora
is "resume: nor with a note, if it is not only for the agent" "1 no" "$rc $(isroot)"
rm -f "$D"/dora*

# --- a home, or a .profile, that is something else -------------------------
useradd -m carol; mv /home/carol /home/carol-real; mkdir -m 755 /etc/subdo-dir
ln -s /etc/subdo-dir /home/carol; chown -h carol /home/carol
run new carol --operator deploy
is "bootstrap: a home that is the agent's link is refused" "yes root 755" "$( ((rc)) && echo yes || echo no) $(stat -c '%U %a' /etc/subdo-dir)"
rm /home/carol; rm -rf /etc/subdo-dir; ln -s /home/carol-real /home/carol
run new carol --operator deploy
is "bootstrap: a home that is root's link works" 0 "$rc"
rm -f "$D/carol"
as "$A" mv "$H/.profile" "$H/.profile.keep"; as "$A" mkfifo "$H/.profile"
run timeout 20 agent-set "$A" --force-self model=x
is "agent-set: a pipe as .profile does not hang it" "yes yes" "$( ((rc && rc != 124)) && echo yes || echo no) $(grep -q 'not a regular file' <<<"$out" && echo yes || echo no)"
run timeout 20 bash scripts/new-agent.sh "$A" --operator deploy --shell /bin/bash --no-verify
is "bootstrap: a pipe as .profile does not hang it" yes "$( ((rc && rc != 124)) && echo yes || echo no)"
run timeout 20 agent-finger "$A"; is "agent-finger: nor this" 0 "$rc"
as "$A" rm -f "$H/.profile"; as "$A" mv "$H/.profile.keep" "$H/.profile"
as "$A" sh -c 'cd && cp .plan .plan.keep && printf "a \033]0;title\007plan \302\2331m\n" > .plan'
for c in "agent-finger $A" "agent-list --only $A"; do
  run $c; is "${c%% *}: no control characters" 0 "$(LC_ALL=C grep -c "$(printf '[\033\007]\\|\302\233')" <<<"$out")"
done
as "$A" sh -c 'cd && mv .plan.keep .plan'

# --- subdo-pause -----------------------------------------------------------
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
run subdo-pause "$A"; run subdo-pause "$A"
is "pause twice: still names who gets in, and exits 1" "1 yes" "$rc $(grep -q 'boss' <<<"$out" && echo yes || echo no)"
run subdo-resume "$A"
sed -i '/^boss /d' /etc/sudoers
run subdo-pause "$A"
is "pause: exits 0 when nobody is left" "0 no" "$rc $(can other $A)"
run subdo-resume "$A"
# Rules after ours that do not allow a shell, or not this one.
while IFS= read -r rule; do
  cp -p /etc/sudoers /tmp/sudoers; echo "$rule" >> /etc/sudoers
  run subdo-pause "$A"
  is "pause, later: $rule" "1 yes yes" "$rc $(can other $A) $(grep -q 'lets these users in: other$' <<<"$out" && echo yes || echo no)"
  run subdo-resume "$A"; cp -p /tmp/sudoers /etc/sudoers
done <<EOF
other ALL=($A) NOPASSWD: /usr/bin/id
other ALL=(ALL) NOPASSWD: /usr/bin/id
other ALL=(ALL:ALL) NOPASSWD: ALL, !/bin/sh
other ALL=(#$(id -u $A)) NOPASSWD: /usr/bin/id, !/bin/sh
other ALL=(%$A) NOPASSWD: /usr/bin/id
EOF
cp -p /etc/sudoers /tmp/sudoers
printf '%s\n' "Runas_Alias LATE = agent_bob, $A" 'User_Alias WHO = other' 'Cmnd_Alias WHAT = /usr/bin/id' 'WHO ALL=(LATE) NOPASSWD: WHAT' >> /etc/sudoers
run subdo-pause "$A"
is "pause, later: a rule made of aliases" "1 yes yes" "$rc $(can other $A) $(grep -q 'lets these users in: other$' <<<"$out" && echo yes || echo no)"
run subdo-resume "$A"; cp -p /tmp/sudoers /etc/sudoers
echo 'other ALL=(root, agent_bob) NOPASSWD: ALL' >> /etc/sudoers
run subdo-pause "$A"
is "pause, later: a rule for others only" 0 "$rc"
run subdo-resume "$A"; cp -p /tmp/sudoers /etc/sudoers
run subdo-pause "$(id -u "$A")"
is "pause: a number is refused" "2 yes" "$rc $(can other $A)"
# A rule without a name runs as runas_default, which can be the agent.
nameless() { as other sudo -n /usr/bin/id -un 2>/dev/null; }
printf '%s\n' "Defaults:other runas_default=$A" 'other ALL = NOPASSWD: /usr/bin/id' >> /etc/sudoers
is "before: runas_default lets other in" "$A" "$(nameless)"
run subdo-pause "$A"
is "pause, later: a rule for runas_default" "1 $A yes" "$rc $(nameless) $(grep -q 'lets these users in: other$' <<<"$out" && echo yes || echo no)"
run subdo-resume "$A"; cp -p /tmp/sudoers /etc/sudoers
printf '%s\n' "Defaults:other runas_default=agent_bob" 'other ALL = NOPASSWD: /usr/bin/id' >> /etc/sudoers
run subdo-pause "$A"
is "pause, later: runas_default is someone else" 0 "$rc"
run subdo-resume "$A"; cp -p /tmp/sudoers /etc/sudoers
# Another name with the agent's number is the same account.
useradd -o -u "$(id -u "$A")" -M -s /bin/bash twin
echo 'other ALL=(twin) NOPASSWD: ALL' > "$D/a-twin"; chmod 440 "$D/a-twin"
is "before: the other name lets other in" yes "$(can other twin)"
run subdo-pause "$A"
is "pause: another name with the same number is refused too" "0 no" "$rc $(can other twin)"
run subdo-resume "$A"
echo 'other ALL=(twin) NOPASSWD: /usr/bin/id' >> /etc/sudoers
run subdo-pause "$A"
is "pause, later: a rule for the other name" "1 yes yes" "$rc $(can other twin) $(grep -q 'lets these users in: other$' <<<"$out" && echo yes || echo no)"
run subdo-resume "$A"; cp -p /tmp/sudoers /etc/sudoers; rm -f "$D/a-twin"
sed -i '/^twin:/d' /etc/passwd /etc/shadow
rm -f "$D/agent_bob"
run subdo-pause agent_bob
is "pause: an agent that only the shared file names" "0 no" "$rc $(can other agent_bob)"
run subdo-resume agent_bob
is "resume: that agent" "0 yes" "$rc $(can other agent_bob)"
for u in root ALL; do
  run subdo-pause "$u"
  is "pause $u: refused" "2 no" "$rc $([[ -e $D/zz-subdo-paused-$u ]] && echo yes || echo no)"
done
useradd -o -u 0 -M toor; run subdo-pause toor
is "pause: any user with uid 0 is refused" 2 "$rc"
sed -i '/^toor:/d' /etc/passwd /etc/shadow
visudo -c >/dev/null 2>&1; is "sudoers is well-formed at the end" 0 "$?"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
