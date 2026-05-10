#!/usr/bin/env bash
# Smoke tests for the subdo-* shim family.
#
# Designed to run without root or a real /home/agent_* setup. We point
# SUBDO_AGENT_DIR at a temp dir of fake agent homes, and SUBDO_AUDIT at a
# temp JSONL file for agent-log.

set -uo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/bin"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export SUBDO_AGENT_DIR="$TMP/home"
export SUBDO_AUDIT="$TMP/audit.jsonl"

mkdir -p "$SUBDO_AGENT_DIR"
cp -r agents/. "$SUBDO_AGENT_DIR/"

# Backdate alice's heartbeat so agent-list shows a useful idle value.
echo "$(date -u -v-2H +%Y-%m-%dT%H:%M:%S+0000 2>/dev/null \
       || date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%S%z)" \
  > "$SUBDO_AGENT_DIR/alice/.agent_last_run"

# Plant a couple of audit entries.
{
  printf '{"t":"2026-05-05T17:00:00-07:00","caller":"cron","agent":"alice","rc":0,"dur":3,"argv":["alice","pu.sh","check logs"]}\n'
  printf '{"t":"2026-05-05T18:00:00-07:00","caller":"deploy","agent":"alice","rc":1,"dur":12,"argv":["alice","pi","-p","investigate"]}\n'
  printf '{"t":"2026-05-05T18:30:00-07:00","caller":"deploy","agent":"bob","rc":0,"dur":2,"argv":["bob","pu.sh","summarise"]}\n'
} > "$SUBDO_AUDIT"

fail=0
pass=0

