<#
.SYNOPSIS
    AI classification module for FileSense.

.DESCRIPTION
    Sends file metadata to OpenAI GPT-4o-mini in batches and receives
    intelligent categorization decisions. The AI considers filename semantics,
    not just file extensions, enabling context-aware sorting (e.g., placing
    "Q4_Revenue_Report.pdf" into Finance/Reports rather than Documents/).
#>

function New-ClassificationPrompt {
    <#
    .SYNOPSIS
        Builds the user prompt from a batch of file metadata.

    .DESCRIPTION
        Takes an array of file metadata objects (from Get-FileManifest) and
        formats them into a structured prompt that the AI model can parse.
        The prompt instructs the model to return a JSON mapping of each
        filename to its recommended category and optional subcategory.

    .PARAMETER Files
        Array of PSCustomObject file metadata entries.

    .PARAMETER Categories
        Array of valid category names the AI should choose from.

    .EXAMPLE
        $prompt = New-ClassificationPrompt -Files $manifest -Categories $config.defaultCategories

    .OUTPUTS
        [string] The formatted user prompt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Files,

        [Parameter()]
        [string[]]$Categories = @('Documents','Images','Videos','Audio','Code','Archives','Finance','Projects','Personal','Misc')
    )

    $fileList = $Files | ForEach-Object {
        "- `"$($_.FileName)`" (ext: $($_.Extension), size: $($_.SizeHuman), modified: $($_.ModifiedDate))"
    }

    $fileListText = $fileList -join "`n"
    $categoryList = $Categories -join ', '

    $prompt = @"
Classify these files into categories. For each file, determine the best category
and an optional subcategory (max 2 levels deep, e.g., "Finance/Reports").

Use context from the filename, not just the extension. For example:
- "Q4_Revenue_Report.xlsx" should be Finance/Reports, not just Documents
- "deploy-script.sh" should be Code/DevOps, not just Code
- "Invoice_March_2026.pdf" should be Finance/Invoices, not just Documents

Available categories: $categoryList

Files to classify:
$fileListText

Return ONLY valid JSON in this exact format:
{
  "classifications": [
    {
      "fileName": "exact_filename.ext",
      "category": "CategoryName",
      "subcategory": "OptionalSubcategory",
      "confidence": 0.95,
      "reasoning": "Brief explanation"
    }
  ]
}
"@

    return $prompt
}

function Get-SystemPrompt {
    <#
    .SYNOPSIS
        Returns the system prompt for the AI classification model.

    .DESCRIPTION
        Provides instructions to GPT-4o-mini on how to behave: return only JSON,
        use semantic understanding, and respect the category constraints.

    .EXAMPLE
        $systemPrompt = Get-SystemPrompt

    .OUTPUTS
        [string] The system prompt.
    #>
    [CmdletBinding()]
    param()

    return @"
You are FileSense, an intelligent file classification assistant. Your job is to
analyze file metadata and assign each file to the most appropriate category and
optional subcategory.

Rules:
1. Return ONLY valid JSON. No markdown, no explanation outside the JSON structure.
2. Use semantic understanding of filenames -- "budget_2026.csv" is Finance, not just Documents.
3. Maximum 2 nesting levels for subcategories (e.g., "Finance/Reports" is OK, "Finance/Reports/Q4" is too deep).
4. Confidence should be 0.0-1.0 reflecting how certain you are.
5. If uncertain, use "Misc" category with low confidence.
6. Consider file extensions as hints but prioritize filename semantics.
"@
}

