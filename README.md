# antigravity-ssh-bridge

**Let your personal AI agent connect directly to your computer.**

Your agent (Muse, or any agent that can run shell commands) talks to you —
and with this bridge, it can also reach into your Windows PC and dispatch real
work to the **Antigravity CLI (`agy`)** over SSH: Gemini, Claude and GPT
models, running under your own account, on your own machine. You keep talking
to your agent; the bridge handles the computer.

**All your AI memberships, one door.** The memberships you already pay for
sit scattered across apps — Gemini inside your Google AI Pro, Claude hiding
inside Antigravity's model list, and so on — and normally only you, clicking
by hand, can spend them. Your computer is where they all live. This bridge
hands their dispatch rights to your agent: once it can reach your computer,
it can call every membership your computer holds, through a single command.

Under the hood it solves the one thing that makes this impossible out of the
box: `agy` refuses to run under an SSH session (see below).

> Unofficial community tool. Not affiliated with Google or the Antigravity team.

## Highlights

- **Your agent, connected to your PC.** One command from the agent side runs
  a task on your computer and returns the result — measured ~25 s round trip
  for a short prompt.
- **Works around an unsolved wall.** From SSH, `agy` always reports
  "Authentication required", because its login lives in the interactive
  desktop session. The bridge runs `agy` inside that session — without GUI
  automation, without touching your password.
- **A whole model roster through one door.** Everything `agy` can call is
  dispatchable, including Claude Opus / Sonnet and GPT-OSS, selectable per
  task with `--model`. No separate API keys, no second subscriptions — the
  calls ride on the memberships you already have.
- **The pitfalls are already mapped.** Non-ASCII usernames, `scp` refusals,
  encoding-mangled paths, `-Principal` errors, CLIXML noise: each one is
  documented below with the defence that actually works.
- **Safe defaults.** SSH is firewalled to your private (Tailscale) network
  only, key-only login, zero credentials in any file. Two scripts, no
  dependencies.

## The problem

`agy --print "task"` is perfect for headless dispatch: send a prompt, get the
result, done. But if you SSH into a Windows PC and run it, you get:

```
Authentication required. Please visit the URL to log in: https://accounts.google.com/...
Error: authentication timed out.
```

The Google login that `agy` uses lives in the **interactive desktop session**
of the logged-in user. An SSH session is a different session, and it cannot see
that login — so from SSH, `agy` always looks "logged out", no matter how many
times you sign in on the desktop.

## The fix: a scheduled-task bridge

A Windows scheduled task registered **without `-Principal`** runs in the
interactive user's session — the session where the `agy` login lives. So:

```
agent machine                                  Windows PC
─────────────                                  ──────────
agy-dispatch.sh ──SSH──► write launcher.cmd ──► Register-ScheduledTask (no -Principal)
                         (bytes via base64)     Start-ScheduledTask
                                                       │
                                                       ▼
                                              agy --print runs in the
                                              desktop session, output
                                              redirected to a file
                                                       │
agent reads result ◄──SSH── type output.txt ◄──────────┘
```

No GUI automation, no mouse/keyboard injection, no credential handling. The
agent never sees your Google password; it borrows the session you already
logged in yourself.

## What's in the box

| File | Runs on | Purpose |
|---|---|---|
| `setup.ps1` | Windows PC (once, elevated) | Installs OpenSSH Server, scopes the firewall to your private network, installs your SSH public key, verifies everything |
| `agy-dispatch.sh` | Agent machine (bash) | Sends one task through the bridge and prints the result |

## Quick start

### 1. On the Windows PC

- Install [Tailscale](https://tailscale.com) (or any private network you trust)
  and note the PC's private IP.
- Install the Antigravity CLI and **log in once, interactively**, in a desktop
  terminal: run `agy`, complete the Google sign-in. This is the login the
  bridge will borrow.
- In an **elevated** PowerShell, run:

```powershell
.\setup.ps1 -PublicKey "ssh-ed25519 AAAA... your-agent-public-key"
```

### 2. On the agent machine

```bash
export AGY_BRIDGE_TARGET="you@100.x.x.x"   # Tailscale IP of the PC
export AGY_BRIDGE_KEY="$HOME/.ssh/id_ed25519"

./agy-dispatch.sh "Reply with exactly: HELLO"
./agy-dispatch.sh --model claude-sonnet-5-5-medium "Review this plan: ..."
```

The script exits with the task's output on stdout. A healthy round trip takes
~25 seconds for a short prompt.

## Gotchas (each of these cost real debugging time)

1. **IDE login ≠ CLI-over-SSH login.** Signing in inside the Antigravity IDE
   does not make `agy` work over SSH. Only the bridge (or an interactive
   terminal) runs in the session that holds the CLI login.
2. **Do not pass `-Principal` to `Register-ScheduledTask`.** With an account
   *name* it can fail with "No mapping between account names and security
   IDs were done." Omitting it defaults to the current interactive user —
   which is exactly the session you want.
3. **Non-ASCII usernames break naive file transfer.** If the Windows account
   name contains non-ASCII characters (e.g. CJK), `scp` may reject the user
   name outright, and writing a launcher file with ASCII encoding silently
   mangles the profile path into `???` — the task then fails with result code
   1 and produces no output at all. Two defences, both used here:
   - the launcher references `%LOCALAPPDATA%` / `%USERPROFILE%` instead of
     literal paths;
   - the launcher's bytes are built on the agent side, shipped as base64, and
     decoded on the PC with `[IO.File]::WriteAllBytes(...)` — no shell or
     PowerShell string ever re-encodes them.
4. **PowerShell over SSH is noisy.** Progress records come back as CLIXML
   blobs. Use `-EncodedCommand` (UTF-16LE base64) for anything non-trivial and
   grep for a sentinel word instead of parsing the stream.
5. **Relayed connections flap.** If your SSH goes through a relay (e.g.
   Tailscale DERP), an empty banner probe or a dropped handshake is often the
   relay, not the PC. Retry before you diagnose.

## Security notes

- `setup.ps1` scopes the SSH firewall rule to the Tailscale CGNAT range
  (`100.64.0.0/10`). Never expose Windows SSH port 22 to the public internet.
- Key-only authentication; the public key for admin accounts goes to
  `C:\ProgramData\ssh\administrators_authorized_keys` with tight ACLs
  (Administrators + SYSTEM only), as OpenSSH on Windows requires.
- The bridge runs tasks **as you, with your `agy` account's full abilities**
  (file access, command execution, your model quota). Only dispatch from
  machines and agents you trust with that power.
- This repo intentionally contains no real IPs, hostnames, usernames, or
  credentials. Keep it that way in your forks.

## Requirements

- Windows 10/11 PC with the Antigravity CLI installed and logged in
- A private path between the two machines (Tailscale recommended)
- bash + OpenSSH client on the agent side

## License

MIT — see [LICENSE](LICENSE).
