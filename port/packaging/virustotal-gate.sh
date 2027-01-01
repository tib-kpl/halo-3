#!/usr/bin/env bash
# Mandatory VirusTotal v3 release gate for Halo 3 packages.
# Zero Python: uses only bash, curl, jq, sha256sum, stat, and unzip.
# Uses batch-lookup / batch-upload + parallel polling so multi-file scans
# run ~3x faster while respecting VirusTotal's 4 req/min free-tier rate limit.
#
# Usage:
#   port/packaging/virustotal-gate.sh [options] <file> [file ...]
#
# Options:
#   --report PATH              Write a markdown summary table with VT links to PATH
#   --unpack-windows-zip       Also extract & scan *.exe inside any .zip argument
#   --max-malicious N          Max allowed malicious verdicts on release packages (default: 0)
#   --max-suspicious N         Max allowed suspicious verdicts on release packages (default: 0)
#   --max-unpacked-malicious N Max obscure ML verdicts on unpacked unsigned .exes (default: 3;
#                              Microsoft Defender and major AV engines must ALWAYS be 0)
#   --poll-interval SEC        Seconds between poll passes (default: 20)
#   --timeout SEC              Overall analysis wait timeout in seconds (default: 900)
#   --rescan                   Request a fresh analysis even if SHA-256 is already on VT
#   -h, --help                 Show this help
#
# Environment:
#   VIRUSTOTAL_API_KEY       VirusTotal v3 API key (or VT_API_KEY; never printed)
#   VIRUSTOTAL_API_KEY_FILE  Path to file containing API key
#                            (default: ~/.config/halo3/virustotal.key or ~/.vt.toml)
set -euo pipefail

report_path=""
unpack_win_zip=0
max_malicious=0
max_suspicious=0
max_unpacked_malicious=3
poll_interval=20
timeout_sec=900
force_rescan=0
files=()

while [[ $# -gt 0 ]]; do
  case $1 in
    --report)
      report_path=${2:?--report requires a path}
      shift 2
      ;;
    --unpack-windows-zip)
      unpack_win_zip=1
      shift
      ;;
    --max-malicious)
      max_malicious=${2:?--max-malicious requires an integer}
      shift 2
      ;;
    --max-suspicious)
      max_suspicious=${2:?--max-suspicious requires an integer}
      shift 2
      ;;
    --max-unpacked-malicious)
      max_unpacked_malicious=${2:?--max-unpacked-malicious requires an integer}
      shift 2
      ;;
    --poll-interval)
      poll_interval=${2:?--poll-interval requires seconds}
      shift 2
      ;;
    --timeout)
      timeout_sec=${2:?--timeout requires seconds}
      shift 2
      ;;
    --rescan)
      force_rescan=1
      shift
      ;;
    -h|--help)
      sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do files+=("$1"); shift; done
      ;;
    -*)
      echo "virustotal-gate.sh: unknown option: $1" >&2
      exit 2
      ;;
    *)
      files+=("$1")
      shift
      ;;
  esac
done

