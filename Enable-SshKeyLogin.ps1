# Enable-SshKeyLogin.ps1 - run on the REMOTE Windows host, elevated. Starts under Windows PowerShell 5.1 or
# PowerShell 7; on 5.1 without PowerShell 7 it installs PowerShell 7 silently and re-runs itself there.
# The block before "$ErrorActionPreference = 'Stop'" must stay Windows PowerShell 5.1 compatible.
param(
    [Parameter(Mandatory)][string]$PublicKey,          # the one line printed by script 1
    [Parameter(Mandatory)][string]$User,               # account that will log in: name, DOMAIN\name or name@domain
    [ValidateSet('Auto','Admin','User')][string]$KeyFile = 'Auto',
    [string]$AllowFrom                                 # optional, comma-separated: 192.168.10.12,10.10.0.0/24
)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    function Install-PowerShell7 {
        # Installs, silently, the highest stable PowerShell release on GitHub that ships an MSI for this CPU
        # (7.7 ships only zip/msix), after checking its sha256 against the GitHub asset digest.
        # Returns the installed pwsh.exe path; throws on any failure.
        $ProgressPreference = 'SilentlyContinue'   # the 5.1 progress bar makes downloads very slow
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $cpu  = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
        $arch = switch ($cpu) { 'AMD64' { 'x64' } 'ARM64' { 'arm64' } 'x86' { 'x86' } default { throw "unsupported CPU architecture: $cpu" } }
        $rels = Invoke-RestMethod -Uri 'https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=30' -UseBasicParsing -TimeoutSec 30
        $cands = foreach ($r in $rels) {
            if ($r.prerelease -or $r.draft) { continue }
            foreach ($a in $r.assets) {
                if ($a.name -match "^PowerShell-(\d+\.\d+\.\d+)-win-$arch\.msi$") { New-Object psobject -Property @{ Ver = [version]$Matches[1]; Asset = $a } }
            }
        }
        $pick = $cands | Sort-Object Ver -Descending | Select-Object -First 1
        if (-not $pick) { throw "no PowerShell-*-win-$arch.msi in the latest stable releases" }
        $asset = $pick.Asset
        if ($asset.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw "asset $($asset.name) has no sha256 digest to verify against" }
        $want = $Matches[1]
        $msi  = Join-Path ([IO.Path]::GetTempPath()) $asset.name
        Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $msi -UseBasicParsing -TimeoutSec 600
        $got = (Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($got -ne $want) { Remove-Item -LiteralPath $msi; throw "sha256 mismatch for $($asset.name): expected $want, got $got" }
        Write-Host "Downloaded $($asset.name), sha256 verified. Installing silently..."
        $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn', '/norestart' -Wait -PassThru
        Remove-Item -LiteralPath $msi
        if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { throw "msiexec failed with exit code $($p.ExitCode)" }
        $exe = Join-Path $pf 'PowerShell\7\pwsh.exe'
        if (-not (Test-Path -LiteralPath $exe)) { throw "MSI finished but $exe does not exist" }
        return $exe
    }

    $pf   = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }   # 64-bit Program Files even from a 32-bit host
    $cmd  = Get-Command pwsh -ErrorAction SilentlyContinue
    $pwsh = if ($cmd) { $cmd.Source } elseif (Test-Path -LiteralPath (Join-Path $pf 'PowerShell\7\pwsh.exe')) { Join-Path $pf 'PowerShell\7\pwsh.exe' } else { $null }
    if (-not $pwsh) {
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)
        if (-not $isAdmin) { Write-Error 'Run this script elevated (Run as administrator).'; exit 1 }
        Write-Host 'PowerShell 7 not found - installing it from GitHub (PowerShell/PowerShell)...'
        try { $pwsh = Install-PowerShell7 }
        catch { Write-Error "Could not install PowerShell 7: $($_.Exception.Message). Install it by hand (winget install Microsoft.PowerShell) and re-run."; exit 1 }
        Write-Host "PowerShell 7 installed: $pwsh"
    }
    $fwd = foreach ($k in $PSBoundParameters.Keys) { "-$k"; [string]$PSBoundParameters[$k] }
    & $pwsh -NoProfile -File $PSCommandPath @fwd; exit $LASTEXITCODE
}
$ErrorActionPreference = 'Stop'

