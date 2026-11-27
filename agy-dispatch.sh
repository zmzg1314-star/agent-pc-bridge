#!/usr/bin/env bash
# agy-dispatch.sh — dispatch one task to Antigravity CLI (agy) on a Windows PC
# through the scheduled-task bridge, and print its output.
#
# Why a bridge? agy's Google login lives in the PC's interactive desktop
# session. A plain SSH session can't see it, so `ssh pc 'agy --print ...'`
# always fails with "Authentication required". A scheduled task registered
# WITHOUT -Principal runs in the interactive session — where the login is.
#
# Required env:
#   AGY_BRIDGE_TARGET   SSH target, e.g. you@100.x.x.x (the PC's private IP)
#   AGY_BRIDGE_KEY      path to the SSH private key for that target
# Optional env:
#   AGY_BRIDGE_PROXY    ProxyCommand string, if your SSH needs one
#   AGY_BRIDGE_TIMEOUT  seconds to wait for the result (default 240)
#
# Usage:
#   ./agy-dispatch.sh "your task prompt"
#   ./agy-dispatch.sh --model claude-sonnet-5-5-medium "your task prompt"
#
# Notes:
#   - The prompt is shipped to the PC as base64 and handed to agy as a
#     process argument by a PowerShell runner — never interpolated into a
#     command line — so quotes, newlines and non-ASCII text in the prompt
#     are safe and cannot inject commands.
#   - Completion is signalled by a done-file carrying agy's exit code.
#   - Each run uses a unique task name and cleans up its files and task
#     when it exits.
set -euo pipefail
MODEL=""; PROMPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --model) [ $# -ge 2 ] || { echo "--model requires a value" >&2; exit 2; }; MODEL="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) [ -z "$PROMPT" ] || { echo "unexpected extra arg: $1" >&2; exit 2; }; PROMPT="$1"; shift ;;
  esac
done
[ $# -gt 0 ] && { [ -z "$PROMPT" ] && [ $# -eq 1 ] || { echo "unexpected extra args" >&2; exit 2; }; PROMPT="$1"; }
[ -n "$PROMPT" ] || { echo "usage: $0 [--model <id>] \"<prompt>\"" >&2; exit 2; }
[ -z "$MODEL" ] || [[ "$MODEL" =~ ^[A-Za-z0-9._:/-]+$ ]] || { echo "invalid model id" >&2; exit 2; }
[ -n "${AGY_BRIDGE_TARGET:-}" ] || { echo "AGY_BRIDGE_TARGET is not set" >&2; exit 2; }
[ -n "${AGY_BRIDGE_KEY:-}" ] && [ -f "$AGY_BRIDGE_KEY" ] || { echo "AGY_BRIDGE_KEY invalid" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

TIMEOUT="${AGY_BRIDGE_TIMEOUT:-240}"
[[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]] || { echo "invalid AGY_BRIDGE_TIMEOUT" >&2; exit 2; }
ID="$(date +%s)-$$-${RANDOM}"
TASK="agy-bridge-${ID}"

SSH_ARGS=(-i "$AGY_BRIDGE_KEY" -o IdentitiesOnly=yes -o BatchMode=yes
          -o StrictHostKeyChecking=accept-new -o ConnectTimeout=25
          -o ServerAliveInterval=10 -o ServerAliveCountMax=2)
[ -n "${AGY_BRIDGE_PROXY:-}" ] && SSH_ARGS+=(-o "ProxyCommand=${AGY_BRIDGE_PROXY}")
run_ssh() { ssh "${SSH_ARGS[@]}" -- "$AGY_BRIDGE_TARGET" "$1"; }
ps_enc() { python3 -c "import sys,base64;print(base64.b64encode(sys.argv[1].encode('utf-16le')).decode())" "$1"; }
PROMPT_B64="$(python3 -c 'import sys,base64;print(base64.b64encode(sys.argv[1].encode()).decode())' "$PROMPT")"

RUNNER_PS=$(cat <<EOF
\$ErrorActionPreference='Stop'
\$u=[Text.UTF8Encoding]::new(\$false)
\$d=Join-Path \$env:LOCALAPPDATA 'agy-bridge'
\$pf=Join-Path \$d 'prompt-${ID}.txt'; \$of=Join-Path \$d 'out-${ID}.txt'
\$dt=Join-Path \$d 'done-${ID}.tmp'; \$df=Join-Path \$d 'done-${ID}.txt'
function Q([string]\$s){if(!\$s.Length){return '""'};'"'+([regex]::Replace([regex]::Replace(\$s,'(\\\\*)\\"','\$1\$1\\"'),'(\\\\+)\$','\$1\$1'))+'"'}
\$rc=1; \$buf=''
try {
  \$psi=[Diagnostics.ProcessStartInfo]::new((Join-Path \$env:LOCALAPPDATA 'agy\\bin\\agy.exe'))
  \$psi.UseShellExecute=\$false; \$psi.CreateNoWindow=\$true
  \$psi.RedirectStandardOutput=\$true; \$psi.RedirectStandardError=\$true
  \$psi.StandardOutputEncoding=\$u; \$psi.StandardErrorEncoding=\$u
  \$a=@(); \$m='${MODEL}'; if(\$m){\$a+='--model',(Q \$m)}
  \$a+='--print',(Q ([IO.File]::ReadAllText(\$pf,\$u)))
  \$psi.Arguments=\$a -join ' '
  \$p=[Diagnostics.Process]::Start(\$psi)
  \$et=\$p.StandardError.ReadToEndAsync(); \$ot=\$p.StandardOutput.ReadToEnd()
  \$err=\$et.GetAwaiter().GetResult(); \$p.WaitForExit()
  \$rc=\$p.ExitCode; \$buf=\$ot+\$err
} catch { \$buf=\$_.Exception.Message; \$rc=1 }
finally {
  [IO.File]::WriteAllText(\$of,\$buf,\$u)
  [IO.File]::WriteAllText(\$dt,[string]\$rc,\$u)
  Move-Item -Force \$dt \$df
}
EOF
)
RUNNER_B64="$(python3 -c 'import sys,base64;print(base64.b64encode(sys.argv[1].encode()).decode())' "$RUNNER_PS")"

cleanup() {
  local ps="\$d=Join-Path \$env:LOCALAPPDATA 'agy-bridge';Stop-ScheduledTask -TaskName '${TASK}' -EA SilentlyContinue;Unregister-ScheduledTask -TaskName '${TASK}' -Confirm:\$false -EA SilentlyContinue;Remove-Item (Join-Path \$d '*-${ID}.*') -Force -EA SilentlyContinue"
  local enc; enc="$(ps_enc "$ps" 2>/dev/null || true)"
  [ -n "$enc" ] && run_ssh "powershell -NoProfile -NonInteractive -EncodedCommand ${enc}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

PS_START="\$ErrorActionPreference='Stop';\$d=Join-Path \$env:LOCALAPPDATA 'agy-bridge';New-Item -ItemType Directory -Force \$d|Out-Null;\$b=(\$input -join '').Trim();[IO.File]::WriteAllBytes((Join-Path \$d 'prompt-${ID}.txt'),[Convert]::FromBase64String(\$b));\$r=Join-Path \$d 'run-${ID}.ps1';[IO.File]::WriteAllBytes(\$r,[Convert]::FromBase64String('${RUNNER_B64}'));\$s=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Parallel -ExecutionTimeLimit (New-TimeSpan -Seconds $((TIMEOUT+60)));\$a=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \"'+\$r+'\"');Register-ScheduledTask -TaskName '${TASK}' -Action \$a -Settings \$s -Force|Out-Null;Start-ScheduledTask -TaskName '${TASK}';'STARTED'"
START_ENC="$(ps_enc "$PS_START")"
printf '%s\n' "$PROMPT_B64" | run_ssh "powershell -NoProfile -NonInteractive -EncodedCommand ${START_ENC}" | tr -d '\r' | grep -qx 'STARTED'

PS_POLL="\$ErrorActionPreference='Stop';\$d=Join-Path \$env:LOCALAPPDATA 'agy-bridge';\$f=Join-Path \$d 'done-${ID}.txt';if(Test-Path \$f){\$u=[Text.UTF8Encoding]::new(\$false);[Console]::OutputEncoding=\$u;[Console]::Out.WriteLine('__DONE__:'+(Get-Content \$f -Raw).Trim());\$o=Join-Path \$d 'out-${ID}.txt';if(Test-Path \$o){[Console]::Out.Write([IO.File]::ReadAllText(\$o,\$u))}}"
POLL_ENC="$(ps_enc "$PS_POLL")"
DEADLINE=$(( $(date +%s) + TIMEOUT ))
ERRS=0
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  sleep 2
  if OUT_RAW="$(run_ssh "powershell -NoProfile -NonInteractive -EncodedCommand ${POLL_ENC}" 2>/dev/null)"; then
    ERRS=0
    if printf '%s\n' "$OUT_RAW" | grep -q '^__DONE__:'; then
      FIRST="$(printf '%s\n' "$OUT_RAW" | grep -m1 '^__DONE__:')"; RC="${FIRST#__DONE__:}"; RC="${RC%$'\r'}"
      BODY="$(printf '%s\n' "$OUT_RAW" | sed -n '/^__DONE__:/,$p' | tail -n +2)"; BODY="${BODY//$'\r'/}"
      if [ "$RC" != "0" ] && printf '%s' "$BODY" | grep -qi "authentication required"; then
        echo "agy is not logged in on the PC. Run 'agy' once in a desktop terminal there and complete the sign-in." >&2
        exit 1
      fi
      [ -n "$BODY" ] && printf '%s\n' "$BODY"
      if [ "$RC" = "0" ]; then exit 0
      elif [[ "$RC" =~ ^[1-9][0-9]*$ ]] && [ "$RC" -le 255 ]; then exit "$RC"
      else exit 1; fi
    fi
  else
    ERRS=$((ERRS + 1))
    [ "$ERRS" -ge 3 ] && { echo "ssh poll failed: $OUT_RAW" >&2; exit 1; }
  fi
done
echo "timed out after ${TIMEOUT}s waiting for ${TASK}" >&2
exit 1
