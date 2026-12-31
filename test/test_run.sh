#!/usr/bin/env bash
# subdo with real users and real sudo: accounts with nologin work and still
# refuse logins; arguments, environment, stdin and exit codes arrive unchanged.
# It creates users and writes to /etc/sudoers.d, so run it in a throwaway
# container only, never on a machine you use:
#
#   podman run --rm -v "$PWD:/src:ro" debian:13 sh -c \
#     'apt-get -qq update && apt-get -qq install -y sudo >/dev/null &&
#      cp -r /src /subdo && SUBDO_ROOT_TESTS=1 bash /subdo/test/test_run.sh'
#
# Skipped without SUBDO_ROOT_TESTS=1 or without root.

set -uo pipefail
cd "$(dirname "$0")/.."
echo "running commands as real users"
if [[ "${SUBDO_ROOT_TESTS:-}" != 1 || "$EUID" -ne 0 || "$(uname -s)" != Linux ]]; then
  echo "  skip: only in a throwaway container (see the top of this file)"
  exit 0
fi
unset SUDO_USER
export USER=root   # a container has none
install -m 0755 bin/subdo bin/agent-id bin/agent-finger /usr/local/bin/
chmod -R a+rX .

pass=0; fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s  %s\n' "$1" "$2"; fail=$((fail+1)); }
is()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "want [$2] got [$3]"; fi; }
has() { if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1" "no [$2] in [$3]"; fi; }

useradd -m -s /bin/bash deploy
A=agent_alice
echo '# as on Fedora' > /etc/skel/.bash_profile   # bash would read it, not ~/.profile
out="$(bash scripts/new-agent.sh "$A" --operator deploy </dev/null 2>&1)"
is  "new-agent.sh: the agent is ready" 0 "$?"
[[ "$out" == *"NOT ready"* ]] && printf '%s\n' "$out"
rm /etc/skel/.bash_profile
is  "the account has nologin" /usr/sbin/nologin "$(getent passwd "$A" | cut -d: -f7)"
useradd -m -s /bin/bash agent_shell                       # as with --shell /bin/bash
echo "deploy ALL=(agent_shell) NOPASSWD: ALL" > /etc/sudoers.d/agent_shell
su "$A" -c true >/dev/null 2>&1;     is "su is refused" 1 "$?"
su - "$A" -c true >/dev/null 2>&1;   is "su - is refused" 1 "$?"
runuser -u deploy -- sudo -n -i -u "$A" true >/dev/null 2>&1; is "sudo -i is refused" 1 "$?"

cat > /usr/local/bin/show <<'S'
#!/bin/sh
for a in "$@"; do printf '[%s]' "$a"; done
S
chmod 755 /usr/local/bin/show
printf 'export FROM_PROFILE=yes\n' | tee -a "/home/$A/.profile" >> /home/agent_shell/.profile
mkdir -p /tmp/evil; printf '#!/bin/sh\necho evil\n' > /tmp/evil/bash; chmod -R a+rx /tmp/evil; cp /tmp/evil/bash /tmp/evil/show

# by CALLER command...: as the operator (sudo) or as root (su)
by() { local who="$1"; shift; if [[ "$who" == root ]]; then (cd /tmp && "$@"); else (cd /tmp && runuser -u "$who" -- "$@"); fi; }
odd=('a b' "it's" '"q"' '$HOME' '$(id)' '`id`' 'a\b' '*' '' $'two\nlines' 'ü' '-x' '~' ';' '&&' '#')
want="$(show "${odd[@]}")"
for u in "$A" agent_shell; do
  for who in deploy root; do
    n="$who, $u"
    is "$n: runs as the agent, in its home" "$u /home/$u" "$(by $who subdo "$u" sh -c 'echo $(id -un) $(pwd)' </dev/null 2>&1)"
    is "$n: arguments" "$want" "$(by $who subdo "$u" show "${odd[@]}" </dev/null 2>&1)"
    is "$n: --env" "[1 \$x 'y'][/home/$u][$u]" "$(by $who subdo "$u" --env "T=1 \$x 'y'" -- sh -c 'show "$T" "$HOME" "$USER"' </dev/null 2>&1)"
    is "$n: ~/.profile is read" yes "$(by $who subdo "$u" printenv FROM_PROFILE </dev/null 2>&1)"
    is "$n: \$SHELL can run commands" ok "$(by $who subdo "$u" sh -c '"$SHELL" -c "echo ok"' </dev/null 2>&1)"
    is "$n: stdin" "in put" "$(echo 'in put' | by $who subdo "$u" cat 2>&1)"
    by $who subdo "$u" sh -c 'exit 37' </dev/null >/dev/null 2>&1; is "$n: exit code" 37 "$?"
    by $who subdo "$u" no-such-command </dev/null >/dev/null 2>&1; is "$n: command not found" 127 "$?"
    is "$n: the caller's variables stay behind" "" "$(by $who env CALLER=1 subdo "$u" printenv CALLER </dev/null 2>&1)"
    is "$n: --shell" ok "$(by $who subdo "$u" --shell sh echo ok </dev/null 2>&1)"
  done
done
# The caller's PATH decides neither the shell nor what the command finds.
is "the caller's PATH is not used" "[x]" "$(cd /tmp && runuser -u deploy -- env PATH="/tmp/evil:$PATH" /bin/bash /usr/local/bin/subdo "$A" show x </dev/null 2>&1)"
out="$(runuser -u deploy -- subdo --dry-run "$A" -- touch /tmp/ran 2>&1)"; is "--dry-run before the user" "0 no" "$? $([[ -e /tmp/ran ]] && echo yes || echo no)"
has "--dry-run shows the user" "user=$A" "$out"
echo 'Defaults !secure_path' > /etc/sudoers.d/zz-path
is "nor without secure_path" "" "$(runuser -u deploy -- env PATH="/tmp/evil:$PATH" /bin/bash /usr/local/bin/subdo "$A" printenv PATH </dev/null 2>&1 | grep evil)"
runuser -u deploy -- subdo root true </dev/null >/dev/null 2>&1; is "sudoers still decides" 1 "$?"
runuser -u deploy -- subdo "$A" --shell ../bash true >/dev/null 2>&1; is "--shell with a relative path is refused" 127 "$?"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
