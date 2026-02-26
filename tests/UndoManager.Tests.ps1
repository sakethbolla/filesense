<#
.SYNOPSIS
    Pester tests for the UndoManager module.

.DESCRIPTION
    Tests for Save-Transaction, Get-SortHistory, Remove-EmptyDirectories,
    and Undo-SortOperation. Uses temporary directories and mock transaction
    objects to validate JSON logging and reversal behavior.
#>

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' 'modules' 'UndoManager.psm1'
    Import-Module $modulePath -Force
}

Describe 'Save-Transaction' {
    BeforeAll {
        $logDir = Join-Path $TestDrive 'test-logs'
    }

    It 'Creates a JSON file in the log directory' {
        $txn = [PSCustomObject]@{
            operationId = 'test123abc00'
            timestamp   = '2026-02-20T10:00:00'
            sourcePath  = 'C:\Test'
            status      = 'complete'
            summary     = @{ total = 5; moved = 5; failed = 0 }
            moves       = @(
                [PSCustomObject]@{
                    source      = 'C:\Test\file.txt'
                    destination = 'C:\Test\Documents\file.txt'
                    category    = 'Documents'
                    status      = 'moved'
                }
            )
        }

        $result = Save-Transaction -Transaction $txn -LogDirectory $logDir
        Test-Path $result | Should -Be $true
    }

    It 'Saves valid JSON content' {
        $logFile = Join-Path $logDir 'test123abc00.json'
        $content = Get-Content -Path $logFile -Raw
        { $content | ConvertFrom-Json } | Should -Not -Throw
    }

    It 'Includes operationId in the saved data' {
        $logFile = Join-Path $logDir 'test123abc00.json'
        $data = Get-Content -Path $logFile -Raw | ConvertFrom-Json
        $data.operationId | Should -Be 'test123abc00'
    }

    It 'Includes moves array in the saved data' {
        $logFile = Join-Path $logDir 'test123abc00.json'
        $data = Get-Content -Path $logFile -Raw | ConvertFrom-Json
        $data.moves.Count | Should -BeGreaterThan 0
    }

    It 'Prunes old logs when exceeding maxHistory' {
        $pruneLogDir = Join-Path $TestDrive 'prune-logs'
        New-Item -ItemType Directory -Path $pruneLogDir -Force | Out-Null

        # Create 5 existing logs
        for ($i = 1; $i -le 5; $i++) {
            $fakeTxn = [PSCustomObject]@{
                operationId = "old_$($i.ToString('D3'))"
                timestamp   = "2026-01-$($i.ToString('D2'))T00:00:00"
                sourcePath  = 'C:\Test'
                status      = 'complete'
                summary     = @{ total = 1; moved = 1; failed = 0 }
                moves       = @()
            }
            Save-Transaction -Transaction $fakeTxn -LogDirectory $pruneLogDir -MaxHistory 100
            Start-Sleep -Milliseconds 50  # Ensure distinct creation times
        }

        # Now save one more with maxHistory = 3
        $newTxn = [PSCustomObject]@{
            operationId = 'new_001'
            timestamp   = '2026-02-01T00:00:00'
            sourcePath  = 'C:\Test'
            status      = 'complete'
            summary     = @{ total = 1; moved = 1; failed = 0 }
            moves       = @()
        }
        Save-Transaction -Transaction $newTxn -LogDirectory $pruneLogDir -MaxHistory 3

        $remaining = Get-ChildItem -Path $pruneLogDir -Filter '*.json'
        $remaining.Count | Should -BeLessOrEqual 3
    }
}

