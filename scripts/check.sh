#!/usr/bin/env bash
# check.sh — single-command health check for a subdo install.
#
# Runs every test in test/, plus a few cross-cutting integration checks
# (links resolve, every shim parses, every example parses, every shim has a
# --help). Exits 0 only if everything passes.
#
# Usage:
#   bash scripts/check.sh           # run all checks
#   bash scripts/check.sh --quiet   # one line per check, no test details
#   bash scripts/check.sh --quick   # skip slow checks
#
# Designed to run anywhere the repo lives — does not require root, does not
# require any real agent users to be provisioned.

set -uo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"

QUIET=0
QUICK=0
for arg in "$@"; do
  case "$arg" in
    --quiet) QUIET=1 ;;
    --quick) QUICK=1 ;;
    -h|--help)
      sed -n '3,15p' "$0"; exit 0 ;;
    *) echo "check.sh: unknown option '$arg'" >&2; exit 2 ;;
  esac
done

red()   { printf '\033[31m%s\033[0m' "$*"; }
green() { printf '\033[32m%s\033[0m' "$*"; }
dim()   { printf '\033[2m%s\033[0m' "$*"; }

total_pass=0
total_fail=0
section_fail=0

section() {
  echo
  echo "=== $* ==="
  section_fail=0
}

check() {
  local desc="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then
    [[ "$QUIET" == 1 ]] || echo "  $(green ok)   $desc"
    total_pass=$((total_pass+1))
  else
    echo "  $(red FAIL) $desc" >&2
    if [[ "$QUIET" == 0 && -n "$out" ]]; then
      printf '%s\n' "$out" | sed 's/^/         /' >&2
    fi
    total_fail=$((total_fail+1))
    section_fail=$((section_fail+1))
  fi
}

# 1. Syntax check every shipped shell script. -----------------------------
# Files with a non-bash shebang (e.g. Python) get checked with their own
# interpreter where available; otherwise skipped.
section "Shell / Python syntax"
for f in bin/* scripts/*.sh examples/*.sh test/*.sh install.sh uninstall.sh; do
  [[ -f "$f" ]] || continue
  shebang="$(head -n1 "$f" 2>/dev/null)"
  case "$shebang" in
    *python*)
      if command -v python3 >/dev/null 2>&1; then
        check "$f $(dim '(python3 -m py_compile)')"  python3 -m py_compile "$f"
      else
        echo "  $(dim skip) $f (no python3)"
      fi
      ;;
    *)
      check "$f"  bash -n "$f"
      ;;
  esac
done

# 2. Every shim has a working --help (exit 0). ----------------------------
section "Shim --help"
for s in bin/subdo bin/agnt bin/agent-think bin/agent-ask bin/agent-chat bin/agent-broadcast bin/agent-a2a-handler bin/agent-finger bin/agent-id bin/agent-list bin/agent-log bin/agent-export bin/agent-import bin/agent-service bin/agent-card bin/agent-doctor bin/subdo-pause bin/subdo-resume; do
  check "$s --help"  "$s" --help
done

# 3. Every shim is executable. --------------------------------------------
section "Permissions"
for f in bin/* scripts/new-agent.sh scripts/check.sh install.sh uninstall.sh examples/*.sh; do
  [[ -f "$f" ]] || continue
  check "$(dim executable:) $f"  test -x "$f"
done

# 4. Run the test suites. -------------------------------------------------
# Note: test_helpers.sh tests check.sh itself (and install.sh, new-agent.sh).
# We deliberately do NOT invoke it from here — that would recurse infinitely.
# Run it separately: `bash test/test_helpers.sh`.
section "Test suites"
check "test/test_subdo.sh"           bash test/test_subdo.sh
# Backend dispatch runs against fake CLIs placed on PATH; macOS provisioning
# runs against a stubbed dscl in --dry-run. Neither needs root, a real
# agentic CLI, or macOS — check.sh's "runs anywhere" guarantee holds.
check "test/test_run.sh"             bash test/test_run.sh   # skipped outside a container
check "test/test_backends.sh"        bash test/test_backends.sh
check "test/test_macos_provision.sh" bash test/test_macos_provision.sh
check "test/test_pause.sh"           bash test/test_pause.sh
check "test/test_root.sh"            bash test/test_root.sh   # skipped outside a container

# 5. Doc links resolve. ---------------------------------------------------
if [[ "$QUICK" == 0 ]]; then
  section "Doc links"
  if [[ -x test/test_doclinks.sh ]]; then
    check "internal markdown links resolve"  bash test/test_doclinks.sh
  else
    echo "  $(dim skip) test/test_doclinks.sh not present"
  fi
fi

# 6. Bootstrap helpers respond to --help (works on any platform). ---------
section "Helpers --help"
check "scripts/new-agent.sh --help"  bash scripts/new-agent.sh --help

# Summary -----------------------------------------------------------------
echo
echo "----------------------------------------------"
if [[ "$total_fail" -eq 0 ]]; then
  echo "$(green '✓ all checks passed') ($total_pass total)"
  exit 0
else
  echo "$(red '✗ some checks failed:') $total_fail of $((total_pass+total_fail))" >&2
  exit 1
fi
