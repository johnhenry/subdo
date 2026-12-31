#!/usr/bin/env bash
# test_macos_provision.sh — provisioning-flow tests for new-agent-macos.sh.
#
# Covers the gap from issue #3: the dscl + sudoers + verify flow had no
# coverage beyond --help and arg rejection, yet retiring the `local` backend
# in #2 made it the ONLY way to run agents on a Mac — critical path, least
# tested script in the repo.
#
# Two seams make it testable without root and without macOS:
#   • DSCL=<stub>  — every directory-service call goes through $DSCL, so a
#     stub captures the command sequence instead of touching OpenDirectory.
#   • --dry-run    — prints the planned dscl/file/sudoers operations and
#     changes nothing, so the whole flow runs at any privilege level.
#
# check.sh's "no root, runs anywhere" guarantee is therefore preserved. The
# real (root, mutating) path is still uncovered by design — that would need an
# opt-in integration test outside the default suite.
set -uo pipefail
cd "$(dirname "$0")/.."

SCRIPT="scripts/new-agent-macos.sh"
AGENT="alice"          # agents/alice exists as a template in-repo
fail=0
pass=0

ok()  { printf '  ok   %s\n' "$1"; ((pass++)); }
bad() { printf '  FAIL %s\n         %s\n' "$1" "$2"; ((fail++)); }

has() {   if [[ "$3" == *"$2"* ]]; then ok "$1"; else bad "$1" "expected $(printf %q "$2") in output"; fi; }
hasnt() { if [[ "$3" != *"$2"* ]]; then ok "$1"; else bad "$1" "did NOT expect $(printf %q "$2")"; fi; }

# --- dscl stub ------------------------------------------------------------
# Logs every call; answers reads/lists so the script takes the "create"
# branch (user and group do not exist yet).
STUBDIR="$(mktemp -d)"
DSCL_LOG="$STUBDIR/dscl.log"
trap 'rm -rf "$STUBDIR"' EXIT
cat > "$STUBDIR/dscl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DSCL_LOG"
case "$*" in
  *-read*) exit 1 ;;            # "does not exist" -> script creates it
  *-list*) echo "someone 700" ;;  # one existing id, so next free is 701
esac
exit 0
EOF
chmod +x "$STUBDIR/dscl"

provision() { # run the script in dry-run with the stubbed dscl
  : > "$DSCL_LOG"
  DSCL="$STUBDIR/dscl" DSCL_LOG="$DSCL_LOG" \
    bash "$SCRIPT" "$AGENT" --dry-run --operator "$(id -un)" "$@" 2>&1
}

echo "new-agent-macos.sh provisioning flow (stubbed dscl, --dry-run)"

# =========================================================================
# The dry-run contract: no root, any platform, nothing mutated
# =========================================================================
echo
echo "-- dry-run contract --"
out="$(provision)"; rc=$?
if [[ $rc == 0 ]]; then ok "dry-run exits 0 as a non-root user"
else bad "dry-run exits 0 as a non-root user" "exit $rc"; fi

has   "announces dry-run up front"      "no user, file, or sudoers change" "$out"
has   "does not claim success"          "dry run complete: nothing was created" "$out"
hasnt "never prints 'agent ready'"      "✓ agent ready" "$out"
has   "tells you how to apply for real" "Re-run without --dry-run" "$out"

# The script must not have touched the real system.
[[ ! -e "/etc/sudoers.d/$AGENT" ]] && ok "wrote no sudoers drop-in" \
  || bad "wrote no sudoers drop-in" "/etc/sudoers.d/$AGENT exists"
[[ ! -d "/Users/$AGENT" ]] && ok "created no home directory" \
  || bad "created no home directory" "/Users/$AGENT exists"

# =========================================================================
# dscl command sequence — assert on what WOULD be sent to OpenDirectory
# =========================================================================
echo
echo "-- dscl call sequence --"
out="$(provision)"
plan="$(printf '%s\n' "$out" | grep 'would:' || true)"

has "probes for the shared group"      ". -read /Groups/agents"          "$(cat "$DSCL_LOG")"
has "picks next free gid from -list"   ". -list /Groups PrimaryGroupID"  "$(cat "$DSCL_LOG")"
has "picks next free uid from -list"   ". -list /Users UniqueID"         "$(cat "$DSCL_LOG")"

has "creates the shared group"         "-create /Groups/agents"          "$plan"
has "creates the user record"          "-create /Users/$AGENT"           "$plan"
has "sets UserShell"                   "-create /Users/$AGENT UserShell" "$plan"
has "sets UniqueID in the 700-999 range" "-create /Users/$AGENT UniqueID 701" "$plan"
has "sets PrimaryGroupID 20 (staff)"   "-create /Users/$AGENT PrimaryGroupID 20" "$plan"
has "sets NFSHomeDirectory"            "-create /Users/$AGENT NFSHomeDirectory" "$plan"
has "hides the account from the login window" "-create /Users/$AGENT IsHidden 1" "$plan"
has "appends to the shared group"      "-append /Groups/agents GroupMembership $AGENT" "$plan"

# The password is deliberately left unset (see the script's comment): an
# account with no auth method cannot be authenticated into directly.
hasnt "never sets a password"          "-passwd" "$plan"

# =========================================================================
# Filesystem + sudoers plan
# =========================================================================
echo
echo "-- filesystem / sudoers plan --"
has "creates the shared workspace setgid 2770" "install -d -m 2770" "$plan"
has "home is mode 700"                 "chmod 700 /Users/$AGENT" "$plan"
has ".profile is for the agent only"   "put /Users/$AGENT/.profile 0600" "$plan"
has ".pu_prompt is for the agent only" "put /Users/$AGENT/.pu_prompt 0600" "$plan"
has "AGENTS.md is an ordinary file"    "put /Users/$AGENT/AGENTS.md 0644" "$plan"
has "home is owned by the agent"       "chown -R $AGENT:staff" "$plan"
has "copies template files"            "$AGENT/.profile"     "$plan"
has "writes the sudoers drop-in 0440 root:wheel" "install -m 0440 -o root -g wheel" "$plan"
has "sudoers targets /etc/sudoers.d/$AGENT" "/etc/sudoers.d/$AGENT" "$plan"

out="$(provision --no-sudoers)"
has   "--no-sudoers skips the drop-in" "sudoers: skipped" "$out"
hasnt "--no-sudoers writes no sudoers file" "install -m 0440" "$out"

# Backend selection reaches the agent's .profile.
out="$(provision --backend ollama --model qwen3:0.6b)"
has "backend lands in .profile"  'set AGENT_BACKEND="ollama"' "$out"
has "model lands in .profile"    'set AGENT_MODEL="qwen3:0.6b"' "$out"

# =========================================================================
# Argument handling
# =========================================================================
echo
echo "-- arguments --"
bash "$SCRIPT" --help >/dev/null 2>&1 && ok "--help exits 0" || bad "--help exits 0" "nonzero"
has "--help documents --dry-run" "--dry-run" "$(bash "$SCRIPT" --help 2>&1)"

bash "$SCRIPT" "$AGENT" --dry-run --bogus >/dev/null 2>&1
[[ $? == 2 ]] && ok "unknown option -> exit 2" || bad "unknown option -> exit 2" "wrong code"

bash "$SCRIPT" >/dev/null 2>&1
[[ $? == 2 ]] && ok "no args -> exit 2" || bad "no args -> exit 2" "wrong code"

out="$(DSCL="$STUBDIR/dscl" bash "$SCRIPT" "$AGENT" --dry-run --operator no_such_user_xyz 2>&1)"
has "rejects a non-existent operator" "is not a real user" "$out"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
