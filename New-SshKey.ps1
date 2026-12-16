# New-SshKey.ps1 - run on the LOCAL machine as the normal user (not elevated).
# Asks for the target host (required), the login account and a short alias, creates one key per target,
# adds a Host entry to ~/.ssh/config, and prints the exact commands for the remote host.
param(
    [string]$Target,     # remote host name or IP; asked for when empty
    [string]$User,       # remote login account; asked for when empty (Enter = local user name)
    [string]$Alias,      # name used with "ssh <alias>"; asked for when empty (Enter = target)
    [switch]$Replace     # existing key/config/known host for this target: delete without asking
)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if (-not $pwsh) { Write-Error 'PowerShell 7 is required. Install it: winget install Microsoft.PowerShell'; exit 1 }
    $fwd = foreach ($k in $PSBoundParameters.Keys) {
        $v = $PSBoundParameters[$k]
        if ($v -is [switch]) { if ($v) { "-$k" } } else { "-$k"; [string]$v }
    }
    & $pwsh.Source -NoProfile -File $PSCommandPath @fwd; exit $LASTEXITCODE
}
$ErrorActionPreference = 'Stop'
$PSNativeCommandArgumentPassing = 'Standard'

if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
    Write-Error 'ssh-keygen not found. Install the OpenSSH client (elevated): Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0'; exit 1
}

# --- input -------------------------------------------------------------------------------------
while ([string]::IsNullOrWhiteSpace($Target)) { $Target = Read-Host 'Target host name or IP (required)' }
$Target = $Target.Trim()
if ($Target -notmatch '^[A-Za-z0-9.\-:]+$') { Write-Error "Not a host name or IP: $Target"; exit 1 }

if ([string]::IsNullOrWhiteSpace($User)) {
    $User = Read-Host "Login account on $Target (Enter = $env:USERNAME)"
    if ([string]::IsNullOrWhiteSpace($User)) { $User = $env:USERNAME }
}
$User = $User.Trim()
if ($User -notmatch '^[A-Za-z0-9._\-\\@]+$') { Write-Error "Not an account name: $User"; exit 1 }

if ([string]::IsNullOrWhiteSpace($Alias)) {
    $Alias = Read-Host "Short name for 'ssh <name>' (Enter = $Target)"
    if ([string]::IsNullOrWhiteSpace($Alias)) { $Alias = $Target }
}
$Alias = $Alias.Trim()
if ($Alias -notmatch '^[A-Za-z0-9._\-]+$') { Write-Error "Alias may use letters, digits, . _ - only: $Alias"; exit 1 }

$dir = Join-Path $HOME '.ssh'
New-Item -ItemType Directory -Force $dir | Out-Null
$key    = Join-Path $dir "id_ed25519_$Alias"
$cfg    = Join-Path $dir 'config'
$known  = Join-Path $dir 'known_hosts'

