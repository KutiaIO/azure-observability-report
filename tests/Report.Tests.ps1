BeforeAll {
    $script:scriptPath = Join-Path $PSScriptRoot '../Invoke-AzObservabilityReport.ps1'

    # The functions of the script, without running it
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
    $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) |
        ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }

    function New-Report([string]$Name, [hashtable]$Options = @{}) {
        $folder = Join-Path $TestDrive $Name
        $result = & $scriptPath -SampleData -OutputPath $folder @Options 6>$null
        [pscustomobject]@{ Folder = $folder; Result = $result; Data = Get-Content "$folder/data/observability-report.json" -Raw | ConvertFrom-Json -Depth 100 }
    }
}

Describe 'Script file' {
    It 'has the same version in the header and in the report' {
        $source = Get-Content $scriptPath -Raw
        $source -match '(?m)^\.VERSION (\S+)' | Should -BeTrue
        $source | Should -Match "reportVersion = `"$([regex]::Escape($Matches[1]))`""
    }
}

Describe 'Sample report' {
    BeforeAll { $script:sample = New-Report 'sample' }

    It 'has no collection errors' {
        $sample.Result.Errors | Should -Be 0
        $sample.Result.Resources | Should -Be 62
    }
    It 'writes every page of the menu' {
        $pages = [regex]::Matches((Get-Content "$($sample.Folder)/index.html" -Raw), '<a href="([\w-]+\.html)"') | ForEach-Object { $_.Groups[1].Value }
        $pages.Count | Should -Be 11
        $pages | ForEach-Object { "$($sample.Folder)/$_" | Should -Exist }
    }
    It 'tells settings with all, some and no logs apart' {
        $status = @{}
        $sample.Data.resourcesCoverage | ForEach-Object { $status[$_.ResourceName] = $_.CoverageStatus }
        $status['kv-store'] | Should -Be 'Configured-AllLogs'
        $status['app-catalog'] | Should -Be 'Configured-PartialOrMetricsOnly'
        $status['kv-data'] | Should -Be 'MissingDiagnosticSettings'
        $status['vnet-hub'] | Should -Be 'NotSupportedOrUnknown'
    }
    It 'links machines to their data collection rules' {
        $machine = $sample.Data.vmAgents | Where-Object Name -EQ 'vm-sql-01'
        $machine.HasAMA | Should -BeTrue
        $machine.DcrNames | Should -Be 'dcr-sql-performance; dcr-windows-baseline'
    }
}

Describe 'Compare' {
    It 'finds nothing between two reports of the same environment' {
        $first = New-Report 'first'
        $second = New-Report 'second' @{ CompareWith = $first.Folder }
        $second.Data.comparison.Changes | Should -BeNullOrEmpty
        $second.Data.comparison.SameSubscriptions | Should -BeTrue
    }
    It 'finds what was added, removed and changed' {
        $changes = (New-Report 'changes').Data.comparison.Changes
        ($changes | Where-Object Change -EQ 'Added').ResourceName | Should -Be @('app-webhooks', 'kv-partners')
        ($changes | Where-Object Change -EQ 'Removed').ResourceName | Should -Be 'app-demo0'
        $retention = $changes | Where-Object Field -EQ 'RetentionInDays'
        $retention.Before | Should -Be '90'
        $retention.After | Should -Be '365'
    }
    It 'refuses a folder without a report, and a report without real names' {
        { New-Report 'x' @{ CompareWith = (Join-Path $TestDrive 'missing') } } | Should -Throw '*No report found*'
        $anonymous = New-Report 'no-names' @{ Anonymize = $true }
        { New-Report 'x' @{ CompareWith = $anonymous.Folder } } | Should -Throw '*no real names*'
    }
}

Describe 'Anonymize' {
    BeforeAll { $script:anonymous = New-Report 'anonymous' @{ Anonymize = $true } }

    It 'leaves no name of the sample in any file' {
        $names = (New-Report 'original').Data
        $values = @(
            $names.subscriptions.Name
            $names.resourcesCoverage.ResourceName
            $names.resourcesCoverage.ResourceGroup
            $names.metadata.Account
            'contoso'
        ) | Where-Object { $_ -and $_ -ne '(subscription)' } | Sort-Object -Unique
        $text = Get-ChildItem $anonymous.Folder -Recurse -File | Where-Object Name -NotIn 'app.js', 'style.css' | Get-Content -Raw | Out-String
        $values | Where-Object { $text -match "(?<![\w-])$([regex]::Escape($_))(?![\w-])" } | Should -BeNullOrEmpty
    }
    It 'keeps the links between machines and rules' {
        $rules = $anonymous.Data.dcrs.Id
        $anonymous.Data.dcrAssociations | Where-Object DataCollectionRuleId | ForEach-Object { $_.DataCollectionRuleId | Should -BeIn $rules }
    }
    It 'hides a property that is not in the lists, and names inside messages' {
        $report = [pscustomobject]@{
            metadata = [pscustomobject]@{ Account = 'ana@contoso.example' }
            rows     = @([pscustomobject]@{ ResourceName = 'vm-payroll'; SomethingNew = 'Payroll of Contoso' })
            errors   = @([pscustomobject]@{ Message = "vm-payroll at 10.1.2.3 refused ana@contoso.example in /subscriptions/6f1d0c5e-1111-2222-3333-444455556666/resourceGroups/rg-pay." })
        }
        # The lists are at the top of the script
        foreach ($name in 'safeProperties', 'textProperties', 'removedProperties', 'knownNames', 'guidPattern') {
            $assignment = $ast.Find({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left.Extent.Text -eq "`$script:$name" }, $false)
            . ([scriptblock]::Create($assignment.Extent.Text))
        }
        $text = ConvertTo-AnonymousReport -Report $report | ConvertTo-Json -Depth 10
        $text | Should -Not -Match 'payroll|contoso|10\.1\.2\.3|6f1d0c5e|rg-pay'
        $text | Should -Match 'refused'
    }
}

