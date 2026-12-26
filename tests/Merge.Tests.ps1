#requires -Version 5.1

BeforeAll {
    $script:root = Split-Path $PSScriptRoot
    $script:mergeModule = Import-Module (Join-Path $root 'BitwardenLoginMerge.psm1') -Force -PassThru
    $script:fixtures = [IO.File]::ReadAllText((Join-Path $root 'demo/synthetic-vault.json'))
    $script:demoRoot = Join-Path $root 'demo'

    function Get-TestPlan([int[]]$Indices) {
        & $script:mergeModule {
            param($Json, $Indices, $DemoRoot)
            $items = (ConvertFrom-MergeJson $Json).items
            New-MergePlan @($items[$Indices]) (Read-ServiceRules $DemoRoot)
        } $script:fixtures $Indices $script:demoRoot
    }
}

Describe 'Duplicate detection' {
    It 'groups equivalent items whose URI lists differ' {
        $plan = @(Get-TestPlan @(0, 1))
        $plan.Count | Should -Be 1
        $plan[0].Service | Should -Be 'Example Service'
        $plan[0].Keeper.id | Should -Be '00000000-0000-4000-8000-000000000001'
        $plan[0].Sources.Count | Should -Be 1
    }

    It 'rejects a <difference>' -TestCases @(
        @{ Difference = 'different password'; Index = 2 }
        @{ Difference = 'different username'; Index = 3 }
        @{ Difference = 'different service'; Index = 4 }
        @{ Difference = 'unknown host'; Index = 5 }
        @{ Difference = 'cross-service item'; Index = 6 }
        @{ Difference = 'TOTP seed'; Index = 7 }
        @{ Difference = 'file attachment'; Index = 8 }
        @{ Difference = 'custom field'; Index = 9 }
        @{ Difference = 'passkey'; Index = 10 }
        @{ Difference = 'password history'; Index = 11 }
        @{ Difference = 'organization item'; Index = 12 }
        @{ Difference = 'collection item'; Index = 13 }
        @{ Difference = 'different item name'; Index = 14 }
        @{ Difference = 'different notes'; Index = 15 }
        @{ Difference = 'different favorite flag'; Index = 16 }
    ) {
        param($Difference, $Index)
        @(Get-TestPlan @(0, $Index)).Count | Should -Be 0
    }

    It 'skips duplicates even when they share the same unknown host' {
        @(Get-TestPlan @(5, 17)).Count | Should -Be 0
    }

    It 'preserves full URI strings, match values and distinct rules for the same URI' {
        $plan = Get-TestPlan @(0, 1)
        $uris = $plan.Expected.login.uris
        $uris.Count | Should -Be 4
        $uris[0].uri | Should -BeExactly 'https://login.example.com/sign-in'
        $uris[0].match | Should -BeNullOrEmpty
        $uris[1].uri | Should -BeExactly 'https://account.example.com/profile'
        $uris[1].match | Should -Be 1
        $uris[2].uri | Should -BeExactly 'androidapp://com.example.login'
        $uris[2].match | Should -Be 5
        $uris[3].uri | Should -BeExactly $uris[0].uri
        $uris[3].match | Should -Be 3
    }

    It 'matches multiple hosts in a local service definition' {
        Copy-Item (Join-Path $root 'services.json') (Join-Path $TestDrive 'services.json')
        Copy-Item (Join-Path $root 'services.example.json') (Join-Path $TestDrive 'services.local.json')
        $plan = & $script:mergeModule {
            param($ConfigRoot, $Json)
            $items = (ConvertFrom-MergeJson $Json).items
            New-MergePlan @($items[0, 1]) (Read-ServiceRules $ConfigRoot)
        } $TestDrive $fixtures
        $plan.Service | Should -Be 'Example Service'
    }

    It 'skips a host with conflicting exact and wildcard assignments' {
        Copy-Item (Join-Path $demoRoot 'services.json') (Join-Path $TestDrive 'services.json')
        '{"services":[{"name":"Conflicting service","hosts":["*.example.com"]}]}' |
            Set-Content -LiteralPath (Join-Path $TestDrive 'services.local.json') -Encoding utf8
        $plan = @(& $script:mergeModule {
            param($ConfigRoot, $Json)
            $items = (ConvertFrom-MergeJson $Json).items
            New-MergePlan @($items[0, 1]) (Read-ServiceRules $ConfigRoot)
        } $TestDrive $fixtures)
        $plan.Count | Should -Be 0
    }
}

