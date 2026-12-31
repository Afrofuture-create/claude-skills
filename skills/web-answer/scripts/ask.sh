#!/usr/bin/env bash
# Get a web-grounded, cited answer from the Perplexity Agent API (POST /v1/agent).
# Docs: https://docs.perplexity.ai/docs/agent-api/quickstart
#
# Usage:
#   ask.sh [options] "question"
#   ask.sh --render response.json      # print a saved raw response as answer + sources
#
# Options:
#   -e, --effort LEVEL     fast | low | medium | high | xhigh | ultra (default: low)
#   -m, --model MODEL      e.g. openai/gpt-6.2-sol. With --effort, overrides the
#                          effort level's default model. Without --effort, the
#                          request enables the web_search tool itself.
#   -p, --previous ID      continue a conversation from a prior response id
#   -s, --schema FILE      JSON Schema file; the answer comes back as JSON
#   -i, --instructions TXT system instructions for the run
#   -r, --raw              print the raw JSON response instead of answer + sources
#
# The API key is read from PERPLEXITY_API_KEY and passed to curl on stdin, so it
# never appears in the process list, in output or in logs.
set -euo pipefail

API_URL="${PERPLEXITY_BASE_URL:-https://api.perplexity.ai}/v1/agent"

die() { echo "ask.sh: $1" >&2; exit "${2:-1}"; }

# Print the answer text, then numbered sources, from a raw Agent API response.
render() {
  local file="$1"
  local status
  status=$(jq -r '.status // empty' "$file")
  if [[ "$status" == "incomplete" ]]; then
    echo "Note: the run stopped early (status: incomplete): $(jq -r '.incomplete_details // {} | tostring' "$file")" >&2
  fi
  # Answer: output[] items of type "message" -> content[] of type "output_text".
  jq -r '[.output[]? | select(.type == "message") | .content[]? | select(.type == "output_text") | .text] | join("\n\n")' "$file"
  # Sources: search_results items and url_citation annotations, de-duplicated by URL.
  jq -r '
    [ (.output[]? | select(.type == "search_results") | .results[]? | {title, url}),
      (.output[]? | select(.type == "message") | .content[]? | .annotations[]?
         | select(.type == "url_citation") | {title, url}) ]
    | map(select(.url != null)) | unique_by(.url)
    | if length > 0 then
        "\nSources:", (to_entries[] | "[\(.key + 1)] \(.value.title // "(untitled)") - \(.value.url)")
      else empty end' "$file"
  local id
  id=$(jq -r '.id // empty' "$file")
  [[ -n "$id" ]] && echo "Response id (for follow-ups with -p): $id" >&2
  return 0
}

effort="" model="" previous="" schema="" instructions="" raw=0 question=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -e|--effort) effort="${2:?missing value for $1}"; shift 2 ;;
    -m|--model) model="${2:?missing value for $1}"; shift 2 ;;
    -p|--previous) previous="${2:?missing value for $1}"; shift 2 ;;
    -s|--schema) schema="${2:?missing value for $1}"; shift 2 ;;
    -i|--instructions) instructions="${2:?missing value for $1}"; shift 2 ;;
    -r|--raw) raw=1; shift ;;
    --render) [[ -f "${2:-}" ]] || die "--render needs a saved response file" 2; render "$2"; exit 0 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --) shift; question="$*"; break ;;
    -*) die "unknown option: $1 (see --help)" 2 ;;
    *) question="${question:+$question }$1"; shift ;;
  esac
done

[[ -n "$question" ]] || die "no question given (see --help)" 2
command -v jq >/dev/null || die "jq is required"
command -v curl >/dev/null || die "curl is required"
if [[ -z "${PERPLEXITY_API_KEY:-}" ]]; then
  die "PERPLEXITY_API_KEY is not set. Create a key at https://console.perplexity.ai (API Keys), then run: export PERPLEXITY_API_KEY=... in your own terminal. Never paste the key into a chat." 3
fi
case "$effort" in ""|fast|low|medium|high|xhigh|ultra) ;; *) die "--effort must be fast, low, medium, high, xhigh or ultra" 2 ;; esac
[[ -z "$effort" && -z "$model" ]] && effort="low"

if [[ -n "$schema" ]]; then
  [[ -f "$schema" ]] || die "schema file not found: $schema" 2
  jq -e 'type == "object"' "$schema" >/dev/null 2>&1 || die "schema file is not a JSON object: $schema" 2
fi

# Build the request body safely with jq (no string interpolation of user input).
body=$(jq -n \
  --arg input "$question" \
  --arg effort "$effort" \
  --arg model "$model" \
  --arg previous "$previous" \
  --arg instructions "$instructions" \
  --slurpfile schema <( [[ -n "$schema" ]] && cat "$schema" || echo 'null' ) \
  '{input: $input}
   + (if $effort != "" then {effort: $effort} else {} end)
   + (if $model != "" then {model: $model} else {} end)
   # A bare model has no tools; turn on web grounding explicitly.
   + (if $effort == "" then {tools: [{type: "web_search"}], max_steps: 3} else {} end)
   + (if $instructions != "" then {instructions: $instructions}
      elif $effort == "" then {instructions: "Search the web before answering."} else {} end)
   + (if $previous != "" then {previous_response_id: $previous} else {} end)
   + (if $schema[0] != null then
        {response_format: {type: "json_schema", json_schema: {name: "answer", schema: $schema[0]}}}
      else {} end)')

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# One request. The key goes to curl as a config file on stdin.
call() {
  printf 'header = "Authorization: Bearer %s"\n' "$PERPLEXITY_API_KEY" |
    curl --config - --silent --show-error --fail-with-body \
      --max-time 600 \
      --dump-header "$tmp/headers" \
      --output "$tmp/response.json" \
      --write-out '%{http_code}' \
      -H "Content-Type: application/json" \
      --data-binary "$body" \
      "$API_URL"
}

attempt=1
while :; do
  set +e
  code=$(call)
  rc=$?
  set -e
  if [[ "$rc" -eq 0 ]]; then break; fi
  if [[ "$code" == "429" && "$attempt" -lt 3 ]]; then
    wait=$(awk 'tolower($1) == "retry-after:" { gsub("\r", "", $2); print $2 }' "$tmp/headers" | tail -n 1)
    [[ "$wait" =~ ^[0-9]+$ ]] || wait=$((attempt * 5))
    (( wait > 120 )) && wait=120
    echo "Rate limited (429). Retrying in ${wait}s..." >&2
    sleep "$wait"
    attempt=$((attempt + 1))
    continue
  fi
  msg=$(jq -r '.error.message // .message // empty' "$tmp/response.json" 2>/dev/null || true)
  case "$code" in
    401) die "HTTP 401: the API key was rejected. Check PERPLEXITY_API_KEY; if it may have leaked, rotate it at https://console.perplexity.ai. ${msg}" 4 ;;
    429) die "HTTP 429: still rate limited after retries. See https://docs.perplexity.ai/docs/admin/rate-limits-usage-tiers. ${msg}" 5 ;;
    000) die "request failed before a response (curl exit $rc): network or timeout" 6 ;;
    *) die "HTTP $code: ${msg:-request failed}" 1 ;;
  esac
done

if [[ "$raw" -eq 1 ]]; then
  cat "$tmp/response.json"
else
  render "$tmp/response.json"
fi
