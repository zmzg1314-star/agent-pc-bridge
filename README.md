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
- **Safe defaults.** `setup.ps1` firewalls SSH to your private (Tailscale)
  network only — including disabling Windows' built-in any-address SSH rule —
  and disables password login. Zero credentials in any file.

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
| GUI control (screenshots, clicks via Windows-MCP) | 🔶 Documented below as a manual procedure; verified in the author's setup on two PCs — a one-click installer is not bundled yet |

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
| `setup.ps1` | **Windows PC** — you, once, in an elevated PowerShell | Installs OpenSSH Server, scopes the firewall to your private network (and disables the built-in any-address rule), disables password login, installs your agent's SSH public key, verifies the local setup |
| `run-in-desktop-session.sh` | **Agent machine** (bash) | Runs one command inside the PC's desktop session through the bridge and prints its output |
| `agy-dispatch.sh` | **Agent machine** (bash) | The `agy` adapter: sends one task to Antigravity CLI through the bridge and prints the result |

Do **not** hand this repo to an agent app that already runs on the target PC
and ask it to "run the package" — the scripts are written for a controller
machine reaching *into* the PC, not for software already inside it.

## Quick start (no Google account, no `agy`)

### 0. Prepare on the agent machine

- Your agent must run on a machine that can execute shell commands and SSH —
  a Linux host with `bash` and `python3` (see Requirements).
  A web-only chat window cannot use this bridge.