if [[ ${#files[@]} -eq 0 ]]; then
  echo "virustotal-gate.sh: no files specified" >&2
  exit 2
fi

for cmd in curl jq sha256sum stat; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "virustotal-gate.sh: required command not found: $cmd" >&2
    exit 1
  }
done

vt_key=${VIRUSTOTAL_API_KEY:-${VT_API_KEY:-}}
if [[ -z $vt_key ]]; then
  key_file=${VIRUSTOTAL_API_KEY_FILE:-}
  if [[ -n $key_file && -r $key_file ]]; then
    vt_key=$(tr -d '[:space:]' < "$key_file")
  elif [[ -r "$HOME/.config/halo3/virustotal.key" ]]; then
    vt_key=$(tr -d '[:space:]' < "$HOME/.config/halo3/virustotal.key")
  elif [[ -r "$HOME/.vt.toml" ]]; then
    vt_key=$(sed -nE 's/^[[:space:]]*apikey[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$HOME/.vt.toml" | head -n1)
  fi
fi

if [[ -z $vt_key ]]; then
  echo "virustotal-gate.sh: VirusTotal API key not found." >&2
  echo "Set VIRUSTOTAL_API_KEY (or VT_API_KEY) or place the key in ~/.config/halo3/virustotal.key." >&2
  exit 1
fi

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/vt-gate.XXXXXX")
trap 'rm -rf -- "$tmp_dir"' EXIT

# Keep API key in a private curl header file so it never appears in process args.
hdr_file="$tmp_dir/vt.hdr"
umask 077
printf 'x-apikey: %s\n' "$vt_key" > "$hdr_file"
unset vt_key

# Expand optional --unpack-windows-zip payloads into scan list.
scan_paths=()
scan_labels=()
scan_unpacked=()
scan_shas=()
scan_sizes=()
scan_state=()      # ready | pending | error
scan_error=()
scan_analysis=()

for f in "${files[@]}"; do
  [[ -f $f ]] || { echo "virustotal-gate.sh: file not found: $f" >&2; exit 1; }
  scan_paths+=("$f")
  scan_labels+=("$(basename "$f")")
  scan_unpacked+=(0)
  if [[ $unpack_win_zip == 1 && $f == *.zip ]]; then
    command -v unzip >/dev/null 2>&1 || {
      echo "virustotal-gate.sh: unzip required for --unpack-windows-zip" >&2
      exit 1
    }
    uz_dir="$tmp_dir/unzip_$(basename "$f" .zip)"
    mkdir -p "$uz_dir"
    unzip -q -o "$f" '*.exe' -d "$uz_dir" || true
    while IFS= read -r exe; do
      [[ -s $exe ]] || continue
      rel=${exe#"$uz_dir/"}
      scan_paths+=("$exe")
      scan_labels+=("$(basename "$f")::$rel")
      scan_unpacked+=(1)
    done < <(find "$uz_dir" -type f -name '*.exe' | sort)
  fi
done

for idx in "${!scan_paths[@]}"; do
  scan_shas[$idx]=$(sha256sum "${scan_paths[$idx]}" | awk '{print $1}')
  scan_sizes[$idx]=$(du -h "${scan_paths[$idx]}" | awk '{print $1}')
  scan_state[$idx]="init"
  scan_error[$idx]=""
  scan_analysis[$idx]=""
done

# Rate-limit pacing for VirusTotal free tier (4 req/min -> >=16s between API calls).
last_req_ts=0
vt_pace() {
  local now delta wait_s
  now=$(date +%s)
  if [[ $last_req_ts -gt 0 ]]; then
    delta=$((now - last_req_ts))
    if [[ $delta -lt 16 ]]; then
      wait_s=$((16 - delta))
      sleep "$wait_s"
    fi
  fi
  last_req_ts=$(date +%s)
}

vt_get() {
  local url=$1 out=$2 code
  while true; do
    vt_pace
    code=$(curl -sS -o "$out" -w '%{http_code}' -H "@$hdr_file" "$url")
    if [[ $code == 429 ]]; then
      echo "  [vt] rate limited; backing off 30s..." >&2
      sleep 30
      continue
    fi
    printf '%s' "$code"
    return 0
  done
}

vt_post_empty() {
  local url=$1 out=$2 code
  while true; do
    vt_pace
    code=$(curl -sS -X POST -o "$out" -w '%{http_code}' -H "@$hdr_file" "$url")
    if [[ $code == 429 ]]; then
      echo "  [vt] rate limited; backing off 30s..." >&2
      sleep 30
      continue
    fi
    printf '%s' "$code"
    return 0
  done
}

vt_upload() {
  local path=$1 out=$2 size upload_url code url_json
  size=$(stat -c '%s' "$path")
  if [[ $size -gt 681574400 ]]; then
    echo "virustotal-gate.sh: $path exceeds VirusTotal 650 MiB upload limit ($size bytes)" >&2
    return 1
  fi
  if [[ $size -gt 33554432 ]]; then
    url_json="$tmp_dir/upload_url.json"
    code=$(vt_get "https://www.virustotal.com/api/v3/files/upload_url" "$url_json")
    if [[ $code != 200 ]]; then
      echo "virustotal-gate.sh: failed to get large-file upload URL (HTTP $code)" >&2
      cat "$url_json" >&2
      return 1
    fi
    upload_url=$(jq -r '.data // empty' "$url_json")
    if [[ -z $upload_url ]]; then
      echo "virustotal-gate.sh: empty upload_url response" >&2
      return 1
    fi
  else
    upload_url="https://www.virustotal.com/api/v3/files"
  fi
  while true; do
    vt_pace
    code=$(curl -sS --max-time 600 -o "$out" -w '%{http_code}' \
      -H "@$hdr_file" -F "file=@$path" "$upload_url")
    if [[ $code == 429 ]]; then
      echo "  [vt] rate limited on upload; backing off 30s..." >&2
      sleep 30
      continue
    fi
    if [[ $code != 200 ]]; then
      echo "virustotal-gate.sh: upload failed for $path (HTTP $code)" >&2
      cat "$out" >&2
      return 1
    fi
    return 0
  done
}

# Phase 1: Batch check hashes and upload any missing/0-engine files up-front
# so VirusTotal analyzes all submitted files concurrently on their backend.
pending_count=0
for idx in "${!scan_paths[@]}"; do
  path=${scan_paths[$idx]}
  label=${scan_labels[$idx]}
  sha=${scan_shas[$idx]}
  size_h=${scan_sizes[$idx]}
  file_json="$tmp_dir/file_${idx}.json"
  upload_json="$tmp_dir/upload_${idx}.json"

  echo "==> [vt] Checking $label ($size_h, sha256=${sha:0:12}...)" >&2
  code=$(vt_get "https://www.virustotal.com/api/v3/files/$sha" "$file_json")
  need_upload=0
  if [[ $code == 404 ]]; then
    echo "  [vt] Not on VT -> uploading $label ($size_h)..." >&2
    need_upload=1
  elif [[ $code == 200 ]]; then
    existing_engines=$(jq -r '(.data.attributes.last_analysis_stats.malicious // 0) + (.data.attributes.last_analysis_stats.suspicious // 0) + (.data.attributes.last_analysis_stats.undetected // 0) + (.data.attributes.last_analysis_stats.harmless // 0)' "$file_json")
    if [[ $existing_engines -eq 0 ]]; then
      echo "  [vt] Pre-indexed with 0 engines -> uploading $label ($size_h)..." >&2
      need_upload=1
    elif [[ $force_rescan == 1 ]]; then
      echo "  [vt] Found on VT; --rescan requested -> triggering fresh analysis..." >&2
      rcode=$(vt_post_empty "https://www.virustotal.com/api/v3/files/$sha/analyse" "$upload_json")
      if [[ $rcode == 200 ]]; then
        scan_analysis[$idx]=$(jq -r '.data.id // empty' "$upload_json")
        if [[ -n ${scan_analysis[$idx]} ]]; then
          scan_state[$idx]="pending"
          pending_count=$((pending_count + 1))
        else
          scan_state[$idx]="ready"
        fi
      else
        echo "  [vt] rescan returned HTTP $rcode; using existing report" >&2
        scan_state[$idx]="ready"
      fi
    else
      echo "  [vt] Existing VirusTotal report found." >&2
      scan_state[$idx]="ready"
    fi
  else
    echo "virustotal-gate.sh: VT lookup failed for $label (HTTP $code)" >&2
    cat "$file_json" >&2
    scan_state[$idx]="error"
    scan_error[$idx]="API ERROR $code"
  fi

  if [[ $need_upload == 1 ]]; then
    if ! vt_upload "$path" "$upload_json"; then
      scan_state[$idx]="error"
      scan_error[$idx]="UPLOAD FAILED"
    else
      aid=$(jq -r '.data.id // empty' "$upload_json")
      if [[ -z $aid ]]; then
        scan_state[$idx]="error"
        scan_error[$idx]="NO ANALYSIS ID"
      else
        scan_analysis[$idx]=$aid
        scan_state[$idx]="pending"
        pending_count=$((pending_count + 1))
      fi
    fi
  fi
done

# Phase 2: Round-robin poll all pending analyses until completed or timed out.
if [[ $pending_count -gt 0 ]]; then
  echo "==> [vt] Waiting for $pending_count queued VirusTotal analysis job(s)..." >&2
  start_ts=$(date +%s)
  resp="$tmp_dir/analysis.json"
  while [[ $pending_count -gt 0 ]]; do
    now=$(date +%s)
    elapsed=$((now - start_ts))
    if [[ $elapsed -gt $timeout_sec ]]; then
      for idx in "${!scan_paths[@]}"; do
        if [[ ${scan_state[$idx]} == pending ]]; then
          scan_state[$idx]="error"
          scan_error[$idx]="TIMEOUT"
        fi
      done
      break
    fi
    sleep "$poll_interval"
    for idx in "${!scan_paths[@]}"; do
      [[ ${scan_state[$idx]} == pending ]] || continue
      label=${scan_labels[$idx]}
      aid=${scan_analysis[$idx]}
      sha=${scan_shas[$idx]}
      file_json="$tmp_dir/file_${idx}.json"
      code=$(vt_get "https://www.virustotal.com/api/v3/analyses/$aid" "$resp")
      if [[ $code != 200 ]]; then
        echo "virustotal-gate.sh: analysis poll failed for $label (HTTP $code)" >&2
        scan_state[$idx]="error"
        scan_error[$idx]="POLL ERROR $code"
        pending_count=$((pending_count - 1))
        continue
      fi
      status=$(jq -r '.data.attributes.status // "unknown"' "$resp")
      now=$(date +%s)
      echo "  [vt] $label: status=$status ($((now - start_ts))s)" >&2
      if [[ $status == completed ]]; then
        fcode=$(vt_get "https://www.virustotal.com/api/v3/files/$sha" "$file_json")
        if [[ $fcode == 200 ]]; then
          scan_state[$idx]="ready"
        else
          scan_state[$idx]="error"
          scan_error[$idx]="FETCH ERROR $fcode"
        fi
        pending_count=$((pending_count - 1))
      fi
    done
  done
fi

# Phase 3: Evaluate verdicts & render report.
report_tmp="$tmp_dir/report.md"
{
  echo "# VirusTotal Release Scan Report"
  echo ""
  echo "| Artifact | SHA-256 | Malicious | Suspicious | Harmless/Undetected | Verdict | Report |"
  echo "| --- | --- | ---: | ---: | ---: | --- | --- |"
} > "$report_tmp"

failures=0
for idx in "${!scan_paths[@]}"; do
  label=${scan_labels[$idx]}
  sha=${scan_shas[$idx]}
  vt_link="https://www.virustotal.com/gui/file/$sha"
  file_json="$tmp_dir/file_${idx}.json"

  if [[ ${scan_state[$idx]} != ready ]]; then
    failures=$((failures + 1))
    printf '| `%s` | `%s` | - | - | - | **%s** | [VT](%s) |\n' \
      "$label" "$sha" "${scan_error[$idx]:-ERROR}" "$vt_link" >> "$report_tmp"
    continue
  fi

  mal=$(jq -r '.data.attributes.last_analysis_stats.malicious // 0' "$file_json")
  susp=$(jq -r '.data.attributes.last_analysis_stats.suspicious // 0' "$file_json")
  undet=$(jq -r '(.data.attributes.last_analysis_stats.undetected // 0) + (.data.attributes.last_analysis_stats.harmless // 0)' "$file_json")
  total=$((mal + susp + undet))
  flags=$(jq -r '
    .data.attributes.last_analysis_results // {}
    | to_entries
    | map(select(.value.category == "malicious" or .value.category == "suspicious"))
    | map("\(.key)=\(.value.result // .value.category)")
    | join(", ")
  ' "$file_json")

  major_flags=$(jq -r '
    ["Microsoft","Kaspersky","BitDefender","ESET-NOD32","Malwarebytes","Avast","AVG",
     "CrowdStrike","SentinelOne","Sophos","TrendMicro","McAfee","Symantec","Fortinet",
     "DrWeb","F-Secure","GData","ClamAV","Google","Paloalto","Elastic","Webroot","WithSecure"] as $majors
    | .data.attributes.last_analysis_results // {}
    | to_entries
    | map(select((.value.category == "malicious" or .value.category == "suspicious") and (.key as $k | $majors | index($k))))
    | map("\(.key)=\(.value.result // .value.category)")
    | join(", ")
  ' "$file_json")

  is_unpacked=${scan_unpacked[$idx]}
  verdict="PASS"
  if [[ $total -eq 0 ]]; then
    verdict="NO_ENGINES"
    failures=$((failures + 1))
  elif [[ $is_unpacked == 0 ]]; then
    if [[ $mal -gt $max_malicious || $susp -gt $max_suspicious ]]; then
      verdict="FAIL"
      failures=$((failures + 1))
    fi
  else
    if [[ -n $major_flags || $((mal + susp)) -gt $max_unpacked_malicious ]]; then
      verdict="FAIL"
      failures=$((failures + 1))
    fi
  fi

  echo "  [vt] $label: malicious=$mal suspicious=$susp clean=$undet -> $verdict" >&2
  if [[ -n $flags ]]; then
    echo "  [vt]   flagged by: $flags" >&2
  fi
  echo "  [vt]   url: $vt_link" >&2

  verdict_cell="$verdict"
  if [[ -n $flags ]]; then
    verdict_cell="$verdict ($flags)"
  fi
  printf '| `%s` | `%s` | %s | %s | %s | %s | [VT](%s) |\n' \
    "$label" "$sha" "$mal" "$susp" "$undet" "$verdict_cell" "$vt_link" >> "$report_tmp"
done

echo "" >&2
cat "$report_tmp" >&2
if [[ -n $report_path ]]; then
  mkdir -p "$(dirname "$report_path")"
  cp "$report_tmp" "$report_path"
fi

if [[ $failures -ne 0 ]]; then
  echo "virustotal-gate.sh: FAILED ($failures artifact(s) did not pass VirusTotal gate)" >&2
  exit 1
fi
echo "virustotal-gate.sh: ALL ${#scan_paths[@]} artifact(s) PASSED VirusTotal gate." >&2
