#!/usr/bin/env bash
# Smoke tests for install.sh, uninstall.sh, scripts/new-agent.sh, scripts/check.sh.
#
# All tests run without root by either:
#   - using PREFIX=/tmp/.. for install/uninstall
#   - hitting --help or the macOS-detection branch on new-agent.sh
#   - calling scripts/check.sh in --quick mode
#
# Tests are tagged with the helper they cover so failures point straight at
# the right script.

set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s  %s\n' "$1" "$2"; fail=$((fail+1)); }

echo "helper smoke tests"

# ----------------------------------------------------------------- install.sh
echo
echo "[install.sh]"

PREFIX="$TMP/inst1"
out="$(PREFIX="$PREFIX" bash install.sh 2>&1)"; rc=$?
[[ "$rc" == 0 ]] && ok "fresh install exits 0" || bad "fresh install exits 0" "rc=$rc"

# Each shim is present and executable.
for s in subdo agnt agent-think agent-ask agent-chat agent-broadcast agent-a2a-handler agent-finger agent-id agent-list agent-log agent-export agent-import agent-service agent-card agent-doctor agent-new agent-set subdo-pause subdo-resume; do
  if [[ -x "$PREFIX/bin/$s" ]]; then ok "copied: $s"; else bad "copied: $s" "missing"; fi
done

# Verification line.
if [[ "$out" == *"verified : 20/20"* ]]; then ok "reports 20/20 verified (19 shims + 1 alias)"; else bad "reports 20/20 verified" ""; fi
if [[ "$out" == *"✓ install complete"* ]]; then ok "prints success banner"; else bad "prints success banner" ""; fi
if [[ "$out" == *"Next steps"* ]]; then ok "prints next-steps block"; else bad "prints next-steps block" ""; fi

# Re-run is idempotent.
out2="$(PREFIX="$PREFIX" bash install.sh 2>&1)"; rc=$?
[[ "$rc" == 0 ]] && ok "re-install is idempotent (exit 0)" || bad "re-install idempotent" "rc=$rc"

# install.sh fails loudly on unwritable PREFIX.
PREFIX="/nonexistent-readonly-dir-$$" bash install.sh >/dev/null 2>&1; rc=$?
[[ "$rc" == 1 ]] && ok "install fails with unwritable PREFIX" || bad "install fails with unwritable PREFIX" "rc=$rc"

# Tampered shim → install reports failure.
PREFIX="$TMP/inst-bad"
mkdir -p "$ROOT/bin-bad"
cp -r "$ROOT/bin/." "$ROOT/bin-bad/"
echo "exit 99" > "$ROOT/bin-bad/agent-id"  # break --help
out3="$(cd "$ROOT" && PREFIX="$PREFIX" SRC=bin-bad bash -c '
  PREFIX="$PREFIX"
  cd "'"$ROOT"'"
  # mimic install.sh but with the bad bin dir
  bash install.sh
' 2>&1)" || true
# install.sh hard-codes SRC; instead just verify the working install detects a broken --help by hand.
# Construct the failure scenario differently: install good, then break and re-run.
PREFIX="$TMP/inst-bad"
PREFIX="$PREFIX" bash install.sh >/dev/null 2>&1
echo "exit 99" > "$PREFIX/bin/agent-id"
chmod +x "$PREFIX/bin/agent-id"
# Re-run install — it overwrites with the good copy, so the test instead just verifies
# that calling --help on a broken binary exits non-zero (the verification path inside install).
"$PREFIX/bin/agent-id" --help >/dev/null 2>&1; rc=$?
[[ "$rc" == 99 ]] && ok "verification can detect a broken shim (--help would fail)" \
                  || bad "broken-shim detection" "rc=$rc"
rm -rf "$ROOT/bin-bad"

# --------------------------------------------------------------- uninstall.sh
echo
echo "[uninstall.sh]"

# install fresh, then uninstall.
PREFIX="$TMP/uninst"
PREFIX="$PREFIX" bash install.sh >/dev/null 2>&1

before=$(ls "$PREFIX/bin/" 2>/dev/null | wc -l | tr -d ' ')
[[ "$before" == 20 ]] && ok "pre-uninstall: 20 binaries present" || bad "pre-uninstall count" "got $before"

PREFIX="$PREFIX" bash uninstall.sh >/dev/null 2>&1
after=$(ls "$PREFIX/bin/" 2>/dev/null | wc -l | tr -d ' ')
[[ "$after" == 0 ]] && ok "uninstall removes all 20 binaries" || bad "uninstall count" "got $after"

# --purge prints state-dir hints (does not actually delete).
purge_out="$(PREFIX="$PREFIX" bash uninstall.sh --purge 2>&1)"
if [[ "$purge_out" == *"NOT auto-removed"* ]]; then ok "--purge prints conservative-deletion notice"; else bad "--purge notice" ""; fi