# --- existing setup for the same target: offer to delete it and start clean ---------------------
# (e.g. the target was reinstalled: its host key changed and the old key is no longer authorized)
$cfgLines = if (Test-Path -LiteralPath $cfg) { @(Get-Content -LiteralPath $cfg) } else { @() }
$blocks = @(); $cur = $null
for ($i = 0; $i -lt $cfgLines.Count; $i++) {          # a block runs from a Host/Match line to the next one
    if ($cfgLines[$i] -match '^\s*(Host|Match)\s+(.*)$') {
        $cur = [pscustomobject]@{ Start = $i; End = $i; Kind = $Matches[1]; Names = @($Matches[2].Trim() -split '\s+')
                                  HostName = $null; IdentityFile = $null }
        $blocks += $cur
    } elseif ($cur) {
        $cur.End = $i
        if ($cfgLines[$i] -match '^\s*HostName\s+(\S+)') { $cur.HostName = $Matches[1] }
        if ($cfgLines[$i] -match '^\s*IdentityFile\s+"?([^"]+?)"?\s*$') { $cur.IdentityFile = $Matches[1] }
    }
}
$oldBlocks = @($blocks | Where-Object { $_.Kind -eq 'Host' -and ($_.Names -contains $Alias -or $_.HostName -eq $Target) })
$oldKeys = @(@($key) + @($oldBlocks | ForEach-Object { $_.IdentityFile }) | Where-Object { $_ } | ForEach-Object {
        $p = $_ -replace '^~', $HOME -replace '/', '\'
        if ((Test-Path -LiteralPath $p) -and ([IO.Path]::GetFullPath($p)).StartsWith([IO.Path]::GetFullPath($dir) + '\')) { $p }
    } | Select-Object -Unique)
$knownLines = @()
if (Test-Path -LiteralPath $known) {
    $knownLines = @(& ssh-keygen -F $Target -f $known | Where-Object { $_ -notmatch '^#' })
}

if ($oldBlocks.Count -or $oldKeys.Count -or $knownLines.Count) {
    Write-Host "Existing setup found for $Target / $Alias :"
    foreach ($b in $oldBlocks) { Write-Host "  ~/.ssh/config: 'Host $($b.Names -join ' ')' (HostName $($b.HostName))" }
    foreach ($k in $oldKeys)   { Write-Host "  key: $k" }
    if ($knownLines.Count)     { Write-Host "  known_hosts: $($knownLines.Count) host key line(s) for $Target" }
    $answer = if ($Replace) { 'y' } else { Read-Host 'Delete these and start fresh with a new key? [y/N]' }
    if ($answer -match '^\s*(y|yes)\s*$') {
        foreach ($k in $oldKeys) {
            Remove-Item -LiteralPath $k -Force
            if (Test-Path -LiteralPath "$k.pub") { Remove-Item -LiteralPath "$k.pub" -Force }
            Write-Host "Deleted key: $k (+ .pub)"
        }
        if ($oldBlocks.Count) {
            $backup = "$cfg.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
            Copy-Item -LiteralPath $cfg -Destination $backup
            $drop = [Collections.Generic.HashSet[int]]::new()
            foreach ($b in $oldBlocks) {
                $b.Start..$b.End | ForEach-Object { [void]$drop.Add($_) }
                # a block owns its trailing blank lines; only the last block also takes the blank line before it
                if ($b.End -eq $cfgLines.Count - 1 -and $b.Start -gt 0 -and [string]::IsNullOrWhiteSpace($cfgLines[$b.Start - 1])) {
                    [void]$drop.Add($b.Start - 1)
                }
            }
            $kept = for ($i = 0; $i -lt $cfgLines.Count; $i++) { if (-not $drop.Contains($i)) { $cfgLines[$i] } }
            [IO.File]::WriteAllLines($cfg, [string[]]@($kept))
            Write-Host "Removed $($oldBlocks.Count) Host block(s) from $cfg (backup: $backup)"
        }
        if ($knownLines.Count) {
            & ssh-keygen -R $Target -f $known | Out-Null
            Write-Host "Removed $Target from $known (backup: $known.old)"
        }
        Write-Host 'If the target was NOT reinstalled, its authorized_keys still holds the old public key line - remove it there.'
    } else {
        Write-Host 'Kept as is.'
    }
}

# --- key (one per target) ----------------------------------------------------------------------
if (Test-Path -LiteralPath $key) {
    Write-Host "Key already exists, NOT overwritten: $key"
} else {
    # The comment has no spaces or shell-special characters, so the key line pastes safely anywhere.
    $comment = "$env:USERNAME-at-$env:COMPUTERNAME-for-$Alias" -replace '[^A-Za-z0-9._\-]', '_'
    & ssh-keygen -t ed25519 -f $key -C $comment -N '' -q
    if ($LASTEXITCODE -ne 0) { Write-Error 'ssh-keygen failed'; exit 1 }
}
& icacls $key /inheritance:r /grant:r "${env:USERNAME}:F" | Out-Null   # OpenSSH refuses a key others can read

# --- ~/.ssh/config entry -----------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $cfg)) { New-Item -ItemType File -Path $cfg | Out-Null }
if (Select-String -LiteralPath $cfg -Pattern ('^\s*Host\s+' + [regex]::Escape($Alias) + '\s*$') -Quiet) {
    Write-Host "~/.ssh/config already has 'Host $Alias' - left unchanged (check it points at $key)."
} else {
    Add-Content -LiteralPath $cfg -Encoding ascii -Value @(
        '',
        "Host $Alias",
        "    HostName $Target",
        "    User $User",
        "    IdentityFile `"$($key -replace '\\', '/')`"",
        '    IdentitiesOnly yes'
    )
    Write-Host "Added 'Host $Alias' to $cfg"
}

# --- output ------------------------------------------------------------------------------------
$pub = (Get-Content -LiteralPath "$key.pub" -Raw).Trim()
$acct = ($User -split '[\\@]')[0]
if ($User -match '\\') { $acct = ($User -split '\\')[-1] }
Write-Host ''
Write-Host "Private key (stays here, never copy it): $key"
& ssh-keygen -lf "$key.pub"
Write-Host ''
Write-Host '=== PUBLIC KEY (one line) ==='
Write-Host $pub
Write-Host ''
Write-Host '=== REMOTE WINDOWS: open PowerShell (5.1 or 7) as Administrator, cd to the script, run: ==='
Write-Host "& .\Enable-SshKeyLogin.ps1 -User '$User' -PublicKey '$pub'"
Write-Host ''
Write-Host '=== REMOTE LINUX: run: ==='
Write-Host "sudo ./enable-ssh-key-login.sh '$acct' '$pub'"
Write-Host ''
Write-Host "=== Then test from this machine: ssh $Alias ==="
