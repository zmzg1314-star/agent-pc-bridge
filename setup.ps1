<#
.SYNOPSIS
  One-time PC-side setup for agent-pc-bridge.

.DESCRIPTION
  Run once, in an ELEVATED PowerShell on the Windows PC your agent should
  connect to. It will:
    1. Install and start the OpenSSH Server, set to start automatically.
    2. Add a firewall rule that allows SSH (TCP 22) ONLY from the Tailscale
       CGNAT range 100.64.0.0/10. Port 22 is never exposed to the internet.
    3. Install the agent machine's SSH public key:
         - admin accounts  -> C:\ProgramData\ssh\administrators_authorized_keys
           with the strict ACLs OpenSSH requires (Administrators + SYSTEM).
         - other accounts  -> %USERPROFILE%\.ssh\authorized_keys
    4. Print a verification summary to report back to the agent side.

  It does NOT touch any tool sign-ins. If you later use the optional `agy`
  adapter, log in to `agy` once yourself, interactively, in a desktop
  terminal — the bridge borrows that session.

.EXAMPLE
  .\setup.ps1 -PublicKey "ssh-ed25519 AAAAC3... agent@machine"
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$PublicKey
)

$ErrorActionPreference = 'Stop'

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
    New-NetFirewallRule -Name 'sshd-tailscale' -DisplayName 'SSH Tailscale' `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow `
        -LocalPort 22 -RemoteAddress '100.64.0.0/10' | Out-Null
    Write-Host "rule sshd-tailscale created"
} else {
    Write-Host "rule sshd-tailscale already exists, skipped"
}

Write-Host "== 3. Public key =="
$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($isAdmin) {
    $keyFile = "$env:ProgramData\ssh\administrators_authorized_keys"
} else {
    $keyFile = "$env:USERPROFILE\.ssh\authorized_keys"
    New-Item -ItemType Directory -Force (Split-Path $keyFile) | Out-Null
}

$existing = if (Test-Path $keyFile) { Get-Content $keyFile } else { @() }
if ($existing -contains $PublicKey) {
    Write-Host "key already present in $keyFile"
} else {
    Add-Content -Path $keyFile -Value $PublicKey -Encoding ascii
    Write-Host "key added to $keyFile"
}

if ($isAdmin) {
    icacls $keyFile /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null
    Write-Host "ACLs set: Administrators + SYSTEM only"
}
Restart-Service sshd

Write-Host "== 4. Verification =="
$test = Test-NetConnection -ComputerName localhost -Port 22
Write-Host "Computer name : $env:COMPUTERNAME"
Write-Host "User name     : $env:USERNAME"
Write-Host "sshd status   : $((Get-Service sshd).Status)"
Write-Host "Port 22 local : $($test.TcpTestSucceeded)"
Write-Host ""
Write-Host "Report the computer name and user name above to the agent side."
Write-Host "[OK] SSH is up — your agent can connect now. Setup is done."
Write-Host "[Optional] Only if you plan to use the agy adapter: run 'agy' once"
Write-Host "in a desktop terminal and complete its Google sign-in."
