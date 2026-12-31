#!/usr/bin/env bash
# Download a Google Drive file of any size through the Drive API.
# Usage: fetch_drive.sh <drive-file-id-or-url> [out-dir]
# The API key is added by the session's network proxy (network secret for
# www.googleapis.com, header x-goog-api-key); this script never sees it.
# Works only for files shared as "Anyone with the link can view".
set -euo pipefail

arg="${1:?usage: fetch_drive.sh <file-id-or-url> [out-dir]}"
out="${2:-./large-files}"
mkdir -p "$out"

# Pull the file id out of the common Drive URL shapes.
id="$arg"
if [[ "$arg" == *"/d/"* ]]; then id="${arg#*/d/}"; id="${id%%/*}"; id="${id%%\?*}"; fi
if [[ "$arg" == *"id="* ]]; then id="${arg#*id=}"; id="${id%%&*}"; fi
if [[ "$arg" == *"/folders/"* ]]; then
  echo "That is a folder link. Pass a file link or id; list the folder with the Google Drive connector first." >&2
  exit 2
fi

api="https://www.googleapis.com/drive/v3/files/$id"
meta=$(curl -sS --fail-with-body "$api?fields=name,mimeType,size&supportsAllDrives=true") || {
  echo "Metadata request failed: $meta" >&2
  echo "Check: the file is shared 'Anyone with the link', and the API key network secret is saved." >&2
  exit 1
}
name=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])' <<<"$meta")
mime=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["mimeType"])' <<<"$meta")
safe=$(python3 -c 'import re,sys; print(re.sub(r"[^A-Za-z0-9._-]+","_",sys.argv[1]).strip("_") or "file")' "$name")

case "$mime" in
  application/vnd.google-apps.document|application/vnd.google-apps.presentation|application/vnd.google-apps.drawing)
    url="$api/export?mimeType=application/pdf"; safe="${safe%.pdf}.pdf" ;;
  application/vnd.google-apps.spreadsheet)
    url="$api/export?mimeType=application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"; safe="$safe.xlsx" ;;
  application/vnd.google-apps.*)
    echo "Can't download Google type $mime." >&2; exit 1 ;;
  *)
    url="$api?alt=media&supportsAllDrives=true&acknowledgeAbuse=false" ;;
esac

curl -sS --fail -L -o "$out/$safe" "$url"
echo "$out/$safe"
