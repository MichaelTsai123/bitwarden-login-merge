# Bitwarden Login Merge

Merge duplicate Bitwarden login items with PowerShell and the official Bitwarden CLI while preserving every distinct URI and match rule.

[![Version v1.0.0](https://img.shields.io/badge/version-v1.0.0-blue)](https://github.com/MichaelTsai123/bitwarden-login-merge/releases/tag/v1.0.0)
![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)
[![MIT license](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![Pester CI](https://github.com/MichaelTsai123/bitwarden-login-merge/actions/workflows/test.yml/badge.svg)](https://github.com/MichaelTsai123/bitwarden-login-merge/actions/workflows/test.yml)

Imports and repeated browser saves can leave multiple copies of the same login, each with different URLs. Scan for equivalent logins and, if you choose to apply, keep one active item with all their URL rules.

| Before | After |
| --- | --- |
| Two copies of the same login, one for `login.example.com` and one for `account.example.com` | One active login with both URI rules and the original source in Trash |

**Read-only by default. Back up before applying.** Bitwarden Login Merge is an unofficial tool with no affiliation with or endorsement from Bitwarden. A batch is not an atomic transaction.

[Quick start](#quick-start) · [Safety](#safety-design) · [Services](#services) · [Limits](#limits) · [FAQ](#faq) · [Recovery](#recovery) · [繁體中文操作 SOP](#繁體中文操作-sop)

## Quick start

1. Download the v1.0.0 ZIP from [Releases](https://github.com/MichaelTsai123/bitwarden-login-merge/releases), compare its SHA-256 with the release checksum, then extract it. In PowerShell 5.1 or later, change into the extracted folder.
2. Try the bundled demo. It needs only PowerShell.

   ```powershell
   .\Merge-BitwardenLogin.ps1 -Demo
   .\Merge-BitwardenLogin.ps1 -Help
   ```

3. Install the [official Bitwarden CLI](https://bitwarden.com/help/cli/). Confirm `bw --version` works. For an EU or self-hosted account, [configure the CLI server](https://bitwarden.com/help/cli/#configure-the-server) before logging in.
4. Log in and unlock. Enter secrets only in the CLI prompts. Keep this PowerShell window open for the scan.

   ```powershell
   bw --version
   $null = bw login --raw
   $env:BW_SESSION = (bw unlock --raw)
   bw status
   .\Merge-BitwardenLogin.ps1
   ```

   If already logged in to the intended account, start with `bw unlock --raw`. Confirm `bw status` shows the correct account and `"status":"unlocked"` before scanning. Do not print the session value or paste it into a command, issue, or chat.

5. Make a **password-protected encrypted JSON backup** in the web vault and save it securely outside this folder. Close other vault clients and pause edits on other devices. Run `.\Merge-BitwardenLogin.ps1 -Apply` only after reviewing the read-only result.
6. Type `BACKUP` to confirm the backup, then `MERGEALL` to update keepers. Once all keepers verify, inspect them and their match rules in Bitwarden. Close the review client and type `TRASHALL` to move verified sources to Trash. Enter cancels the pending phase. Cancelling at `TRASHALL` leaves keeper updates in place and sources active.
7. When done, run `bw lock` and `Remove-Item Env:BW_SESSION -ErrorAction SilentlyContinue`.

### Demo output

```text
Demo using synthetic data.
Items: 19. Candidate groups: 2.
1. Example Service | account **** | 2 items -> 1 | 4 URI rules
   Keep: https://login.example.com | match default
   Keep: https://account.example.com | match 1
   Source: androidapp://com.example.login | match 5
   Source: https://login.example.com | match 3
   Source: https://login.example.com | match default
2. Other Example Service | account **** | 2 items -> 1 | 2 URI rules
   Keep: https://login.example.net | match default
   Source: https://login.example.net | match default
   Source: https://account.example.net | match 4
Read-only scan finished.
```

The preview shows hosts and match types. The merge retains the full URI strings, including paths, query strings, and fragments, together with their original match values. A repeated identical URI rule is stored once. Different match values for the same URI remain separate rules.

## Safety design

- An eligible group consists of personal login items on one configured service with the same username, password, title, notes, folder, and every other item-content field. URI lists may differ. Bitwarden's IDs and lifecycle timestamps identify records and are excluded from grouping.
- Items with attachments, TOTP, passkeys (FIDO2), custom fields, password history, organization or collection membership, missing credentials, or missing URI lists are skipped. All URIs must identify one known service.
- The keeper is chosen deterministically, preferring an HTTPS item and then the oldest creation date. The tool changes only its URI list.
- Before writing, the script synchronizes and re-reads every planned item. A change in any group cancels the batch before edits. It also rechecks each group at the point of use.
- All keepers must be updated and verified before source items can be moved to Trash. After the separate trash confirmation, the script rechecks the batch, revalidates each source and keeper before moving it, and verifies each move by reading Trash. It never permanently deletes items.
- Vault data flows through memory and the official `bw` CLI. The script creates no plaintext vault files, runs no network client, and displays no usernames, passwords, notes, tokens, or URI paths. The official CLI uses its normal connection and storage when it synchronizes with your Bitwarden server.

## Services

[services.json](services.json) contains public defaults for major services such as Google, Microsoft, Apple, GitHub, and Steam. It uses specific known hosts and selected Android package IDs.

Copy [services.example.json](services.example.json) to `services.local.json` in the same directory as the script. Replace the synthetic entries with your own service names and hosts. This local file is ignored by Git.

```json
{
  "services": [
    {
      "name": "Example Service",
      "hosts": ["login.example.com", "account.example.com", "com.example.login"]
    }
  ]
}
```

- Each service can have multiple hostnames. Use hostnames only, without schemes, paths, or ports. An exact Android package name is also accepted for an `androidapp://` URI.
- Use an exact hostname unless you intentionally want to trust all subdomains. `*.workspace.example.net` matches subdomains only. Add `workspace.example.net` separately to include the apex. Avoid wildcards on shared hosting or multi-tenant domains.
- To add hosts to a built-in service, use its exact name. Conflicting definitions for the same host rule are rejected. A host that resolves to multiple service names through overlapping rules is skipped.
- Keep the configuration outside shared folders. To remove built-in matches from your locally extracted copy, edit its `services.json`.

## Limits

- A batch **is not atomic**. A failure, disconnect, or later cancellation can leave earlier keeper edits or Trash moves in place. Re-reading reduces the chance of racing another client. A concurrent change can still occur between a check and the following CLI write.
- Strict matching skips similar names, different passwords or notes, different folders, unknown hosts, and items whose link patterns cannot be classified. Review service boundaries before confirming. The tool neither combines secrets nor deduplicates organization data.
- The release tests use synthetic records and a mocked CLI. Windows PowerShell 5.1 and PowerShell 7 are covered by CI. The test suite does not connect to a vault.
- The script neither installs the CLI nor backs up the vault. Device, CLI, and server controls still apply.

## FAQ

**Why did the scan find zero groups?** Check that all URI hosts appear in one service definition and that the candidate items match in every other content field. Items with protected or shared fields are excluded.

**What do match numbers mean?** They are Bitwarden's URI matching values. `default` means the item leaves the choice to the client setting. Compare the labels in [Bitwarden's URI match documentation](https://bitwarden.com/help/uri-match-detection/). Review conflicting rules for the same URI in the Bitwarden UI.

**Can I run the scan again after a stop?** Yes. Inspect the keeper and Trash first before applying again. Avoid retrying an interrupted batch blindly.

**How do I verify the release?** Run `Get-FileHash .\bitwarden-login-merge-v1.0.0.zip -Algorithm SHA256` and compare the hash to the `.sha256` asset on the same release page.

## Recovery

1. Stop making changes and open your Bitwarden web vault. In Trash, select each affected source item and choose **Restore**. Bitwarden normally retains trashed items for 30 days. Check that each source and its original match settings are back.
2. The keeper may still contain merged URI rules. Compare it against your pre-merge records, then manually remove only the rules added by the merge. Never remove a rule if you are unsure it was added.
3. Use the encrypted backup if items are missing or you cannot reconstruct their original state. Follow [Bitwarden's encrypted import instructions](https://bitwarden.com/help/encrypted-export/#import-an-encrypted-export). Verify the destination and format first. An import can add duplicates to an existing vault. Avoid importing into the active vault until you plan how to reconcile the result.

## 繁體中文操作 SOP

### 1. 下載工具與安裝官方 Bitwarden CLI

在 [Releases](https://github.com/MichaelTsai123/bitwarden-login-merge/releases) 下載 ZIP 和 `.sha256`。在下載目錄執行 `Get-FileHash .\bitwarden-login-merge-v1.0.0.zip -Algorithm SHA256`，核對後解壓縮。從 [Bitwarden 官方 CLI 說明](https://bitwarden.com/help/cli/) 下載 Windows 版，將 `bw.exe` 所在目錄加入 PATH，重新開啟 PowerShell。

```powershell
$PSVersionTable.PSVersion
bw --version
```

預期結果：PowerShell 顯示 5.1 以上，`bw --version` 顯示 CLI 版本。若 Windows 封鎖下載的腳本，先核對雜湊並檢視解壓縮檔案，再以 `Unblock-File` 解鎖該檔案。無須改全機的執行原則。

### 2. 跑假資料示範

在 PowerShell 切換到解壓縮後含有腳本的資料夾，執行：

```powershell
.\Merge-BitwardenLogin.ps1 -Demo
.\Merge-BitwardenLogin.ps1 -Help
```

預期結果：Demo 顯示 19 筆合成資料、2 組候選，帳號顯示為 `****`。它不啟動 `bw`。`-Help` 顯示參數和用法。

### 3. 設定伺服器並登入

若使用 Bitwarden 歐洲站或自架伺服器，先依[官方說明](https://bitwarden.com/help/cli/#configure-the-server)設定你實際連線的伺服器。若要隔離本次 CLI 設定，可在全新的 PowerShell 視窗先設定 `BITWARDENCLI_APPDATA_DIR` 為專用的絕對路徑，再登入。

```powershell
$null = bw login --raw
```

預期結果：CLI 提示輸入帳號、主密碼及必要的第二因素，成功後回到提示字元。`--raw` 的輸出已丟棄。如果 CLI 已登入，先用 `bw status` 確認帳號與伺服器，符合預期即可跳到下一步。

### 4. 解鎖

```powershell
$env:BW_SESSION = (bw unlock --raw)
bw status
```

預期結果：輸入主密碼後，`bw status` 顯示 `unlocked`，帳號與伺服器均正確。Session 只放在目前 PowerShell 的環境變數內。不要輸出、複製到文件或傳給他人。

### 5. 只讀掃描

```powershell
.\Merge-BitwardenLogin.ps1
```

預期結果：顯示總筆數、候選組數、遮罩帳號與 URI 主機及比對規則，最後顯示 `Read-only scan finished.`。0 組表示目前的嚴格條件下沒有候選。需要增加服務時，把 `services.example.json` 複製成 `services.local.json`，填入主機名稱後重掃。自訂檔維持在本機。

### 6. 備份後套用

先在 Bitwarden 網頁保險庫匯出**受密碼保護的加密 JSON**。確認選的是加密格式，備份檔可以讀取，備份密碼也能取得。把備份存放於工具目錄外，暫停其他裝置的保險庫編輯並關閉其他用戶端。

```powershell
.\Merge-BitwardenLogin.ps1 -Apply
```

1. 確認備份後輸入 `BACKUP`。預期結果：進入第二次確認，尚未修改保險庫。
2. 確認掃描結果後輸入 `MERGEALL`。預期結果：腳本會先同步並逐項重讀。若任何項目在初次檢查時變更，整批在首次寫入前停止。若全部通過，將更新並回讀每筆保留項目。
3. 看到 `All keepers verified` 後，可開啟 Bitwarden 檢查保留項目的 URI 和比對方式。查看時請勿修改項目，確認後關閉用戶端。此時來源全部仍在作用中。
4. 輸入 `TRASHALL`。預期結果：再次檢查整批，逐筆移至垃圾桶並驗證，最後顯示已驗證的保留項目與垃圾桶來源筆數。每個階段直接按 Enter 可取消該階段。在此步取消，前一階段已更新的 URI 仍會保留。

批次不是原子交易。若過程中止，先檢查保留項目與垃圾桶，確認哪些操作已生效，再決定是否重掃或復原。

### 7. 復原

1. 停止編輯。開啟網頁保險庫的「垃圾桶」，找到來源項目並按「還原」。預期結果：原來源回到保險庫。Bitwarden 通常保留垃圾桶項目 30 天。
2. 如果要撤銷 URI 合併，依原始紀錄核對保留項目，只移除合併新增的規則。預期結果：保留項目回到原本的網址與比對設定。無法確認的規則先保留。
3. 若來源已遺失，依[官方加密匯入說明](https://bitwarden.com/help/encrypted-export/#import-an-encrypted-export)，在網頁保險庫選擇正確匯入目的地和加密的 Bitwarden JSON 格式，選擇備份並輸入備份密碼。預期結果：匯入資料後可核對需要找回的項目。匯入可能在現有保險庫新增重複項目，先釐清目標保險庫與整理方式。

### 8. 鎖定 CLI

```powershell
bw lock
Remove-Item Env:BW_SESSION -ErrorAction SilentlyContinue
bw status
```

預期結果：`bw status` 顯示 `locked`，目前視窗不再持有 Session。如果本次使用專用 CLI 設定，也可執行 `bw logout` 再關閉視窗。
