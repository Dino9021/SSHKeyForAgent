# SSHKeyForAgent

用幾支腳本，快速讓本機上的 AI Agent（Claude Code、Codex CLI 等）能以 **SSH 金鑰免密碼** 登入遠端 Windows 或 Linux 主機。

Agent 無法在互動式密碼提示中輸入密碼，因此需要事先設好金鑰登入；設定完成後，Agent 只要執行 `ssh <別名> <指令>` 即可操作遠端主機。

## 腳本

| 腳本 | 在哪裡執行 | 權限 | 用途 |
|---|---|---|---|
| `New-SshKey.ps1` | **本機**（Agent 所在的 Windows） | 一般使用者（不要用系統管理員） | 為每台目標主機產生一把專用金鑰、寫入 `~/.ssh/config`，並印出要在遠端執行的完整指令 |
| `new-ssh-key.sh` | **本機**（Agent 所在的 Linux 或 macOS） | 一般使用者（不要用 root） | 與 `New-SshKey.ps1` 相同 |
| `Enable-SshKeyLogin.ps1` | **遠端 Windows** 主機 | 系統管理員（PowerShell 5.1 或 7） | 安裝／啟動 OpenSSH Server、把公鑰放進正確的 authorized_keys、設定 ACL 與防火牆 |
| `enable-ssh-key-login.sh` | **遠端 Linux** 主機 | `sudo` | 安裝 openssh-server（若缺）、加入公鑰、確保開啟公鑰登入、重啟服務 |

**不帶參數直接執行也可以**：每支腳本都會在執行時詢問缺少的必要資料（見各節說明）。

## 需求

- 本機 Windows：PowerShell 7（`winget install Microsoft.PowerShell`）、OpenSSH Client（`ssh-keygen`）。
- 本機 Linux／macOS：`bash`（macOS 內建的 3.2 即可）、OpenSSH Client（`ssh-keygen`，兩者通常都已內建）。
- 遠端 Windows：系統管理員權限（Windows PowerShell 5.1 即可，見下方說明）；登入帳號必須已在該機器登入過一次（要有使用者設定檔）。
- 遠端 Linux：`bash`、`systemd`；套件管理器為 `apt-get` 或 `dnf`（其他發行版需先自行安裝 openssh-server）。