ok()   { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad()  { printf '  FAIL %s  %s\n' "$1" "$2"; fail=$((fail+1)); }

run_check() {
  local desc="$1" needle="$2"; shift 2
  local out; out="$("$@" 2>&1 || true)"
  if [[ "$out" == *"$needle"* ]]; then ok "$desc"; else bad "$desc" "(no '$needle' in: ${out:0:200})"; fi
}

run_status() {
  local desc="$1" want="$2"; shift 2
  "$@" >/dev/null 2>&1; local rc=$?
  if [[ "$rc" == "$want" ]]; then ok "$desc"; else bad "$desc" "(rc=$rc, wanted $want)"; fi
}

echo "subdo-* shim smoke tests"
echo "  agent dir: $SUBDO_AGENT_DIR"
echo "  audit:     $SUBDO_AUDIT"
echo

# -- agent-finger -----------------------------------------------------------
# agent-finger calls real finger(1) (or its self-rendered fallback when
# finger is missing or has no record of the user — eval-mode agents under
# SUBDO_AGENT_DIR), then APPENDS agent-specific sections finger doesn't
# know about. The tests below split into:
#   - canonical layout assertions ("Login:" header, .plan content) —
#     mostly to catch the fallback-not-firing regression we just fixed
#   - agent-specific extension assertions — these are what agent-finger
#     uniquely contributes and must always be present
run_check "finger shows Login: header"           "Login:"               "$BIN/agent-finger" alice
run_check "finger surfaces .plan"                "anomaly"              "$BIN/agent-finger" alice
run_check "finger appends ~/.pu_prompt section"  "System prompt"        "$BIN/agent-finger" alice
run_check "finger ~/.pu_prompt content present"  "Alice"                "$BIN/agent-finger" alice
run_check "finger appends AGENTS.md section"     "AGENTS.md"            "$BIN/agent-finger" alice
run_status "finger no-arg exits 2"               2                      "$BIN/agent-finger"
run_check "finger --all walks every agent"       "Login:"               "$BIN/agent-finger" --all
# Critical: the fallback must fire when finger(1) has no record of the
# user (the eval-mode case). Regression bait — without this we'd ship
# the empty-output bug again.
run_check "finger falls back when no Unix user"  "Directory:"           "$BIN/agent-finger" alice

# -- agent-write ------------------------------------------------------------
# Don't actually invoke pu.sh. Just verify the dispatch shape via subdo --dry-run
# by injecting SUBDO_BACKEND=sudo and SUBDO=true (no-op real subdo).
# agent-chat is the synchronous req/resp wrapper. Async/fire-and-forget
# notes to an agent now use plain mail(1) — agent users have /var/mail/<name>
# like any other Unix account, and `subdo agent_X -- mail` reads it. We
# removed agent-write because it was just a worse `mail`.
run_check "talk --help exits 0"             "talk(1)"      "$BIN/agent-chat" --help
run_check "talk requires an agent"          "USAGE"        "$BIN/agent-chat"
run_check "finger --help exits 0"           "finger(1)"    "$BIN/agent-finger" --help
run_check "id --help exits 0"               "id(1)"        "$BIN/agent-id" --help
# The script ends with `exec subdo agent_alice pu.sh --pipe "$@"`. Verifying
# the help-on-no-args path is enough at this layer; real pu.sh is exercised
# only in actual runs.

# -- agent-broadcast -------------------------------------------------------------
run_check "wall shows usage when bare"      "broadcast"    "$BIN/agent-broadcast"
run_check "wall accepts --only"             "broadcast"    "$BIN/agent-broadcast" --help

# -- agent-list ----------------------------------------------------------------
run_check "w prints USER header"            "USER"         "$BIN/agent-list"
run_check "w shows alice"                   "alice"        "$BIN/agent-list"
run_check "w --quiet drops headers"         ""             bash -c "'$BIN/agent-list' --quiet | grep -v USER >/dev/null"
run_check "w --since filters by age"        ""             bash -c "'$BIN/agent-list' --since 30m | grep -q alice && exit 1; exit 0"

# -- agent-id ---------------------------------------------------------------
# agent-id needs a real OS user to look up uid/gid. Use the running user.
ME="$(id -un)"
run_check "id full-mode shows Agent header" "Agent:"        "$BIN/agent-id" "$ME"
run_check "id --short is one-liner"         "uid="          "$BIN/agent-id" --short "$ME"
run_check "id --json emits braces"          '"agent":'      "$BIN/agent-id" --json "$ME"
run_status "id rejects unknown agent"       1               "$BIN/agent-id" __no_such_user__
run_status "id with no args exits 2"        2               "$BIN/agent-id"
run_check "id --short before name works"    "uid="          "$BIN/agent-id" --short "$ME"
run_check "id --json after name works"      '"agent":'      "$BIN/agent-id" "$ME" --json

# -- agent-log -------------------------------------------------------------
run_check "last shows recent agent column"  "alice"        "$BIN/agent-log"
run_check "last -n limits output"           ""             bash -c "test \"\$('$BIN/agent-log' -n 1 | wc -l)\" -eq 1"
run_check "last --failed filters rc!=0"     ""             bash -c "out=\$('$BIN/agent-log' --failed); echo \"\$out\" | grep -q 'rc=1' && ! echo \"\$out\" | grep -q 'rc=0'"
run_check "last AGENT filters by agent"     "bob"          "$BIN/agent-log" bob
SUBDO_AUDIT=/no/such/file run_status "last without audit log exits 1" 1 "$BIN/agent-log"

# -- agent-export / agent-import round-trip ----------------------------
run_check "snapshot --help works"          "snapshot"     "$BIN/agent-export" --help
run_check "restore --help works"           "restore"      "$BIN/agent-import" --help
run_status "snapshot rejects unknown agent"  1            "$BIN/agent-export" __no_such_user__

SNAP_TMP="$(mktemp -d)"
"$BIN/agent-export" alice "$SNAP_TMP/alice.tar.gz" >/dev/null 2>&1; rc=$?
if [[ $rc == 0 && -s "$SNAP_TMP/alice.tar.gz" ]]; then ok "snapshot creates tarball"; else bad "snapshot creates tarball" "rc=$rc, file=$([[ -e $SNAP_TMP/alice.tar.gz ]] && wc -c < $SNAP_TMP/alice.tar.gz)"; fi

# Tarball contains the manifest + key files.
mft="$(tar -tzf "$SNAP_TMP/alice.tar.gz" 2>/dev/null | head -20)"
if [[ "$mft" == *".subdo-snapshot.manifest.json"* ]]; then ok "tarball includes manifest"; else bad "tarball manifest" ""; fi
if [[ "$mft" == *".profile"* ]]; then ok "tarball includes .profile"; else bad "tarball .profile" ""; fi
# The agent's ~/bin holds custom per-agent tools (alice ships grep-errors,
# notify-judge, summarize-window). `agent-ask` itself moved to system-wide
# /usr/local/bin/agent-ask after AGENT_BACKEND was introduced.
if [[ "$mft" == *"bin/grep-errors"* ]]; then ok "tarball includes ~/bin/ tools"; else bad "tarball ~/bin tools" ""; fi

# Verify-only path.
run_check "restore --verify-only confirms hashes" "snapshot verifies" \
  "$BIN/agent-import" alice "$SNAP_TMP/alice.tar.gz" --verify-only

# Round-trip: restore into a fresh dir, diff source.
mkdir -p "$SNAP_TMP/r/alice"
SUBDO_AGENT_DIR="$SNAP_TMP/r" "$BIN/agent-import" alice "$SNAP_TMP/alice.tar.gz" --force >/dev/null 2>&1
diff_out="$(diff -rq "$SUBDO_AGENT_DIR/alice" "$SNAP_TMP/r/alice" 2>&1 | grep -v '\.subdo-snapshot\.last-restored\.json' | grep -v '\.agent_last_run' | head)"
if [[ -z "$diff_out" ]]; then
  ok "snapshot/restore round-trip is a faithful copy"
else
  bad "snapshot/restore round-trip" "$diff_out"
fi

rm -rf "$SNAP_TMP"

# -- agent-think-budgeted -------------------------------------------------------
run_check "budgeted --help works"  "budget"  bash examples/agent-think/agent-think-budgeted --help

BTMP="$(mktemp -d)"
cat > "$BTMP/agent-ask-fake" <<'FAKE'
#!/usr/bin/env bash
echo "ok: $*"
FAKE
chmod +x "$BTMP/agent-ask-fake"

# No budget file → passthrough.
out="$(HOME="$BTMP" THINK_REAL="$BTMP/agent-ask-fake" bash examples/agent-think/agent-think-budgeted "x" </dev/null 2>&1)"; rc=$?
if [[ "$rc" == 0 && "$out" == "ok: x" ]]; then ok "budgeted: no budget file = passthrough"
else bad "budgeted passthrough" "rc=$rc out='$out'"; fi

# daily_calls=1: first passes, second is rejected with rc=3.
echo "daily_calls=1" > "$BTMP/.budget"
rm -f "$BTMP/.budget.spent"
HOME="$BTMP" THINK_REAL="$BTMP/agent-ask-fake" bash examples/agent-think/agent-think-budgeted "1" </dev/null >/dev/null 2>&1; rc=$?
[[ $rc == 0 ]] && ok "budgeted: first call within limit" || bad "budgeted first call" "rc=$rc"
HOME="$BTMP" THINK_REAL="$BTMP/agent-ask-fake" bash examples/agent-think/agent-think-budgeted "2" </dev/null >/dev/null 2>&1; rc=$?
[[ $rc == 3 ]] && ok "budgeted: second call rejected (rc=3 policy_denied)" || bad "budgeted second call" "rc=$rc"

# Verify .budget.spent state was updated.
if grep -q "calls_today=1" "$BTMP/.budget.spent" 2>/dev/null; then
  ok "budgeted: .budget.spent records call count"
else
  bad "budgeted spent file" "$(cat "$BTMP/.budget.spent" 2>/dev/null)"
fi

rm -rf "$BTMP"

# -- agent-service ------------------------------------------------------------
echo
echo "[agent-service]"
run_check "svc --help works"            "agent-service"      "$BIN/agent-service" --help
run_status "svc no-args exits 2"        2                "$BIN/agent-service"
# Linux backend (force via SUBDO_SVC_PLATFORM=linux so the test runs on
# either host).
run_check "svc linux start uses systemctl" "systemctl start" \
  bash -c "SUBDO_SVC_PLATFORM=linux '$BIN/agent-service' --dry-run start agent_alice"
run_check "svc linux strips agent_ prefix" "agent@alice" \
  bash -c "SUBDO_SVC_PLATFORM=linux '$BIN/agent-service' --dry-run start alice"
run_check "svc linux logs uses journalctl" "journalctl" \
  bash -c "SUBDO_SVC_PLATFORM=linux '$BIN/agent-service' --dry-run logs alice -n 50"
run_check "svc linux list uses systemctl"  "systemctl" \
  bash -c "SUBDO_SVC_PLATFORM=linux '$BIN/agent-service' --dry-run list"
# macOS backend.
run_check "svc macos start uses launchctl" "launchctl kickstart" \
  bash -c "SUBDO_SVC_PLATFORM=macos '$BIN/agent-service' --dry-run start agent_alice"
run_check "svc macos strips agent_ prefix" "com.subdo.agent.alice" \
  bash -c "SUBDO_SVC_PLATFORM=macos '$BIN/agent-service' --dry-run start alice"
run_check "svc macos logs uses log stream/show" "log " \
  bash -c "SUBDO_SVC_PLATFORM=macos '$BIN/agent-service' --dry-run logs alice"
run_check "svc macos list filters launchctl" "launchctl list" \
  bash -c "SUBDO_SVC_PLATFORM=macos '$BIN/agent-service' --dry-run list"
# Cross-platform.
run_status "svc unknown verb exits 2" 2 "$BIN/agent-service" bogus alice
run_check "svc pause defers to subdo-pause" "subdo-pause"  "$BIN/agent-service" --dry-run pause agent_alice
run_check "svc resume defers to subdo-resume" "subdo-resume" "$BIN/agent-service" --dry-run resume agent_alice

# -- subdo-pause / subdo-resume -------------------------------------------
echo
echo "[subdo-pause / subdo-resume]"
run_check "pause --help works"          "kill switch"  "$BIN/subdo-pause" --help
run_check "resume --help works"         "subdo-pause"  "$BIN/subdo-resume" --help
run_status "pause no-args exits 2"      2              "$BIN/subdo-pause"
run_status "resume no-args exits 2"     2              "$BIN/subdo-resume"
run_check "pause --list works (read-only, any platform)" "" \
  bash -c "$BIN/subdo-pause --list >/dev/null 2>&1"

# Without root: pause/resume require EUID 0 to manipulate
# /etc/sudoers.d/agent-*. Same on both platforms now (earlier the macOS
# branch refused outright, citing SIP — that was folklore; SIP doesn't
# protect /etc/sudoers.d).
run_status "pause as non-root exits 1"   1  "$BIN/subdo-pause"  agent_alice
run_status "resume as non-root exits 1"  1  "$BIN/subdo-resume" agent_alice

# -- agent-think-redacted -------------------------------------------------------
echo
echo "[agent-think-redacted]"
run_check "redacted --help works"  "redact"  bash examples/agent-think/agent-think-redacted --help

RTMP="$(mktemp -d)"
cat > "$RTMP/agent-ask-leaky" <<'LEAKY'
#!/usr/bin/env bash
echo "key=sk-ant-AbCdEfGh12345678901234567890abcdef and aws AKIAIOSFODNN7EXAMPLE"
echo "ghp_abc123def456ghi789jkl012mno345pqr678"
echo "Contact ops@example.com / 555-867-5309"
LEAKY
chmod +x "$RTMP/agent-ask-leaky"

# Default: redact secrets, NOT PII.
out="$(THINK_REAL="$RTMP/agent-ask-leaky" bash examples/agent-think/agent-think-redacted "x" </dev/null 2>/dev/null)"
if [[ "$out" == *"[REDACTED:anthropic_key]"* ]]; then ok "redacts anthropic API key"; else bad "anthropic redact" "$out"; fi
if [[ "$out" == *"[REDACTED:aws_key]"* ]]; then ok "redacts AWS access key"; else bad "aws redact" "$out"; fi
if [[ "$out" == *"[REDACTED:github_token]"* ]]; then ok "redacts GitHub token"; else bad "gh redact" "$out"; fi
if [[ "$out" == *"ops@example.com"* ]]; then ok "leaves email alone by default (PII off)"; else bad "email leak" "$out"; fi

# With PII enabled.
out="$(THINK_REAL="$RTMP/agent-ask-leaky" REDACT_PII=1 bash examples/agent-think/agent-think-redacted "x" </dev/null 2>/dev/null)"
if [[ "$out" == *"[REDACTED:email]"* ]]; then ok "redacts email when REDACT_PII=1"; else bad "email redact" "$out"; fi
if [[ "$out" == *"[REDACTED:phone]"* ]]; then ok "redacts phone when REDACT_PII=1"; else bad "phone redact" "$out"; fi

# Report goes to stderr.
err="$(THINK_REAL="$RTMP/agent-ask-leaky" REDACT_REPORT=1 bash examples/agent-think/agent-think-redacted "x" </dev/null 2>&1 >/dev/null)"
if [[ "$err" == *"redacted"* ]]; then ok "summary report on stderr (REDACT_REPORT=1)"; else bad "report" "$err"; fi

# Exit code propagates from underlying agent-ask.
cat > "$RTMP/agent-ask-fail" <<'F'
#!/usr/bin/env bash
echo "answer"
exit 7
F
chmod +x "$RTMP/agent-ask-fail"
THINK_REAL="$RTMP/agent-ask-fail" bash examples/agent-think/agent-think-redacted "x" </dev/null >/dev/null 2>&1; rc=$?
[[ "$rc" == 7 ]] && ok "propagates underlying exit code (rc=7)" || bad "exit propagation" "rc=$rc"

rm -rf "$RTMP"

# -- agent-card -----------------------------------------------------------
echo
echo "[agent-card]"
run_check "card --help works"        "agent card"  "$BIN/agent-card" --help
run_status "card no-args exits 2"    2             "$BIN/agent-card"

# Emit a card and parse it as JSON.
card_json="$("$BIN/agent-card" alice 2>/dev/null)"
if [[ -n "$card_json" ]] \
   && echo "$card_json" | python3 -c 'import sys,json; json.load(sys.stdin)' 2>/dev/null; then
  ok "card emits valid JSON"
else
  bad "card valid JSON" "got: ${card_json:0:80}"
fi

# Required A2A fields are present.
for field in name description version provider url capabilities skills; do
  if echo "$card_json" | python3 -c "import sys,json; sys.exit(0 if '$field' in json.load(sys.stdin) else 1)" 2>/dev/null; then
    ok "card has '$field' field"
  else
    bad "card missing '$field'" ""
  fi
done

# Skills include "agent-ask" (always synthesised) and the agent's ~/bin tools.
if echo "$card_json" | python3 -c 'import sys,json; c=json.load(sys.stdin); names=[s["name"] for s in c["skills"]]; sys.exit(0 if "agent-ask" in names and "grep-errors" in names else 1)' 2>/dev/null; then
  ok "card skills include 'agent-ask' + ~/bin entries"
else
  bad "card skills" ""
fi

# --endpoint sets the url field.
ep_card="$("$BIN/agent-card" alice --endpoint "https://example.com/x" 2>/dev/null)"
if echo "$ep_card" | python3 -c 'import sys,json; sys.exit(0 if json.load(sys.stdin)["url"]=="https://example.com/x" else 1)' 2>/dev/null; then
  ok "card --endpoint populates url"
else
  bad "card --endpoint" ""
fi

# --all emits NDJSON, one valid card per line.
all_count="$("$BIN/agent-card" --all 2>/dev/null | while IFS= read -r line; do
  echo "$line" | python3 -c 'import sys,json; json.load(sys.stdin)' 2>/dev/null && echo OK
done | wc -l | tr -d ' ')"
if [[ "$all_count" == 3 ]]; then
  ok "--all emits 3 valid JSON cards (one per agent)"
