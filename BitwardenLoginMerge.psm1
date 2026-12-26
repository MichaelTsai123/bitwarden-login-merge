#requires -Version 5.1

function Stop-Merge([string]$Message) {
    throw ('Bitwarden Login Merge: ' + $Message)
}

function ConvertFrom-MergeJson([string]$Text) {
    try {
        $options = @{ ErrorAction = 'Stop' }
        if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
            $options.DateKind = 'String'
        }
        ConvertFrom-Json -InputObject $Text @options
    } catch {
        Stop-Merge 'Invalid JSON. Check your service configuration or official Bitwarden CLI version.'
    }
}

function ConvertTo-MergeJson($Value) {
    ConvertTo-Json -InputObject $Value -Depth 100 -Compress -WarningAction Stop
}

function Get-CanonicalJson($Value) {
    if ($Value -is [pscustomobject] -or $Value -is [System.Collections.IDictionary]) {
        if ($Value -is [System.Collections.IDictionary]) {
            [string[]]$names = @($Value.Keys)
        } else {
            [string[]]$names = @($Value.PSObject.Properties.Name)
        }
        [Array]::Sort($names, [StringComparer]::Ordinal)
        $parts = foreach ($name in $names) {
            if ($Value -is [System.Collections.IDictionary]) {
                $child = $Value[$name]
            } else {
                $child = $Value.PSObject.Properties[$name].Value
            }
            (ConvertTo-MergeJson $name) + ':' + (Get-CanonicalJson $child)
        }
        return '{' + ($parts -join ',') + '}'
    }
    if ($Value -is [array]) {
        $parts = foreach ($child in $Value) { Get-CanonicalJson $child }
        return '[' + ($parts -join ',') + ']'
    }
    ConvertTo-MergeJson $Value
}

function Get-Fingerprint($Value) {
    $hasher = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes((Get-CanonicalJson $Value))
        [Convert]::ToBase64String($hasher.ComputeHash($bytes))
    } finally {
        $hasher.Dispose()
    }
}

function Read-ServiceRules([string]$Root, [switch]$BuiltInOnly) {
    $rules = @{}
    foreach ($file in @('services.json', 'services.local.json')) {
        $path = Join-Path $Root $file
        if ($file -eq 'services.local.json' -and ($BuiltInOnly -or -not (Test-Path -LiteralPath $path))) { continue }
        try {
            $config = ConvertFrom-MergeJson ([IO.File]::ReadAllText($path))
        } catch {
            Stop-Merge "Could not read $file as JSON."
        }
        if ($config -isnot [pscustomobject] -or $config.services -isnot [array]) {
            Stop-Merge "$file must contain a services array."
        }
        foreach ($service in $config.services) {
            if ($service.name -isnot [string] -or $service.name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9 &_/-]{0,63}\z' -or
                $service.hosts -isnot [array] -or $service.hosts.Count -eq 0) {
                Stop-Merge "$file has an invalid service name or hosts array."
            }
            foreach ($hostRule in $service.hosts) {
                if ($hostRule -isnot [string] -or $hostRule -notmatch '^(?:\*\.)?(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z') {
                    Stop-Merge "$file has an invalid host. Use an exact host or a *.domain suffix."
                }
                if ($rules.ContainsKey($hostRule) -and $rules[$hostRule] -cne $service.name) {
                    Stop-Merge "$file assigns one host rule to multiple services."
                }
                $rules[$hostRule] = $service.name
            }
        }
    }
    $rules
}

function Test-MergeItem($Item) {
    $guid = [guid]::Empty
    if ($Item -isnot [pscustomobject] -or $Item.id -isnot [string] -or
        -not [guid]::TryParseExact($Item.id, 'D', [ref]$guid) -or $guid -eq [guid]::Empty -or
        $Item.type -ne 1 -or $Item.login -isnot [pscustomobject] -or
        $Item.deletedDate -or $Item.organizationId -or $Item.collectionIds -or $Item.attachments -or
        $Item.fields -or $Item.passwordHistory -or $Item.login.fido2Credentials -or $Item.login.totp -or
        $Item.login.username -isnot [string] -or [string]::IsNullOrWhiteSpace($Item.login.username) -or
        $Item.login.password -isnot [string] -or [string]::IsNullOrEmpty($Item.login.password) -or
        $Item.login.uris -isnot [array] -or $Item.login.uris.Count -eq 0) { return $false }
    foreach ($entry in $Item.login.uris) {
        if ($entry -isnot [pscustomobject] -or $entry.uri -isnot [string] -or
            $entry.uri -notmatch '^(?:https?|androidapp)://' -or
            $entry.uri -match '[\s\p{Cc}\\]' -or
            ($null -ne $entry.match -and (($entry.match -isnot [int] -and $entry.match -isnot [long]) -or
            $entry.match -lt 0 -or $entry.match -gt 5))) { return $false }
    }
    $true
}

