<#
.SYNOPSIS
    Generates the sample report of the website, and fails if the collection has an error.

.EXAMPLE
    ./tools/New-SampleReport.ps1 -OutputPath ./sample
#>
[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path $PSScriptRoot '../sample')
)

$ErrorActionPreference = 'Stop'

& (Join-Path $PSScriptRoot '../Invoke-AzObservabilityReport.ps1') -SampleData -OutputPath $OutputPath

$errorFile = Join-Path $OutputPath 'data/collection-errors.csv'
if (Import-Csv $errorFile -Delimiter ';' | Where-Object { $_.PSObject.Properties['Stage'] }) { Get-Content $errorFile; throw 'The sample report has collection errors.' }