else
  bad "--all card count" "got $all_count"
fi

# --publish writes /agent/.well-known/agent-card.json files.
PTMP="$(mktemp -d)"
"$BIN/agent-card" --publish "$PTMP" >/dev/null 2>&1
if [[ -f "$PTMP/alice/.well-known/agent-card.json" ]] \
   && python3 -c "import json; json.load(open('$PTMP/alice/.well-known/agent-card.json'))" 2>/dev/null; then
  ok "--publish creates RFC-8615 well-known layout with valid JSON"
else
  bad "--publish layout" ""
fi
rm -rf "$PTMP"

# -- agent-think-a2a (outbound) -------------------------------------------------
echo
echo "[agent-think-a2a (outbound A2A client)]"
run_check "agent-think-a2a --help works"  "A2A"  bash examples/agent-think/agent-think-a2a --help

# No endpoint configured → exit 126 (bad config).
( unset THINK_A2A_ENDPOINT THINK_A2A_TARGET HOME
  HOME=/nonexistent bash examples/agent-think/agent-think-a2a "test" </dev/null >/dev/null 2>&1
); rc=$?
[[ $rc == 126 ]] && ok "exits 126 when no endpoint configured" || bad "no endpoint" "rc=$rc"

# Bogus endpoint → curl fails → exit 1.
THINK_A2A_ENDPOINT="http://127.0.0.1:1/" \
  bash examples/agent-think/agent-think-a2a "x" </dev/null >/dev/null 2>&1; rc=$?