$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $elevated) { Write-Error 'Run this script elevated (Run as administrator).'; exit 1 }

# Making SYSTEM or another user the owner of a file needs SeRestorePrivilege enabled in the token, and
# rewriting a file whose ACL leaves Administrators out needs SeTakeOwnershipPrivilege. An elevated admin
# holds both, disabled. "icacls /setowner" failed on Windows Server 2012 R2 (likely for this reason), so
# enable them here once and write owner + ACL in-process.
Add-Type -Namespace SshKeyLogin -Name TokenPrivilege -MemberDefinition @'
[StructLayout(LayoutKind.Sequential, Pack = 1)]
struct TokPriv1 { public int Count; public long Luid; public int Attr; }
[DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
[DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr proc, int access, out IntPtr token);
[DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out long luid);
[DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokPriv1 state, int len, IntPtr prev, IntPtr retLen);
public static void Enable(string name) {
    IntPtr token;
    if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) throw new System.ComponentModel.Win32Exception();
    try {
        TokPriv1 tp = new TokPriv1();
        tp.Count = 1; tp.Attr = 2;
        if (!LookupPrivilegeValue(null, name, out tp.Luid)) throw new System.ComponentModel.Win32Exception();
        bool ok = AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        int err = Marshal.GetLastWin32Error();
        if (!ok || err != 0) throw new System.ComponentModel.Win32Exception(err);
    } finally { CloseHandle(token); }
}
'@
foreach ($priv in 'SeRestorePrivilege', 'SeTakeOwnershipPrivilege') {
    try { [SshKeyLogin.TokenPrivilege]::Enable($priv) }
    catch { Write-Error "Cannot enable $priv ($($_.Exception.Message)); key file permissions cannot be set."; exit 1 }
}

function Set-SshFileAcl([string]$Path, [string]$OwnerSid, [string[]]$AllowSids) {
    # sshd ignores a key file whose owner or ACL lets anyone else in ("Bad owner" / "bad permissions").
    # Write the owner and a protected ACL of exactly FullControl for $AllowSids in one call.
    $sec = New-Object Security.AccessControl.FileSecurity
    $sec.SetOwner([Security.Principal.SecurityIdentifier]::new($OwnerSid))
    $sec.SetAccessRuleProtection($true, $false)
    foreach ($s in $AllowSids) {
        $sec.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($s), 'FullControl', 'Allow'))
    }
    try { [IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($Path), $sec) }
    catch { throw "Cannot set owner/ACL on ${Path}: $($_.Exception.Message)" }
    # Read back and refuse to report success on a file that still has the wrong owner or an extra entry.
    $acl   = Get-Acl -LiteralPath $Path
    $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    $left  = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
        ForEach-Object { $_.IdentityReference.Value } | Where-Object { $_ -notin $AllowSids })
    if ($owner -ne $OwnerSid -or $left.Count) { throw "ACL still wrong on $Path (owner $owner, extra: $($left -join ', '))" }
}

$PublicKey = $PublicKey.Trim()
if ($PublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/]+={0,3}( \S+)?$') {
    Write-Error "Not an OpenSSH public key line (got: $($PublicKey.Substring(0, [Math]::Min(40, $PublicKey.Length)))...)."; exit 1
}

