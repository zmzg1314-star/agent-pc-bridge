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
#   - Keep the command free of double-quote characters; it is embedded in a
#     .cmd launcher line.
#   - The launcher is built locally and shipped as base64, then decoded on
#     the PC byte-for-byte. This matters when the Windows user name contains
#     non-ASCII characters: any re-encoding step would mangle profile paths.
set -euo pipefail

COMMAND="${1:-}"
[ -n "$COMMAND" ] || { echo "usage: $0 \"<cmd.exe command line>\"" >&2; exit 2; }
[ -n "${PC_BRIDGE_TARGET:-}" ] || { echo "PC_BRIDGE_TARGET is not set" >&2; exit 2; }
[ -n "${PC_BRIDGE_KEY:-}" ] || { echo "PC_BRIDGE_KEY is not set" >&2; exit 2; }

TIMEOUT="${PC_BRIDGE_TIMEOUT:-240}"
STAMP="$(date +%s)"
OUT="pc-bridge-out-${STAMP}.txt"
TASK="pc-bridge-run"

SSH_ARGS=(-i "$PC_BRIDGE_KEY" -o IdentitiesOnly=yes -o BatchMode=yes
          -o StrictHostKeyChecking=accept-new -o ConnectTimeout=25)
if [ -n "${PC_BRIDGE_PROXY:-}" ]; then
  SSH_ARGS+=(-o "ProxyCommand=${PC_BRIDGE_PROXY}")
fi
run_ssh() { ssh "${SSH_ARGS[@]}" "$PC_BRIDGE_TARGET" "$1"; }

# PowerShell -EncodedCommand takes UTF-16LE base64.
ps_encode() {
  python3 -c "import sys,base64;print(base64.b64encode(sys.argv[1].encode('utf-16le')).decode())" "$1"
}

# 1. Build the launcher locally. It references env vars only — no literal
#    profile paths — so its bytes are pure ASCII and survive any transport.
LAUNCHER="@echo off
${COMMAND} > \"%USERPROFILE%\\${OUT}\" 2>&1
"
B64="$(printf '%s' "$LAUNCHER" | base64 -w0)"

# 2. Write the launcher byte-exact on the PC, register + start the task.
PS="\$p = \"\$env:USERPROFILE\\Desktop\\pc-bridge-run.cmd\"; [IO.File]::WriteAllBytes(\$p, [Convert]::FromBase64String('${B64}')); Remove-Item \"\$env:USERPROFILE\\${OUT}\" -Force -ErrorAction SilentlyContinue; \$a = New-ScheduledTaskAction -Execute \$p; Register-ScheduledTask -TaskName '${TASK}' -Action \$a -Force | Out-Null; Start-ScheduledTask -TaskName '${TASK}'; Write-Output 'STARTED'"
run_ssh "powershell -EncodedCommand $(ps_encode "$PS")" | grep -a STARTED >/dev/null

# 3. Poll the output file until the task writes it.
WAITED=0
while [ "$WAITED" -lt "$TIMEOUT" ]; do
  sleep 5; WAITED=$((WAITED + 5))
  RESULT="$(run_ssh "type \"%USERPROFILE%\\${OUT}\"" 2>/dev/null | tr -d '\r' || true)"
  if [ -n "$RESULT" ]; then
    printf '%s\n' "$RESULT"
    exit 0
  fi
done
echo "timed out after ${TIMEOUT}s waiting for ${OUT}" >&2
exit 1