function Invoke-ClassifyBatch {
    <#
    .SYNOPSIS
        Sends a single batch of files to the OpenAI API for classification.

    .DESCRIPTION
        Constructs the API request with the system prompt and user prompt,
        then calls the OpenAI chat completions endpoint. Implements retry
        logic with exponential backoff (1s, 3s, 9s) on transient failures.

    .PARAMETER Files
        Array of file metadata objects for this batch.

    .PARAMETER ApiKey
        The OpenAI API key.

    .PARAMETER Model
        The model to use. Defaults to 'gpt-4o-mini'.

    .PARAMETER Temperature
        Sampling temperature. Defaults to 0.2 for deterministic output.

    .PARAMETER Categories
        Array of valid category names.

    .PARAMETER MaxRetries
        Maximum number of retry attempts. Defaults to 3.

    .EXAMPLE
        $result = Invoke-ClassifyBatch -Files $batch -ApiKey $key
        $result.classifications | Format-Table fileName, category

    .OUTPUTS
        [PSCustomObject] Parsed JSON response with classifications array.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Files,

        [Parameter(Mandatory)]
        [string]$ApiKey,

        [Parameter()]
        [string]$Model = 'gpt-4o-mini',

        [Parameter()]
        [double]$Temperature = 0.2,

        [Parameter()]
        [string[]]$Categories = @('Documents','Images','Videos','Audio','Code','Archives','Finance','Projects','Personal','Misc'),

        [Parameter()]
        [int]$MaxRetries = 3
    )

    $systemPrompt = Get-SystemPrompt
    $userPrompt = New-ClassificationPrompt -Files $Files -Categories $Categories

    $body = @{
        model       = $Model
        temperature = $Temperature
        response_format = @{ type = 'json_object' }
        messages    = @(
            @{ role = 'system'; content = $systemPrompt }
            @{ role = 'user';   content = $userPrompt }
        )
    } | ConvertTo-Json -Depth 10

    $headers = @{
        'Authorization' = "Bearer $ApiKey"
        'Content-Type'  = 'application/json'
    }

    $retryDelays = @(1, 3, 9)
    $attempt = 0

    while ($attempt -lt $MaxRetries) {
        try {
            $response = Invoke-RestMethod `
                -Uri 'https://api.openai.com/v1/chat/completions' `
                -Method Post `
                -Headers $headers `
                -Body $body `
                -ErrorAction Stop

            $content = $response.choices[0].message.content
            $parsed = $content | ConvertFrom-Json

            # Attach token usage metadata
            $parsed | Add-Member -NotePropertyName '_usage' -NotePropertyValue @{
                prompt_tokens     = $response.usage.prompt_tokens
                completion_tokens = $response.usage.completion_tokens
                total_tokens      = $response.usage.total_tokens
            } -Force

            return $parsed
        }
        catch {
            $attempt++
            if ($attempt -ge $MaxRetries) {
                Write-Error "API call failed after $MaxRetries attempts: $_"
                throw
            }

            $delay = $retryDelays[$attempt - 1]
            Write-Warning "API call failed (attempt $attempt/$MaxRetries). Retrying in ${delay}s... Error: $_"
            Start-Sleep -Seconds $delay
        }
    }
}

function Get-SortPlan {
    <#
    .SYNOPSIS
        Classifies all files in the manifest using AI in batches.

    .DESCRIPTION
        Takes the full file manifest, splits it into batches of the configured
        size, sends each batch to GPT-4o-mini for classification, and aggregates
        the results into a unified sort plan. Tracks estimated token usage and
        API cost across all batches.

    .PARAMETER Manifest
        Array of file metadata objects from Get-FileManifest.

    .PARAMETER ApiKey
        The OpenAI API key.

    .PARAMETER Config
        The FileSense configuration object.

    .EXAMPLE
        $plan = Get-SortPlan -Manifest $files -ApiKey $key -Config $config
        $plan.classifications | Format-Table fileName, category, subcategory

    .OUTPUTS
        [PSCustomObject] Combined sort plan with:
        - classifications: array of file-to-category mappings
        - totalTokens: estimated total tokens used
        - estimatedCost: estimated API cost in USD
        - batchCount: number of API calls made
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Manifest,

        [Parameter(Mandatory)]
        [string]$ApiKey,

        [Parameter(Mandatory)]
        [object]$Config
    )

    $batchSize = if ($Config.batchSize) { $Config.batchSize } else { 20 }
    $model = if ($Config.model) { $Config.model } else { 'gpt-4o-mini' }
    $temperature = if ($Config.temperature) { $Config.temperature } else { 0.2 }
    $categories = if ($Config.defaultCategories) { $Config.defaultCategories } else {
        @('Documents','Images','Videos','Audio','Code','Archives','Finance','Projects','Personal','Misc')
    }

    $allClassifications = @()
    $totalTokens = 0
    $batchCount = 0

    # Split manifest into batches
    $batches = @()
    for ($i = 0; $i -lt $Manifest.Count; $i += $batchSize) {
        $end = [Math]::Min($i + $batchSize, $Manifest.Count)
        $batch = $Manifest[$i..($end - 1)]
        $batches += ,@($batch)
    }

    Write-Host "`n[FileSense] Classifying $($Manifest.Count) file(s) in $($batches.Count) batch(es)..." -ForegroundColor Cyan

    foreach ($batch in $batches) {
        $batchCount++
        Write-Progress `
            -Activity "AI Classification" `
            -Status "Processing batch $batchCount of $($batches.Count)" `
            -PercentComplete (($batchCount / $batches.Count) * 100)

        $result = Invoke-ClassifyBatch `
            -Files $batch `
            -ApiKey $ApiKey `
            -Model $model `
            -Temperature $temperature `
            -Categories $categories

        if ($result.classifications) {
            $allClassifications += $result.classifications
        }

        if ($result._usage) {
            $totalTokens += $result._usage.total_tokens
        }
    }

    Write-Progress -Activity "AI Classification" -Completed

    # Estimate cost: GPT-4o-mini pricing ~$0.15/1M input + $0.60/1M output
    $estimatedCost = ($totalTokens / 1000000) * 0.375  # blended average

    $sortPlan = [PSCustomObject]@{
        classifications = $allClassifications
        totalTokens     = $totalTokens
        estimatedCost   = [Math]::Round($estimatedCost, 4)
        batchCount      = $batchCount
        fileCount       = $Manifest.Count
    }

    Write-Host "[FileSense] Classification complete. Tokens used: $totalTokens (~`$$($sortPlan.estimatedCost))" -ForegroundColor Green

    return $sortPlan
}

Export-ModuleMember -Function Get-SortPlan, Invoke-ClassifyBatch, New-ClassificationPrompt, Get-SystemPrompt
