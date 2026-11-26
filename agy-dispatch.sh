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
#   - Keep the prompt free of double-quote characters; it is embedded in a
#     .cmd launcher line.
#   - The launcher is built locally and shipped as base64, then decoded on
#     the PC byte-for-byte. This matters when the Windows user name contains
#     non-ASCII characters: any re-encoding step would mangle profile paths.
set -euo pipefail

MODEL=""
PROMPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --model) MODEL="$2"; shift 2 ;;
    *) PROMPT="$1"; shift ;;
  esac
done
[ -n "$PROMPT" ] || { echo "usage: $0 [--model <id>] \"<prompt>\"" >&2; exit 2; }
[ -n "${AGY_BRIDGE_TARGET:-}" ] || { echo "AGY_BRIDGE_TARGET is not set" >&2; exit 2; }
[ -n "${AGY_BRIDGE_KEY:-}" ] || { echo "AGY_BRIDGE_KEY is not set" >&2; exit 2; }

TIMEOUT="${AGY_BRIDGE_TIMEOUT:-240}"
STAMP="$(date +%s)"
OUT="agy-out-${STAMP}.txt"
TASK="agy-bridge-dispatch"

SSH_ARGS=(-i "$AGY_BRIDGE_KEY" -o IdentitiesOnly=yes -o BatchMode=yes
          -o StrictHostKeyChecking=accept-new -o ConnectTimeout=25)
if [ -n "${AGY_BRIDGE_PROXY:-}" ]; then
  SSH_ARGS+=(-o "ProxyCommand=${AGY_BRIDGE_PROXY}")
fi
run_ssh() { ssh "${SSH_ARGS[@]}" "$AGY_BRIDGE_TARGET" "$1"; }

# PowerShell -EncodedCommand takes UTF-16LE base64.
ps_encode() {
  python3 -c "import sys,base64;print(base64.b64encode(sys.argv[1].encode('utf-16le')).decode())" "$1"
}

# 1. Build the launcher locally. It references env vars only — no literal
#    profile paths — so its bytes are pure ASCII and survive any transport.
MODELARG=""
[ -n "$MODEL" ] && MODELARG="--model ${MODEL}"
LAUNCHER="@echo off
\"%LOCALAPPDATA%\\agy\\bin\\agy.exe\" ${MODELARG} --print \"${PROMPT}\" > \"%USERPROFILE%\\${OUT}\" 2>&1
"
B64="$(printf '%s' "$LAUNCHER" | base64 -w0)"

# 2. Write the launcher byte-exact on the PC, register + start the task.
PS="\$p = \"\$env:USERPROFILE\\Desktop\\agy-bridge.cmd\"; [IO.File]::WriteAllBytes(\$p, [Convert]::FromBase64String('${B64}')); Remove-Item \"\$env:USERPROFILE\\${OUT}\" -Force -ErrorAction SilentlyContinue; \$a = New-ScheduledTaskAction -Execute \$p; Register-ScheduledTask -TaskName '${TASK}' -Action \$a -Force | Out-Null; Start-ScheduledTask -TaskName '${TASK}'; Write-Output 'STARTED'"
run_ssh "powershell -EncodedCommand $(ps_encode "$PS")" | grep -a STARTED >/dev/null

# 3. Poll the output file until the task writes it (agy output appears whole).
WAITED=0
while [ "$WAITED" -lt "$TIMEOUT" ]; do
  sleep 5; WAITED=$((WAITED + 5))
  RESULT="$(run_ssh "type \"%USERPROFILE%\\${OUT}\"" 2>/dev/null | tr -d '\r' || true)"
  if [ -n "$RESULT" ]; then
    if printf '%s' "$RESULT" | grep -qi "authentication required"; then
      echo "agy is not logged in on the PC. Run 'agy' once in a desktop terminal there and complete the sign-in." >&2
      exit 1
    fi
    printf '%s\n' "$RESULT"
    exit 0
  fi
done
echo "timed out after ${TIMEOUT}s waiting for ${OUT}" >&2
exit 1