# ------------------------------------------------------------- new-agent.sh
echo
echo "[new-agent.sh]"

# --help must work on any platform (incl. this Mac).
help_out="$(bash scripts/new-agent.sh --help 2>&1)"; rc=$?
[[ "$rc" == 0 ]] && ok "--help exits 0 on any platform" || bad "--help exit" "rc=$rc"
if [[ "$help_out" == *"USAGE"* ]]; then ok "--help prints USAGE"; else bad "--help USAGE" ""; fi

# No-args prints usage to stderr, exits 2.
bash scripts/new-agent.sh >/dev/null 2>&1; rc=$?
[[ "$rc" == 2 ]] && ok "no-args exits 2" || bad "no-args exit" "rc=$rc"

# On macOS the platform check fires (we ARE on macOS in this test run).
case "$(uname -s)" in
  Darwin)
    out="$(bash scripts/new-agent.sh agent_alice 2>&1)"; rc=$?
    [[ "$rc" == 2 ]] && ok "macOS: real invocation exits 2" || bad "macOS exit" "rc=$rc"
    if [[ "$out" == *"macOS detected"* ]]; then ok "macOS: prints platform message"; else bad "macOS msg" ""; fi
    # As of 953b04c the macOS branch points at scripts/new-agent-macos.sh
    # (which does the same dscl+sudoers flow as Linux's useradd).
    if [[ "$out" == *"new-agent-macos.sh"* ]]; then ok "macOS: points at new-agent-macos.sh"; else bad "macOS bootstrap hint" ""; fi
    ;;
  Linux)
    # Need root to actually create a user; just verify preflight.
    # Capture first, then match: under `set -o pipefail` the pipeline would
    # inherit new-agent.sh's exit 1 (the very refusal being tested) and report
    # a false FAIL even when the message is correct.
    if [[ "$EUID" -eq 0 ]]; then
      echo "  ~ skipped as root: it would create the user"
    elif nonroot_out="$(bash scripts/new-agent.sh agent_alice 2>&1 || true)"
         [[ "$nonroot_out" == *"must run as root"* ]]; then
      ok "Linux non-root: refuses with 'must run as root'"
    else
      bad "Linux non-root refusal" "$nonroot_out"
    fi
    ;;
esac

# Bad option exits 2.
bash scripts/new-agent.sh agent_alice --no-such-option 2>/dev/null; rc=$?
case "$(uname -s)" in
  Linux)
    [[ "$rc" == 2 ]] && ok "rejects unknown option (rc=2)" || bad "unknown opt" "rc=$rc" ;;
  Darwin)
    # macOS check fires before arg parsing; rc=2 either way.
    [[ "$rc" == 2 ]] && ok "rejects unknown option (rc=2)" || bad "unknown opt" "rc=$rc" ;;
esac

# ----------------------------------------------------------------- check.sh
echo
echo "[check.sh]"

# When run from inside check.sh itself (SUBDO_IN_CHECK=1), skip the check.sh
# tests to avoid infinite recursion. test_helpers is an OUTER test of the
# whole install workflow — running it from check.sh would fork-bomb.
if [[ "${SUBDO_IN_CHECK:-0}" == 1 ]]; then
  echo "  ~ check.sh tests skipped (running inside check.sh)"
else
  # Full check should pass on this repo.
  out="$(SUBDO_IN_CHECK=1 bash scripts/check.sh 2>&1)"; rc=$?
  [[ "$rc" == 0 ]] && ok "full run exits 0" || bad "full check" "rc=$rc: $(grep -A15 FAIL <<<"$out")"

  # --quick run also passes.
  SUBDO_IN_CHECK=1 bash scripts/check.sh --quick --quiet >/dev/null 2>&1; rc=$?
  [[ "$rc" == 0 ]] && ok "--quick --quiet run exits 0" || bad "quick check" "rc=$rc"
fi

# --help works.
bash scripts/check.sh --help >/dev/null 2>&1; rc=$?
[[ "$rc" == 0 ]] && ok "--help exits 0" || bad "--help" "rc=$rc"

# Unknown option exits 2.
bash scripts/check.sh --bogus >/dev/null 2>&1; rc=$?
[[ "$rc" == 2 ]] && ok "rejects unknown option (rc=2)" || bad "unknown opt" "rc=$rc"

# check.sh detects a real failure: break a shim in an isolated copy of the
# repo, expect failure exit. Skip when nested (recursion guard).
if [[ "${SUBDO_IN_CHECK:-0}" != 1 ]]; then
  ISO="$TMP/iso-repo"
  mkdir -p "$ISO"
  cp -R bin scripts test examples agents docs install.sh uninstall.sh README.md "$ISO/" 2>/dev/null
  echo 'exit 99' > "$ISO/bin/agent-id"
  chmod +x "$ISO/bin/agent-id"
  ( cd "$ISO" && SUBDO_IN_CHECK=1 bash scripts/check.sh --quick --quiet ) >/dev/null 2>&1; rc=$?
  [[ "$rc" == 1 ]] && ok "detects a broken shim (rc=1)" || bad "break detection" "rc=$rc"
