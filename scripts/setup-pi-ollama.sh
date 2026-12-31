#!/usr/bin/env bash
# setup-pi-ollama.sh — register an `ollama` provider in pi's models.json so
# `pi --provider ollama --model <name>` routes to a local ollama daemon.
#
# Why this exists:
#   pi (mariozechner/pi-coding-agent) supports custom providers via
#   ~/.pi/agent/models.json. Out of the box it ships an `apfel` provider that
#   already points at http://127.0.0.1:11434/v1 (ollama's OpenAI-compatible
#   endpoint), but with only Apple Foundation Model listed. This script
#   discovers the models you actually have via `ollama list` and writes a
#   real `ollama` provider entry that knows about all of them.
#
# Idempotent. Safe to re-run. Backs up models.json before touching it.
#
# Usage:
#   scripts/setup-pi-ollama.sh
#   scripts/setup-pi-ollama.sh --print          # show JSON, don't write
#   scripts/setup-pi-ollama.sh --dry-run        # show diff, don't write
#   PI_DIR=~/.pi/agent scripts/setup-pi-ollama.sh
#
# After running:
#   pi --provider ollama --model qwen3:0.6b -p "hello"

set -euo pipefail
PROG="${0##*/}"

usage() {
  cat <<EOF
$PROG — register an ollama provider in pi's models.json

USAGE
  $PROG [--print] [--dry-run] [--ollama-url URL] [--include-cloud]

OPTIONS
  --print          print the new models.json to stdout, don't write
  --dry-run        write nothing, only show what would change
  --ollama-url URL ollama base URL (default: http://127.0.0.1:11434/v1)
  --include-cloud  also register known ollama Cloud tags (gpt-oss:20b-cloud,
                   gpt-oss:120b-cloud, gemma4:31b-cloud, deepseek-v3.1:671b-cloud,
                   kimi-k2:1t-cloud). \`ollama list\` doesn't include these
                   until you've used them at least once locally, so they're
                   added from a known list. Requires \`ollama signin\` to use.
  -h, --help

ENVIRONMENT
  PI_DIR           pi config dir (default: \$HOME/.pi/agent)

EXIT
  0 success / 1 ollama not running / 2 jq missing / 3 pi config missing
EOF
}

PRINT_ONLY=0
DRY_RUN=0
OLLAMA_URL="http://127.0.0.1:11434/v1"
INCLUDE_CLOUD=0

# Cloud tags ollama routes to its hosted infrastructure. Maintained by
# hand because there's no public API to list cloud-only tags. As of
# 2026-05, these are what ollama.com/library exposes with -cloud suffix.
CLOUD_TAGS=(
  gpt-oss:20b-cloud
  gpt-oss:120b-cloud
  gemma4:31b-cloud
  deepseek-v3.1:671b-cloud
  kimi-k2:1t-cloud
)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --print)         PRINT_ONLY=1; shift ;;
    --dry-run)       DRY_RUN=1;    shift ;;
    --ollama-url)    OLLAMA_URL="$2"; shift 2 ;;
    --include-cloud) INCLUDE_CLOUD=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               echo "$PROG: unknown option '$1'" >&2; exit 2 ;;
  esac
done

PI_DIR="${PI_DIR:-$HOME/.pi/agent}"
MODELS="$PI_DIR/models.json"

# --- preflight -------------------------------------------------------------
command -v jq >/dev/null 2>&1 || {
  echo "$PROG: jq required (brew install jq)" >&2; exit 2
}
command -v ollama >/dev/null 2>&1 || {
  echo "$PROG: ollama not on PATH (brew install ollama)" >&2; exit 1
}
[[ -d "$PI_DIR" ]] || {
  echo "$PROG: pi config dir not found at $PI_DIR" >&2
  echo "       run pi once first, or set PI_DIR" >&2
  exit 3
}

# --- discover installed ollama models -------------------------------------
# `ollama list` columns: NAME ID SIZE MODIFIED
MODELS_LIST=()   # no mapfile: the bash of macOS is 3.2
while IFS= read -r m; do MODELS_LIST+=("$m"); done < <(ollama list 2>/dev/null | awk 'NR>1 && $1 != "" {print $1}')
if [[ ${#MODELS_LIST[@]} -eq 0 ]]; then
  echo "$PROG: ollama list returned no models — pull one first:" >&2
  echo "       ollama pull qwen3:0.6b" >&2
  exit 1
fi

if [[ "$INCLUDE_CLOUD" == 1 ]]; then
  # Append cloud tags that aren't already in the local list.
  for ctag in "${CLOUD_TAGS[@]}"; do
    seen=0
    for existing in "${MODELS_LIST[@]}"; do
      [[ "$existing" == "$ctag" ]] && { seen=1; break; }
    done
    [[ $seen == 0 ]] && MODELS_LIST+=("$ctag")
  done
fi

echo "  found ${#MODELS_LIST[@]} ollama model(s)$([[ $INCLUDE_CLOUD == 1 ]] && echo ' (incl. cloud)'):"
for m in "${MODELS_LIST[@]}"; do echo "    - $m"; done

# --- build the ollama provider object as JSON -----------------------------
# Best-effort context windows: most ollama models default to 4K but
# accept overrides at runtime. We list 8K as a safe lower bound; pi will
# still respect the model's actual capability when it reports it.
provider_json=$(
  jq -n \
    --arg url "$OLLAMA_URL" \
    --argjson models "$(printf '%s\n' "${MODELS_LIST[@]}" \
        | jq -Rn '[inputs | select(length>0) | {
            id: .,
            name: ("Ollama: " + .),
            reasoning: false,
            input: ["text"],
            contextWindow: 8192,
            maxTokens: 2048,
            cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 }
          }]')" \
    '{
      baseUrl: $url,
      api: "openai-completions",
      apiKey: "ollama",
      compat: {
        supportsDeveloperRole: false,
        supportsReasoningEffort: false
      },
      models: $models
    }'
)

# --- merge into models.json ------------------------------------------------
if [[ -f "$MODELS" ]]; then
  current="$(cat "$MODELS")"
else
  current='{"providers": {}}'
fi

new=$(jq --argjson p "$provider_json" '.providers.ollama = $p' <<<"$current")

if [[ "$PRINT_ONLY" == 1 ]]; then
  printf '%s\n' "$new"
  exit 0
fi

if [[ "$DRY_RUN" == 1 ]]; then
  echo
  echo "  --- diff (current vs new) ---"
  diff <(printf '%s\n' "$current" | jq -S .) \
       <(printf '%s\n' "$new"     | jq -S .) || true
  echo "  -----------------------------"
  echo "  (dry-run, nothing written)"
  exit 0
fi

# Backup, then write.
if [[ -f "$MODELS" ]]; then
  cp "$MODELS" "$MODELS.bak.$(date +%Y%m%d-%H%M%S)"
fi
printf '%s\n' "$new" > "$MODELS"

echo
echo "✓ pi → ollama provider registered"
echo "  config : $MODELS"
echo "  models : ${#MODELS_LIST[@]} entries under provider 'ollama'"
echo
echo "Try it:"
echo "  pi --provider ollama --model ${MODELS_LIST[0]} -p \"say hello\""