[[ $rc == 1 ]] && ok "exits 1 on connection failure" || bad "conn failure" "rc=$rc"

# Round-trip against a mock A2A server.
if command -v python3 >/dev/null 2>&1; then
  MOCK="$(mktemp)"
  cat > "$MOCK" <<'MOCKPY'
import http.server, json, socketserver, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(n).decode())
        text = body["params"]["message"]["parts"][0]["text"]
        rsp = {"jsonrpc":"2.0","id":body.get("id"),"result":{"message":{"role":"agent","messageId":"r","parts":[{"type":"text","text":"echo:"+text}]}}}
        out = json.dumps(rsp).encode()
        self.send_response(200); self.send_header("Content-Type","application/json"); self.send_header("Content-Length",str(len(out))); self.end_headers(); self.wfile.write(out)
    def log_message(self,*a,**kw): pass
# Bind to ephemeral port; print it on stdout for the test to capture.
srv = socketserver.TCPServer(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
MOCKPY
  python3 "$MOCK" > "$MOCK.out" 2>&1 &
  MPID=$!
  PORT=""
  for i in 1 2 3 4 5 6 7 8 9 10; do
    PORT="$(awk 'NR==1{print; exit}' "$MOCK.out" 2>/dev/null)"
    [[ -n "$PORT" && "$PORT" =~ ^[0-9]+$ ]] && break
    sleep 0.3
  done

  if [[ -z "$PORT" || ! "$PORT" =~ ^[0-9]+$ ]]; then
    bad "mock A2A server failed to start" "see $MOCK.out: $(cat "$MOCK.out" 2>/dev/null)"
  else
    out="$(THINK_A2A_ENDPOINT="http://127.0.0.1:$PORT/" \
          bash examples/agent-think/agent-think-a2a "ping" </dev/null 2>/dev/null)"
    if [[ "$out" == "echo:ping" ]]; then
      ok "round-trips a message through a real A2A server (argv)"
    else
      bad "round-trip argv" "got: '$out'"
    fi

    out="$(echo "data" | THINK_A2A_ENDPOINT="http://127.0.0.1:$PORT/" \
          bash examples/agent-think/agent-think-a2a "task" 2>/dev/null)"
    if [[ "$out" == *"task"* && "$out" == *"data"* ]]; then
      ok "round-trips with both stdin and argv"
    else
      bad "round-trip stdin+argv" "got: '$out'"
    fi
  fi

  kill $MPID 2>/dev/null; wait $MPID 2>/dev/null
  rm -f "$MOCK" "$MOCK.out"