function Get-ItemService($Item, [hashtable]$Rules) {
    $itemService = $null
    foreach ($entry in $Item.login.uris) {
        $uri = $null
        if (-not [uri]::TryCreate($entry.uri, [UriKind]::Absolute, [ref]$uri) -or
            $uri.UserInfo -or -not $uri.Host) { return }
        $hostName = $uri.IdnHost
        $services = @(
            if ($Rules.ContainsKey($hostName)) { $Rules[$hostName] }
            if ($uri.Scheme -ne 'androidapp') {
                $firstDot = $hostName.IndexOf('.')
                while ($firstDot -ge 0) {
                    $rule = '*' + $hostName.Substring($firstDot)
                    if ($Rules.ContainsKey($rule)) { $Rules[$rule] }
                    $firstDot = $hostName.IndexOf('.', $firstDot + 1)
                }
            }
        )
        if ($services.Count -eq 0) { return }
        foreach ($service in $services) {
            if ($null -eq $itemService) { $itemService = $service }
            if ($itemService -cne $service) { return }
        }
    }
    $itemService
}

function Get-ItemContent($Item) {
    $content = @{}
    foreach ($property in $Item.PSObject.Properties) {
        if ($property.Name -in @('id', 'creationDate', 'revisionDate', 'deletedDate')) { continue }
        if ($property.Name -eq 'login') {
            $login = @{}
            foreach ($field in $property.Value.PSObject.Properties) {
                if ($field.Name -ne 'uris') { $login[$field.Name] = $field.Value }
            }
            $content.login = $login
        } else {
            $content[$property.Name] = $property.Value
        }
    }
    Get-Fingerprint $content
}

function Get-ItemSnapshot($Item) {
    $snapshot = @{}
    foreach ($property in $Item.PSObject.Properties) {
        if ($property.Name -notin @('revisionDate', 'deletedDate')) {
            $snapshot[$property.Name] = $property.Value
        }
    }
    Get-Fingerprint $snapshot
}

function New-MergePlan([object[]]$Items, [hashtable]$Rules) {
    $groups = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $ids = @{}
    foreach ($item in $Items) {
        if (-not (Test-MergeItem $item)) { continue }
        if ($ids.ContainsKey($item.id)) { Stop-Merge 'The CLI returned a duplicate item ID. Restart the scan.' }
        $ids[$item.id] = $true
        $service = Get-ItemService $item $Rules
        if (-not $service) { continue }
        $key = $service + '|' + (Get-ItemContent $item)
        if (-not $groups.ContainsKey($key)) { $groups[$key] = [Collections.Generic.List[object]]::new() }
        $groups[$key].Add($item)
    }
    foreach ($group in $groups.Values | Sort-Object { $_[0].id }) {
        if ($group.Count -lt 2) { continue }
        $ordered = @($group | Sort-Object -Property @{
            Expression = { @($_.login.uris | Where-Object { $_.uri -like 'https://*' }).Count -gt 0 }
            Descending = $true
        }, creationDate, id)
        $keeper = $ordered[0]
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $uris = @(foreach ($item in $ordered) {
            foreach ($entry in $item.login.uris) {
                if ($seen.Add((Get-CanonicalJson $entry))) { $entry }
            }
        })
        $expected = ConvertFrom-MergeJson (ConvertTo-MergeJson $keeper)
        $expected.login.uris = $uris
        [pscustomobject]@{
            Service = Get-ItemService $keeper $Rules
            Keeper = $keeper
            Sources = @($ordered | Select-Object -Skip 1)
            Expected = $expected
            Verified = $null
        }
    }
}

function Invoke-Bw([string[]]$Arguments, [string]$InputText) {
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $app = Get-Command bw -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $app) { Stop-Merge 'Official bw CLI was not found on PATH.' }

    $previousConsoleEncoding = [Console]::OutputEncoding
    try {
        $OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        if ($PSBoundParameters.ContainsKey('InputText')) {
            $result = $InputText | & $app.Source @Arguments 2>$null
        } else {
            $result = & $app.Source @Arguments 2>$null
        }
        if ($LASTEXITCODE -ne 0) {
            Stop-Merge "CLI $($Arguments[0]) failed. Verify bw status and the unlocked CLI session."
        }
        $result -join [Environment]::NewLine
    } finally {
        [Console]::OutputEncoding = $previousConsoleEncoding
    }
}

function Sync-Vault {
    $null = Invoke-Bw @('sync')
}

function Get-VaultItems([switch]$Trash) {
    $arguments = @('list', 'items')
    if ($Trash) { $arguments += '--trash' }
    $response = ConvertFrom-MergeJson ('{"items":' + (Invoke-Bw $arguments) + '}')
    if ($response.items -isnot [array]) { Stop-Merge 'CLI list did not return an array.' }
    $response.items
}

function Get-VaultItem([string]$Id) {
    $item = ConvertFrom-MergeJson (Invoke-Bw @('get', 'item', $Id))
    if ($item -isnot [pscustomobject] -or $item.id -cne $Id) {
        Stop-Merge 'CLI get did not return the requested item.'
    }
    $item
}

function Confirm-FreshItem($Before) {
    $current = Get-VaultItem $Before.id
    if (-not (Test-MergeItem $current) -or (Get-Fingerprint $Before) -cne (Get-Fingerprint $current)) {
        Stop-Merge 'An item changed after the scan or verification. The batch has stopped.'
    }
}

