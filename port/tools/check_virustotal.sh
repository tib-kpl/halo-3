#!/usr/bin/env bash
# Pre-release VirusTotal v3 API scan gate for Windows release artifacts (.msi / .zip).
#
# Usage:
#   port/tools/check_virustotal.sh [options] [file ...]
#
# Options:
#   --max-detections N     Fail if malicious+suspicious count > N (default: $VT_MAX_DETECTIONS or 2)
#   --allow-major-vendor   Do not auto-fail on BitDefender or Microsoft detections
#   --no-upload            Only look up existing SHA-256 reports; fail if not yet scanned
#   --rescan               Force re-analysis even if a cached report exists
#   --timeout SEC          Max seconds to wait for each scan to finish (default: 600)
#   --dist-dir DIR         Directory to scan when no files are passed (default: build-pc/dist)
#
# API Key Discovery (first match wins):
#   1. $VT_API_KEY or $VIRUSTOTAL_API_KEY
#   2. ~/.config/halo3/virustotal.key  (single line, chmod 600)
#   3. ~/.vt.toml                      (standard vt-cli config: apikey="...")
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$script_dir/../.." && pwd)

max_detections=${VT_MAX_DETECTIONS:-2}
allow_major_vendor=${VT_ALLOW_MAJOR_VENDOR:-0}
no_upload=0
force_rescan=0
timeout_sec=${VT_TIMEOUT_SEC:-600}
dist_dir="$repo/build-pc/dist"
files=()

while [[ $# -gt 0 ]]; do
  case $1 in
    --max-detections)   max_detections=$2; shift 2 ;;
    --allow-major-vendor) allow_major_vendor=1; shift ;;
    --no-upload)        no_upload=1; shift ;;
    --rescan)           force_rescan=1; shift ;;
    --timeout)          timeout_sec=$2; shift 2 ;;
    --dist-dir)         dist_dir=$2; shift 2 ;;
    -h|--help)
      sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --) shift; files+=("$@"); break ;;
    -*) echo "check_virustotal: unknown option '$1'" >&2; exit 2 ;;
    *)  files+=("$1"); shift ;;
  esac
done

for cmd in curl jq sha256sum stat; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "check_virustotal: required tool '$cmd' not found" >&2
    exit 1
  }
done

resolve_api_key() {
  if [[ -n ${VT_API_KEY:-} ]]; then
    printf '%s' "$VT_API_KEY"
    return 0
  fi
  if [[ -n ${VIRUSTOTAL_API_KEY:-} ]]; then
    printf '%s' "$VIRUSTOTAL_API_KEY"
    return 0
  fi
  local keyfile="$HOME/.config/halo3/virustotal.key"
  if [[ -r $keyfile ]]; then
    tr -d ' \t\r\n' < "$keyfile"
    return 0
  fi
  local vttoml="$HOME/.vt.toml"
  if [[ -r $vttoml ]]; then
    sed -nE 's/^[[:space:]]*apikey[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$vttoml" | head -n1
    return 0
  fi
  return 1
}

api_key=$(resolve_api_key || true)
if [[ -z $api_key ]]; then
  echo "check_virustotal: ERROR: No VirusTotal API key configured." >&2
  echo "  Get a free API key at https://www.virustotal.com/gui/my-apikey and save it via:" >&2
  echo "    mkdir -p ~/.config/halo3 && chmod 700 ~/.config/halo3" >&2
  echo "    printf '%s\\n' '<YOUR_KEY>' > ~/.config/halo3/virustotal.key && chmod 600 ~/.config/halo3/virustotal.key" >&2
  echo "  Or export VT_API_KEY='<YOUR_KEY>'." >&2
  exit 2
fi