Describe 'Requests in batches' {
    BeforeEach {
        $script:armBatchFailures = 0
        $ThrottleDelayMs = 0
        function Invoke-AzRestMethod { param($Method, $Path, $Payload) }
        Mock Write-Log { }
    }

    It 'asks for 20 addresses at a time' {
        Mock Invoke-AzRestMethod {
            $responses = ($Payload | ConvertFrom-Json).requests | ForEach-Object { @{ name = $_.name; httpStatusCode = 200; content = @{ value = @(@{ name = $_.url }) } } }
            [pscustomobject]@{ StatusCode = 200; Content = (@{ responses = @($responses) } | ConvertTo-Json -Depth 10) }
        }
        $result = Get-ArmBatchResult -Path (1..45 | ForEach-Object { "/r$_" })
        Should -Invoke Invoke-AzRestMethod -Times 3 -Exactly
        $result.Count | Should -Be 45
        $result['/r33'].Items[0].name | Should -Be '/r33'
    }
    It 'reports a refusal, and leaves out what can be tried again' {
        Mock Invoke-AzRestMethod {
            $responses = @(
                @{ name = '0'; httpStatusCode = 403; content = @{ error = @{ code = 'AuthorizationFailed'; message = 'No access.' } } }
                @{ name = '1'; httpStatusCode = 429; content = @{ error = @{ code = 'TooManyRequests' } } }
                @{ name = '2'; httpStatusCode = 200; content = @{ value = @() } }
            )
            [pscustomobject]@{ StatusCode = 200; Content = (@{ responses = $responses } | ConvertTo-Json -Depth 10) }
        }
        $result = Get-ArmBatchResult -Path '/a', '/b', '/c'
        $result['/a'].Error | Should -Be '[AuthorizationFailed] No access.'
        $result.ContainsKey('/b') | Should -BeFalse
        $result['/c'].Items | Should -BeNullOrEmpty
        $result['/c'].Error | Should -BeNullOrEmpty
    }
    It 'stops after three failures in a row' {
        Mock Invoke-AzRestMethod { throw 'offline' }
        (Get-ArmBatchResult -Path (1..200 | ForEach-Object { "/r$_" })).Count | Should -Be 0
        Should -Invoke Invoke-AzRestMethod -Times 3 -Exactly
    }
}
