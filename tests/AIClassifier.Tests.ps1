<#
.SYNOPSIS
    Pester tests for the AIClassifier module.

.DESCRIPTION
    Tests for New-ClassificationPrompt, Get-SystemPrompt, and prompt structure
    validation. Does not make actual API calls -- focuses on prompt construction
    and input/output format validation.
#>

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' 'modules' 'AIClassifier.psm1'
    Import-Module $modulePath -Force
}

Describe 'Get-SystemPrompt' {
    It 'Returns a non-empty string' {
        $prompt = Get-SystemPrompt
        $prompt | Should -Not -BeNullOrEmpty
    }

    It 'Contains JSON instruction' {
        $prompt = Get-SystemPrompt
        $prompt | Should -Match 'JSON'
    }

    It 'Mentions confidence range' {
        $prompt = Get-SystemPrompt
        $prompt | Should -Match '0\.0.*1\.0'
    }

    It 'Mentions the Misc category as fallback' {
        $prompt = Get-SystemPrompt
        $prompt | Should -Match 'Misc'
    }
}

Describe 'New-ClassificationPrompt' {
    BeforeAll {
        $testFiles = @(
            [PSCustomObject]@{
                FileName     = 'Q4_Revenue_Report.xlsx'
                Extension    = '.xlsx'
                SizeBytes    = 245760
                SizeHuman    = '240.00 KB'
                CreatedDate  = '2026-01-15 10:30:00'
                ModifiedDate = '2026-01-20 14:22:00'
                FullPath     = 'C:\Test\Q4_Revenue_Report.xlsx'
                ParentFolder = 'C:\Test'
            },
            [PSCustomObject]@{
                FileName     = 'deploy-script.sh'
                Extension    = '.sh'
                SizeBytes    = 4096
                SizeHuman    = '4.00 KB'
                CreatedDate  = '2026-02-01 09:00:00'
                ModifiedDate = '2026-02-10 11:15:00'
                FullPath     = 'C:\Test\deploy-script.sh'
                ParentFolder = 'C:\Test'
            },
            [PSCustomObject]@{
                FileName     = 'vacation_photo.jpg'
                Extension    = '.jpg'
                SizeBytes    = 3145728
                SizeHuman    = '3.00 MB'
                CreatedDate  = '2025-12-25 08:00:00'
                ModifiedDate = '2025-12-25 08:00:00'
                FullPath     = 'C:\Test\vacation_photo.jpg'
                ParentFolder = 'C:\Test'
            }
        )
    }

    It 'Returns a non-empty prompt string' {
        $prompt = New-ClassificationPrompt -Files $testFiles
        $prompt | Should -Not -BeNullOrEmpty
    }

    It 'Includes all filenames in the prompt' {
        $prompt = New-ClassificationPrompt -Files $testFiles
        $prompt | Should -Match 'Q4_Revenue_Report\.xlsx'
        $prompt | Should -Match 'deploy-script\.sh'
        $prompt | Should -Match 'vacation_photo\.jpg'
    }

    It 'Includes file metadata (extension, size, date)' {
        $prompt = New-ClassificationPrompt -Files $testFiles
        $prompt | Should -Match '\.xlsx'
        $prompt | Should -Match '240\.00 KB'
        $prompt | Should -Match '2026-01-20'
    }

    It 'Includes category list' {
        $categories = @('Documents', 'Images', 'Finance', 'Code')
        $prompt = New-ClassificationPrompt -Files $testFiles -Categories $categories
        $prompt | Should -Match 'Documents'
        $prompt | Should -Match 'Finance'
        $prompt | Should -Match 'Code'
    }

    It 'Requests JSON output format' {
        $prompt = New-ClassificationPrompt -Files $testFiles
        $prompt | Should -Match 'JSON'
        $prompt | Should -Match 'classifications'
    }

    It 'Includes expected JSON structure fields' {
        $prompt = New-ClassificationPrompt -Files $testFiles
        $prompt | Should -Match 'fileName'
        $prompt | Should -Match 'category'
        $prompt | Should -Match 'subcategory'
        $prompt | Should -Match 'confidence'
    }

    It 'Uses default categories when none specified' {
        $prompt = New-ClassificationPrompt -Files $testFiles
        $prompt | Should -Match 'Documents'
        $prompt | Should -Match 'Images'
        $prompt | Should -Match 'Code'
        $prompt | Should -Match 'Misc'
    }

    It 'Handles a single file correctly' {
        $singleFile = @($testFiles[0])
        $prompt = New-ClassificationPrompt -Files $singleFile
        $prompt | Should -Match 'Q4_Revenue_Report\.xlsx'
        $prompt | Should -Not -Match 'deploy-script\.sh'
    }
}
