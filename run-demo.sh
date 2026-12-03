#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
: "${GREGALE_TOKEN:?Export a key for a disposable Gregale workspace}"
export GREGALE_API=https://api.gregale.dev
for cmd in gregale curl jq openssl; do command -v "$cmd" >/dev/null; done
umask 077
tmp=$(mktemp -d)
export XDG_STATE_HOME="$tmp/state"
slug=dot-route-budget-$(openssl rand -hex 7)
id=
uuid='strings | select(test("^[0-9a-f]{32}$|^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"))'
g(){ gregale --non-interactive --json "$@"; }
same_app(){ g app get "$slug" | jq -e --arg id "$id" --arg slug "$slug" '.id==$id and .slug==$slug' >/dev/null; }
cleanup(){
  local rc=$? gone=0
  trap - EXIT
  trap '' INT TERM
  set +e
  if [[ -n "$id" ]]; then
    if g app get "$slug" >"$tmp/app" 2>"$tmp/err"; then
      if jq -e --arg id "$id" --arg slug "$slug" '.id==$id and .slug==$slug' "$tmp/app" >/dev/null; then
        g app delete "$slug" --yes >"$tmp/delete" 2>"$tmp/delete-err" || true
        if ! g app get "$slug" >"$tmp/app" 2>"$tmp/err" && jq -e '.status==404' "$tmp/err" >/dev/null; then gone=1; fi
      fi
    elif jq -e '.status==404' "$tmp/err" >/dev/null; then gone=1; fi
    if [[ $gone == 1 ]]; then echo 'Cleanup verified: app gone'
    else echo "Cleanup unverified: $slug ($id)" >&2; [[ $rc != 0 ]] || rc=1; fi
  fi
  rm -rf "$tmp"
  exit "$rc"
}
trap cleanup EXIT
trap 'printf "Demo stopped near line %s.\n" "$LINENO" >&2' ERR
trap 'exit 130' INT
trap 'exit 143' TERM
printf 'Reserving synthetic app candidate %s\n' "$slug"
status=$(curl -q -sS --max-time 30 --config - --output "$tmp/create" --write-out '%{http_code}' \
  --json "$(jq -nc --arg slug "$slug" '{slug:$slug,type:"app",require_authn:false}')" "$GREGALE_API/v1/apps" <<AUTH
header = "Authorization: Bearer $GREGALE_TOKEN"
AUTH
)
[[ "$status" == 201 ]] || { echo "No fresh app receipt, HTTP $status" >&2; exit 1; }
id=$(jq -er --arg slug "$slug" 'select(.slug==$slug and .require_authn==false)|.id|'"$uuid" "$tmp/create")
printf 'Verified disposable app %s (%s)\n' "$slug" "$id"



same_app
g deploy --name "$slug" --path "$PWD/app" --source=worktree --no-require-authn \
  --rollout immediate --wait --yes >"$tmp/deploy"
deployment=$(jq -er --arg id "$id" 'select(.app_id==$id and .status=="live")|.id|'"$uuid" "$tmp/deploy")
host="$slug.gregale.app"
url=$(jq -er --arg url "https://$host" '.app_url|select(.==$url or .==($url+"/"))' "$tmp/deploy")
url=${url%/}
serving(){
  g release traffic status "$slug" | jq -e --arg id "$deployment" \
    '[.deployments[]|select(.traffic_percent>0)|[.id,.traffic_percent]] == [[$id,100]]' >/dev/null
}
probe(){
  local path=$1 expect=$2 code
  code=$(curl -q -sS --max-time 25 --output "$tmp/resp" --write-out '%{http_code}' "$url$path")
  if [[ "$code" != "$expect" ]]; then
    printf 'Expected %s for %s; got %s\n' "$expect" "$path" "$code" >&2
    jq -c '{status,code,title,detail,fixture,path}' "$tmp/resp" >&2 || true
    return 1
  fi
  if [[ "$expect" == 200 ]]; then
    jq -e --arg path "$path" '.fixture=="route-request-budgets" and .path==$path and .synthetic_delay_ms==2000' "$tmp/resp" >/dev/null
  else
    jq -e '.status==503 and .code=="request_budget_exceeded" and .fixture==null' "$tmp/resp" >/dev/null || {
      jq -c '{status,code,title,detail,fixture,path}' "$tmp/resp" >&2 || true
      return 1
    }
  fi
  printf 'GET %s -> HTTP %s\n' "$path" "$code"
}
rule_matches(){
  local path=$1 cap=$2
  jq -e --arg path "$path" --arg host "$host" --argjson cap "$cap" '
    .kind=="budget" and .match_path==$path and .match_host==$host and
    .match_methods==["GET"] and (.action.budget.budget_ms // .action.budget_ms)==$cap
  '
}
add(){
  local path=$1 cap=$2
  same_app
  g edge rule create --app "$slug" --kind budget --match-host "$host" --match-path "$path" \
    --match-method GET --budget-ms "$cap"
}
serving
echo 'Before setting the edge rules:'
probe /search 200
probe /report 200
add /search 1000 >"$tmp/search"
rule_matches /search 1000 <"$tmp/search" >/dev/null
search=$(jq -er '.id|'"$uuid" "$tmp/search")
add /report 4000 >"$tmp/report"
rule_matches /report 4000 <"$tmp/report" >/dev/null
echo 'With 1 second for search and 4 seconds for report:'
probe /search 503
probe /report 200
same_app
g edge rule update "$search" --app "$slug" --kind budget --budget-ms 4000 >"$tmp/search-updated"
rule_matches /search 4000 <"$tmp/search-updated" >/dev/null
echo 'After changing only the search rule:'
probe /search 200
probe /report 200
serving
echo 'PASS: verified the platform budget error, successful handler responses, and unchanged serving deployment.'