- Install [Tailscale](https://tailscale.com) on **both** machines, signed in
  to the same account, and download or clone this repo on both.
- If the agent machine has no SSH key pair yet, generate one
  (`ssh-keygen -t ed25519`). You will need the contents of the **public** key
  file (`~/.ssh/id_ed25519.pub`) in the next step — never share the private
  key.

### 1. On the Windows PC

- Note this PC's Tailscale IPv4 address (`100.x.x.x`).
- Open **PowerShell as Administrator** (right-click PowerShell → *Run as
  administrator*), `cd` into the repo folder, and run (`-ExecutionPolicy
  Bypass` stops Windows from blocking the script):

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1 -PublicKey "ssh-ed25519 AAAA... <paste the .pub contents>"
```

- Note the `User name` printed at the end — the next step needs it exactly
  as printed.

### 2. On the agent machine — prove the bridge

```bash
chmod +x run-in-desktop-session.sh agy-dispatch.sh
export PC_BRIDGE_TARGET="WINUSER@100.x.x.x"   # 'User name' from setup.ps1 + the PC's Tailscale IP
export PC_BRIDGE_KEY="$HOME/.ssh/id_ed25519"

# 1) plain SSH works (on first connect, check the fingerprint and type 'yes'):
ssh -i "$PC_BRIDGE_KEY" "$PC_BRIDGE_TARGET" hostname

# 2) a visible result — a file appears on your Windows Desktop:
ssh -i "$PC_BRIDGE_KEY" "$PC_BRIDGE_TARGET" 'echo Hello from your agent > "%USERPROFILE%\Desktop\hello-from-agent.txt"'

# 3) the desktop-session runner works:
./run-in-desktop-session.sh "whoami"
```

If `hello-from-agent.txt` is sitting on your Desktop, you are done — your
agent is connected. If you are setting this up *for* an agent, don't just send
it the repo link and say "run this". Give it a task, for example:

> Tell your agent: "SSH into my PC and create `hello-from-agent.txt` on my
> Desktop, then run `whoami` through the desktop-session runner and show me
> both results."

Programs launched through the runner execute in your desktop session (so
GUI apps do appear on your screen). Completion is signalled by a done-file
carrying the command's exit code, so silent commands return promptly with
no output, failures propagate their exit code to the agent side, and long
output is returned whole when the command finishes — never truncated
mid-run. For a GUI app, "finished" means the app was closed. The command
is a single `cmd.exe` command line (compound commands with `&&` work);
it is shipped to the PC as base64 and written to a file there, so quotes
and non-ASCII text survive intact. Each run uses a unique task name and
removes its launcher, output files and scheduled task when it exits.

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

## Optional layer: GUI control (Windows-MCP)

The bridge gets your agent *into* the PC; it does not give it eyes or
hands. For that, the author's setup uses
[Windows-MCP](https://pypi.org/project/windows-mcp/), an open-source MCP
server for Windows that exposes the desktop as tools:

- **Snapshot** — the UI Automation tree of the desktop (windows, buttons,
  text fields, each with labels your agent can address), plus
  **Screenshot** for pixels when the tree is not enough.
- **Input tools** — Click, Type, Shortcut and friends, so the agent can
  operate GUI apps that have no CLI at all.

Status: **verified in the author's setup on two PCs** (a work laptop and a
home desktop). The procedure below is the exact one used there, but it is a
manual procedure — this repo does not bundle a one-click installer for it
yet.

### Before you start: the connection has two sides

Installing the server is only half of this layer. Two things must both
happen before your agent gains eyes and hands:

1. **On the PC**: install and start the Windows-MCP server (the steps
   below).
2. **In your agent**: register that server as an MCP server — the
   endpoint from step 3 below, with the key presented as a Bearer
   token — using whatever "add MCP server" setting your agent provides.

That second step has a hard precondition: **your agent must support
adding MCP servers at all.** If it does not, this layer will never
become available to it, no matter how correctly the server is installed
on the PC.

How to tell whether it worked: after connecting, tools such as
**Snapshot**, **Click** and **Type** appear in your agent's tool list.
If you installed the server and your agent's abilities are unchanged,
the server is up but your agent is not connected to it yet — finish
step 2 (or check whether your agent supports it).

### Set it up (on the Windows PC)

1. Install it as a `uv` tool (if PyPI is slow or unreachable from your
   network, point `uv` at a mirror index you trust):

   ```powershell
   uv tool install windows-mcp
   ```

2. Create the config at `%USERPROFILE%\.windows-mcp\config.toml`. Generate
   a long random key and save it as `%USERPROFILE%\.windows-mcp\auth-key.txt`
   (your agent's MCP client will present the same key — store it on the
   agent side, never in a repo), and lock the server down:

   ```toml
   [security]
   ip_allowlist = ["100.x.x.x"]   # your agent machine's private IP, only

   [tools]
   exclude = ["PowerShell", "Registry"]
   ```

   The exclusions matter: with the shell and registry tools removed, the
   GUI server cannot be talked into becoming a second, unaudited command
   channel.

3. Install it as a resident service, bound to the PC's **private
   (Tailscale) IP only**:

   ```powershell
   windows-mcp install --transport streamable-http --host <pc-private-ip> --port 8000
   ```

   This creates a per-user scheduled task (`windows-mcp-server`) that
   starts it at every logon. The endpoint is then
   `http://<pc-private-ip>:8000/mcp`. Never bind it to a public interface.

### How your agent uses it

Any MCP client connects to that endpoint with the header
`Authorization: Bearer <your key>`. The working loop is: **Snapshot** to
see the current UI tree → address an element by its label → **Click** /
**Type** → **Screenshot** to verify the result.

Two behaviours worth knowing before you rely on it:

- **Input is consent-gated.** Click/Type first claim control of the
  desktop behind a short countdown; if you move the mouse, control returns
  to you. Don't demo input actions while someone is actively using the
  machine.
- **Stale control leases happen.** If an earlier session died while
  holding control, input calls return `CONTROL_PREEMPTED`. Release the
  lease (the server's ControlStatus tool, with `release: true`) and retry.

And the standing warning, now with teeth: with GUI control attached, your
agent can **see everything on your screen** and click anywhere you could.
The allowlist, the key, and the tool exclusions above are what keep that
power pointed at exactly one trusted agent.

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
- **Host key verification failed** — if the agent machine's `known_hosts`
  was reset, verify the PC's identity out of band, then reconnect once with
  `-o StrictHostKeyChecking=accept-new`. If instead the PC's key has
  *changed* (a conflict), `accept-new` will not override it: verify out of
  band, remove the stale entry with `ssh-keygen -R <PC-IP>`, then reconnect.

## Security notes

- `setup.ps1` adds an SSH firewall rule scoped to the Tailscale CGNAT range
  (`100.64.0.0/10`) **and disables Windows' built-in `OpenSSH-Server-In-TCP`
  rule**, which otherwise allows port 22 from any address — adding a scoped
  rule alone does not close that door. Never expose Windows SSH port 22 to
  the public internet. Note that `100.64.0.0/10` still covers your whole
  tailnet; to tighten further, restrict the rule to your agent machine's
  exact IP and use Tailscale ACLs.
- Key-only authentication: `setup.ps1` sets `PasswordAuthentication no` in
  `C:\ProgramData\ssh\sshd_config`. The public key for admin accounts goes
  to `C:\ProgramData\ssh\administrators_authorized_keys` with tight ACLs
  (Administrators + SYSTEM only), as OpenSSH on Windows requires.
- **What the scripts do with your text.** The runner's argument *is* a
  command by design — whoever can call it already has command execution.
  The `agy` prompt, by contrast, is never interpolated into a command
  line: it travels as base64 and is handed to `agy` as a process argument
  by a PowerShell runner, so a prompt cannot break out and execute as a
  command. Quotes inside a prompt are live-tested on the author's setup;
  newlines are excluded by the same design (the prompt never passes
  through a command line at all), though they have not been separately
  live-tested. Still, never feed either script instructions from
  untrusted sources (web pages, emails, other people's messages) — a
  prompt is an instruction to a model that can act. Both scripts clean up
  their per-run files and scheduled task on exit; if a run is killed
  mid-flight, its files may remain under `%LOCALAPPDATA%\pc-bridge` or
  `%LOCALAPPDATA%\agy-bridge` — treat leftovers there as sensitive.
- **First-connect trust.** The scripts use
  `-o StrictHostKeyChecking=accept-new` and `-o BatchMode=yes`: the first
  connection trusts the PC's key as presented, and the agent's private key
  is used unattended. Protect the agent machine and that key accordingly —
  whoever holds them holds this bridge.
- Whoever connects through this bridge acts **as you** on that PC — file
  access, command execution, and the abilities of anything already signed in
  there. Connect only your own agent, to your own PC, from machines you
  trust. With GUI control attached, the agent can also see whatever is on
  your screen.
- Emergency stop: on the PC, `Stop-Service sshd; Set-Service sshd
  -StartupType Disabled` cuts the bridge off (`Stop-Service` alone is not
  enough — setup sets `sshd` to start automatically at boot).
- This repo intentionally contains no real IPs, hostnames, usernames, or
  credentials. Keep it that way in your forks.

## Requirements

- Windows 10/11 PC, signed in to the desktop as the same account used for
  SSH
- Tailscale on both machines (or another private network, if you adjust the
  firewall range in `setup.ps1`)
- On the agent side: **Linux** with `bash`, OpenSSH client and `python3`
  (the scripts do all base64 encoding through `python3`, so no particular
  `base64` binary is required)
- For the `agy` adapter only: the Antigravity CLI installed at
  `%LOCALAPPDATA%\agy\bin\agy.exe` on the PC and signed in once in a desktop
  terminal

## License

MIT — see [LICENSE](LICENSE).
