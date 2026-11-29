#!/bin/bash
# Espera la compilación en GitHub Actions del commit actual (HEAD) y, si falla,
# muestra las líneas "error:" del registro. Uso: bash ios/scripts/wait_build.sh
cd "$(git rev-parse --show-toplevel)" || exit 1
REPO="tenkachi-max/Alternative-HeyCyan-App-and-SDK"
API="https://api.github.com/repos/$REPO"
AUTH=()
[ -n "$GITHUB_TOKEN" ] && AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")
h=$(git rev-parse --short=7 HEAD)
for i in $(seq 1 12); do
  id=$(curl -s "${AUTH[@]}" "$API/actions/runs?per_page=8" | python3 -c "
import json,sys;d=json.load(sys.stdin)
r=[r['id'] for r in d.get('workflow_runs',[]) if r['name'].startswith('Build') and r['head_sha'].startswith('$h')]
print(r[0] if r else '')")
  [ -n "$id" ] && break; sleep 10
done
[ -z "$id" ] && { echo "No encontré la compilación de $h"; exit 1; }
echo "run $id  →  https://github.com/$REPO/actions/runs/$id"
for i in $(seq 1 40); do
  s=$(curl -s "${AUTH[@]}" "$API/actions/runs/$id" | python3 -c "import json,sys;d=json.load(sys.stdin);print(d['status'],d['conclusion'])")
  case "$s" in completed*) break;; esac; sleep 20
done
echo "$s"
if [[ "$s" != *success* ]]; then
  jid=$(curl -s "${AUTH[@]}" "$API/actions/runs/$id/jobs" | python3 -c "import json,sys;print(json.load(sys.stdin)['jobs'][0]['id'])")
  curl -sL "${AUTH[@]}" "$API/actions/jobs/$jid/logs" -o /tmp/job.log
  grep -E "error:" /tmp/job.log | sed -E 's/^[0-9T:.Z-]+ //' | sed -E 's#/Users/runner/work/[^ ]*/ios/##' | sort -u | head -60
  exit 1
fi
