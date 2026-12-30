# Stores the outside bot's webhook URL and key (docs/supervisor.md, "An outside
# chat bot") in the sops secret bot-env and pushes the secrets repo; the
# machine applies it and restarts the bridge. For an admin on Windows, where
# sops and the admin age key are on another host (scripts/host-tools): the
# values go there through stdin, never into argv, output or a plaintext file.
#
#   pwsh -File scripts/set-bot-webhook.ps1 [-SopsHost <ssh host>] [-SecretsRepo <url>]
param(
    [string]$SopsHost = 'dbmart',
    # Default: this repo's origin with "-secrets" after its name.
    [string]$SecretsRepo = (((git -C $PSScriptRoot remote get-url origin) -replace '\.git$', '') + '-secrets')
)
$ErrorActionPreference = 'Stop'

# Runs on $SopsHost. stdin: {"file": <base64 of the encrypted yaml>, "url", "key"}.
# Replaces bot-env's webhook lines, keeps the others, and writes the
# re-encrypted yaml to stdout.
$helper = @'
set -euo pipefail
umask 077
export PATH="$HOME/.local/share/eldar-os-vm/bin:$PATH"
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
in=$(cat)
f=$d/eldar-os.yaml
jq -r .file <<<"$in" | base64 -d >"$f"
old=$(sops decrypt --extract '["bot-env"]' "$f")
token=$(grep '^BOT_TOKEN=' <<<"$old") || { echo "bot-env has no BOT_TOKEN line" >&2; exit 1; }
{
  grep -v '^BOT_WEBHOOK_' <<<"$old"
  jq -r '"BOT_WEBHOOK_URL=\(.url)\nBOT_WEBHOOK_SECRET=\(.key)"' <<<"$in"
} | jq -Rs . | sops set --value-stdin "$f" '["bot-env"]' >&2
new=$(sops decrypt --extract '["bot-env"]' "$f")
[ "$(grep '^BOT_TOKEN=' <<<"$new")" = "$token" ] || { echo "BOT_TOKEN changed" >&2; exit 1; }
echo "bot-env now has: $(cut -d= -f1 <<<"$new" | tr '\n' ' ')" >&2
cat "$f"
'@ -replace "`r", ''

$url = (Read-Host 'Webhook URL').Trim()
if ($url -notmatch '^https://\S+$') { throw 'The URL must start with https:// and have no spaces.' }
$key = (Read-Host 'Webhook key' -AsSecureString | ConvertFrom-SecureString -AsPlainText).Trim()
if ($key -notmatch '^\S+$') { throw 'The key must not be empty or have spaces.' }

$repo = Join-Path ([IO.Path]::GetTempPath()) "secrets-$([guid]::NewGuid())"
git clone -q -c core.autocrlf=false $SecretsRepo $repo
if ($LASTEXITCODE) { throw 'git clone failed.' }
try {
    $file = Join-Path $repo 'eldar-os.yaml'
    $payload = @{ file = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file)); url = $url; key = $key } | ConvertTo-Json -Compress
    $script = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($helper))
    $out = $payload | ssh $SopsHost "bash -c `"`$(echo $script | base64 -d)`""
    if ($LASTEXITCODE -or -not ($out -match '^sops:')) { throw "The update on $SopsHost failed. Nothing was pushed." }
    [IO.File]::WriteAllText($file, (($out -join "`n") + "`n"))

    git -C $repo commit -q -am 'bot-env: webhook URL and key'
    if ($LASTEXITCODE) { throw 'git commit failed. Nothing was pushed.' }
    git -C $repo push -q origin HEAD
    if ($LASTEXITCODE) { throw 'git push failed.' }
    Write-Host 'Pushed. The machine applies it in a few minutes.'
}
finally {
    Remove-Item -Recurse -Force $repo
}
