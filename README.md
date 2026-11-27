# agent-pc-bridge

**Let your personal AI agent connect directly to your computer.**

Your agent talks to you in a chat window. With this bridge, it can also reach
into your own Windows PC over SSH and do real work there: run commands, move
files, and launch programs **inside your logged-in desktop session** — the
session where your apps and accounts are already signed in. You keep talking
to your agent; the bridge handles the computer.

The bridge itself is vendor-neutral: no Google account, no specific AI tool,
and no API key is required to connect your agent to your PC. Tools that live
on your PC — the Antigravity CLI (`agy`), WorkBuddy, your browser, your
scripts — are things your agent can drive *after* it is in. Each such tool is
an optional adapter on top of the bridge, with its own requirements.

> **Do you need this? (30 seconds)**
>
> **You probably don't** if your agent already ships with a client that
> connects it to your PC (for example a bot app you keep open on the PC), or
> if your agent already runs on the PC itself (a desktop agent app) — and you
> don't need unattended SSH access or borrowing a desktop sign-in. Don't stack
> a second bridge under a working one.
>
> **You do** if your agent lives somewhere else — a cloud VM, another
> machine — and you want it to work on your Windows PC over standard SSH:
> unattended, scriptable, and able to run programs inside your desktop
> session (which is how it can borrow sign-ins that only exist there, like
> `agy`'s).

> Unofficial community tool. Not affiliated with Google or the Antigravity team.

## Highlights

- **Your agent, connected to your PC.** One command from the agent side runs
  a task on your computer and returns the result — measured ~25 s round trip
  for a short prompt (single-machine measurement, your mileage may vary).
- **Works around an unsolved wall.** Programs whose sign-in lives in the
  interactive desktop session refuse to run under SSH — `agy` always reports
  "Authentication required" there. The bridge runs them inside that session,
  without GUI automation and without touching your password.
- **Open to any agent.** Anything that can run a shell and SSH can use this —
  it is not tied to one assistant, one vendor, or one account.
- **The pitfalls are already mapped.** Non-ASCII usernames, `scp` refusals,
  encoding-mangled paths, `-Principal` errors, CLIXML noise: each one is
  documented below with the defence that actually works.
- **Safe defaults.** SSH is firewalled to your private (Tailscale) network
  only, key-only login, zero credentials in any file.

## Two layers — don't confuse them

| Layer | What it is | Needs a Google account? |
|---|---|---|
| **Bridge** (this project) | How your agent gets into the PC and acts: SSH for commands and files, plus a desktop-session runner for programs that must execute in your logged-in session | No |
| **Tool adapters** (optional) | What your agent drives once it is in: `agy`, WorkBuddy, your own scripts… | Only if the tool itself requires one — `agy` does |

Most confusion around this project comes from mixing the layers: a sign-in
prompt from `agy` is the *adapter* asking, not the bridge failing.

A note on names: earlier versions of this README used the author's own agent,
**Muse**, as the running example. Muse here is a personal AI agent running in
a cloud VM — not the Muse EEG headband, and not any desktop app of the same
name. Everything below works with any agent that can run shell commands.

## Capabilities & status

| Capability | Status |
|---|---|
| SSH remote commands & file transfer | ✅ Included (`setup.ps1`) |
| Run a command inside the desktop session (scheduled-task bridge) | ✅ Included (`run-in-desktop-session.sh`) |
| Antigravity CLI (`agy`) adapter | ✅ Included, optional (`agy-dispatch.sh`) — needs your own Google sign-in on the desktop |
| GUI control (screenshots, clicks via Windows-MCP) | 🔶 Works in the author's setup; scripts/docs not bundled in this repo yet — treat as planned, not included |

## The problem the bridge solves

Some programs keep their sign-in in the **interactive desktop session** of
the logged-in user. An SSH session is a different Windows session and cannot
see that sign-in. The classic symptom, with `agy`:

```
$ ssh pc 'agy --print "task"'
Authentication required. Please visit the URL to log in: https://accounts.google.com/...
Error: authentication timed out.
```

No matter how many times you sign in on the desktop, SSH stays "logged out".
This is Windows session isolation, not a broken install — and it affects any
desktop-session-dependent program, not just `agy`.

## The fix: a scheduled-task bridge

A Windows scheduled task registered **without `-Principal`** runs in the
interactive user's session — the session where the sign-ins live. So:

```
agent machine                                  Windows PC
─────────────                                  ──────────
dispatch script ──SSH──► write launcher.cmd ──► Register-ScheduledTask (no -Principal)
                         (bytes via base64)     Start-ScheduledTask
                                                       │
                                                       ▼
                                              command runs in the
                                              desktop session, output
                                              redirected to a file
                                                       │
agent reads result ◄──SSH── type output.txt ◄──────────┘
```

No GUI automation, no mouse/keyboard injection, no credential handling. The
agent never sees your passwords; it borrows the session you already logged in
yourself.

## What's in the box — and where each file runs

| File | Runs on | Purpose |
|---|---|---|
| `setup.ps1` | **Windows PC** — you, once, in an elevated PowerShell | Installs OpenSSH Server, scopes the firewall to your private network, installs your agent's SSH public key, verifies everything |
| `run-in-desktop-session.sh` | **Agent machine** (bash) | Runs one command inside the PC's desktop session through the bridge and prints its output |
| `agy-dispatch.sh` | **Agent machine** (bash) | The `agy` adapter: sends one task to Antigravity CLI through the bridge and prints the result |

Do **not** hand this repo to an agent app that already runs on the target PC
and ask it to "run the package" — the scripts are written for a controller
machine reaching *into* the PC, not for software already inside it.

## Quick start (no Google account, no `agy`)

### 1. On the Windows PC

- Install [Tailscale](https://tailscale.com) (or any private network you
  trust) and note the PC's private IP.
- In an **elevated** PowerShell, run:

```powershell
.\setup.ps1 -PublicKey "ssh-ed25519 AAAA... your-agent-public-key"
```

### 2. On the agent machine — prove the bridge

```bash
export PC_BRIDGE_TARGET="you@100.x.x.x"   # Tailscale IP of the PC
export PC_BRIDGE_KEY="$HOME/.ssh/id_ed25519"

# 1) plain SSH works:
ssh -i "$PC_BRIDGE_KEY" "$PC_BRIDGE_TARGET" hostname

# 2) a visible result — a file appears on your Windows Desktop:
ssh -i "$PC_BRIDGE_KEY" "$PC_BRIDGE_TARGET" "echo Hello from your agent > %USERPROFILE%\Desktop\hello-from-agent.txt"

# 3) the desktop-session runner works:
./run-in-desktop-session.sh "whoami"
```

If `hello-from-agent.txt` is sitting on your Desktop, you are done — your
agent is connected. If you are setting this up *for* an agent, don't just send
it the repo link and say "run this". Give it a task, for example:

> Tell your agent: "SSH into my PC and create `hello-from-agent.txt` on my
> Desktop, then run `whoami` through the desktop-session runner and show me
> both results."

Programs launched through the runner run in your desktop session, so GUI
programs started this way (e.g. `notepad`) do appear on your screen.

## Optional adapter: Antigravity CLI (`agy`)

If you pay for Google AI Pro and are signed in to `agy` on your PC, your agent
can dispatch tasks to it through the bridge — and through `agy`'s model list,
that one sign-in reaches Gemini, Claude and GPT-OSS models, selectable per
task with `--model`. This is the "all your memberships, one door" idea; so
far it is verified **only through this adapter**.

**About the Google sign-in.** It is `agy`'s own requirement, not this
project's. You sign in **once, yourself, on your own PC's desktop**, with your
own Google account — the repo contains no account and no credentials, and
nobody can "pre-sign-in" it for you. If you don't use `agy`, you never see a
Google prompt at all.

> **Why not just run `agy -p "..."` over SSH?**
> Because of the session isolation described above: the SSH session cannot
> see the desktop session's Google sign-in, so `agy -p` over plain SSH
> returns "Authentication required" forever — no matter what other guides or
> AI assistants suggest. The scheduled-task bridge exists precisely to cross
> that wall.

### Use

1. On the PC, in a **desktop** terminal, run `agy` once and complete the
   Google sign-in.
2. On the agent machine:

```bash
export AGY_BRIDGE_TARGET="you@100.x.x.x"
export AGY_BRIDGE_KEY="$HOME/.ssh/id_ed25519"

./agy-dispatch.sh "Reply with exactly: HELLO"
./agy-dispatch.sh --model claude-sonnet-5-5-medium "Review this plan: ..."
```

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

## Troubleshooting

- **"Authentication required" when calling `agy`** — the bridge is fine; the
  message means the *adapter's* precondition is missing: nobody has signed in
  to `agy` in a desktop terminal on that PC yet. Sign in once there (see the
  adapter section). If you don't use `agy`, ignore this entirely.
- **SSH connects but the runner returns nothing** — check that the PC is
  signed in to the desktop (the bridge runs in the interactive session; a
  signed-out PC has no session to borrow).
- **Host key verification failed after the agent machine rebooted** — its
  `known_hosts` may have been reset. Re-verify the PC's identity out of band,
  then reconnect once with `-o StrictHostKeyChecking=accept-new`.

## Security notes

- `setup.ps1` scopes the SSH firewall rule to the Tailscale CGNAT range
  (`100.64.0.0/10`). Never expose Windows SSH port 22 to the public internet.
- Key-only authentication; the public key for admin accounts goes to
  `C:\ProgramData\ssh\administrators_authorized_keys` with tight ACLs
  (Administrators + SYSTEM only), as OpenSSH on Windows requires.
- Whoever connects through this bridge acts **as you** on that PC — file
  access, command execution, and the abilities of anything already signed in
  there. Connect only your own agent, to your own PC, from machines you
  trust. With GUI control attached, the agent can also see whatever is on
  your screen.
- Emergency stop: on the PC, `Stop-Service sshd` cuts the bridge off.
- This repo intentionally contains no real IPs, hostnames, usernames, or
  credentials. Keep it that way in your forks.

## Requirements

- Windows 10/11 PC, signed in to the desktop
- A private path between the two machines (Tailscale recommended)
- bash + OpenSSH client on the agent side
- For the `agy` adapter only: the Antigravity CLI installed on the PC and
  signed in once in a desktop terminal

## License

MIT — see [LICENSE](LICENSE).