Windows 上的 OpenSSH（Client 與 Server）來自 [Win32-OpenSSH](https://github.com/PowerShell/Win32-OpenSSH)。`Enable-SshKeyLogin.ps1` 在遠端找不到 `sshd` 服務時，會從 Win32-OpenSSH 的最新 Release 下載 MSI 安裝；只有下載不到時才改裝 Windows 內建版本。已經有 `sshd`（任何版本）就直接沿用、不重裝。

兩支 PowerShell 腳本若在 Windows PowerShell 5.1 中啟動，會自動改用 PowerShell 7（`pwsh`）重新執行。找不到 PowerShell 7 時：

- `Enable-SshKeyLogin.ps1`（遠端）會從 [PowerShell 的 GitHub Releases](https://github.com/PowerShell/PowerShell/releases) 下載「有提供 MSI 安裝檔的最新正式版」（7.7 起只提供 zip／msix，因此目前會是 7.6.x），以 GitHub 提供的 SHA256 核對後**無聲安裝**，再自動改用 PowerShell 7 執行。無法下載或核對失敗時停止並說明原因。
- `New-SshKey.ps1`（本機）會停止並提示安裝方式（`winget install Microsoft.PowerShell`）。

## 使用流程

### 1. 本機：產生金鑰

```powershell
pwsh .\New-SshKey.ps1 -Target 192.168.10.20 -User admin -Alias lab-win
```

參數都可省略，直接執行 `pwsh .\New-SshKey.ps1` 時會逐一詢問（直接按 Enter 採用預設值；Target 必填，空白會重問）：

| 參數 | 說明 | 預設 |
|---|---|---|
| `-Target` | 遠端主機名稱或 IP（必填） | — |
| `-User` | 遠端登入帳號，可用 `name`、`DOMAIN\name`、`name@domain` | 本機使用者名稱 |
| `-Alias` | 之後 `ssh <別名>` 用的短名稱 | 與 Target 相同 |
| `-Replace` | 同一目標已有舊設定時，不詢問直接刪除並重建（見下方第 0 步） | 不指定（會詢問） |

腳本會：

0. 檢查同一目標是否已有舊設定：`~/.ssh/config` 裡同別名或 `HostName` 相同的區段、同別名的金鑰檔、`~/.ssh/known_hosts` 裡該主機的主機金鑰。有的話列出來並詢問「刪除並重新開始？[y/N]」（例如目標重灌後出現 `REMOTE HOST IDENTIFICATION HAS CHANGED`）：
   - `y`（或 `-Replace`）：刪除舊金鑰檔、刪除對應的 config 區段（先備份成 `config.bak-<時間>`）、以 `ssh-keygen -R` 清除 known_hosts 紀錄（備份為 `known_hosts.old`），接著產生新金鑰。若目標**沒有**重灌，遠端 authorized_keys 裡的舊公鑰那一行仍在，請自行刪除。
   - 直接按 Enter：全部保留，行為與原本相同。
1. 產生 `~/.ssh/id_ed25519_<別名>`（ed25519、無密碼），**已存在就不覆寫**，並把私鑰 ACL 鎖成只有自己可讀。
2. 在 `~/.ssh/config` 加入 `Host <別名>` 區段（`HostName`、`User`、`IdentityFile`、`IdentitiesOnly yes`）；同名區段已存在則不更動。
3. 印出公鑰，以及要貼到遠端 Windows 或 Linux 執行的整行指令。

> 私鑰只留在本機，絕不複製到遠端；只有 `.pub` 那一行公鑰需要帶過去。

#### 本機是 Linux 或 macOS

改用 `new-ssh-key.sh`，做的事與上面完全相同（含第 0 步的舊設定檢查），只是參數改成短選項：

```bash
chmod +x new-ssh-key.sh   # 若從 Git clone 下來已可執行，可省略
./new-ssh-key.sh -t 192.168.10.20 -u admin -a lab-win
```

| 參數 | 對應 `New-SshKey.ps1` | 說明 |
|---|---|---|
| `-t` | `-Target` | 遠端主機名稱或 IP（必填） |
| `-u` | `-User` | 遠端登入帳號，預設為本機使用者名稱 |
| `-a` | `-Alias` | 短名稱，預設與目標相同 |
| `-r` | `-Replace` | 舊設定不詢問直接刪除並重建 |

不帶參數時會在終端機逐一詢問；不是在終端機執行（例如由程式呼叫）而又缺少目標時，會顯示用法後結束，遇到舊設定則一律保留（要刪除請加 `-r`）。私鑰權限設為 600，`~/.ssh` 設為 700。

### 2a. 遠端 Windows

把 `Enable-SshKeyLogin.ps1` 複製到遠端，以系統管理員身分開啟 PowerShell（Windows PowerShell 5.1 或 PowerShell 7 皆可），執行步驟 1 印出的指令，例如：

```powershell
& .\Enable-SshKeyLogin.ps1 -User 'admin' -PublicKey 'ssh-ed25519 AAAA... user-at-PC-for-lab-win'
```

| 參數 | 說明 |
|---|---|
| `-PublicKey` | 步驟 1 印出的公鑰（必填） |
| `-User` | 要登入的帳號（必填） |
| `-KeyFile` | `Auto`（預設）／`Admin`／`User`，決定公鑰寫入哪個檔案 |
| `-AllowFrom` | 選用，逗號分隔的來源 IP 或網段，例如 `192.168.10.12,10.10.0.0/24` |

直接執行 `.\Enable-SshKeyLogin.ps1` 不帶參數時，PowerShell 會依序提示輸入 `PublicKey`（貼上步驟 1 印出的整行公鑰）與 `User`。`-KeyFile`、`-AllowFrom` 不會詢問，未指定時分別採用 `Auto` 與「不限制來源」。

腳本會依序：

1. 沒有 `sshd` 服務才安裝 OpenSSH Server：
   - 優先從 [Win32-OpenSSH 最新 Release](https://github.com/PowerShell/Win32-OpenSSH/releases/latest) 下載符合本機架構的 MSI（`OpenSSH-Win64/ARM64/Win32-v*.msi`），以 GitHub 提供的 SHA256 核對後靜默安裝。
   - 無法連上 GitHub、找不到對應檔案或 SHA256 核對失敗時，才改裝 Windows 內建版本（Windows capability）。
   - 安裝後設為自動啟動並啟動。
   - 修正主機金鑰（`%ProgramData%\ssh\ssh_host_*_key`）的權限：擁有者設為 SYSTEM，只允許 SYSTEM 與 Administrators 存取。權限過寬的主機金鑰會被 sshd 略過；全部被略過時連線會出現 `no matching host key type found. Their offer:`（後面空白）。
2. 解析帳號 SID，判斷是否為本機 Administrators 成員（以 ADSI 直接讀成員 SID；群組裡有已刪除帳號留下的孤兒 SID 也不影響）。讀不到群組成員時會停止並提示改用 `-KeyFile Admin` 或 `-KeyFile User`，不會自行猜測。
3. 寫入公鑰（ASCII、不重複）並鎖定 ACL（設定擁有者、移除繼承與其他所有帳號的權限；腳本會先啟用 SeRestorePrivilege／SeTakeOwnershipPrivilege，才能把擁有者設為 SYSTEM 或其他帳號）：
   - 帳號是系統管理員且 `sshd_config` 使用 `administrators_authorized_keys` → 寫入 `%ProgramData%\ssh\administrators_authorized_keys`
   - 其他情況 → 寫入該帳號的 `%USERPROFILE%\.ssh\authorized_keys`
   - 若帳號只是透過網域或巢狀群組成為管理員，`Auto` 可能判斷錯誤，請改用 `-KeyFile Admin` 重跑。
4. 確保防火牆有開放 TCP 22 的入站規則；有 `-AllowFrom` 時把該規則限縮到指定來源（**其他已開放 22 埠的規則仍然有效**）。
   - 在 Windows Server 2012 R2 這類只有 Windows PowerShell 4.0 的主機上，PowerShell 7 載入不了防火牆模組（NetSecurity），此時改用 `netsh advfirewall` 建立／限縮 `SshKeyLogin-In-TCP` 規則。
5. 若有安裝 PowerShell 7，把 SSH 預設 shell 設為 `pwsh.exe`，然後重啟 `sshd`。

### 2b. 遠端 Linux

把 `enable-ssh-key-login.sh` 複製到遠端，執行步驟 1 印出的指令：

```bash
chmod +x enable-ssh-key-login.sh
sudo ./enable-ssh-key-login.sh admin 'ssh-ed25519 AAAA... user-at-PC-for-lab-linux' [allow-from-cidr]
```

參數也可省略，直接執行 `sudo ./enable-ssh-key-login.sh` 時會依序詢問帳號、公鑰（貼上步驟 1 印出的整行）與允許的來源網段（直接按 Enter 表示不限制）；帳號與公鑰空白會重問。若不是在終端機執行（例如透過管線或排程），缺少帳號或公鑰時會顯示用法後結束。

腳本會依序：

1. 沒有 `sshd` 才用 `apt-get` 或 `dnf` 安裝 openssh-server。
2. 建立 `~/.ssh`（700）與 `authorized_keys`（600），加入公鑰（不重複），SELinux 主機會執行 `restorecon`。家目錄若群組或其他人可寫入，會移除該寫入權限（否則 sshd 拒絕金鑰登入）；家目錄擁有者不是該帳號或 root 時會顯示警告。
3. 主機金鑰：先以 `ssh-keygen -A` 補齊缺少的預設主機金鑰，再把 sshd 回報「權限過寬」的主機金鑰改為 600。其他主機金鑰維持發行版原本的權限。
4. 若 `PubkeyAuthentication` 未開啟，寫入 `/etc/ssh/sshd_config.d/10-pubkey.conf`（沒有 `sshd_config.d` include 時會提示手動設定）。**密碼登入設定不會被更動。**
5. 先用 `sshd -t` 檢查設定，通過才啟用並重啟服務（`ssh` 或 `sshd`）。
6. 有第三個參數時，在 ufw 或 firewalld（須為啟用中）**新增**一條允許該來源連 22 埠的規則。這只是加一條允許規則，**不會**封鎖其他來源；兩者都未啟用則忽略。

> 本腳本必須是 LF 換行。若從 Windows 複製過去後出現 `$'\r': command not found` 或 `invalid option name`，請先執行 `sed -i 's/\r$//' enable-ssh-key-login.sh`。

### 3. 測試

回到本機：

```powershell
ssh lab-win
```

能直接登入、不問密碼即完成。之後 Agent 就能這樣使用：

```powershell
ssh lab-win "Get-Service sshd"
ssh lab-linux "uname -a"
```

## 安全注意事項

- 金鑰沒有密碼保護（Agent 才能無人值守使用），**任何能讀取本機私鑰的人都能登入遠端**。請只在受信任的機器上使用，並維持腳本設定的 ACL。
- 每台目標主機一把金鑰；要撤銷某台的存取權，只需從該主機的 authorized_keys 刪除對應那一行（行尾註解為 `<本機使用者>-at-<電腦名稱>-for-<別名>`）。
- 建議讓 Agent 使用權限最小的帳號，非必要不要用系統管理員或 root。
- 腳本都可重複執行：已存在的金鑰、設定區段、公鑰行都不會重複加入或被覆寫。