function Confirm-Batch([object[]]$Plan, [switch]$AfterUpdate) {
    Sync-Vault
    foreach ($group in $Plan) {
        if ($AfterUpdate) { Confirm-FreshItem $group.Verified } else { Confirm-FreshItem $group.Keeper }
        foreach ($source in $group.Sources) { Confirm-FreshItem $source }
    }
}

function Set-VaultKeeper($Group) {
    if ((Get-ItemSnapshot $Group.Keeper) -cne (Get-ItemSnapshot $Group.Expected)) {
        $encoded = Invoke-Bw @('encode') -InputText (ConvertTo-MergeJson $Group.Expected)
        $null = Invoke-Bw @('edit', 'item', $Group.Keeper.id) -InputText $encoded
        Sync-Vault
    }
    $verified = Get-VaultItem $Group.Keeper.id
    if (-not (Test-MergeItem $verified) -or (Get-ItemSnapshot $verified) -cne (Get-ItemSnapshot $Group.Expected)) {
        Stop-Merge 'Keeper verification failed. No source has been moved to Trash.'
    }
    $Group.Verified = $verified
}

function Move-VaultSourceToTrash($Group, $Source) {
    Sync-Vault
    Confirm-FreshItem $Group.Verified
    Confirm-FreshItem $Source
    $null = Invoke-Bw @('delete', 'item', $Source.id)
    Sync-Vault
    $matches = @(Get-VaultItems -Trash | Where-Object { $_.id -ceq $Source.id })
    if ($matches.Count -ne 1 -or -not $matches[0].deletedDate -or
        (Get-ItemSnapshot $matches[0]) -cne (Get-ItemSnapshot $Source)) {
        Stop-Merge 'Trash verification failed. Inspect your vault and Trash before retrying.'
    }
}

function Show-MergePlan([object[]]$Plan, [int]$Total, [switch]$Details) {
    Write-Host "Items: $Total. Candidate groups: $($Plan.Count)."
    for ($index = 0; $index -lt $Plan.Count; $index++) {
        $group = $Plan[$index]
        Write-Host ("{0}. {1} | account **** | {2} items -> 1 | {3} URI rules" -f
            ($index + 1), $group.Service, ($group.Sources.Count + 1), $group.Expected.login.uris.Count)
        if ($Details) {
            $role = 'Keep'
            foreach ($item in (@($group.Keeper) + $group.Sources)) {
                foreach ($entry in $item.login.uris) {
                    $uri = [uri]$entry.uri
                    $match = if ($null -eq $entry.match) { 'default' } else { $entry.match }
                    Write-Host ("   {0}: {1}://{2} | match {3}" -f $role, $uri.Scheme, $uri.IdnHost, $match)
                }
                $role = 'Source'
            }
        }
    }
}

function Invoke-BitwardenLoginMerge {
    [CmdletBinding()]
    param([string]$Root, [switch]$Apply, [switch]$Demo)

    if ($Apply -and $Demo) { Stop-Merge 'Demo is read-only.' }
    if ($Demo) {
        $rules = Read-ServiceRules (Join-Path $Root 'demo') -BuiltInOnly
        $fixture = ConvertFrom-MergeJson ([IO.File]::ReadAllText((Join-Path $Root 'demo/synthetic-vault.json')))
        $items = @($fixture.items)
        Write-Host 'Demo using synthetic data.'
    } else {
        $rules = Read-ServiceRules $Root
        Sync-Vault
        $items = @(Get-VaultItems)
    }
    $plan = @(New-MergePlan $items $rules)
    Show-MergePlan $plan $items.Count -Details
    if (-not $Apply -or $plan.Count -eq 0) {
        Write-Host 'Read-only scan finished.'
        return
    }
    if ((Read-Host 'Verify a password-protected encrypted backup and close other vault clients. Type BACKUP to continue') -cne 'BACKUP') { return }
    if ((Read-Host 'Type MERGEALL to update all keepers, or press Enter to cancel') -cne 'MERGEALL') { return }

    try {
        Confirm-Batch $plan
        foreach ($group in $plan) {
            Sync-Vault
            Confirm-FreshItem $group.Keeper
            foreach ($source in $group.Sources) { Confirm-FreshItem $source }
            Set-VaultKeeper $group
        }
        Confirm-Batch $plan -AfterUpdate
        Write-Host 'All keepers verified. Review them in your vault. All source items are still active.'
        if ((Read-Host 'Type TRASHALL to move verified sources to Trash, or press Enter to keep them') -cne 'TRASHALL') { return }

        Confirm-Batch $plan -AfterUpdate
        $trashed = 0
        foreach ($group in $plan) {
            foreach ($source in $group.Sources) {
                Move-VaultSourceToTrash $group $source
                $trashed++
            }
        }
        Write-Host "Finished. Verified keepers: $($plan.Count). Verified sources in Trash: $trashed."
    } catch {
        Write-Warning 'Batch stopped. Earlier operations may have completed. Inspect your vault, Trash and encrypted backup before retrying.'
        throw
    }
}

Export-ModuleMember -Function Invoke-BitwardenLoginMerge
