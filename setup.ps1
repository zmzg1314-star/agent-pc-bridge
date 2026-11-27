<#
.SYNOPSIS
  One-time PC-side setup for agent-pc-bridge.

.DESCRIPTION
  Run once, in an ELEVATED PowerShell on the Windows PC your agent should
  connect to. It will:
    1. Install and start the OpenSSH Server, set to start automatically.
    2. Add a firewall rule that allows SSH (TCP 22) ONLY from the Tailscale
       CGNAT range 100.64.0.0/10, and disable the built-in OpenSSH firewall
       rule that would otherwise allow port 22 from any address. Also set
       'PasswordAuthentication no' in sshd_config (key-only login).
    3. Install the agent machine's SSH public key into
       C:\ProgramData\ssh\administrators_authorized_keys (the file OpenSSH
       uses for administrator accounts) with the strict ACLs OpenSSH
       requires (Administrators + SYSTEM only, set by SID so it works on
       non-English Windows).
    4. Print a verification summary to report back to the agent side.

  It does NOT touch any tool sign-ins. If you later use the optional `agy`
  adapter, log in to `agy` once yourself, interactively, in a desktop
  terminal — the bridge borrows that session.

.EXAMPLE
  .\setup.ps1 -PublicKey "ssh-ed25519 AAAAC3... agent@machine"
#>
#Requires -RunAsAdministrator
param(
    [Parameter(Mandatory = $true)]
    [string]$PublicKey
)

$ErrorActionPreference = 'Stop'

# The key must be exactly one OpenSSH public-key line. Anything else —
# extra lines, a private key pasted by mistake — is rejected up front
# instead of corrupting the authorized_keys file.
$PublicKey = $PublicKey.Trim()
if ($PublicKey -match '[\r\n]' -or $PublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+[A-Za-z0-9+/=]+(\s+\S.*)?$') {
    throw "Invalid OpenSSH public key (must be a single valid public key line)."
}

Write-Host "== 1. OpenSSH Server =="
$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
if ($cap.State -ne 'Installed') {
    Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
}
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic
Write-Host "sshd: $((Get-Service sshd).Status), startup Automatic"

Write-Host "== 2. Firewall (Tailscale range only) =="
if (-not (Get-NetFirewallRule -Name 'sshd-tailscale' -ErrorAction SilentlyContinue)) {
    # Bind the rule to the Tailscale adapter when one is present, so the
    # CGNAT range alone is not the only thing scoping it.
    $tsIface = Get-NetAdapter -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'Tailscale' -or $_.InterfaceDescription -like '*Tailscale*' } |
        Select-Object -First 1 -ExpandProperty Name
    $fwArgs = @{
        Name = 'sshd-tailscale'; DisplayName = 'SSH Tailscale'; Enabled = 'True'
        Direction = 'Inbound'; Protocol = 'TCP'; Action = 'Allow'
        LocalPort = 22; RemoteAddress = '100.64.0.0/10'
    }
    if ($tsIface) { $fwArgs['InterfaceAlias'] = $tsIface }
    else { Write-Warning "Tailscale adapter not found; rule scoped by IP range only." }
    New-NetFirewallRule @fwArgs | Out-Null
    Write-Host "rule sshd-tailscale created"
} else {
    Write-Host "rule sshd-tailscale already exists, skipped"
}
# Installing the OpenSSH capability also creates a built-in rule that allows
# port 22 from ANY address. Firewall allow rules union, so the scoped rule
# above is meaningless until the built-in one is disabled.
$builtin = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
if ($builtin -and $builtin.Enabled -eq 'True') {
    Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' | Out-Null
    Write-Host "built-in OpenSSH-Server-In-TCP rule disabled (was: allow any)"
} else {
    Write-Host "built-in OpenSSH-Server-In-TCP rule not present/enabled, skipped"
}

Write-Host "== 2b. Key-only login (disable password authentication) =="
$sshdConfig = "$env:ProgramData\ssh\sshd_config"
if (-not (Test-Path $sshdConfig)) {
    New-Item -ItemType File -Path $sshdConfig -Force | Out-Null
}
$cfgLines = @(Get-Content $sshdConfig)
if ($cfgLines -match '^\s*PasswordAuthentication\s+') {
    $cfgLines = $cfgLines -replace '^\s*PasswordAuthentication\s+.*', 'PasswordAuthentication no'
    Write-Host "sshd_config: existing PasswordAuthentication line set to 'no'"
} else {
    # Prepend: a global keyword must land BEFORE any Match block (the default
    # Windows config ends with 'Match Group administrators'), or it would
    # only apply inside that block.
    $cfgLines = @('PasswordAuthentication no') + $cfgLines
    Write-Host "sshd_config: 'PasswordAuthentication no' added"
}
Set-Content -Path $sshdConfig -Value $cfgLines -Encoding ascii

Write-Host "== 3. Public key =="
# Every earlier step needs elevation anyway, so this script always runs as
# an administrator and the key always lands in the administrators file.
$keyFile = "$env:ProgramData\ssh\administrators_authorized_keys"
New-Item -ItemType Directory -Force (Split-Path $keyFile) | Out-Null

$utf8NoBom = [Text.UTF8Encoding]::new($false)
$keyLines = if (Test-Path $keyFile) { @(Get-Content $keyFile) } else { @() }
if ($keyLines -contains $PublicKey) {
    Write-Host "key already present in $keyFile"
} else {
    # Rewrite line-by-line: appending to a file whose last line has no
    # trailing newline would glue the two keys together and break both.
    $keyLines += $PublicKey
    [IO.File]::WriteAllLines($keyFile, [string[]]$keyLines, $utf8NoBom)
    Write-Host "key added to $keyFile"
}

# Grant by SID, not by group name: "Administrators" does not resolve on
# non-English Windows. Check icacls' exit code — it is an external command,
# so $ErrorActionPreference alone would swallow its failures.
icacls $keyFile /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed on $keyFile (exit $LASTEXITCODE)" }
Write-Host "ACLs set: Administrators + SYSTEM only"
Restart-Service sshd

Write-Host "== 4. Verification =="
$test = Test-NetConnection -ComputerName localhost -Port 22
$builtinNow = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
$pwLine = (Get-Content "$env:ProgramData\ssh\sshd_config" | Select-String '^\s*PasswordAuthentication\s+').Line
Write-Host "Computer name : $env:COMPUTERNAME"
Write-Host "User name     : $env:USERNAME"
Write-Host "sshd status   : $((Get-Service sshd).Status)"
Write-Host "Port 22 local : $($test.TcpTestSucceeded)"
Write-Host "Built-in any-IP SSH rule enabled : $(if ($builtinNow) { $builtinNow.Enabled } else { 'absent' })"
Write-Host "sshd_config PasswordAuthentication : $pwLine"
Write-Host ""
Write-Host "Report the computer name and user name above to the agent side."
Write-Host "[OK] SSH is up — your agent can connect now. Setup is done."
Write-Host "[Optional] Only if you plan to use the agy adapter: run 'agy' once"
Write-Host "in a desktop terminal and complete its Google sign-in."