if (( ${#files[@]} == 0 )); then
  shopt -s nullglob
  files=("$dist_dir"/*.msi "$dist_dir"/*Windows-Portable.zip)
  shopt -u nullglob
fi

if (( ${#files[@]} == 0 )); then
  echo "check_virustotal: ERROR: no Windows release artifacts (.msi / *Windows-Portable.zip) found in $dist_dir" >&2
  exit 1
fi

vt_api="https://www.virustotal.com/api/v3"
tmp_resp=$(mktemp /tmp/vt-check.XXXXXX.json)
trap 'rm -f "$tmp_resp"' EXIT

# Respect VirusTotal free-tier rate limit (4 requests / minute -> 16s spacing between API calls)
last_req_ts=0
VT_HTTP_CODE=""

vt_throttle() {
  local now elapsed wait_s
  now=$(date +%s)
  elapsed=$((now - last_req_ts))
  if (( last_req_ts > 0 && elapsed < 16 )); then
    wait_s=$((16 - elapsed))
    sleep "$wait_s"
  fi
  last_req_ts=$(date +%s)
}

vt_get() {
  local url=$1 tries=0
  while true; do
    vt_throttle
    VT_HTTP_CODE=$(curl -sS -w '%{http_code}' -o "$tmp_resp" \
      -H "x-apikey: $api_key" \
      -H "Accept: application/json" \
      "$url")
    if [[ $VT_HTTP_CODE == "429" && $tries -lt 4 ]]; then
      tries=$((tries + 1))
      echo "    rate-limited (HTTP 429); sleeping 60s before retry $tries..." >&2
      sleep 60
      last_req_ts=$(date +%s)
      continue
    fi
    return 0
  done
}

vt_post_file() {
  local url=$1 file=$2 tries=0
  while true; do
    vt_throttle
    VT_HTTP_CODE=$(curl -sS -w '%{http_code}' -o "$tmp_resp" \
      -H "x-apikey: $api_key" \
      -H "Accept: application/json" \
      -F "file=@${file}" \
      "$url")
    if [[ $VT_HTTP_CODE == "429" && $tries -lt 4 ]]; then
      tries=$((tries + 1))
      echo "    rate-limited (HTTP 429); sleeping 60s before retry $tries..." >&2
      sleep 60
      last_req_ts=$(date +%s)
      continue
    fi
    return 0
  done
}

overall_fail=0

for f in "${files[@]}"; do
  if [[ ! -f $f ]]; then
    echo "check_virustotal: ERROR: file not found: $f" >&2
    overall_fail=1
    continue
  fi
  base=$(basename "$f")
  sha=$(sha256sum "$f" | cut -d' ' -f1)
  fsize=$(stat -c%s "$f")
  echo "==> VirusTotal check: $base ($((fsize / 1048576)) MiB, sha256=$sha)"
  echo "    URL: https://www.virustotal.com/gui/file/$sha"

  vt_get "$vt_api/files/$sha"
  http_code=$VT_HTTP_CODE
  analysis_id=""

  if [[ $http_code == "200" && $force_rescan == 1 ]]; then
    echo "    cached report found; requesting fresh re-analysis..."
    vt_throttle
    rc=$(curl -sS -w '%{http_code}' -o "$tmp_resp" -X POST \
      -H "x-apikey: $api_key" "$vt_api/files/$sha/analyse")
    if [[ $rc != "200" ]]; then
      echo "    ERROR: rescan request failed (HTTP $rc)" >&2
      overall_fail=1
      continue
    fi
    analysis_id=$(jq -r '.data.id // empty' "$tmp_resp")
  elif [[ $http_code == "404" ]]; then
    if (( no_upload )); then
      echo "    FAIL: hash not yet on VirusTotal (--no-upload set)" >&2
      overall_fail=1
      continue
    fi
    upload_url="$vt_api/files"
    if (( fsize > 33554432 )); then
      echo "    file > 32 MiB; requesting large upload URL..."
      vt_get "$vt_api/files/upload_url"
      if [[ $VT_HTTP_CODE != "200" ]]; then
        echo "    ERROR: failed to get large upload URL (HTTP $VT_HTTP_CODE)" >&2
        overall_fail=1
        continue
      fi
      upload_url=$(jq -r '.data // empty' "$tmp_resp")
    fi
    echo "    uploading $base to VirusTotal..."
    vt_post_file "$upload_url" "$f"
    if [[ $VT_HTTP_CODE != "200" ]]; then
      echo "    ERROR: upload failed (HTTP $VT_HTTP_CODE): $(cat "$tmp_resp")" >&2
      overall_fail=1
      continue
    fi
    analysis_id=$(jq -r '.data.id // empty' "$tmp_resp")
  elif [[ $http_code != "200" ]]; then
    echo "    ERROR: VirusTotal lookup failed (HTTP $http_code): $(cat "$tmp_resp")" >&2
    overall_fail=1
    continue
  fi

  if [[ -n $analysis_id ]]; then
    echo "    waiting for analysis $analysis_id (timeout ${timeout_sec}s)..."
    deadline=$(( $(date +%s) + timeout_sec ))
    while true; do
      vt_get "$vt_api/analyses/$analysis_id"
      if [[ $VT_HTTP_CODE != "200" ]]; then
        echo "    ERROR: analysis poll failed (HTTP $VT_HTTP_CODE)" >&2
        overall_fail=1
        break
      fi
      status=$(jq -r '.data.attributes.status // "unknown"' "$tmp_resp")
      if [[ $status == "completed" ]]; then
        break
      fi
      if (( $(date +%s) >= deadline )); then
        echo "    ERROR: timed out waiting for VirusTotal analysis (status=$status)" >&2
        overall_fail=1
        break
      fi
      echo "    ... status=$status (next check in 20s)"
      sleep 4
    done
    # Fetch full file report after analysis completes
    vt_get "$vt_api/files/$sha"
    if [[ $VT_HTTP_CODE != "200" ]]; then
      echo "    ERROR: post-analysis report fetch failed (HTTP $VT_HTTP_CODE)" >&2
      overall_fail=1
      continue
    fi
  fi

  # If VT already has the hash but its analysis is still queued (0 engines reported), poll until populated.
  poll_deadline=$(( $(date +%s) + timeout_sec ))
  while true; do
    mal=$(jq -r '.data.attributes.last_analysis_stats.malicious // 0' "$tmp_resp")
    susp=$(jq -r '.data.attributes.last_analysis_stats.suspicious // 0' "$tmp_resp")
    undet=$(jq -r '.data.attributes.last_analysis_stats.undetected // 0' "$tmp_resp")
    harm=$(jq -r '.data.attributes.last_analysis_stats.harmless // 0' "$tmp_resp")
    total=$((mal + susp + undet + harm))
    if (( total >= 30 )); then
      break
    fi
    if (( $(date +%s) >= poll_deadline )); then
      echo "    ERROR: VirusTotal report remained incomplete ($total engines) after ${timeout_sec}s" >&2
      overall_fail=1
      break
    fi
    echo "    ... waiting for engine results ($total engines so far; next check in 20s)"
    sleep 4
    vt_get "$vt_api/files/$sha"
    if [[ $VT_HTTP_CODE != "200" ]]; then
      echo "    ERROR: VirusTotal poll failed (HTTP $VT_HTTP_CODE)" >&2
      overall_fail=1
      break
    fi
  done
  if (( total < 30 )); then
    continue
  fi
  flagged=$((mal + susp))

  echo "    Result: $flagged / $total flagged (malicious=$mal, suspicious=$susp)"
  if (( flagged > 0 )); then
    jq -r '.data.attributes.last_analysis_results | to_entries[] | select(.value.category == "malicious" or .value.category == "suspicious") | "      - \(.key): \(.value.result // .value.category) (\(.value.category))"' "$tmp_resp"
  fi

  major_hit=""
  if (( ! allow_major_vendor )); then
    major_hit=$(jq -r '.data.attributes.last_analysis_results | to_entries[] | select((.key == "BitDefender" or .key == "Microsoft") and (.value.category == "malicious" or .value.category == "suspicious")) | "\(.key)=\(.value.result // .value.category)"' "$tmp_resp" | tr '\n' ' ')
  fi

  if (( flagged > max_detections )); then
    echo "    FAIL: $base exceeded max detections ($flagged > $max_detections)" >&2
    overall_fail=1
  elif [[ -n $major_hit ]]; then
    echo "    FAIL: $base flagged by major vendor: $major_hit" >&2
    overall_fail=1
  else
    echo "    PASS: $base ($flagged / $total <= $max_detections)"
  fi
done

if (( overall_fail )); then
  echo "check_virustotal: FAILED" >&2
  exit 1
fi
echo "check_virustotal: ALL ARTIFACTS PASSED"