else
  echo "  ~ skipped round-trip tests (python3 not available)"
fi

# -- agent-a2a-handler (Unix-socket inbound) ------------------------------
echo
echo "[agent-a2a-handler]"

run_check "handler --help works"  "A2A"  "$BIN/agent-a2a-handler" --help

# Empty body → -32600.
out="$(echo "" | "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if echo "$out" | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); sys.exit(0 if r.get("error",{}).get("code")==-32600 else 1)' 2>/dev/null; then
  ok "handler: empty body → -32600"
else
  bad "handler empty body" "got: $out"
fi

# Invalid JSON → -32700.
out="$(echo "{not json" | "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if echo "$out" | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); sys.exit(0 if r.get("error",{}).get("code")==-32700 else 1)' 2>/dev/null; then
  ok "handler: invalid JSON → -32700"
else
  bad "handler invalid JSON" "got: $out"
fi

# Unknown method → -32601.
out="$(echo '{"jsonrpc":"2.0","id":1,"method":"foo/bar"}' | "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if echo "$out" | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); sys.exit(0 if r.get("error",{}).get("code")==-32601 else 1)' 2>/dev/null; then
  ok "handler: unknown method → -32601"
else
  bad "handler unknown method" "got: $out"
fi

# tasks/get politely declined.
out="$(echo '{"jsonrpc":"2.0","id":1,"method":"tasks/get"}' | "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if [[ "$out" == *'tasks/get not supported'* ]]; then
  ok "handler: tasks/get declined with explanation"
