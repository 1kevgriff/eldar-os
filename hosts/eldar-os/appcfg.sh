# appcfg: read an Azure App Configuration store with every secret masked.
#   appcfg list <store> [key-filter] [label]       current keys: key, label, value or <secret>, last modified
#   appcfg history <store> <key-filter> [since]    changes since then (ISO 8601 or 30m / 6h / 2d; default 7d)
# store: the store's name (my-config-store), reached at <store>.azconfig.io.
# key-filter: an exact key, or a prefix ending in * (Email:*).
#
# A store can hold connection strings and API keys as plain values, which a
# data-reader credential sees. Nothing secret-like is printed: Key Vault references,
# keys whose name says secret, values that look like credentials, and long
# opaque tokens all show as <secret len=N>. Its credential is deliberately not
# ambient: each call goes through the supervisor and Kevin approves it.
# APPCONFIG_CLIENT_ID, APPCONFIG_CLIENT_SECRET, APPCONFIG_TENANT_ID: a service
# principal with App Configuration Data Reader on the stores.
set -euo pipefail

usage() { grep '^#   appcfg' "$0" | sed 's/^# *//' >&2; exit 2; }
[ "$#" -ge 2 ] || usage
: "${APPCONFIG_CLIENT_ID:?name APPCONFIG_CLIENT_ID, APPCONFIG_CLIENT_SECRET, APPCONFIG_TENANT_ID in supervisor_exec}"
: "${APPCONFIG_CLIENT_SECRET:?}" "${APPCONFIG_TENANT_ID:?}"

# A config dir for this one call: no token cache stays behind.
AZURE_CONFIG_DIR=$(mktemp -d)
export AZURE_CONFIG_DIR AZURE_CORE_COLLECT_TELEMETRY=false AZURE_CORE_NO_COLOR=true AZURE_CORE_ONLY_SHOW_ERRORS=true
trap 'rm -rf "$AZURE_CONFIG_DIR"' EXIT
az login --service-principal -u "$APPCONFIG_CLIENT_ID" --tenant "$APPCONFIG_TENANT_ID" \
  -p @<(printf %s "$APPCONFIG_CLIENT_SECRET") --allow-no-subscriptions --output none
unset APPCONFIG_CLIENT_SECRET

ts() {  # relative (30m/6h/2d) -> ISO UTC; ISO passes through
  case "$1" in
    *[0-9]m) date -u -d "-${1%m} minutes" +%FT%TZ ;;
    *[0-9]h) date -u -d "-${1%h} hours" +%FT%TZ ;;
    *[0-9]d) date -u -d "-${1%d} days" +%FT%TZ ;;
    *) printf '%s' "$1" ;;
  esac
}

# One key-value ({key, label, value, content_type, last_modified}) as a line, masked.
mask='
  def secretname: test("pass(word)?|pwd|secret|token|api_?key|apikey|(^|[:_.])key$|connection|connstr|sas|credential|private|auth|signature|webhook"; "i");
  def secretvalue: test("password=|pwd=|accountkey=|sharedaccesskey=|endpoint=sb://|sk_(live|test)_|rk_live_|://[^/:@ ]+:[^@ ]+@|[?&]sig=|-----BEGIN|^ey[A-Za-z0-9_-]{10,}[.][A-Za-z0-9_-]+"; "i");
  def guid: test("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"; "i");
  def opaque: (length >= 20) and test("^[A-Za-z0-9+/=_.~-]+$") and (guid | not) and (test("^[0-9.]+$") | not);
  def shown:
    (.value // "") as $v
    | if ((.content_type // "") | startswith("application/vnd.microsoft.appconfig.keyvaultref"))
        then "<key vault reference>"
      elif (.key | secretname) or ($v | secretvalue) or ($v | opaque)
        then "<secret len=\($v | length)>"
      elif ($v | length) > 200 then ($v[:200] + "…")
      else $v end;
  [.key, (.label // "-"), shown, (.last_modified // "")[:19]] | @tsv'

cmd=$1 store=$2
endpoint="https://$store.azconfig.io"
case "$cmd" in
  list)
    args=(--endpoint "$endpoint" --auth-mode login --all --fields key label value content_type last_modified -o json)
    [ -n "${3:-}" ] && args+=(--key "$3")
    [ -n "${4:-}" ] && args+=(--label "$4")
    az appconfig kv list "${args[@]}" | jq -r ".[] | $mask" ;;
  history)
    [ "$#" -ge 3 ] || usage
    az appconfig revision list --endpoint "$endpoint" --auth-mode login --key "$3" --all \
      --fields key label value content_type last_modified -o json |
      jq -r --arg since "$(ts "${4:-7d}")" "sort_by(.last_modified) | .[] | select(.last_modified >= \$since) | $mask" ;;
  *) usage ;;
esac
