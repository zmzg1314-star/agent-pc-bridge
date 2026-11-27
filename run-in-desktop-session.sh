#!/usr/bin/env bash
# run-in-desktop-session.sh — run one command inside a Windows PC's
# interactive desktop session, through the scheduled-task bridge, and print
# its output.
#
# Why a bridge? A plain SSH session on Windows is an isolated session: it
# cannot see the interactive desktop session, where the user's sign-ins and
# visible windows live. A scheduled task registered WITHOUT -Principal runs
# in the interactive session. This script uses that to run an arbitrary
# command there — the generic mechanism behind the agy adapter.
#
# The command is a single cmd.exe command line. Its stdout/stderr are
# captured to a file and printed here, so do not add your own redirections.
# GUI programs launched this way DO appear on the PC's screen; the script
# returns once the command exits (for a GUI app, when the user closes it).
#
# Required env:
#   PC_BRIDGE_TARGET    SSH target, e.g. you@100.x.x.x (the PC's private IP)
#   PC_BRIDGE_KEY       path to the SSH private key for that target
# Optional env:
#   PC_BRIDGE_PROXY     ProxyCommand string, if your SSH needs one
#   PC_BRIDGE_TIMEOUT   seconds to wait for the result (default 240)
#
# Usage:
#   ./run-in-desktop-session.sh "whoami"
#   ./run-in-desktop-session.sh "hostname && echo done"
#
# Notes:
#   - The command is shipped to the PC as base64 and written to a .cmd file
#     there byte-for-byte, so quotes and non-ASCII text survive — this
#     matters when the Windows user name contains non-ASCII characters,
#     where any re-encoding step would mangle profile paths. It is still a
#     single cmd.exe command line: no embedded newlines.
#   - Completion is signalled by a done-file carrying the exit code, so
#     silent commands return promptly and failures propagate their code.
#   - Each run uses a unique task name and cleans up its files and task
#     when it exits.
set -euo pipefail
[ $# -eq 1 ] && [ -n "$1" ] || { echo "usage: $0 \"<cmd.exe command line>\"" >&2; exit 2; }
COMMAND="$1"
[ -n "${PC_BRIDGE_TARGET:-}" ] || { echo "PC_BRIDGE_TARGET is not set" >&2; exit 2; }
[ -n "${PC_BRIDGE_KEY:-}" ] && [ -f "$PC_BRIDGE_KEY" ] || { echo "PC_BRIDGE_KEY invalid" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

TIMEOUT="${PC_BRIDGE_TIMEOUT:-240}"
[[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]] || { echo "invalid PC_BRIDGE_TIMEOUT" >&2; exit 2; }
ID="$(date +%s)-$$-${RANDOM}"
TASK="pc-bridge-run-${ID}"

SSH_ARGS=(-i "$PC_BRIDGE_KEY" -o IdentitiesOnly=yes -o BatchMode=yes
          -o StrictHostKeyChecking=accept-new -o ConnectTimeout=25
          -o ServerAliveInterval=10 -o ServerAliveCountMax=2)
[ -n "${PC_BRIDGE_PROXY:-}" ] && SSH_ARGS+=(-o "ProxyCommand=${PC_BRIDGE_PROXY}")
run_ssh() { ssh "${SSH_ARGS[@]}" -- "$PC_BRIDGE_TARGET" "$1"; }
ps_enc() { python3 -c "import sys,base64;print(base64.b64encode(sys.argv[1].encode('utf-16le')).decode())" "$1"; }

CMD_B64="$(python3 -c 'import sys,base64;print(base64.b64encode(("@echo off\r\nchcp 65001 >nul 2>&1\r\n"+sys.argv[1]+"\r\n").encode()).decode())' "$COMMAND")"
WRAP_B64="$(printf '@echo off\r\ncmd.exe /d /c ""%%LOCALAPPDATA%%\\pc-bridge\\cmd-%s.cmd"" > "%%LOCALAPPDATA%%\\pc-bridge\\out-%s.txt" 2>&1\r\nset "RC=%%ERRORLEVEL%%"\r\n> "%%LOCALAPPDATA%%\\pc-bridge\\done-%s.tmp" echo(%%RC%%\r\nmove /y "%%LOCALAPPDATA%%\\pc-bridge\\done-%s.tmp" "%%LOCALAPPDATA%%\\pc-bridge\\done-%s.txt" >nul\r\n' "$ID" "$ID" "$ID" "$ID" "$ID" | python3 -c 'import sys,base64;print(base64.b64encode(sys.stdin.buffer.read()).decode())')"

cleanup() {
  local ps="\$d=Join-Path \$env:LOCALAPPDATA 'pc-bridge';Stop-ScheduledTask -TaskName '${TASK}' -EA SilentlyContinue;Unregister-ScheduledTask -TaskName '${TASK}' -Confirm:\$false -EA SilentlyContinue;Remove-Item (Join-Path \$d '*-${ID}.*') -Force -EA SilentlyContinue"
  local enc; enc="$(ps_enc "$ps" 2>/dev/null || true)"
  [ -n "$enc" ] && run_ssh "powershell -NoProfile -NonInteractive -EncodedCommand ${enc}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

PS_START="\$ErrorActionPreference='Stop';\$d=Join-Path \$env:LOCALAPPDATA 'pc-bridge';New-Item -ItemType Directory -Force \$d|Out-Null;\$b=(\$input -join '').Trim();[IO.File]::WriteAllBytes((Join-Path \$d 'cmd-${ID}.cmd'),[Convert]::FromBase64String(\$b));\$w=Join-Path \$d 'wrap-${ID}.cmd';[IO.File]::WriteAllBytes(\$w,[Convert]::FromBase64String('${WRAP_B64}'));\$s=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Parallel -ExecutionTimeLimit (New-TimeSpan -Seconds $((TIMEOUT+60)));Register-ScheduledTask -TaskName '${TASK}' -Action (New-ScheduledTaskAction -Execute \$w) -Settings \$s -Force|Out-Null;Start-ScheduledTask -TaskName '${TASK}';'STARTED'"
START_ENC="$(ps_enc "$PS_START")"
printf '%s\n' "$CMD_B64" | run_ssh "powershell -NoProfile -NonInteractive -EncodedCommand ${START_ENC}" | tr -d '\r' | grep -qx 'STARTED'

PS_POLL="\$ErrorActionPreference='Stop';\$d=Join-Path \$env:LOCALAPPDATA 'pc-bridge';\$f=Join-Path \$d 'done-${ID}.txt';if(Test-Path \$f){\$u=[Text.UTF8Encoding]::new(\$false);[Console]::OutputEncoding=\$u;\$rc=(Get-Content \$f -Raw).Trim();[Console]::Out.WriteLine('__DONE__:'+\$rc);\$o=Join-Path \$d 'out-${ID}.txt';if(Test-Path \$o){[Console]::Out.Write([IO.File]::ReadAllText(\$o,\$u))}}"
POLL_ENC="$(ps_enc "$PS_POLL")"
DEADLINE=$(( $(date +%s) + TIMEOUT ))
ERRS=0
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  sleep 2
  if OUT_RAW="$(run_ssh "powershell -NoProfile -NonInteractive -EncodedCommand ${POLL_ENC}" 2>/dev/null)"; then
    ERRS=0
    if printf '%s\n' "$OUT_RAW" | grep -q '^__DONE__:'; then
      FIRST="$(printf '%s\n' "$OUT_RAW" | grep -m1 '^__DONE__:')"; RC="${FIRST#__DONE__:}"; RC="${RC%$'\r'}"
      BODY="$(printf '%s\n' "$OUT_RAW" | sed -n '/^__DONE__:/,$p' | tail -n +2)"
      [ -n "$BODY" ] && printf '%s\n' "${BODY//$'\r'/}"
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