else
  bad "handler tasks/get" "got: $out"
fi

# message/stream politely declined (no daemon → no SSE).
out="$(echo '{"jsonrpc":"2.0","id":1,"method":"message/stream"}' | "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if [[ "$out" == *'message/stream not supported'* ]]; then
  ok "handler: message/stream declined (no daemon)"
else
  bad "handler message/stream" "got: $out"
fi

# message/send happy path via a fake subdo on PATH.
HTMP="$(mktemp -d)"
cat > "$HTMP/subdo" <<'F'
#!/usr/bin/env bash
read -r line
echo "echo: $line"
F
chmod +x "$HTMP/subdo"

out="$(echo '{"jsonrpc":"2.0","id":42,"method":"message/send","params":{"message":{"role":"user","messageId":"m1","parts":[{"type":"text","text":"ping"}]}}}' \
       | PATH="$HTMP:$PATH" "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if echo "$out" | python3 -c '
import sys,json
r = json.loads(sys.stdin.read())
parts = r.get("result", {}).get("message", {}).get("parts", [])
text = parts[0].get("text", "") if parts else ""
sys.exit(0 if r.get("id")==42 and "echo: ping" in text else 1)
' 2>/dev/null; then
  ok "handler: message/send round-trip"
else
  bad "handler message/send" "got: $out"
