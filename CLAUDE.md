# SSHKeyForAgent — project instructions

## Exception to the user-scope PowerShell version rule

The user-scope rule says a PowerShell script started under Windows PowerShell 5.1 re-executes under
`pwsh` and, when `pwsh` is not installed, refuses and says how to install it.

**Exception (owner decision, 2026-12-10): `Enable-SshKeyLogin.ps1` does not refuse.** It runs on remote
hosts that often have only 5.1, so when `pwsh` is missing it installs PowerShell 7 silently — the
highest stable GitHub release of PowerShell/PowerShell that ships a `win-<arch>.msi`, sha256-checked
against the GitHub asset digest — and then re-executes under `pwsh`. If that install fails, it refuses
as the user-scope rule says. Consequence: the block before `$ErrorActionPreference = 'Stop'` in that
file must stay Windows PowerShell 5.1 compatible (no `??`, `?.`, ternary, `&&`/`||` pipeline chains;
`-UseBasicParsing` and TLS 1.2 for web calls). The rest of the file runs only under PowerShell 7.

`New-SshKey.ps1` follows the user-scope rule unchanged.