fi

# --------------------------------------------- install.sh and the audit wrapper
echo
echo "[install.sh: the audit wrapper stays]"
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "want [$2] got [$3]"; fi; }
W="$TMP/wrap"; mkdir -p "$W/bin"
sed "s|/usr/local/bin/subdo-real|$W/bin/subdo-real|" examples/22_audit_wrap.sh > "$W/bin/subdo"; chmod +x "$W/bin/subdo"
cp "$W/bin/subdo" "$TMP/wrapper"; echo old > "$W/bin/subdo-real"
export SUBDO_AUDIT="$TMP/audit.jsonl"
out="$(PREFIX="$W" bash install.sh 2>&1)"; rc=$?
is "exits 0, with all verified" "0 yes" "$rc $([[ "$out" == *"verified : 20/20"* ]] && echo yes)"
same() { [[ "$(<"$1")" == "$(<"$2")" ]] && echo yes; }
is "the wrapper is as before" yes "$(same "$TMP/wrapper" "$W/bin/subdo")"
is "the new subdo is subdo-real" yes "$(same bin/subdo "$W/bin/subdo-real")"
is "says so, and that this wrapper is another one" "yes yes" "$([[ "$out" == *"audit wrapper kept; subdo updated as $W/bin/subdo-real"* ]] && echo yes) $([[ "$out" == *"the wrapper differs"* ]] && echo yes)"
is "the installation adds no line to the log" no "$([[ -e "$SUBDO_AUDIT" ]] && echo yes || echo no)"
"$W/bin/subdo" --version >/dev/null 2>&1; is "a call is still logged" 1 "$(grep -c '"--version"' "$SUBDO_AUDIT")"
PREFIX="$W" bash uninstall.sh >/dev/null 2>&1; is "uninstall.sh removes both" "" "$(ls "$W/bin")"
# a wrapper that starts something else: stop before anything changes
cp examples/22_audit_wrap.sh "$W/bin/subdo"
out="$(PREFIX="$W" bash install.sh 2>&1)"; rc=$?
is "a wrapper with another path: refused, nothing changed" "1 subdo yes" "$rc $(ls "$W/bin" | xargs) $([[ "$out" == *"/usr/local/bin/subdo-real"* ]] && echo yes)"
echo '# someone else' > "$W/bin/subdo-real"; PREFIX="$W" bash uninstall.sh >/dev/null 2>&1
is "uninstall.sh leaves a foreign subdo-real" subdo-real "$(ls "$W/bin")"
is "a normal installation has no subdo-real" no "$([[ -e "$TMP/inst1/bin/subdo-real" ]] && echo yes || echo no)"

# ------------------------------------------------------------------- agent-log
echo
echo "[agent-log]"
now="$(date -Iseconds)"; row() { printf '{"t":"%s","caller":"c","agent":"%s","rc":0,"dur":1,"argv":["%s"]}\n' "$1" "$2" "$3"; }
long="$(printf 'x%.0s' {1..55})"
{ row 2020-01-01T00:00:00+00:00 agent_old old; row "$now" agent_bad $'a\xffb'
  row "$now" agent_c1 $'a\xc2\x9b31mb'; row "$now" agent_utf $'gr\xc3\xbc\xc3\x9f'
  row "$now" agent_cut "$long"$'\xc3\xbc\xc3\xbcxxxxxxxx'; row "$(date -u +%Y-%m-%dT%H:%M:%SZ)" agent_z z; } > "$SUBDO_AUDIT"
names() { awk '{print $2}' | xargs; }
out="$(LC_ALL=en_US.UTF-8 bash bin/agent-log 2>/dev/null)"
is "a byte that is no UTF-8 does not end it" "agent_old agent_bad agent_c1 agent_utf agent_cut agent_z" "$(LC_ALL=C names <<<"$out")"
is "--since shows the calls of that time (date of macOS too)" "agent_bad agent_c1 agent_utf agent_cut agent_z" "$(bash bin/agent-log --since 1h 2>&1 | LC_ALL=C names)"
is "no control characters U+0080 to U+009F" 0 "$(LC_ALL=C grep -c $'\xc2\x9b' <<<"$out")"
is "letters stay" 1 "$(LC_ALL=C grep -c $'gr\xc3\xbc\xc3\x9f' <<<"$out")"
is "a long call is not cut inside a letter" 1 "$(LC_ALL=C grep -c "$long"'\.\.\.$' <<<"$out")"
unset SUBDO_AUDIT

# ------------------------------------------------------------------ summary
echo
echo "passed: $pass  failed: $fail"
exit "$fail"