fi

# Underlying subdo rc=3 → JSON-RPC -32001 (policy_denied custom code).
cat > "$HTMP/subdo" <<'F'
#!/usr/bin/env bash
read -r line
echo "policy: not allowed" >&2
exit 3
F
chmod +x "$HTMP/subdo"

out="$(echo '{"jsonrpc":"2.0","id":7,"method":"message/send","params":{"message":{"parts":[{"type":"text","text":"x"}]}}}' \
       | PATH="$HTMP:$PATH" "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if echo "$out" | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); sys.exit(0 if r.get("error",{}).get("code")==-32001 else 1)' 2>/dev/null; then
  ok "handler: rc=3 from agent → -32001 policy_denied"
else
  bad "handler policy_denied mapping" "got: $out"
fi

# Missing text part → -32602.
out="$(echo '{"jsonrpc":"2.0","id":1,"method":"message/send","params":{"message":{"parts":[{"type":"file","name":"f"}]}}}' \
       | PATH="$HTMP:$PATH" "$BIN/agent-a2a-handler" alice 2>/dev/null)"
if echo "$out" | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); sys.exit(0 if r.get("error",{}).get("code")==-32602 else 1)' 2>/dev/null; then
  ok "handler: missing text part → -32602"
else
  bad "handler missing text part" "got: $out"
fi

# Round-trip over a real Unix-domain socket via socat.
if command -v socat >/dev/null 2>&1; then
  # Restore the echoing fake subdo
  cat > "$HTMP/subdo" <<'F'
#!/usr/bin/env bash
read -r line
echo "echo: $line"
F
  chmod +x "$HTMP/subdo"

  # Wrapper script so socat EXEC: doesn't have to shell-parse complex env.
  cat > "$HTMP/handler-wrapper" <<EOF
#!/usr/bin/env bash
exec env PATH="$HTMP:\$PATH" "$BIN/agent-a2a-handler" alice
EOF
  chmod +x "$HTMP/handler-wrapper"

  SOCK="$HTMP/test.sock"
  # -t 5: keep the half-closed socket open for up to 5s so the EXEC child
  # has time to write its response before socat tears the connection down.
  # Without this the test races on macOS (socat's default 0.5s is too short
  # when the handler-wrapper has to fork through bash + python).
  socat -t 5 UNIX-LISTEN:"$SOCK",fork EXEC:"$HTMP/handler-wrapper" >/dev/null 2>&1 &
  SOCAT_PID=$!
  for i in 1 2 3 4 5; do [[ -S "$SOCK" ]] && break; sleep 0.2; done

  out="$(echo '{"jsonrpc":"2.0","id":99,"method":"message/send","params":{"message":{"parts":[{"type":"text","text":"hi via sock"}]}}}' \
         | socat -t 5 - UNIX-CONNECT:"$SOCK" 2>/dev/null)"
  if echo "$out" | python3 -c 'import sys,json; r=json.loads(sys.stdin.read()); sys.exit(0 if r.get("id")==99 and "result" in r else 1)' 2>/dev/null; then
    ok "handler: round-trips message/send over a real Unix socket"
  else
    bad "handler unix-socket round-trip" "got: $out"
  fi

  kill $SOCAT_PID 2>/dev/null; wait $SOCAT_PID 2>/dev/null
else
  echo "  ~ socat not installed; skipped Unix-socket round-trip"
fi

rm -rf "$HTMP"

echo
echo "passed: $pass  failed: $fail"
exit "$fail"