# --- 1. OpenSSH server: install only if there is no sshd service at all (any edition counts) ---
# Prefers the latest release MSI from https://github.com/PowerShell/Win32-OpenSSH; only when that MSI
# cannot be obtained and verified does it fall back to the Windows built-in capability.
function Get-Win32OpenSshMsi {
    # Returns the path of a downloaded, sha256-verified MSI; throws on any failure.
    $arch = switch ([string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture) {
        'X64' { 'Win64' } 'Arm64' { 'ARM64' } 'X86' { 'Win32' }
        default { throw "unsupported OS architecture: $_" }
    }
    $rel   = Invoke-RestMethod -Uri 'https://api.github.com/repos/PowerShell/Win32-OpenSSH/releases/latest' -TimeoutSec 30
    $asset = @($rel.assets | Where-Object { $_.name -match "^OpenSSH-$arch-v[\d.]+\.msi$" })
    if ($asset.Count -ne 1) { throw "expected one OpenSSH-$arch-v*.msi in release $($rel.tag_name), found $($asset.Count)" }
    $asset = $asset[0]
    if ($asset.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw "asset $($asset.name) has no sha256 digest to verify against" }
    $want = $Matches[1]
    $msi  = Join-Path ([IO.Path]::GetTempPath()) $asset.name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $msi -TimeoutSec 300
    $got = (Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($got -ne $want) { Remove-Item -LiteralPath $msi; throw "sha256 mismatch for $($asset.name): expected $want, got $got" }
    Write-Host "Downloaded $($asset.name) (release $($rel.tag_name)), sha256 verified."
    return $msi
}

$svc = Get-Service sshd -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host 'No sshd service found - fetching the latest Win32-OpenSSH release from GitHub...'
    $msi = $null
    try { $msi = Get-Win32OpenSshMsi }
    catch { Write-Warning "Could not get the Win32-OpenSSH MSI ($($_.Exception.Message))." }
    if ($msi) {
        Write-Host "Installing $msi ..."
        $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn', '/norestart' -Wait -PassThru
        Remove-Item -LiteralPath $msi
        if ($p.ExitCode -notin 0, 3010) { Write-Error "msiexec failed with exit code $($p.ExitCode)"; exit 1 }
    } else {
        Write-Host 'Falling back to the Windows built-in OpenSSH Server (Windows capability)...'
        $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*'
        Add-WindowsCapability -Online -Name $cap.Name | Out-Null
    }
    if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { Write-Error 'Install finished but no sshd service exists.'; exit 1 }
} else {
    Write-Host "sshd already installed: $((Get-CimInstance Win32_Service -Filter "Name='sshd'").PathName)"
}
Set-Service sshd -StartupType Automatic
Start-Service sshd   # also creates %ProgramData%\ssh\sshd_config on first start

# --- 1b. Host keys: sshd skips a private host key not owned/accessible by SYSTEM+Administrators only.
# With every usable key skipped it still listens, but offers no host key ("Their offer:" empty).
$sshData  = Join-Path $env:ProgramData 'ssh'
$hostKeys = @(Get-ChildItem -LiteralPath $sshData -File | Where-Object { $_.Name -match '^ssh_host_.+_key$' })
foreach ($hk in $hostKeys) { Set-SshFileAcl $hk.FullName 'S-1-5-18' @('S-1-5-18', 'S-1-5-32-544') }
if ($hostKeys.Count) { Write-Host "Host key permissions set (owner SYSTEM; SYSTEM + Administrators only): $($hostKeys.Name -join ', ')" }
else { Write-Warning "No host keys found in $sshData." }

# --- 2. Resolve the account: SID, admin or not, profile folder ---------------------------------
$acctName = if ($User -match '@') { $u, $d = $User -split '@', 2; "$($d.Split('.')[0])\$u" } else { $User }
try { $sid = (New-Object Security.Principal.NTAccount($acctName)).Translate([Security.Principal.SecurityIdentifier]).Value }
catch { Write-Error "Account not found: $User (try DOMAIN\name or the local name)"; exit 1 }

$cfgPath = Join-Path $env:ProgramData 'ssh\sshd_config'
$adminFileInUse = (Test-Path $cfgPath) -and
    (Select-String -LiteralPath $cfgPath -Pattern '^\s*AuthorizedKeysFile\s+.*administrators_authorized_keys' -Quiet)

if ($KeyFile -eq 'Auto') {
    # ADSI reads each member's SID directly. Get-LocalGroupMember throws when the group holds an
    # orphaned or unresolvable member, which used to read as "not admin" and put the key in the wrong file.
    try {
        $grpName = (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
        $memberSids = @(([ADSI]"WinNT://./$grpName,group").psbase.Invoke('Members') | ForEach-Object {
            $bytes = $_.GetType().InvokeMember('objectSid', 'GetProperty', $null, $_, $null)
            (New-Object Security.Principal.SecurityIdentifier($bytes, 0)).Value
        })
        $isAdmin = $memberSids -contains $sid
    } catch {
        Write-Error ("Cannot read the local Administrators group ($($_.Exception.Message)). " +
            "Re-run with -KeyFile Admin if $acctName is an administrator, otherwise -KeyFile User."); exit 1
    }
    $KeyFile = if ($isAdmin -and $adminFileInUse) { 'Admin' } else { 'User' }
    Write-Host "Account $acctName ($sid): admin=$isAdmin, sshd uses administrators_authorized_keys=$adminFileInUse -> key file: $KeyFile"
    Write-Host '  (if the account is an admin only through a domain/nested group, re-run with -KeyFile Admin)'
}

if ($KeyFile -eq 'Admin') {
    $authFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    $aclOwner = 'S-1-5-18'
    $aclAllow = @('S-1-5-18', 'S-1-5-32-544')
} else {
    $profile = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction SilentlyContinue).ProfileImagePath
    if (-not $profile -or -not (Test-Path -LiteralPath $profile)) {
        Write-Error "$acctName has no profile on this machine yet - sign in as that account once, then re-run."; exit 1
    }
    $sshDir = Join-Path $profile '.ssh'
    New-Item -ItemType Directory -Force $sshDir | Out-Null
    $authFile = Join-Path $sshDir 'authorized_keys'
    $aclOwner = $sid
    $aclAllow = @($sid, 'S-1-5-18', 'S-1-5-32-544')
}

# --- 3. Add the key once, ASCII, and lock the ACL (sshd ignores a file others can write) -------
if (-not (Test-Path -LiteralPath $authFile)) { New-Item -ItemType File -Path $authFile | Out-Null }
if ((Get-Content -LiteralPath $authFile -ErrorAction SilentlyContinue) -contains $PublicKey) {
    Write-Host "Key already present in $authFile"
} else {
    Add-Content -LiteralPath $authFile -Value $PublicKey -Encoding ascii
    Write-Host "Key added to $authFile"
}
Set-SshFileAcl $authFile $aclOwner $aclAllow

# --- 4. Firewall: make sure TCP 22 is open inbound; optionally restrict the source -------------
function Set-SshFirewallNetsh([string]$Name, [int]$Port, [string[]]$RemoteIp) {
    # For hosts where PowerShell 7 cannot load the NetSecurity module (Windows Server 2012 R2 and older
    # ship Windows PowerShell 4.0, and loading it through Windows PowerShell compatibility needs 5.1).
    $null = & netsh advfirewall firewall show rule "name=$Name" 2>&1
    if ($LASTEXITCODE -ne 0) {
        $out = & netsh advfirewall firewall add rule "name=$Name" dir=in action=allow protocol=TCP "localport=$Port" enable=yes 2>&1
        if ($LASTEXITCODE -ne 0) { throw "netsh could not add firewall rule ${Name}: $out" }
    }
    if ($RemoteIp) {
        $out = & netsh advfirewall firewall set rule "name=$Name" new "remoteip=$($RemoteIp -join ',')" 2>&1
        if ($LASTEXITCODE -ne 0) { throw "netsh could not restrict firewall rule ${Name}: $out" }
    }
}

$list = if ($AllowFrom) { @($AllowFrom -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) } else { @() }
$netSec = $true
try { Import-Module NetSecurity -ErrorAction Stop }
catch { $netSec = $false; Write-Host "NetSecurity module not loadable here ($($_.Exception.Message.Split([Environment]::NewLine)[0])) - using netsh." }
if ($netSec) {
    $rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
    if (-not $rule) { $rule = Get-NetFirewallRule -Name 'SshKeyLogin-In-TCP' -ErrorAction SilentlyContinue }
    if (-not $rule) {
        $rule = New-NetFirewallRule -Name 'SshKeyLogin-In-TCP' -DisplayName 'OpenSSH Server (TCP 22)' `
                -Enabled True -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow
    }
    if ($list) { $rule | Set-NetFirewallRule -RemoteAddress $list }
    $ruleName = $rule.Name
} else {
    $ruleName = 'SshKeyLogin-In-TCP'
    Set-SshFirewallNetsh $ruleName 22 $list
}
Write-Host "Firewall rule ${ruleName}: inbound TCP 22 allowed."
if ($list) { Write-Host "Rule ${ruleName}: SSH allowed only from $($list -join ', ') (other rules opening port 22 still apply)" }

# --- 5. Default shell = PowerShell 7 when present, then restart ---------------------------------
$pwsh7 = 'C:\Program Files\PowerShell\7\pwsh.exe'
if (Test-Path $pwsh7) {
    New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
    New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $pwsh7 -PropertyType String -Force | Out-Null
}
Restart-Service sshd
Write-Host ''
Write-Host 'Done. Test from the local machine with: ssh <the short name you gave script 1>'