Describe 'Get-SortHistory' {
    BeforeAll {
        $historyLogDir = Join-Path $TestDrive 'history-logs'
        New-Item -ItemType Directory -Path $historyLogDir -Force | Out-Null

        # Create some test transaction files
        @(
            @{ operationId = 'hist_001'; timestamp = '2026-02-10T10:00:00' }
            @{ operationId = 'hist_002'; timestamp = '2026-02-15T14:30:00' }
            @{ operationId = 'hist_003'; timestamp = '2026-02-20T09:00:00' }
        ) | ForEach-Object {
            $txn = [PSCustomObject]@{
                operationId = $_.operationId
                timestamp   = $_.timestamp
                sourcePath  = 'C:\Test'
                status      = 'complete'
                summary     = @{ total = 3; moved = 3; failed = 0 }
                moves       = @()
            }
            $txn | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $historyLogDir "$($_.operationId).json")
        }
    }

    It 'Returns all transactions' {
        $history = Get-SortHistory -LogDirectory $historyLogDir
        $history.Count | Should -Be 3
    }

    It 'Returns transactions sorted by date (newest first)' {
        $history = Get-SortHistory -LogDirectory $historyLogDir
        $history[0].OperationId | Should -Be 'hist_003'
    }

    It 'Includes expected properties' {
        $history = Get-SortHistory -LogDirectory $historyLogDir
        $first = $history[0]

        $first.PSObject.Properties.Name | Should -Contain 'OperationId'
        $first.PSObject.Properties.Name | Should -Contain 'Timestamp'
        $first.PSObject.Properties.Name | Should -Contain 'SourcePath'
        $first.PSObject.Properties.Name | Should -Contain 'Status'
        $first.PSObject.Properties.Name | Should -Contain 'Total'
        $first.PSObject.Properties.Name | Should -Contain 'Moved'
    }

    It 'Returns empty array for non-existent directory' {
        $history = Get-SortHistory -LogDirectory (Join-Path $TestDrive 'nonexistent')
        $history.Count | Should -Be 0
    }
}

Describe 'Remove-EmptyDirectories' {
    It 'Removes empty subdirectories' {
        $cleanDir = Join-Path $TestDrive 'clean-test'
        $emptySubDir = Join-Path $cleanDir 'empty-sub'
        New-Item -ItemType Directory -Path $emptySubDir -Force | Out-Null

        $removed = Remove-EmptyDirectories -Path $cleanDir
        $removed | Should -Be 1
        Test-Path $emptySubDir | Should -Be $false
    }

    It 'Does not remove directories with files' {
        $keepDir = Join-Path $TestDrive 'keep-test'
        $fileSubDir = Join-Path $keepDir 'has-file'
        New-Item -ItemType Directory -Path $fileSubDir -Force | Out-Null
        'content' | Set-Content (Join-Path $fileSubDir 'file.txt')

        $removed = Remove-EmptyDirectories -Path $keepDir
        $removed | Should -Be 0
        Test-Path $fileSubDir | Should -Be $true
    }

    It 'Handles nested empty directories' {
        $nestedDir = Join-Path $TestDrive 'nested-test'
        $deep = Join-Path $nestedDir 'a' 'b' 'c'
        New-Item -ItemType Directory -Path $deep -Force | Out-Null

        $removed = Remove-EmptyDirectories -Path $nestedDir
        $removed | Should -BeGreaterOrEqual 1
    }

    It 'Returns 0 for non-existent path' {
        $removed = Remove-EmptyDirectories -Path (Join-Path $TestDrive 'ghost')
        $removed | Should -Be 0
    }
}

Describe 'Undo-SortOperation' {
    It 'Restores files to their original locations' {
        # Setup: create source and destination
        $undoTestDir = Join-Path $TestDrive 'undo-test'
        $undoLogDir = Join-Path $undoTestDir 'logs'
        $categoryDir = Join-Path $undoTestDir 'Documents'
        New-Item -ItemType Directory -Path $categoryDir -Force | Out-Null
        New-Item -ItemType Directory -Path $undoLogDir -Force | Out-Null

        # Create the "moved" file in its destination
        $destFile = Join-Path $categoryDir 'readme.txt'
        'content' | Set-Content $destFile

        # Create the transaction log
        $originalPath = Join-Path $undoTestDir 'readme.txt'
        $txn = [PSCustomObject]@{
            operationId = 'undo_test_01'
            timestamp   = '2026-02-20T10:00:00'
            sourcePath  = $undoTestDir
            status      = 'complete'
            summary     = @{ total = 1; moved = 1; failed = 0 }
            moves       = @(
                [PSCustomObject]@{
                    source      = $originalPath
                    destination = $destFile
                    category    = 'Documents'
                    status      = 'moved'
                }
            )
        }
        $txn | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $undoLogDir 'undo_test_01.json')

        # Execute undo
        $result = Undo-SortOperation -OperationId 'undo_test_01' -LogDirectory $undoLogDir

        # Verify file is back
        Test-Path $originalPath | Should -Be $true
        $result.Restored | Should -Be 1
    }
}