Describe 'Batch workflow using a fake CLI' {
    BeforeEach {
        $state = @{ Active = @{}; Trash = @{}; Writes = [Collections.Generic.List[string]]::new(); Reads = @{} }
        foreach ($item in (ConvertFrom-Json $fixtures).items) { $state.Active[$item.id] = $item }
        $state.ChangedId = $null
        $state.ChangeOnTrashPrompt = $false
        $state.BadKeeper = $false
        $state.BadTrash = $false
        $state.Cancel = $null
        Mock Write-Host -ModuleName BitwardenLoginMerge {}
        Mock Invoke-Bw -ModuleName BitwardenLoginMerge {
            switch ($Arguments[0]) {
                'sync' { return 'Synced' }
                'list' {
                    $items = if ($Arguments -contains '--trash') { $state.Trash.Values } else { $state.Active.Values }
                    return ConvertTo-Json -InputObject @($items | ForEach-Object { $_ }) -Depth 40 -Compress
                }
                'get' {
                    $id = $Arguments[2]
                    $state.Reads[$id]++
                    $item = $state.Active[$id] | ConvertTo-Json -Depth 40 | ConvertFrom-Json
                    if ($id -eq $state.ChangedId) { $item.notes = 'Synthetic concurrent change' }
                    return ConvertTo-Json -InputObject $item -Depth 40 -Compress
                }
                'encode' { return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($InputText)) }
                'edit' {
                    $id = $Arguments[2]
                    $state.Writes.Add('edit')
                    $item = ConvertFrom-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($InputText)))
                    $item.revisionDate = '2025-01-02T00:00:00Z'
                    if ($state.BadKeeper) { $item.login.uris = @($item.login.uris[0]) }
                    $state.Active[$id] = $item
                    return '{}'
                }
                'delete' {
                    $Arguments.Count | Should -Be 3
                    $id = $Arguments[2]
                    $state.Writes.Add('delete')
                    $item = $state.Active[$id]
                    $state.Active.Remove($id)
                    $item.deletedDate = '2025-01-02T00:00:00Z'
                    if (-not $state.BadTrash) { $state.Trash[$id] = $item }
                    return '{}'
                }
                default { throw 'Unexpected fake CLI command.' }
            }
        }
        Mock Read-Host -ModuleName BitwardenLoginMerge {
            $answer = if ($Prompt -like '*BACKUP*') { 'BACKUP' }
            elseif ($Prompt -like '*MERGEALL*') { 'MERGEALL' }
            elseif ($Prompt -like '*TRASHALL*') { 'TRASHALL' }
            else { throw 'Unexpected prompt.' }
            if ($answer -eq 'TRASHALL' -and $state.ChangeOnTrashPrompt) {
                $state.ChangedId = '00000000-0000-4000-8000-000000000019'
            }
            if ($answer -eq $state.Cancel) { return '' }
            $answer
        }
    }

    It 'uses no write commands and asks for no confirmation during a normal scan' {
        Invoke-BitwardenLoginMerge -Root $demoRoot
        Should -Invoke Invoke-Bw -ModuleName BitwardenLoginMerge -Times 1 -Exactly -ParameterFilter { $Arguments[0] -eq 'list' }
        Should -Invoke Invoke-Bw -ModuleName BitwardenLoginMerge -Times 0 -Exactly -ParameterFilter { $Arguments[0] -in @('encode', 'edit', 'delete') }
        Should -Invoke Read-Host -ModuleName BitwardenLoginMerge -Times 0 -Exactly
    }

    It 'starts no official CLI command in demo mode' {
        Invoke-BitwardenLoginMerge -Root $root -Demo
        Should -Invoke Invoke-Bw -ModuleName BitwardenLoginMerge -Times 0 -Exactly
    }

    It 'aborts the entire batch before edits when a later group changed' {
        $state.ChangedId = '00000000-0000-4000-8000-000000000019'
        { Invoke-BitwardenLoginMerge -Root $demoRoot -Apply } | Should -Throw '*item changed*'
        $state.Writes.Count | Should -Be 0
    }

    It 'updates and verifies all keepers before any source is trashed' {
        Invoke-BitwardenLoginMerge -Root $demoRoot -Apply
        ($state.Writes -join ',') | Should -Be 'edit,edit,delete,delete'
        $state.Trash.Count | Should -Be 2
        Should -Invoke Invoke-Bw -ModuleName BitwardenLoginMerge -Times 2 -Exactly -ParameterFilter { $Arguments -contains '--trash' }
    }

    It 'does not trash anything if keeper readback differs' {
        $state.BadKeeper = $true
        { Invoke-BitwardenLoginMerge -Root $demoRoot -Apply } | Should -Throw '*Keeper verification failed*'
        ($state.Writes -join ',') | Should -Be 'edit'
    }

    It 'checks every source again after the trash confirmation' {
        $state.ChangeOnTrashPrompt = $true
        { Invoke-BitwardenLoginMerge -Root $demoRoot -Apply } | Should -Throw '*item changed*'
        ($state.Writes -join ',') | Should -Be 'edit,edit'
    }

    It 'does not trash any further sources after failed trash readback' {
        $state.BadTrash = $true
        { Invoke-BitwardenLoginMerge -Root $demoRoot -Apply } | Should -Throw '*Trash verification failed*'
        ($state.Writes -join ',') | Should -Be 'edit,edit,delete'
    }

    It 'leaves all sources active when the trash confirmation is declined' {
        $state.Cancel = 'TRASHALL'
        Invoke-BitwardenLoginMerge -Root $demoRoot -Apply
        ($state.Writes -join ',') | Should -Be 'edit,edit'
        $state.Trash.Count | Should -Be 0
    }

    It 'makes no edits when the merge confirmation is declined' {
        $state.Cancel = 'MERGEALL'
        Invoke-BitwardenLoginMerge -Root $demoRoot -Apply
        $state.Writes.Count | Should -Be 0
    }
}
