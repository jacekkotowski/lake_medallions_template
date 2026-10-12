# shaper.ps1 — the Shaper CLI on Windows, run inside the Shaper container.
# The CLI has no Windows build, but the server image ships the same `shaper` binary. This wrapper
# runs it in the running container, in /work (= this folder), so it reads shaper.json and edits
# the files in dashboards/ as if it ran here.
# `deploy` and `validate` authenticate with an API key (Shaper > Admin > API keys, "Deploy" only).
# The wrapper asks for it with hidden input, or takes $env:SHAPER_DEPLOY_API_KEY if set, and passes
# it to the container for this one command; it is never written to a file. `shaper login` (and so
# `pull`, which needs it) does not work from Windows: login waits for a browser callback on a
# random container port that isn't mapped.
# Usage (Shaper must be running):
#   .\archive\shaper\shaper.ps1 ids                                    # after adding a dashboard file
#   .\archive\shaper\shaper.ps1 validate "dashboards/Overview.dashboard.sql"
#   .\archive\shaper\shaper.ps1 deploy                                 # publish every file in dashboards/
$compose = Join-Path $PSScriptRoot "docker-compose.yml"
$askedForKey = $false
if ($args[0] -in "deploy", "validate" -and -not $env:SHAPER_DEPLOY_API_KEY) {
  $env:SHAPER_DEPLOY_API_KEY = Read-Host -MaskInput "Shaper API key (Deploy permission)"
  $askedForKey = $true
}
# -it needs a terminal; -T when run from a script or an agent without one
$tty = if ([Console]::IsInputRedirected) { "-T" } else { "-it" }
try {
  docker compose -f $compose exec $tty -e SHAPER_DEPLOY_API_KEY -w /work shaper shaper @args
  $code = $LASTEXITCODE
} finally {
  if ($askedForKey) { Remove-Item Env:SHAPER_DEPLOY_API_KEY }
}
exit $code
