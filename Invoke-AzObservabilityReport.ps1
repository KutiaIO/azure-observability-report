<#PSScriptInfo

.VERSION 0.4.0

.GUID 5f0d7f0e-6a55-4a0e-9c0c-3b1a1f6e2d84

.AUTHOR Henderson Andrade (GitHub: @hendersonandrade) | Henrique Mizael (GitHub: @hmizael)

.COMPANYNAME Kutia

.COPYRIGHT (c) 2026 Kutia. MIT License.

.TAGS Azure AzureMonitor Observability DiagnosticSettings LogAnalytics AzureMonitorAgent DataCollectionRules Report HTML PSEdition_Core Windows Linux MacOS

.LICENSEURI https://github.com/KutiaIO/azure-observability-report/blob/main/LICENSE

.PROJECTURI https://kutiaio.github.io/azure-observability-report/

.EXTERNALMODULEDEPENDENCIES Az.Accounts,Az.Monitor,Az.OperationalInsights,Az.ApplicationInsights

.RELEASENOTES
https://github.com/KutiaIO/azure-observability-report/blob/main/CHANGELOG.md

#>

#Requires -Version 7.0

<#
.SYNOPSIS
    Shows what you are not monitoring in Azure, in an HTML report that opens offline.

.DESCRIPTION
    Reads the resources, diagnostic settings, Log Analytics workspaces, Application Insights resources, data
    collection rules and monitoring agents of your Azure subscriptions, and writes an HTML report with filters,
    plus the raw data in CSV and JSON. It only reads: it never creates or changes a setting in Azure.

    It needs PowerShell 7, the modules Az.Accounts, Az.Monitor, Az.OperationalInsights and
    Az.ApplicationInsights, and the Reader role. Sign in with Connect-AzAccount first.

.PARAMETER OutputPath
    Folder for the report. It is created if it does not exist.

.PARAMETER SubscriptionId
    Only these subscriptions, by ID. Without it, the script reads all the enabled ones.

.PARAMETER TestSubscription
    Only one subscription, by ID or by a part of the name. Use it to try the script.

.PARAMETER ExcludeSubscriptionNameContains
    Leave out the subscriptions with one of these texts in the name. Pass @() to leave out none.

.PARAMETER IncludeResourceType
    Only these resource types, such as microsoft.keyvault/vaults.

.PARAMETER ExcludeResourceType
    Leave out these resource types.

.PARAMETER SkipDiagnosticCategories
    Do not read which log categories each resource supports. Faster, but the coverage is no longer useful.

.PARAMETER SkipDiagnosticSettings
    Do not read the diagnostic settings.

.PARAMETER IncludeWorkspaceTables
    Also read the plan and the retention of each Log Analytics table.

.PARAMETER DeepDcrAssociationScan
    Read the data collection rules of each machine, even with -SkipMachineDcrAssociationScan.

.PARAMETER SkipMachineDcrAssociationScan
    Do not read the data collection rules of each machine. Faster, but most of those links are missing.

.PARAMETER AzGraphPageSize
    Resources in each page of Azure Resource Graph.

.PARAMETER DiscoveryMode
    How to list the resources. Auto tries Azure Resource Graph first, and then the slower ways.

.PARAMETER ShowAzBreakingChangeWarnings
    Show the warnings of the Az modules about future changes.

.PARAMETER ThrottleDelayMs
    Wait this long, in milliseconds, between the requests about resources and machines.

.PARAMETER CompareWith
    Folder of an earlier report. The Changes page then shows what is different since that report.

.PARAMETER Anonymize
    Replace names, IDs and addresses with labels such as resource-12, in the pages and in the raw data.
    Types, regions, log categories and counts stay. Read the result before you share it.

.PARAMETER SampleData
    Use made-up data. It does not connect to Azure and does not need the Az modules.

.PARAMETER OpenReport
    Open the report in the browser at the end.

.EXAMPLE
    ./Invoke-AzObservabilityReport.ps1 -TestSubscription 'Networking' -OpenReport

    Reads one subscription and opens the report.

.EXAMPLE
    ./Invoke-AzObservabilityReport.ps1 -OutputPath ./june -CompareWith ./may

    Reads all the subscriptions, and shows what changed since the report in ./may.

.EXAMPLE
    ./Invoke-AzObservabilityReport.ps1 -SampleData -OpenReport

    Shows what the report looks like, without Azure.

.OUTPUTS
    An object with the paths of the report and the totals.

.LINK
    https://kutiaio.github.io/azure-observability-report/
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutputPath = ".\az-observability-report",

    [Parameter(Mandatory = $false)]
    [string[]]$SubscriptionId,

    [Parameter(Mandatory = $false)]
    [string]$TestSubscription,

    [Parameter(Mandatory = $false)]
    [string[]]$ExcludeSubscriptionNameContains = @("MSDN", "Sponsorship"),

    [Parameter(Mandatory = $false)]
    [string[]]$IncludeResourceType,

    [Parameter(Mandatory = $false)]
    [string[]]$ExcludeResourceType = @(
        "microsoft.compute/virtualmachines/extensions",
        "microsoft.hybridcompute/machines/extensions"
    ),

    [Parameter(Mandatory = $false)]
    [switch]$SkipDiagnosticCategories,

    [Parameter(Mandatory = $false)]
    [switch]$SkipDiagnosticSettings,

    [Parameter(Mandatory = $false)]
    [switch]$IncludeWorkspaceTables,

    [Parameter(Mandatory = $false)]
    [switch]$DeepDcrAssociationScan,

    [Parameter(Mandatory = $false)]
    [switch]$SkipMachineDcrAssociationScan,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 1000)]
    [int]$AzGraphPageSize = 1000,

    [Parameter(Mandatory = $false)]
    [ValidateSet("Auto", "ResourceGraphRest", "ResourceGraph", "AzResource")]
    [string]$DiscoveryMode = "Auto",

    [Parameter(Mandatory = $false)]
    [switch]$ShowAzBreakingChangeWarnings,

    [Parameter(Mandatory = $false)]
    [int]$ThrottleDelayMs = 0,

    [Parameter(Mandatory = $false)]
    [string]$CompareWith,

    [Parameter(Mandatory = $false)]
    [switch]$Anonymize,

    [Parameter(Mandatory = $false)]
    [switch]$SampleData,

    [Parameter(Mandatory = $false)]
    [switch]$OpenReport
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$script:reportVersion = "0.4.0"

# Runtime cache used by the AzResource discovery backend.
# This avoids repeatedly calling ARM when Resource Graph is unavailable or incompatible.
$script:AzResourceInventoryCache = @{}
$script:AzResourceFallbackNoticeShown = $false
$script:ResourceGraphRestNoticeShown = $false
$script:armBatchFailures = 0

#region Helpers
function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR", "SUCCESS", "DEBUG")][string]$Level = "INFO"
    )
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $color = switch ($Level) {
        "INFO" { "Cyan" }
        "WARN" { "Yellow" }
        "ERROR" { "Red" }
        "SUCCESS" { "Green" }
        "DEBUG" { "DarkGray" }
        default { "White" }
    }
    Write-Host "[$ts][$Level] $Message" -ForegroundColor $color
}

function Ensure-Module {
    param([Parameter(Mandatory = $true)][string[]]$Name)

    foreach ($moduleName in $Name) {
        try {
            Import-Module $moduleName -ErrorAction Stop
            Write-Log "Module loaded: $moduleName" "DEBUG"
        }
        catch {
            throw "Required module not found/loaded: $moduleName. Install it with: Install-Module $moduleName -Scope CurrentUser -Force. Error: $($_.Exception.Message)"
        }
    }
}

function Get-ObjValue {
    param(
        [Parameter(Mandatory = $false)]$Object,
        [Parameter(Mandatory = $true)][string[]]$Names,
        [Parameter(Mandatory = $false)]$Default = $null
    )

    if ($null -eq $Object) { return $Default }
    foreach ($name in $Names) {
        try {
            if ($Object -is [System.Collections.IDictionary] -and $Object.Contains($name)) {
                if ($null -ne $Object[$name]) { return $Object[$name] }
            }
            $prop = $Object.PSObject.Properties[$name]
            if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
        }
        catch { }
    }
    return $Default
}

function ConvertTo-FlatString {
    param([Parameter(Mandatory = $false)]$Value)
    if ($null -eq $Value) { return "" }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [System.Collections.IEnumerable]) {
        try { return (@($Value) | ForEach-Object { [string]$_ }) -join "; " } catch { return [string]$Value }
    }
    return [string]$Value
}

function Get-SafeCount {
    param([Parameter(Mandatory = $false)]$InputObject)

    # StrictMode treats '.Count' on scalar PSCustomObject/String values as an error.
    # Several Az/ARG cmdlets collapse a single-row result to a scalar, so use this
    # helper whenever a value may be a single object, array, List, or $null.
    if ($null -eq $InputObject) { return 0 }
    if ($InputObject -is [string]) { return 1 }
    if ($InputObject -is [System.Array]) { return [int]$InputObject.Length }
    if ($InputObject -is [System.Collections.ICollection]) { return [int]$InputObject.Count }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        $counter = 0
        foreach ($item in $InputObject) { $counter++ }
        return $counter
    }
    return 1
}

function ConvertTo-ObjectArray {
    param([Parameter(Mandatory = $false)]$InputObject)

    if ($null -eq $InputObject) { return @() }
    if ($InputObject -is [string]) { return @($InputObject) }
    if ($InputObject -is [System.Array]) { return @($InputObject) }
    if ($InputObject -is [System.Collections.IEnumerable] -and $InputObject -isnot [System.Collections.IDictionary]) {
        $items = New-Object System.Collections.Generic.List[object]
        foreach ($item in $InputObject) { $items.Add($item) | Out-Null }
        return @($items.ToArray())
    }
    return @($InputObject)
}

function Get-SafePropertyString {
    param(
        [Parameter(Mandatory = $false)]$Object,
        [Parameter(Mandatory = $true)][string[]]$Names,
        [Parameter(Mandatory = $false)][string]$Default = ""
    )

    $value = Get-ObjValue -Object $Object -Names $Names -Default $Default
    return [string](ConvertTo-FlatString $value)
}

function Get-SafeBool {
    param([Parameter(Mandatory = $false)]$Value)

    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    $text = ([string](ConvertTo-FlatString $Value)).Trim()
    return ($text -match '^(?i:true|1|yes|y)$')
}

function Get-ResourceGroupFromId {
    param([Parameter(Mandatory = $false)][string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return "" }
    if ($ResourceId -match "(?i)/resourceGroups/([^/]+)") { return $Matches[1] }
    return ""
}

function Get-NameFromResourceId {
    param([Parameter(Mandatory = $false)][string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return "" }
    $parts = $ResourceId.Trim("/").Split("/")
    if ($parts.Count -gt 0) { return $parts[$parts.Count - 1] }
    return $ResourceId
}

function Get-TypeFromResourceId {
    param([Parameter(Mandatory = $false)][string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return "" }
    $parts = $ResourceId.Trim("/").Split("/")
    $providersIndex = [Array]::IndexOf($parts, "providers")
    if ($providersIndex -lt 0 -or $providersIndex + 2 -ge $parts.Count) { return "" }

    $providerNamespace = $parts[$providersIndex + 1]
    $typeParts = @()
    for ($i = $providersIndex + 2; $i -lt $parts.Count; $i += 2) {
        $typeParts += $parts[$i]
    }
    if ($typeParts.Count -eq 0) { return "" }
    return ($providerNamespace + "/" + ($typeParts -join "/")).ToLowerInvariant()
}

function Get-SubscriptionIdFromResourceId {
    param([Parameter(Mandatory = $false)][string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return "" }
    if ($ResourceId -match "(?i)/subscriptions/([^/]+)") { return $Matches[1] }
    return ""
}

function Get-ParentResourceIdFromExtensionId {
    param([Parameter(Mandatory = $false)][string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return "" }

    $id = $ResourceId.Trim()

    # VM extension resource IDs are shaped as:
    # /.../providers/Microsoft.Compute/virtualMachines/<vmName>/extensions/<extensionName>
    # The previous implementation did not account for <vmName>, so AMA/MMA extensions were not mapped back to the parent VM.
    if ($id -match "(?i)^(.*/providers/Microsoft\.Compute/virtualMachines/[^/]+)/extensions/[^/]+$") {
        return $Matches[1]
    }

    # Azure Arc machine extension resource IDs are shaped as:
    # /.../providers/Microsoft.HybridCompute/machines/<machineName>/extensions/<extensionName>
    if ($id -match "(?i)^(.*/providers/Microsoft\.HybridCompute/machines/[^/]+)/extensions/[^/]+$") {
        return $Matches[1]
    }

    # DCRA is an extension resource under the target resource:
    # /<targetResourceId>/providers/Microsoft.Insights/dataCollectionRuleAssociations/<associationName>
    if ($id -match "(?i)^(.+)/providers/Microsoft\.Insights/dataCollectionRuleAssociations/[^/]+$") {
        return $Matches[1]
    }

    return $id
}

function Get-DestinationSummary {
    param([Parameter(Mandatory = $false)]$DiagnosticSetting)

    $destinations = New-Object System.Collections.Generic.List[object]

    # Az.Monitor has changed/will change several Diagnostic Settings properties across versions.
    # Some tenants/modules can return strings, arrays, generic lists, or complex objects for the same field.
    # Normalize every destination property to a flat string before validation to avoid:
    # "Argument types do not match" from [string]::IsNullOrWhiteSpace().
    $workspaceId = ConvertTo-FlatString (Get-ObjValue -Object $DiagnosticSetting -Names @("WorkspaceId", "workspaceId") -Default "")
    if (-not [string]::IsNullOrWhiteSpace([string]$workspaceId)) {
        $destinations.Add([pscustomobject]@{
            DestinationType = "LogAnalytics"
            DestinationId   = [string]$workspaceId
            DestinationName = Get-NameFromResourceId ([string]$workspaceId)
        }) | Out-Null
    }

    $storageId = ConvertTo-FlatString (Get-ObjValue -Object $DiagnosticSetting -Names @("StorageAccountId", "storageAccountId") -Default "")
    if (-not [string]::IsNullOrWhiteSpace([string]$storageId)) {
        $destinations.Add([pscustomobject]@{
            DestinationType = "StorageAccount"
            DestinationId   = [string]$storageId
            DestinationName = Get-NameFromResourceId ([string]$storageId)
        }) | Out-Null
    }

    $eventHubRuleId = ConvertTo-FlatString (Get-ObjValue -Object $DiagnosticSetting -Names @("EventHubAuthorizationRuleId", "eventHubAuthorizationRuleId") -Default "")
    $eventHubName = ConvertTo-FlatString (Get-ObjValue -Object $DiagnosticSetting -Names @("EventHubName", "eventHubName") -Default "")
    if (-not [string]::IsNullOrWhiteSpace([string]$eventHubRuleId) -or -not [string]::IsNullOrWhiteSpace([string]$eventHubName)) {
        $resolvedEventHubName = [string]$eventHubName
        if ([string]::IsNullOrWhiteSpace($resolvedEventHubName)) {
            $resolvedEventHubName = Get-NameFromResourceId ([string]$eventHubRuleId)
        }
        $destinations.Add([pscustomobject]@{
            DestinationType = "EventHub"
            DestinationId   = [string]$eventHubRuleId
            DestinationName = $resolvedEventHubName
        }) | Out-Null
    }

    $marketplaceId = ConvertTo-FlatString (Get-ObjValue -Object $DiagnosticSetting -Names @("MarketplacePartnerId", "marketplacePartnerId") -Default "")
    if (-not [string]::IsNullOrWhiteSpace([string]$marketplaceId)) {
        $destinations.Add([pscustomobject]@{
            DestinationType = "MarketplacePartner"
            DestinationId   = [string]$marketplaceId
            DestinationName = Get-NameFromResourceId ([string]$marketplaceId)
        }) | Out-Null
    }

    if ($destinations.Count -eq 0) {
        $destinations.Add([pscustomobject]@{
            DestinationType = "UnknownOrNone"
            DestinationId   = ""
            DestinationName = ""
        }) | Out-Null
    }

    return @($destinations.ToArray())
}

function New-DcraInventoryRow {
    param(
        [Parameter(Mandatory = $true)]$Association,
        [Parameter(Mandatory = $false)][string]$TargetResourceId = "",
        [Parameter(Mandatory = $false)][string]$FallbackSubscriptionId = "",
        [Parameter(Mandatory = $false)][string]$FallbackResourceGroup = "",
        [Parameter(Mandatory = $false)][string]$FallbackTargetName = "",
        [Parameter(Mandatory = $false)][string]$FallbackTargetType = ""
    )

    $props = Get-ObjValue -Object $Association -Names @("properties", "Properties") -Default $Association

    $assocId = ConvertTo-FlatString (Get-ObjValue -Object $Association -Names @("id", "Id") -Default "")
    $assocName = ConvertTo-FlatString (Get-ObjValue -Object $Association -Names @("name", "Name", "AssociationName") -Default "")
    if ([string]::IsNullOrWhiteSpace($assocName)) { $assocName = Get-NameFromResourceId $assocId }

    if ([string]::IsNullOrWhiteSpace($TargetResourceId)) {
        $TargetResourceId = Get-ParentResourceIdFromExtensionId $assocId
    }

    $subscriptionId = ConvertTo-FlatString (Get-ObjValue -Object $Association -Names @("subscriptionId", "SubscriptionId") -Default "")
    if ([string]::IsNullOrWhiteSpace($subscriptionId)) { $subscriptionId = $FallbackSubscriptionId }
    if ([string]::IsNullOrWhiteSpace($subscriptionId)) { $subscriptionId = Get-SubscriptionIdFromResourceId $TargetResourceId }

    $resourceGroup = ConvertTo-FlatString (Get-ObjValue -Object $Association -Names @("resourceGroup", "ResourceGroup", "ResourceGroupName") -Default "")
    if ([string]::IsNullOrWhiteSpace($resourceGroup)) { $resourceGroup = $FallbackResourceGroup }
    if ([string]::IsNullOrWhiteSpace($resourceGroup)) { $resourceGroup = Get-ResourceGroupFromId $TargetResourceId }

    $dcrId = ConvertTo-FlatString (Get-ObjValue -Object $Association -Names @("DataCollectionRuleId", "dataCollectionRuleId") -Default "")
    if ([string]::IsNullOrWhiteSpace($dcrId)) {
        $dcrId = ConvertTo-FlatString (Get-ObjValue -Object $props -Names @("DataCollectionRuleId", "dataCollectionRuleId") -Default "")
    }

    $dceId = ConvertTo-FlatString (Get-ObjValue -Object $Association -Names @("DataCollectionEndpointId", "dataCollectionEndpointId") -Default "")
    if ([string]::IsNullOrWhiteSpace($dceId)) {
        $dceId = ConvertTo-FlatString (Get-ObjValue -Object $props -Names @("DataCollectionEndpointId", "dataCollectionEndpointId") -Default "")
    }

    $targetType = $FallbackTargetType
    if ([string]::IsNullOrWhiteSpace($targetType)) { $targetType = Get-TypeFromResourceId $TargetResourceId }

    $targetName = $FallbackTargetName
    if ([string]::IsNullOrWhiteSpace($targetName)) { $targetName = Get-NameFromResourceId $TargetResourceId }

    $associationKind = "Unknown"
    if (-not [string]::IsNullOrWhiteSpace($dcrId)) { $associationKind = "DataCollectionRule" }
    elseif (-not [string]::IsNullOrWhiteSpace($dceId)) { $associationKind = "DataCollectionEndpoint" }

    $subName = ""
    try {
        $subKey = $subscriptionId.ToLowerInvariant()
        if ($subscriptionMap.ContainsKey($subKey)) { $subName = $subscriptionMap[$subKey] }
    } catch { }

    [pscustomobject]@{
        SubscriptionName           = $subName
        SubscriptionId             = $subscriptionId
        ResourceGroup              = $resourceGroup
        AssociationName            = $assocName
        AssociationKind            = $associationKind
        Id                         = $assocId
        TargetResourceId           = $TargetResourceId
        TargetResourceName         = $targetName
        TargetResourceType         = ([string]$targetType).ToLowerInvariant()
        DataCollectionRuleId       = $dcrId
        DataCollectionRuleName     = Get-NameFromResourceId $dcrId
        DataCollectionEndpointId   = $dceId
        DataCollectionEndpointName = Get-NameFromResourceId $dceId
    }
}

function Normalize-SubscriptionIds {
    param([Parameter(Mandatory = $false)]$SubscriptionIds)

    $items = New-Object System.Collections.Generic.List[string]

    function Add-SubIdItem {
        param([Parameter(Mandatory = $false)]$Item)
        if ($null -eq $Item) { return }

        if ($Item -is [System.Array]) {
            foreach ($i in $Item) { Add-SubIdItem -Item $i }
            return
        }

        $value = ([string]$Item).Trim()
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $items.Add($value) | Out-Null
        }
    }

    Add-SubIdItem -Item $SubscriptionIds

    return [string[]]@($items | Sort-Object -Unique)
}

function Add-ArgSubscriptionFilter {
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $true)][string[]]$SubscriptionIds
    )

    $quoted = @(
        $SubscriptionIds |
            ForEach-Object { "'" + (($_.ToLowerInvariant()) -replace "'", "''") + "'" }
    ) -join ","

    $filterLine = "| where tolower(tostring(subscriptionId)) in~ ($quoted)"

    if ($Query -match "(?im)^\s*resources\s*$") {
        return [regex]::Replace($Query, "(?im)^(\s*resources\s*)$", "`$1`r`n$filterLine", 1)
    }

    if ($Query -match "(?im)^\s*resourcecontainers\s*$") {
        return [regex]::Replace($Query, "(?im)^(\s*resourcecontainers\s*)$", "`$1`r`n$filterLine", 1)
    }

    return "$Query`r`n$filterLine"
}


function ConvertTo-ArgLikeRowFromAzResource {
    param(
        [Parameter(Mandatory = $true)]$Resource,
        [Parameter(Mandatory = $true)][string]$SubscriptionId
    )

    $id = [string](Get-ObjValue -Object $Resource -Names @("ResourceId", "Id", "id"))
    $name = [string](Get-ObjValue -Object $Resource -Names @("Name", "ResourceName", "name"))
    $type = [string](Get-ObjValue -Object $Resource -Names @("ResourceType", "Type", "type"))
    $resourceGroup = [string](Get-ObjValue -Object $Resource -Names @("ResourceGroupName", "ResourceGroup", "resourceGroup"))
    $location = [string](Get-ObjValue -Object $Resource -Names @("Location", "location"))
    $kind = [string](Get-ObjValue -Object $Resource -Names @("Kind", "kind"))
    $properties = Get-ObjValue -Object $Resource -Names @("Properties", "properties") -Default $null
    $sku = Get-ObjValue -Object $Resource -Names @("Sku", "sku") -Default $null

    if ([string]::IsNullOrWhiteSpace($type)) { $type = Get-TypeFromResourceId $id }
    if ([string]::IsNullOrWhiteSpace($resourceGroup)) { $resourceGroup = Get-ResourceGroupFromId $id }
    if ([string]::IsNullOrWhiteSpace($name)) { $name = Get-NameFromResourceId $id }

    $osType = ""
    $osName = ""
    $osSku = ""
    try {
        $storageProfile = Get-ObjValue -Object $properties -Names @("storageProfile") -Default $null
        $osDisk = Get-ObjValue -Object $storageProfile -Names @("osDisk") -Default $null
        $osType = [string](Get-ObjValue -Object $osDisk -Names @("osType") -Default "")
        $osName = [string](Get-ObjValue -Object $properties -Names @("osName") -Default "")
        $osSku = [string](Get-ObjValue -Object $properties -Names @("osSku") -Default "")
    }
    catch { }

    [pscustomobject]@{
        id             = $id
        name           = $name
        type           = $type.ToLowerInvariant()
        resourceGroup  = $resourceGroup
        subscriptionId = $SubscriptionId
        location       = $location
        kind           = $kind
        properties     = $properties
        sku            = $sku
        osType         = $osType
        osName         = $osName
        osSku          = $osSku
    }
}

function Get-AzResourceInventoryRows {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$SubscriptionIds)

    [string[]]$normalizedSubscriptionIds = Normalize-SubscriptionIds -SubscriptionIds $SubscriptionIds
    if ($normalizedSubscriptionIds.Count -eq 0) { return @() }

    $cacheKey = (@($normalizedSubscriptionIds | Sort-Object -Unique) -join ";").ToLowerInvariant()
    if ($script:AzResourceInventoryCache.ContainsKey($cacheKey)) {
        return @($script:AzResourceInventoryCache[$cacheKey])
    }

    if (-not $script:AzResourceFallbackNoticeShown) {
        Write-Log "Using the AzResource/ARM backend for resource discovery. It is slower than Azure Resource Graph, but now runs without -ExpandProperties to avoid ResourceNotFound/ApiVersionNotRegistered failures in specific providers." "WARN"
        $script:AzResourceFallbackNoticeShown = $true
    }

    $rows = New-Object System.Collections.Generic.List[object]
    $index = 0
    foreach ($subId in $normalizedSubscriptionIds) {
        $index++
        $subKey = ([string]$subId).ToLowerInvariant()
        $subName = if ($script:subscriptionMap -and $script:subscriptionMap.ContainsKey($subKey)) { $script:subscriptionMap[$subKey] } else { $subId }
        Write-Log "Inventorying resources through ARM: $index/$($normalizedSubscriptionIds.Count) - $subName" "INFO"
        try {
            Set-AzContext -SubscriptionId $subId -ErrorAction Stop | Out-Null

            # Important: do not use -ExpandProperties here. Some resource providers return
            # ResourceNotFound or ApiVersionNotRegistered during expansion and fail the entire subscription.
            # For coverage discovery, the basic fields are enough.
            $azResources = @(Get-AzResource -ErrorAction Stop)
            foreach ($resource in $azResources) {
                $converted = ConvertTo-ArgLikeRowFromAzResource -Resource $resource -SubscriptionId $subId
                if ($null -ne $converted) { $rows.Add($converted) | Out-Null }
            }
        }
        catch {
            if ($script:errors) {
                $script:errors.Add([pscustomobject]@{
                    Stage            = "GetAzResourceInventory"
                    SubscriptionName = $subName
                    ResourceName     = ""
                    ResourceType     = ""
                    ResourceId       = "/subscriptions/$subId"
                    Message          = $_.Exception.Message
                }) | Out-Null
            }
            Write-Log "Failed to inventory subscription through ARM '$subName': $($_.Exception.Message)" "ERROR"
        }
    }

    $result = @($rows.ToArray())
    $script:AzResourceInventoryCache[$cacheKey] = $result
    return @($result)
}

function Get-QueryResourceTypes {
    param([Parameter(Mandatory = $true)][string]$Query)

    $q = $Query.ToLowerInvariant()

    if ($q -match "microsoft\.insights/datacollectionrules" -and $q -notmatch "microsoft\.insights/datacollectionruleassociations") {
        return @("microsoft.insights/datacollectionrules")
    }
    if ($q -match "microsoft\.insights/datacollectionruleassociations") {
        return @("microsoft.insights/datacollectionruleassociations")
    }
    if ($q -match "microsoft\.compute/virtualmachines/extensions" -or $q -match "microsoft\.hybridcompute/machines/extensions") {
        return @("microsoft.compute/virtualmachines/extensions", "microsoft.hybridcompute/machines/extensions")
    }
    if ($q -match "microsoft\.compute/virtualmachines" -or $q -match "microsoft\.hybridcompute/machines") {
        return @("microsoft.compute/virtualmachines", "microsoft.hybridcompute/machines")
    }
    if ($q -match "microsoft\.operationalinsights/workspaces") {
        return @("microsoft.operationalinsights/workspaces")
    }
    if ($q -match "microsoft\.insights/components") {
        return @("microsoft.insights/components")
    }

    return @()
}

function Invoke-AzResourceFallbackQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $true)][string[]]$SubscriptionIds
    )

    $rows = @(Get-AzResourceInventoryRows -SubscriptionIds $SubscriptionIds)
    $typeFilter = @(Get-QueryResourceTypes -Query $Query)

    if ($typeFilter.Count -gt 0) {
        $rows = @($rows | Where-Object { $typeFilter -contains ([string]$_.type).ToLowerInvariant() })
    }
    else {
        if ($IncludeResourceType -and $IncludeResourceType.Count -gt 0) {
            $include = @($IncludeResourceType | ForEach-Object { $_.ToLowerInvariant() })
            $rows = @($rows | Where-Object { $include -contains ([string]$_.type).ToLowerInvariant() })
        }
        if ($ExcludeResourceType -and $ExcludeResourceType.Count -gt 0) {
            $exclude = @($ExcludeResourceType | ForEach-Object { $_.ToLowerInvariant() })
            $rows = @($rows | Where-Object { $exclude -notcontains ([string]$_.type).ToLowerInvariant() })
        }
    }

    return @($rows | Sort-Object subscriptionId, type, resourceGroup, name)
}

function Get-ArgResultRows {
    param([Parameter(Mandatory = $false)]$Result)

    if ($null -eq $Result) { return @() }

    try {
        $dataProp = $Result.PSObject.Properties["Data"]
        if ($null -ne $dataProp -and $null -ne $dataProp.Value) {
            return @($dataProp.Value)
        }
    }
    catch { }

    return @($Result)
}

function Get-ArgSkipToken {
    param([Parameter(Mandatory = $false)]$Result)

    if ($null -eq $Result) { return $null }

    foreach ($name in @("SkipToken", "skipToken")) {
        try {
            $prop = $Result.PSObject.Properties[$name]
            if ($null -ne $prop -and -not [string]::IsNullOrWhiteSpace([string]$prop.Value)) {
                return [string]$prop.Value
            }
        }
        catch { }
    }

    return $null
}

function Get-ArgRestRows {
    param([Parameter(Mandatory = $false)]$Response)

    if ($null -eq $Response) { return @() }

    $content = $null
    try { $content = [string]$Response.Content } catch { }
    if ([string]::IsNullOrWhiteSpace($content)) { return @() }

    try {
        $json = $content | ConvertFrom-Json -Depth 100
        if ($null -ne $json.data) { return @($json.data) }
    }
    catch {
        throw "Failed to convert Azure Resource Graph REST response. Error: $($_.Exception.Message)"
    }

    return @()
}

function Get-ArgRestSkipToken {
    param([Parameter(Mandatory = $false)]$Response)

    if ($null -eq $Response) { return $null }
    $content = $null
    try { $content = [string]$Response.Content } catch { }
    if ([string]::IsNullOrWhiteSpace($content)) { return $null }

    try {
        $json = $content | ConvertFrom-Json -Depth 100
        foreach ($name in @("skipToken", "SkipToken")) {
            $prop = $json.PSObject.Properties[$name]
            if ($null -ne $prop -and -not [string]::IsNullOrWhiteSpace([string]$prop.Value)) {
                return [string]$prop.Value
            }
        }
    }
    catch { }

    return $null
}

function Invoke-ResourceGraphRestPaged {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $true)]$SubscriptionIds,
        [Parameter(Mandatory = $false)][ValidateRange(1, 1000)][int]$First = 1000
    )

    [string[]]$normalizedSubscriptionIds = Normalize-SubscriptionIds -SubscriptionIds $SubscriptionIds
    if ($normalizedSubscriptionIds.Count -eq 0) { return @() }

    if (-not $script:ResourceGraphRestNoticeShown) {
        Write-Log "Using Azure Resource Graph through REST/Invoke-AzRestMethod. This avoids the 'Argument types do not match' error observed with the Search-AzGraph cmdlet." "INFO"
        $script:ResourceGraphRestNoticeShown = $true
    }

    $all = New-Object System.Collections.Generic.List[object]
    $page = 0
    $skipToken = $null

    while ($true) {
        $page++
        $body = [ordered]@{
            subscriptions = @($normalizedSubscriptionIds)
            query         = $Query
            options       = [ordered]@{
                resultFormat = "objectArray"
                '$top'       = $First
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($skipToken)) {
            $body.options['$skipToken'] = $skipToken
        }

        $payload = $body | ConvertTo-Json -Depth 100 -Compress
        Write-Log "Resource Graph REST page $page | top=$First | subscriptions=$($normalizedSubscriptionIds.Count)" "DEBUG"

        try {
            $response = Invoke-AzRestMethod `
                -Method POST `
                -Path "/providers/Microsoft.ResourceGraph/resources?api-version=2021-03-01" `
                -Payload $payload `
                -ErrorAction Stop
        }
        catch {
            throw "Azure Resource Graph REST failed. Error: $($_.Exception.Message)"
        }

        $rows = @(Get-ArgRestRows -Response $response)
        foreach ($row in $rows) {
            if ($null -ne $row) { $all.Add($row) | Out-Null }
        }

        $skipToken = Get-ArgRestSkipToken -Response $response
        if ([string]::IsNullOrWhiteSpace($skipToken)) { break }
        if ((Get-SafeCount $rows) -eq 0) { break }
    }

    return @($all.ToArray())
}

function Invoke-SearchAzGraphPaged {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $false)][ValidateRange(1, 1000)][int]$First = 1000,
        [Parameter(Mandatory = $false)][switch]$UseTenantScope
    )

    $cmd = Get-Command Search-AzGraph -ErrorAction Stop
    $hasUseTenantScope = $cmd.Parameters.ContainsKey("UseTenantScope")
    $hasSkipToken = $cmd.Parameters.ContainsKey("SkipToken")

    if ($UseTenantScope -and -not $hasUseTenantScope) {
        throw "The loaded Az.ResourceGraph module does not have the -UseTenantScope parameter. Update the module or use the per-subscription fallback."
    }

    $all = New-Object System.Collections.Generic.List[object]
    $page = 0
    $skip = 0
    $skipToken = $null

    while ($true) {
        $page++
        $params = @{
            Query       = $Query
            First       = $First
            ErrorAction = "Stop"
        }

        if ($UseTenantScope) {
            $params.UseTenantScope = $true
        }

        if ($hasSkipToken -and -not [string]::IsNullOrWhiteSpace($skipToken)) {
            $params.SkipToken = $skipToken
        }
        elseif ($skip -gt 0) {
            # Fallback paging mode. Also useful for Az.ResourceGraph versions that expose
            # -SkipToken but return plain rows without a SkipToken property.
            $params.Skip = $skip
        }

        Write-Log "Resource Graph page $page | first=$First | skip=$skip | tenantScope=$([bool]$UseTenantScope)" "DEBUG"

        $result = Search-AzGraph @params
        $rows = @(Get-ArgResultRows -Result $result)

        foreach ($row in $rows) {
            if ($null -ne $row) { $all.Add($row) | Out-Null }
        }

        $count = Get-SafeCount $rows
        $skipToken = Get-ArgSkipToken -Result $result

        if (-not [string]::IsNullOrWhiteSpace($skipToken)) {
            continue
        }

        if ($count -lt $First -or $count -eq 0) { break }
        $skip += $count
    }

    return @($all)
}

function Invoke-ArgQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Query,
        [Parameter(Mandatory = $false)]$SubscriptionIds,
        [Parameter(Mandatory = $false)][ValidateRange(1, 1000)][int]$First = 1000
    )

    [string[]]$normalizedSubscriptionIds = Normalize-SubscriptionIds -SubscriptionIds $SubscriptionIds

    if ($normalizedSubscriptionIds.Count -eq 0) {
        throw "No subscription to query. Check the options that filter subscriptions."
    }

    if ($DiscoveryMode -eq "AzResource") {
        return @(Invoke-AzResourceFallbackQuery -Query $Query -SubscriptionIds $normalizedSubscriptionIds)
    }

    if ($DiscoveryMode -eq "ResourceGraphRest" -or $DiscoveryMode -eq "Auto") {
        try {
            return @(Invoke-ResourceGraphRestPaged -Query $Query -SubscriptionIds $normalizedSubscriptionIds -First $First)
        }
        catch {
            $restError = $_.Exception.Message
            if ($DiscoveryMode -eq "ResourceGraphRest") {
                throw "Failed to run Azure Resource Graph through REST. Original error: $restError"
            }
            Write-Log "Azure Resource Graph REST failed. Trying the Search-AzGraph cmdlet. Error: $restError" "WARN"
        }
    }

    if ($DiscoveryMode -eq "ResourceGraph" -or $DiscoveryMode -eq "Auto") {
        try {
            # Do not use -Subscription here because some Az.ResourceGraph versions have
            # binding/type errors. Scope is applied directly in the query.
            $scopedQuery = Add-ArgSubscriptionFilter -Query $Query -SubscriptionIds $normalizedSubscriptionIds
            return @(Invoke-SearchAzGraphPaged -Query $scopedQuery -First $First -UseTenantScope)
        }
        catch {
            $cmdletError = $_.Exception.Message
            if ($DiscoveryMode -eq "ResourceGraph") {
                throw "Failed to run Azure Resource Graph through Search-AzGraph. Original error: $cmdletError"
            }
            Write-Log "Search-AzGraph failed. Automatically switching to AzResource/ARM. Error: $cmdletError" "WARN"
            return @(Invoke-AzResourceFallbackQuery -Query $Query -SubscriptionIds $normalizedSubscriptionIds)
        }
    }

    return @(Invoke-AzResourceFallbackQuery -Query $Query -SubscriptionIds $normalizedSubscriptionIds)
}

function Get-ArmBatchResult {
    # Reads Azure Resource Manager addresses, 20 in each request. The result has an entry for each address,
    # with Items or Error. An address without an entry could not be read this way, for example because Azure
    # asked to slow down: read it with the Az command, which waits and tries again.
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$Path)

    $result = @{}
    for ($i = 0; $i -lt $Path.Count -and $script:armBatchFailures -lt 3; $i += 20) {
        $chunk = @($Path[$i..([math]::Min($i + 19, $Path.Count - 1))])
        $requests = @(for ($n = 0; $n -lt $chunk.Count; $n++) {
            @{ httpMethod = "GET"; name = "$n"; url = ($chunk[$n] -replace " ", "%20" -replace "#", "%23") }
        })
        try {
            $response = Invoke-AzRestMethod -Method POST -Path "/batch?api-version=2020-06-01" -Payload (@{ requests = $requests } | ConvertTo-Json -Depth 5) -ErrorAction Stop
            if ($response.StatusCode -ne 200) { throw "HTTP $($response.StatusCode)" }

            foreach ($item in @(($response.Content | ConvertFrom-Json -Depth 100).responses)) {
                $status = [int](Get-ObjValue -Object $item -Names @("httpStatusCode") -Default 0)
                $content = Get-ObjValue -Object $item -Names @("content")
                $key = $chunk[[int]$item.name]
                if ($status -eq 200 -and $content.PSObject.Properties["value"] -and -not (Get-ObjValue -Object $content -Names @("nextLink"))) {
                    $result[$key] = [pscustomobject]@{ Items = @($content.value | Where-Object { $null -ne $_ }); Error = "" }
                }
                elseif ($status -ge 400 -and $status -lt 500 -and $status -notin 408, 429) {
                    $detail = Get-ObjValue -Object $content -Names @("error") -Default $content
                    $code = Get-ObjValue -Object $detail -Names @("code") -Default "HTTP $status"
                    $message = Get-ObjValue -Object $detail -Names @("message") -Default "Azure refused the request."
                    $result[$key] = [pscustomobject]@{ Items = @(); Error = "[$code] $message" }
                }
            }
            $script:armBatchFailures = 0
        }
        catch {
            $script:armBatchFailures++
            Write-Log "A request for $($chunk.Count) items failed. Reading them one by one. Error: $($_.Exception.Message)" "WARN"
        }
        if ($ThrottleDelayMs -gt 0) { Start-Sleep -Milliseconds $ThrottleDelayMs }
    }
    return $result
}

function ConvertTo-JsonSafeObject {
    param(
        [Parameter(Mandatory = $false)]$InputObject,
        [Parameter(Mandatory = $false)][int]$Depth = 16
    )

    if ($null -eq $InputObject) { return $null }
    if ($Depth -le 0) { return (ConvertTo-FlatString $InputObject) }

    if ($InputObject -is [string]) { return $InputObject }
    if ($InputObject -is [bool]) { return [bool]$InputObject }
    if ($InputObject -is [byte] -or $InputObject -is [sbyte] -or
        $InputObject -is [int16] -or $InputObject -is [uint16] -or
        $InputObject -is [int] -or $InputObject -is [uint32] -or
        $InputObject -is [long] -or $InputObject -is [uint64] -or
        $InputObject -is [float] -or $InputObject -is [double] -or
        $InputObject -is [decimal]) { return $InputObject }
    if ($InputObject -is [datetime]) { return $InputObject.ToString("o") }
    if ($InputObject -is [guid]) { return $InputObject.ToString() }
    if ($InputObject -is [System.Enum]) { return $InputObject.ToString() }

    if ($InputObject -is [System.Collections.IDictionary]) {
        $ordered = [ordered]@{}
        foreach ($key in $InputObject.Keys) {
            $safeKey = [string]$key
            if ([string]::IsNullOrWhiteSpace($safeKey)) { $safeKey = "Value" }
            if ($ordered.Contains($safeKey)) { $safeKey = "$safeKey`_Duplicate" }
            try {
                $ordered[$safeKey] = ConvertTo-JsonSafeObject -InputObject $InputObject[$key] -Depth ($Depth - 1)
            }
            catch {
                $ordered[$safeKey] = "<SerializationError: $($_.Exception.Message)>"
            }
        }
        return [pscustomobject]$ordered
    }

    if ($InputObject -is [System.Collections.IEnumerable] -and $InputObject -isnot [string]) {
        $items = New-Object System.Collections.Generic.List[object]
        foreach ($item in $InputObject) {
            try {
                $items.Add((ConvertTo-JsonSafeObject -InputObject $item -Depth ($Depth - 1))) | Out-Null
            }
            catch {
                $items.Add("<SerializationError: $($_.Exception.Message)>") | Out-Null
            }
        }
        return @($items.ToArray())
    }

    $properties = @()
    try { $properties = @($InputObject.PSObject.Properties) } catch { $properties = @() }
    if ((Get-SafeCount $properties) -eq 0) { return (ConvertTo-FlatString $InputObject) }

    $result = [ordered]@{}
    foreach ($prop in $properties) {
        $propName = ""
        try { $propName = [string]$prop.Name } catch { $propName = "" }
        if ([string]::IsNullOrWhiteSpace($propName)) { continue }
        if ($propName -match '^(PSComputerName|RunspaceId|PSShowComputerName)$') { continue }
        if ($result.Contains($propName)) { continue }

        try {
            $result[$propName] = ConvertTo-JsonSafeObject -InputObject $prop.Value -Depth ($Depth - 1)
        }
        catch {
            $result[$propName] = "<PropertyReadError: $($_.Exception.Message)>"
        }
    }

    if ($result.Count -eq 0) { return (ConvertTo-FlatString $InputObject) }
    return [pscustomobject]$result
}

function ConvertTo-CsvCellValue {
    param([Parameter(Mandatory = $false)]$Value)

    if ($null -eq $Value) { return "" }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [datetime]) { return $Value.ToString("o") }
    if ($Value -is [guid]) { return $Value.ToString() }
    if ($Value -is [bool]) { return [string]$Value }
    if ($Value -is [byte] -or $Value -is [sbyte] -or
        $Value -is [int16] -or $Value -is [uint16] -or
        $Value -is [int] -or $Value -is [uint32] -or
        $Value -is [long] -or $Value -is [uint64] -or
        $Value -is [float] -or $Value -is [double] -or
        $Value -is [decimal]) { return [string]$Value }

    try {
        $safe = ConvertTo-JsonSafeObject -InputObject $Value -Depth 6
        return ($safe | ConvertTo-Json -Depth 12 -Compress -ErrorAction Stop)
    }
    catch {
        return (ConvertTo-FlatString $Value)
    }
}

function ConvertTo-CsvSafeObject {
    param([Parameter(Mandatory = $false)]$InputObject)

    if ($null -eq $InputObject) { return [pscustomobject]@{ Value = "" } }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) {
        return [pscustomobject]@{ Value = ConvertTo-CsvCellValue $InputObject }
    }

    $properties = @()
    try { $properties = @($InputObject.PSObject.Properties) } catch { $properties = @() }
    if ((Get-SafeCount $properties) -eq 0) {
        return [pscustomobject]@{ Value = ConvertTo-CsvCellValue $InputObject }
    }

    $ordered = [ordered]@{}
    foreach ($prop in $properties) {
        $name = ""
        try { $name = [string]$prop.Name } catch { $name = "" }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        if ($ordered.Contains($name)) { continue }
        try {
            $ordered[$name] = ConvertTo-CsvCellValue $prop.Value
        }
        catch {
            $ordered[$name] = "<CsvPropertyError: $($_.Exception.Message)>"
        }
    }

    if ($ordered.Count -eq 0) { return [pscustomobject]@{ Value = ConvertTo-CsvCellValue $InputObject } }
    return [pscustomobject]$ordered
}

function ConvertTo-SafeCsv {
    param(
        [Parameter(Mandatory = $false)]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path
    )

    New-ParentDirectoryIfNeeded -FilePath $Path

    $rows = @(ConvertTo-ObjectArray $InputObject)
    if ((Get-SafeCount $rows) -eq 0) {
        "NoData" | Out-File -FilePath $Path -Encoding utf8 -ErrorAction Stop
        return
    }

    $safeRows = @($rows | ForEach-Object { ConvertTo-CsvSafeObject -InputObject $_ })
    $safeRows | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8 -Delimiter ";" -ErrorAction Stop
}

function Export-ReportCsv {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $false)]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)]$ErrorList
    )

    try {
        Write-Log "Exporting CSV: $Name" "DEBUG"
        ConvertTo-SafeCsv -InputObject $InputObject -Path $Path
    }
    catch {
        $msg = "Failed to export CSV '$Name' to '$Path'. Error: $($_.Exception.Message)"
        Write-Log $msg "WARN"
        if ($null -ne $ErrorList) {
            try {
                $ErrorList.Add([pscustomobject]@{
                    Stage            = "ExportCsv:$Name"
                    SubscriptionName = ""
                    ResourceName     = $Name
                    ResourceType     = "csv"
                    ResourceId       = Split-Path -Path $Path -Leaf
                    Message          = $_.Exception.Message.Replace($Path, (Split-Path -Path $Path -Leaf))
                }) | Out-Null
            }
            catch { }
        }
        try {
            New-ParentDirectoryIfNeeded -FilePath $Path
            "ExportError;Message" | Out-File -FilePath $Path -Encoding utf8 -ErrorAction Stop
            ('"{0}";"{1}"' -f $Name.Replace('"','""'), $_.Exception.Message.Replace('"','""')) | Out-File -FilePath $Path -Encoding utf8 -Append -ErrorAction Stop
        }
        catch {
            Write-Log "Additional failure while writing minimum error CSV '$Name' to '$Path'. Error: $($_.Exception.Message)" "WARN"
        }
    }
}

function Export-ReportJson {
    param(
        [Parameter(Mandatory = $true)]$ReportObject,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)][switch]$Compress
    )

    New-ParentDirectoryIfNeeded -FilePath $Path

    $safeReport = ConvertTo-JsonSafeObject -InputObject $ReportObject -Depth 22
    $jsonParams = @{ Depth = 100; ErrorAction = "Stop" }
    if ($Compress) { $jsonParams["Compress"] = $true }
    $json = $safeReport | ConvertTo-Json @jsonParams
    $json | Out-File -FilePath $Path -Encoding utf8
}

function New-DirectoryIfNeeded {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -Path $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function New-ParentDirectoryIfNeeded {
    param([Parameter(Mandatory = $true)][string]$FilePath)
    $parent = Split-Path -Path $FilePath -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent)) {
        New-DirectoryIfNeeded -Path $parent
    }
}
#endregion Helpers

#region Compare
function Import-EarlierReport {
    param([Parameter(Mandatory = $true)][string]$Path)

    $file = Join-Path $Path "data/observability-report.json"
    if (-not (Test-Path -LiteralPath $file)) { throw "No report found in '$Path'. Use the folder that has index.html." }
    $earlier = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -Depth 100
    if (-not $earlier.PSObject.Properties["resourcesCoverage"]) { throw "The report in '$Path' is not complete, so it cannot be compared." }
    if (Get-ObjValue -Object $earlier.metadata -Names @("Anonymized") -Default $false) {
        throw "The report in '$Path' has no real names, so it cannot be compared. Use the original report."
    }
    return $earlier
}

function Get-ReportTotals {
    param([Parameter(Mandatory = $true)]$Report)

    $eligible = @($Report.resourcesCoverage | Where-Object { $_.CoverageEligible })
    $covered = @($eligible | Where-Object { [int]$_.DiagnosticSettingCount -gt 0 })
    $machines = @($Report.vmAgents | Where-Object { $null -ne $_ })
    $percent = { param($part, $whole) if ($whole) { [math]::Round($part / $whole * 100, 2) } else { 0 } }
    [pscustomobject]@{
        Resources           = @($Report.resourcesCoverage).Count
        CoveragePercent     = & $percent $covered.Count $eligible.Count
        WithoutSettings     = $eligible.Count - $covered.Count
        Machines            = $machines.Count
        AgentPercent        = & $percent @($machines | Where-Object { $_.HasAMA }).Count $machines.Count
        RulePercent         = & $percent @($machines | Where-Object { $_.HasDcrAssociation }).Count $machines.Count
    }
}

function Compare-Report {
    param(
        [Parameter(Mandatory = $true)]$Current,
        [Parameter(Mandatory = $true)]$Previous
    )

    $changes = New-Object System.Collections.Generic.List[object]
    # The property of the ID and of the name in each list, and the properties to compare.
    $areas = @(
        @{ Area = "Resource"; List = "resourcesCoverage"; Id = "ResourceId"; Name = "ResourceName"; Whole = $true; Fields = [ordered]@{
            CoverageStatus = "Diagnostic settings"; MissingLogCategories = "Missing log categories"; DestinationNames = "Destinations" } }
        @{ Area = "Machine"; List = "vmAgents"; Id = "Id"; Name = "Name"; Whole = $false; Fields = [ordered]@{
            HasAMA = "Azure Monitor Agent"; LegacyAgents = "Old agents"; DcrNames = "Data collection rules"; DceNames = "Data collection endpoints" } }
        @{ Area = "Data collection rule"; List = "dcrs"; Id = "Id"; Name = "Name"; Whole = $false; Fields = [ordered]@{
            DataFlowSummary = "Data flows"; DestinationSummary = "Kinds of destination" } }
        @{ Area = "Workspace"; List = "workspaces"; Id = "Id"; Name = "Name"; Whole = $false; Fields = [ordered]@{
            Sku = "Price tier"; RetentionInDays = "Retention in days"; DailyQuotaGb = "Daily cap in GB"
            PublicNetworkAccessForIngestion = "Public ingestion"; PublicNetworkAccessForQuery = "Public queries" } }
    )
    $show = { param($value) if ($value -is [bool]) { if ($value) { "Yes" } else { "No" } } else { ConvertTo-FlatString $value } }

    foreach ($area in $areas) {
        $before = @{}
        foreach ($item in @($Previous.($area.List))) { if ($null -ne $item) { $before[([string]$item.($area.Id)).ToLowerInvariant()] = $item } }
        $add = {
            param($Change, $Item, $Field, $Setting, $Old, $New)
            $changes.Add([pscustomobject]@{
                Change = $Change; Area = $area.Area; SubscriptionName = [string]$Item.SubscriptionName; ResourceGroup = [string]$Item.ResourceGroup
                ResourceName = [string]$Item.($area.Name); ResourceType = Get-TypeFromResourceId ([string]$Item.($area.Id))
                Setting = $Setting; Before = $Old; After = $New; Field = $Field; ResourceId = [string]$Item.($area.Id)
            })
        }
        foreach ($item in @($Current.($area.List))) {
            if ($null -eq $item) { continue }
            $key = ([string]$item.($area.Id)).ToLowerInvariant()
            $old = $before[$key]
            $before.Remove($key)
            if ($null -eq $old) {
                if ($area.Whole) { & $add "Added" $item "CoverageStatus" "Diagnostic settings" "" $item.CoverageStatus }
                continue
            }
            foreach ($field in $area.Fields.Keys) {
                $oldValue = & $show (Get-ObjValue -Object $old -Names @($field) -Default "")
                $newValue = & $show (Get-ObjValue -Object $item -Names @($field) -Default "")
                if ($oldValue -cne $newValue) { & $add "Changed" $item $field $area.Fields[$field] $oldValue $newValue }
            }
        }
        if ($area.Whole) {
            foreach ($item in $before.Values) { & $add "Removed" $item "CoverageStatus" "Diagnostic settings" $item.CoverageStatus "" }
        }
    }

    $subscriptionIds = @($Current.subscriptions | ForEach-Object { $_.Id })
    $previousIds = @($Previous.subscriptions | ForEach-Object { $_.Id })
    [pscustomobject]@{
        PreviousGeneratedAt = [string]$Previous.metadata.GeneratedAtLocal
        SameSubscriptions   = @($subscriptionIds | Where-Object { $_ -notin $previousIds }).Count + @($previousIds | Where-Object { $_ -notin $subscriptionIds }).Count -eq 0
        Before              = Get-ReportTotals -Report $Previous
        After               = Get-ReportTotals -Report $Current
        Changes             = @($changes | Sort-Object Change, Area, SubscriptionName, ResourceGroup, ResourceName)
    }
}

function New-SampleEarlierReport {
    # An earlier version of the made-up environment, so that the Changes page has something to show.
    param([Parameter(Mandatory = $true)]$Report)

    $earlier = $Report | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 100
    $earlier.metadata.GeneratedAtLocal = (Get-Date).AddDays(-30).ToString("yyyy-MM-dd HH:mm:ss zzz")
    $earlier.resourcesCoverage = @($earlier.resourcesCoverage | Where-Object { $_.ResourceName -notin "kv-partners", "app-webhooks" })
    foreach ($row in $earlier.resourcesCoverage) {
        if ($row.ResourceName -in "app-checkout", "sqldb-customers", "aks-prod") {
            $row.CoverageStatus = "MissingDiagnosticSettings"; $row.DiagnosticSettingCount = 0; $row.DestinationNames = ""
        }
    }
    $removed = $earlier.resourcesCoverage | Where-Object ResourceName -EQ "app-demo1" | ConvertTo-Json | ConvertFrom-Json
    $removed.ResourceName = "app-demo0"
    $removed.ResourceId = $removed.ResourceId -replace "app-demo1", "app-demo0"
    $earlier.resourcesCoverage += $removed
    foreach ($row in $earlier.vmAgents) {
        if ($row.Name -like "vm-sql-*") { $row.HasAMA = $false; $row.HasDcrAssociation = $false; $row.LegacyAgents = "MicrosoftMonitoringAgent"; $row.DcrNames = "" }
    }
    foreach ($row in $earlier.workspaces) { if ($row.Name -eq "log-contoso-security") { $row.RetentionInDays = "90" } }
    return $earlier
}
#endregion Compare

#region Anonymize
# Replaces what identifies the environment with labels such as subscription-1 or resource-12. The same value
# always gets the same label, so the pages still connect. A text stays only if its property is in one of these
# lists: a property that is new to the report is hidden until someone adds it here.

# Properties with values that Azure or this script define.
$script:safeProperties = @(
    "GeneratedAtLocal", "StartedAtLocal", "PreviousGeneratedAt", "PowerShell", "Version", "State", "Stage"
    "ResourceType", "TargetResourceType", "Location", "Kind", "OsType", "Sku", "Plan", "CoverageStatus", "AssociationKind"
    "EnabledLogCategories", "EnabledLogCategoryGroups", "EnabledMetricCategories", "MissingLogCategories", "CategoryType", "CategoryName", "EnabledBy"
    "DestinationType", "DestinationTypes", "DestinationSummary", "LogAnalyticsDestinationType", "AmaPublishers", "AmaProvisioning"
    "RetentionInDays", "TotalRetentionInDays", "ArchiveRetentionInDays", "DailyQuotaGb", "PublicNetworkAccessForIngestion", "PublicNetworkAccessForQuery"
    "ApplicationType", "IngestionMode", "Change", "Area", "Setting", "Field", "HasAMA"
)
# Text of Azure that can mention a resource. The names found in the rest of the report are replaced in it.
$script:textProperties = @("Message", "CategoryCollectionError", "SettingCollectionError")
$script:removedProperties = @("Host", "Parameters", "PropertiesJson")
# Names that Azure gives to extensions, associations and tables. The same properties can also have names that people chose.
$script:knownNames = @(
    "AzureMonitorWindowsAgent", "AzureMonitorLinuxAgent", "MicrosoftMonitoringAgent", "OmsAgentForLinux", "DependencyAgentWindows", "DependencyAgentLinux"
    "MDE.Windows", "MDE.Linux", "AzurePolicyforWindows", "AzurePolicyforLinux", "AADSSHLoginForLinux", "AADLoginForWindows", "configurationAccessEndpoint"
)
$script:guidPattern = "[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"

function Get-Label {
    param([hashtable]$State, [string]$Value, [string]$Prefix)
    $key = $Value.ToLowerInvariant()
    if (-not $State.Labels.ContainsKey($key)) {
        $number = 1 + $(if ($State.Counters.ContainsKey($Prefix)) { $State.Counters[$Prefix] } else { 0 })
        $State.Counters[$Prefix] = $number
        $State.Labels[$key] = if ($Prefix -eq "guid") { "00000000-0000-0000-0000-{0:d12}" -f $number } else { "$Prefix-$number" }
    }
    return $State.Labels[$key]
}

function ConvertTo-AnonymousId {
    param([hashtable]$State, [string]$Id)
    $parts = $Id -split "/"
    $previous = ""
    $position = -1      # After "providers": 0 is the namespace, then type, name, type, name
    for ($i = 0; $i -lt $parts.Count; $i++) {
        $part = $parts[$i]
        if (-not $part) { continue }
        if ($part -eq "providers") { $position = 0 }
        elseif ($position -ge 0) {
            if (($position -ge 2 -and $position % 2 -eq 0) -or $part -notmatch "^[A-Za-z][A-Za-z0-9.]*$") {
                if ($part -notin $script:knownNames) { $parts[$i] = Get-Label $State $part "resource" }
            }
            $position++
        }
        elseif ($previous -eq "subscriptions") { $parts[$i] = Get-Label $State $part "guid" }
        elseif ($previous -eq "resourceGroups") { $parts[$i] = Get-Label $State $part "group" }
        elseif ($part -notin "subscriptions", "resourceGroups") { $parts[$i] = Get-Label $State $part "resource" }
        $previous = $part
    }
    return $parts -join "/"
}

function ConvertTo-AnonymousText {
    param([hashtable]$State, [string]$Value, [string]$Property, [string]$List)

    if ([string]::IsNullOrWhiteSpace($Value) -or $Property -in $script:textProperties -or $Property -in $script:safeProperties) { return $Value }
    if ($List -eq "workspaceTables" -and $Property -eq "Name" -and $Value -notmatch "_(CL|SRCH|RST)$") { return $Value }
    if ($Value -match "^$script:guidPattern$") { return Get-Label $State $Value "guid" }
    if ($Value -match "^/(subscriptions|providers)/") { return ConvertTo-AnonymousId $State $Value }

    $prefix = switch ($Property) {
        "SubscriptionName" { "subscription" }
        "ResourceGroup" { "group" }
        "Account" { "account" }
        "Name" { if ($List -eq "subscriptions") { "subscription" } else { "resource" } }
        default { "resource" }
    }
    # Lists such as "rule-a; rule-b", and data flows such as "Microsoft-Perf -> central"
    $parts = @($Value -split "(; | -> )")
    for ($i = 0; $i -lt $parts.Count; $i += 2) {
        if ($parts[$i] -and $parts[$i] -notin $script:knownNames -and $parts[$i] -ne "(subscription)" -and -not ($Property -eq "DataFlowSummary" -and $parts[$i] -like "Microsoft-*")) {
            $parts[$i] = Get-Label $State $parts[$i] $prefix
        }
    }
    return $parts -join ""
}

function ConvertTo-AnonymousMessage {
    param([hashtable]$State, [string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $Value }
    $text = [regex]::Replace($Value, "(?i)/subscriptions/[^\s'"",;)]+", { param($match) ConvertTo-AnonymousId $State $match.Value })
    if ($State.Phrases) { $text = $State.Phrases.Replace($text, { param($match) $State.Labels[$match.Value.ToLowerInvariant()] }) }
    $text = [regex]::Replace($text, "\w[\w.-]*\w", { param($match)
        $key = $match.Value.ToLowerInvariant()
        if ($key.Length -ge 4 -and $State.Labels.ContainsKey($key)) { $State.Labels[$key] } else { $match.Value } })
    $text = [regex]::Replace($text, "[\w.+-]+@[\w-]+(\.[\w-]+)+", "account")
    $text = [regex]::Replace($text, $script:guidPattern, { param($match)
        if ($match.Value -in $State.Labels.Values) { $match.Value } else { Get-Label $State $match.Value "guid" } })
    return [regex]::Replace($text, "\b\d{1,3}(\.\d{1,3}){3}\b", { param($match) Get-Label $State $match.Value "address" })
}

function ConvertTo-AnonymousNode {
    param([hashtable]$State, $Node, [string]$Property, [string]$List, [int]$Pass)

    if ($null -eq $Node -or $Node -is [ValueType]) { return $Node }
    if ($Node -is [string]) {
        if ($Pass -eq 1) { return ConvertTo-AnonymousText $State $Node $Property $List }
        if ($Property -in $script:textProperties) { return ConvertTo-AnonymousMessage $State $Node }
        return $Node
    }
    if ($Node -is [pscustomobject]) {
        $result = [ordered]@{}
        foreach ($item in $Node.PSObject.Properties) {
            if ($item.Name -in $script:removedProperties) { continue }
            $name = $item.Name
            if ($name -in "Before", "After" -and $item.Value -is [string]) { $name = [string]$Node.Field }
            $result[$item.Name] = ConvertTo-AnonymousNode $State $item.Value $name $List $Pass
        }
        return [pscustomobject]$result
    }
    if ($Node -is [System.Collections.IEnumerable]) {
        $items = New-Object System.Collections.Generic.List[object]
        foreach ($item in $Node) { $items.Add((ConvertTo-AnonymousNode $State $item $Property $Property $Pass)) }
        return , $items.ToArray()
    }
    return ""
}

function ConvertTo-AnonymousReport {
    param([Parameter(Mandatory = $true)]$Report)

    $state = @{ Labels = @{}; Counters = @{}; Phrases = $null }
    $first = ConvertTo-AnonymousNode $state $Report "" "" 1
    # Names with spaces need a pattern, with the longest first. The others are looked up word by word.
    $phrases = @($state.Labels.Keys | Where-Object { $_.Length -ge 4 -and $_ -notmatch "^\w[\w.-]*\w$" } | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) })
    if ($phrases.Count -gt 0) { $state.Phrases = [regex]::new("(?<![\w-])(" + ($phrases -join "|") + ")(?![\w-])", "IgnoreCase") }
    $second = ConvertTo-AnonymousNode $state $first "" "" 2
    $second.metadata | Add-Member -NotePropertyName Anonymized -NotePropertyValue $true
    return $second
}
#endregion Anonymize

#region HTML assets
function Write-HtmlAssets {
    param(
        [Parameter(Mandatory = $true)][string]$AssetsPath,
        [Parameter(Mandatory = $true)][string]$DataPath,
        [Parameter(Mandatory = $true)]$ReportObject
    )

    New-DirectoryIfNeeded -Path $AssetsPath
    New-DirectoryIfNeeded -Path $DataPath

    $css = @'
/* Colors, fonts and corners of the Kutia design system: Kutia Light and Kutia Dark. */
:root {
  color-scheme: light dark;
  --bg: light-dark(#f3f6fc, #090f26);
  --side: light-dark(#e6ecf8, #0f1733);
  --surface: light-dark(#fff, #111a3a);
  --surface-2: light-dark(#eaedf4, #1b2443);
  --text: light-dark(#0b1238, #dce4f7);
  --muted: light-dark(#536179, #93a1c4);
  --line: light-dark(#d3d6e1, #292f45);
  --control: light-dark(#7d8399, #6b7594);
  --edge: light-dark(#9b9fb2, #5b6480);
  --accent: light-dark(#0957f5, #4d9dff);
  --accent-text: light-dark(#063dac, #94c4ff);
  --good: light-dark(#0b8a6a, #4fd1a5);
  --warn: light-dark(#b76e00, #f5b53d);
  --bad: light-dark(#b3261e, #faa3a3);
  --purple: light-dark(#6b3fd4, #a88dff);
  --cyan: light-dark(#0b7f95, #4cc9de);
  --good-text: light-dark(#09623e, #7be2bd);
  --warn-text: light-dark(#805000, #fcd571);
  --purple-text: light-dark(#5b2fc4, #c4b0ff);
  --shadow: 0 1px 2px light-dark(rgb(11 18 56 / .08), transparent), 0 1px 6px light-dark(rgb(11 18 56 / .04), transparent);
  --mono: "JetBrains Mono", ui-monospace, "Cascadia Mono", Consolas, Menlo, monospace;
}
:root:has(> head > meta[name="color-scheme"][content="light"]) { color-scheme: light; }
:root:has(> head > meta[name="color-scheme"][content="dark"]) { color-scheme: dark; }
* { box-sizing: border-box; }
body { margin: 0; font: 400 14px/1.5 Poppins, "Segoe UI", system-ui, sans-serif; color: var(--text); background: var(--bg); }
button, input, select { font: inherit; color: inherit; }
button { cursor: pointer; }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
.icon { flex: none; fill: none; stroke: currentColor; stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }
.sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }

.layout { display: grid; grid-template-columns: 248px minmax(0, 1fr); min-height: 100vh; }
.sidebar { position: sticky; top: 0; height: 100vh; overflow-y: auto; display: flex; flex-direction: column; background: var(--side); border-right: 1px solid var(--line); }
.brand-wrap { display: flex; align-items: center; gap: 11px; padding: 18px 16px; }
.brand-wrap > svg { flex: none; }
.brand { font-weight: 600; line-height: 1.25; }
.brand-sub { font-size: 12px; color: var(--muted); }
.nav-toggle { display: none; margin-left: auto; padding: 8px; border: 1px solid var(--line); border-radius: 7px; background: var(--surface); }
.nav-toggle svg { display: block; }
.nav-category { margin: 16px 16px 4px; font-size: 12px; font-weight: 600; color: var(--muted); }
.nav a { display: flex; align-items: center; gap: 10px; padding: 8px 14px; border-left: 2px solid transparent; font-size: 13px; font-weight: 500; color: var(--muted); text-decoration: none; }
.nav a:hover { color: var(--text); background: color-mix(in srgb, var(--accent) 7%, transparent); }
.nav a.active { color: var(--accent-text); background: color-mix(in srgb, var(--accent) 13%, transparent); border-left-color: var(--accent); font-weight: 600; }
.sidebar-footer { margin-top: auto; padding: 16px; font-size: 12px; color: var(--muted); }
.sidebar-footer p { margin: 8px 0 0; }

.main { min-width: 0; padding: 26px clamp(16px, 3vw, 34px) 34px; }
.header { display: flex; align-items: flex-start; justify-content: space-between; gap: 20px; margin-bottom: 22px; }
h1 { margin: 0 0 4px; font-size: 25px; font-weight: 600; letter-spacing: -.02em; line-height: 1.25; }
.lead { margin: 0; max-width: 78ch; color: var(--muted); }
.theme-btn { flex: none; display: inline-flex; padding: 8px; border: 0; border-radius: 7px; background: none; color: var(--muted); }
.theme-btn:hover { background: var(--surface-2); color: var(--text); }
.on-dark { display: none; }
@media (prefers-color-scheme: dark) { .on-dark { display: block; } .on-light { display: none; } }
:root:has(> head > meta[content="light"]) .on-light, :root:has(> head > meta[content="dark"]) .on-dark { display: block; }
:root:has(> head > meta[content="light"]) .on-dark, :root:has(> head > meta[content="dark"]) .on-light { display: none; }

.grid { display: grid; gap: 14px; }
.grid-2 { grid-template-columns: repeat(2, minmax(0, 1fr)); }
.grid-4 { grid-template-columns: repeat(4, minmax(0, 1fr)); }
.section { margin-top: 14px; }
.card { min-width: 0; padding: 18px; background: var(--surface); border: 1px solid var(--line); border-radius: 10px; box-shadow: var(--shadow); }
.card h2 { margin: 0 0 14px; font-size: 15px; font-weight: 600; }
.kpi { display: flex; justify-content: space-between; gap: 12px; }
.kpi .label { font-size: 13px; color: var(--muted); }
.kpi .value { margin-top: 4px; font-size: 28px; font-weight: 600; letter-spacing: -.02em; line-height: 1.2; }
.kpi .hint { margin-top: 4px; font-size: 12px; color: var(--muted); }
.dot { flex: none; width: 10px; height: 10px; margin-top: 5px; border-radius: 50%; background: var(--accent); }
.dot.good { background: var(--good); } .dot.warn { background: var(--warn); } .dot.bad { background: var(--bad); } .dot.purple { background: var(--purple); }
.small { font-size: 12px; color: var(--muted); }
.notice { padding: 12px 16px; border-radius: 10px; background: color-mix(in srgb, var(--warn) 14%, var(--surface)); color: var(--warn-text); }
.footer { margin-top: 28px; font-size: 12px; color: var(--muted); }

input, select { width: 100%; min-height: 38px; padding: 7px 11px; border: 1px solid var(--control); border-radius: 7px; background: var(--surface); }
input::placeholder { color: var(--muted); opacity: 1; }
input[type="checkbox"] { width: 16px; min-height: 0; height: 16px; margin: 0; accent-color: var(--accent); }
.button { padding: 7px 12px; border: 1px solid var(--control); border-radius: 7px; background: var(--surface); font-weight: 500; }
.button:hover { border-color: var(--accent); color: var(--accent-text); }
.toolbar { display: grid; grid-template-columns: minmax(220px, 1.4fr) repeat(auto-fit, minmax(170px, .8fr)); gap: 10px; margin-bottom: 14px; }
.multi-select { position: relative; min-width: 0; }
.multi-button { width: 100%; min-height: 38px; display: flex; align-items: center; gap: 8px; padding: 7px 11px; border: 1px solid var(--control); border-radius: 7px; background: var(--surface); text-align: left; }
.multi-select.open .multi-button { border-color: var(--accent); }
.multi-title { flex: 1; min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
.multi-count { font-size: 12px; color: var(--muted); }
.multi-button svg { color: var(--muted); }
.multi-menu { position: absolute; z-index: 20; top: calc(100% + 6px); left: 0; display: none; width: min(320px, 90vw); max-height: 380px; overflow: auto; padding: 10px; border: 1px solid var(--line); border-radius: 10px; background: var(--surface); box-shadow: 0 10px 30px rgb(11 18 56 / .2); }
.multi-select.open .multi-menu { display: block; }
.multi-search { margin-bottom: 6px; }
.multi-option { display: flex; align-items: center; gap: 9px; padding: 7px 6px; border-radius: 6px; font-size: 13px; cursor: pointer; }
.multi-option:hover { background: var(--surface-2); }
.multi-option span { overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
.multi-actions { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; margin-top: 8px; padding-top: 10px; border-top: 1px solid var(--line); }

.table-count { font-size: 12px; color: var(--muted); }
.table-wrap { max-height: 72vh; margin-top: 8px; overflow: auto; border: 1px solid var(--line); border-radius: 10px; background: var(--surface); }
table { width: 100%; border-collapse: separate; border-spacing: 0; font-size: 13px; }
th, td { padding: 9px 13px; border-bottom: 1px solid var(--line); text-align: left; vertical-align: top; }
th { position: sticky; top: 0; z-index: 1; background: var(--surface-2); font-size: 12px; font-weight: 600; white-space: nowrap; }
tbody tr:last-child td { border-bottom: 0; }
tbody tr:hover td { background: color-mix(in srgb, var(--accent) 6%, transparent); }
.mono { font-family: var(--mono); font-size: 12px; }
td.short, td .mono { white-space: nowrap; }
.pill { display: inline-flex; margin: 1px 3px 1px 0; padding: 1px 8px; border-radius: 20px; font-size: 12px; font-weight: 500; white-space: nowrap; background: var(--surface-2); }
.pill.good { background: color-mix(in srgb, var(--good) 16%, transparent); color: var(--good-text); }
.pill.warn { background: color-mix(in srgb, var(--warn) 18%, transparent); color: var(--warn-text); }
.pill.bad { background: color-mix(in srgb, var(--bad) 14%, transparent); color: var(--bad); }
.pill.info { background: color-mix(in srgb, var(--accent) 13%, transparent); color: var(--accent-text); }
.pill.purple { background: color-mix(in srgb, var(--purple) 15%, transparent); color: var(--purple-text); }

.bar-list { display: grid; gap: 10px; }
.bar-row { display: grid; grid-template-columns: minmax(0, 1.1fr) minmax(0, 1.2fr) 64px; gap: 12px; align-items: center; font-size: 13px; }
.bar-label { overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
.bar-track { height: 8px; border-radius: 4px; background: var(--surface-2); }
.bar-fill { height: 100%; border-radius: 4px; background: var(--accent); }
.bar-value { text-align: right; font-weight: 600; white-space: nowrap; }
.chart-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 14px; }
.chart-card { display: grid; grid-template-columns: 96px 1fr; gap: 16px; align-items: center; }
.donut { position: relative; display: grid; place-items: center; width: 96px; height: 96px; border-radius: 50%; --ring: var(--accent); background: conic-gradient(var(--ring) var(--angle), var(--surface-2) 0); }
.donut.good { --ring: var(--good); } .donut.warn { --ring: var(--warn); } .donut.bad { --ring: var(--bad); }
.donut::after { content: ""; position: absolute; inset: 11px; border-radius: 50%; background: var(--surface); }
.donut span { position: relative; z-index: 1; font-size: 17px; font-weight: 600; }
.chart-title { font-weight: 600; }
.chart-sub { margin-top: 2px; font-size: 12px; color: var(--muted); }
.legend { display: flex; flex-wrap: wrap; gap: 4px 16px; margin-top: 10px; font-size: 12px; color: var(--muted); }
.chart-card .legend { margin-top: 6px; color: var(--text); font-weight: 500; }
.legend-item { display: inline-flex; align-items: center; gap: 6px; }
.legend-dot { width: 9px; height: 9px; border-radius: 50%; }

.topology-layout { display: grid; grid-template-columns: minmax(0, 1fr) 320px; gap: 14px; align-items: start; }
.topology-controls { display: grid; grid-template-columns: 1.3fr repeat(4, minmax(140px, .65fr)); gap: 10px; }
.topology-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 14px; margin: 12px 0 8px; }
.topology-actions label { display: inline-flex; align-items: center; gap: 8px; }
.topology-canvas-wrap { position: relative; height: 70vh; min-height: 520px; overflow: auto; border: 1px solid var(--line); border-radius: 10px; background: var(--bg); }
.topology-canvas { position: relative; min-width: 1060px; min-height: 518px; }
.topology-svg { position: absolute; inset: 0; width: 100%; height: 100%; pointer-events: none; }
.topology-edge { fill: none; stroke: var(--edge); stroke-width: 1.5; }
.topology-edge.dce { stroke: var(--cyan); stroke-dasharray: 7 5; }
.topology-node { position: absolute; width: 235px; min-height: 58px; padding: 9px 11px; text-align: left; border: 1px solid var(--line); border-left: 3px solid var(--accent); border-radius: 8px; background: var(--surface); box-shadow: var(--shadow); }
.topology-node:hover, .topology-node.selected { border-color: var(--accent); }
.topology-node.selected { box-shadow: 0 0 0 2px var(--accent); }
.topology-node-title { display: flex; align-items: center; gap: 7px; font-size: 13px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.topology-node-meta { display: block; margin-top: 2px; font-size: 12px; color: var(--muted); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.node-icon { padding: 0 5px; border-radius: 4px; font-size: 11px; font-weight: 600; background: var(--surface-2); color: var(--muted); }
.node-machine { border-left-color: var(--good); } .node-machine.ama-no-dcr { border-left-color: var(--warn); } .node-machine.no-ama, .node-orphan { border-left-color: var(--bad); }
.node-dcr:not(.node-orphan) { border-left-color: var(--purple); } .node-dce { border-left-color: var(--cyan); }
.topology-column-label { position: absolute; top: 18px; font-size: 13px; font-weight: 600; }
.topology-details { position: sticky; top: 20px; }
.topology-details dl { margin: 0; }
.topology-details dt { font-size: 12px; color: var(--muted); }
.topology-details dd { margin: 0 0 10px; font-size: 13px; overflow-wrap: anywhere; }
.topology-empty { display: grid; place-items: center; min-height: 360px; padding: 40px; text-align: center; }

@media (max-width: 1300px) { .topology-layout, .chart-grid { grid-template-columns: 1fr; } .topology-details { position: static; } .grid-4 { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
@media (max-width: 1000px) { .grid-2, .topology-controls { grid-template-columns: 1fr; } }
@media (max-width: 760px) {
  .layout { grid-template-columns: minmax(0, 1fr); align-content: start; }
  .sidebar { position: static; height: auto; border-right: 0; border-bottom: 1px solid var(--line); }
  .nav-toggle { display: block; }
  .sidebar:not(.open) .nav, .sidebar:not(.open) .sidebar-footer { display: none; }
  .toolbar { grid-template-columns: 1fr; }
  .grid-4 { grid-template-columns: 1fr; }
}
@media print { .sidebar, .toolbar, .theme-btn { display: none; } .layout { display: block; } .table-wrap { max-height: none; } }
'@

    $js = @'
(function () {
  const data = window.AzureObsReport || {};
  const page = document.body.dataset.page || 'overview';

  const state = { rows: [], columns: [] };
  const FILTER_LABELS = {
    SubscriptionName: 'Subscription', ResourceGroup: 'Resource Group', ResourceType: 'Type', CoverageStatus: 'Status', DestinationTypes: 'Destination',
    CategoryType: 'Category Type', TargetResourceType: 'Target Type', AssociationKind: 'Kind', DataCollectionRuleName: 'DCR', HasAMA: 'AMA',
    HasDcrAssociation: 'DCR', HasDceAssociation: 'DCE', WorkspaceName: 'Workspace', Sku: 'SKU', WorkspaceBased: 'Workspace Based'
  };

  function byId(id) { return document.getElementById(id); }
  function val(v) { return v === null || v === undefined || v === '' ? '' : String(v); }
  function pct(num, den) { return den ? Math.round((num / den) * 10000) / 100 : 0; }
  function uniq(arr) { return [...new Set((arr || []).filter(x => x !== null && x !== undefined && x !== '').map(String))].sort((a,b) => a.localeCompare(b)); }
  function countBy(rows, field) {
    const m = new Map();
    (rows || []).forEach(r => { const k = val(r[field]) || '(blank)'; m.set(k, (m.get(k) || 0) + 1); });
    return [...m.entries()].map(([name, count]) => ({ name, count })).sort((a,b) => b.count - a.count || a.name.localeCompare(b.name));
  }
  function htmlEscape(s) {
    return val(s).replace(/[&<>'"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;',"'":'&#39;','"':'&quot;'}[c]));
  }
  function pill(text, kind) { return `<span class="pill ${kind || ''}">${htmlEscape(text)}</span>`; }
  function boolPill(v) { return v ? pill('Yes', 'good') : pill('No', 'bad'); }
  function splitPills(value, kind) {
    const items = Array.isArray(value) ? value : val(value).split(/;|,/).map(x => x.trim()).filter(Boolean);
    if (!items.length) return '<span class="small">-</span>';
    return items.slice(0, 14).map(x => pill(x, kind)).join(' ') + (items.length > 14 ? pill(`+${items.length - 14}`, 'info') : '');
  }
  function setActiveNav() {
    document.querySelectorAll('.nav a').forEach(a => {
      if (a.getAttribute('href') === (page === 'overview' ? 'index.html' : `${page}.html`)) {
        a.classList.add('active');
        a.setAttribute('aria-current', 'page');
      }
    });
    const toggle = document.querySelector('.nav-toggle');
    toggle.addEventListener('click', () => {
      toggle.setAttribute('aria-expanded', String(document.querySelector('.sidebar').classList.toggle('open')));
    });
  }
  function summary() {
    const rows = data.resourcesCoverage || [];
    const eligible = rows.filter(r => r.CoverageEligible === true || r.CoverageEligible === 'True');
    const configured = eligible.filter(r => Number(r.DiagnosticSettingCount || 0) > 0);
    const subs = data.subscriptions || [];
    const workspaces = data.workspaces || [];
    const appInsights = data.appInsights || [];
    const vmAgents = data.vmAgents || [];
    const vmTotal = vmAgents.length;
    const vmAma = vmAgents.filter(v => v.HasAMA === true || v.HasAMA === 'True').length;
    const vmDcra = vmAgents.filter(v => v.HasDcrAssociation === true || v.HasDcrAssociation === 'True').length;
    const vmDce = vmAgents.filter(v => v.HasDceAssociation === true || v.HasDceAssociation === 'True').length;
    return { rows, eligible, configured, subs, workspaces, appInsights, vmAgents, vmTotal, vmAma, vmDcra, vmDce };
  }
  function renderKpis(el, items) {
    el.innerHTML = `<div class="grid grid-4">${items.map(i => `<div class="card kpi"><div><div class="label">${htmlEscape(i.label)}</div><div class="value">${htmlEscape(i.value)}</div><div class="hint">${htmlEscape(i.hint || '')}</div></div><span class="dot ${i.kind || 'info'}"></span></div>`).join('')}</div>`;
  }
  function renderBars(el, items, valueField, labelField, max, suffix) {
    const safeMax = max || Math.max(...items.map(i => Number(i[valueField] || 0)), 1);
    el.innerHTML = `<div class="bar-list">${items.map(i => {
      const v = Number(i[valueField] || 0);
      const w = Math.min(100, Math.round((v / safeMax) * 10000) / 100);
      return `<div class="bar-row"><div class="bar-label" title="${htmlEscape(i[labelField])}">${htmlEscape(i[labelField])}</div><div class="bar-track"><div class="bar-fill" style="width:${w}%"></div></div><div class="bar-value">${htmlEscape(v)}${suffix || ''}</div></div>`;
    }).join('')}</div>`;
  }
  function healthKind(percent) { return percent >= 90 ? 'good' : (percent >= 60 ? 'warn' : 'bad'); }
  function renderDonut(label, value, total, subtitle) {
    const percent = pct(value, total);
    const angle = Math.max(0, Math.min(360, Math.round(percent * 3.6)));
    const kind = healthKind(percent);
    return `<div class="card chart-card"><div class="donut ${kind}" style="--angle:${angle}deg"><span>${percent}%</span></div><div><div class="chart-title">${htmlEscape(label)}</div><div class="chart-sub">${htmlEscape(subtitle || `${value}/${total}`)}</div><div class="legend"><span class="legend-item">${htmlEscape(value)} of ${htmlEscape(total)}</span></div></div></div>`;
  }
  function renderDashboardCharts(container, charts) {
    const wrap = document.createElement('div');
    wrap.className = 'chart-grid section';
    wrap.innerHTML = charts.join('');
    container.appendChild(wrap);
  }
  function normalizeCell(row, col) {
    const raw = typeof col.value === 'function' ? col.value(row) : row[col.field];
    if (col.type === 'bool') return boolPill(raw === true || raw === 'True');
    if (col.type === 'boolBad') return raw === true || raw === 'True' ? pill('Yes', 'warn') : pill('No');
    if (col.type === 'pills') return splitPills(raw, col.kind);
    if (col.type === 'status') {
      const s = val(raw);
      const k = /Missing|Removed|Get|Export/.test(s) ? 'bad' : (/Partial|Changed/.test(s) ? 'warn' : (/Configured|Added|DataCollection/.test(s) ? 'good' : ''));
      return pill(s || '-', k);
    }
    if (col.type === 'mono') return `<span class="mono">${htmlEscape(raw)}</span>`;
    return htmlEscape(raw);
  }
  function getFilterTokens(row, field) {
    const raw = row ? row[field] : '';
    if (Array.isArray(raw)) {
      return raw.map(x => val(x)).filter(Boolean);
    }
    const value = val(raw);
    if (!value) return [];
    if (value.includes(';') || value.includes(',')) {
      return value.split(/;|,/).map(x => x.trim()).filter(Boolean);
    }
    return [value];
  }
  function createMultiSelect(field, label, values) {
    const safeField = htmlEscape(field);
    const safeLabel = htmlEscape(label);
    const options = (values || []).map(v => {
      const safeValue = htmlEscape(v);
      return `<label class="multi-option" data-option-text="${htmlEscape(String(v).toLowerCase())}" title="${safeValue}">
        <input type="checkbox" value="${safeValue}" />
        <span>${safeValue}</span>
      </label>`;
    }).join('');
    return `<div class="multi-select" data-filter-field="${safeField}">
      <button class="multi-button" type="button" aria-haspopup="true" aria-expanded="false">
        <span class="multi-title">${safeLabel}</span>
        <span class="multi-count">All</span>
        <svg class="icon" viewBox="0 0 24 24" width="14" height="14" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>
      </button>
      <div class="multi-menu">
        <input class="multi-search" type="search" placeholder="Search" aria-label="Search ${safeLabel}" />
        <div class="multi-options">${options || '<div class="small">No values found</div>'}</div>
        <div class="multi-actions">
          <button class="button" type="button" data-multi-action="all">Select all</button>
          <button class="button" type="button" data-multi-action="clear">Clear</button>
        </div>
      </div>
    </div>`;
  }
  function getMultiSelected(component) {
    return [...component.querySelectorAll('input[type="checkbox"]:checked')].map(cb => cb.value);
  }
  function updateMultiSelect(component) {
    const selected = getMultiSelected(component);
    const count = component.querySelector('.multi-count');
    const button = component.querySelector('.multi-button');
    if (count) count.textContent = selected.length ? String(selected.length) : 'All';
    if (button) button.setAttribute('aria-expanded', component.classList.contains('open') ? 'true' : 'false');
  }
  function bindMultiSelects(container, onChange) {
    container.querySelectorAll('.multi-select').forEach(component => {
      const button = component.querySelector('.multi-button');
      const search = component.querySelector('.multi-search');
      button.addEventListener('click', e => {
        e.stopPropagation();
        container.querySelectorAll('.multi-select.open').forEach(other => {
          if (other !== component) {
            other.classList.remove('open');
            updateMultiSelect(other);
          }
        });
        component.classList.toggle('open');
        updateMultiSelect(component);
      });
      component.querySelector('.multi-menu').addEventListener('click', e => e.stopPropagation());
      component.querySelectorAll('input[type="checkbox"]').forEach(cb => {
        cb.addEventListener('change', () => {
          updateMultiSelect(component);
          onChange();
        });
      });
      if (search) {
        search.addEventListener('input', () => {
          const q = search.value.trim().toLowerCase();
          component.querySelectorAll('.multi-option').forEach(option => {
            option.style.display = !q || option.dataset.optionText.includes(q) ? '' : 'none';
          });
        });
      }
      component.querySelectorAll('[data-multi-action]').forEach(action => {
        action.addEventListener('click', () => {
          const check = action.dataset.multiAction === 'all';
          component.querySelectorAll('input[type="checkbox"]').forEach(cb => { cb.checked = check; });
          updateMultiSelect(component);
          onChange();
        });
      });
      updateMultiSelect(component);
    });
  }
  document.addEventListener('click', () => {
    document.querySelectorAll('.multi-select.open').forEach(component => {
      component.classList.remove('open');
      updateMultiSelect(component);
    });
  });
  function renderTable(container, rows, columns, options) {
    options = options || {};
    state.rows = rows || [];
    state.columns = columns || [];
    const id = options.id || 'table';
    const filterFields = options.filterFields || ['SubscriptionName', 'ResourceGroup', 'ResourceType', 'CoverageStatus'];
    const filterControls = filterFields.map(f => {
      const values = uniq((rows || []).flatMap(r => getFilterTokens(r, f)));
      const label = options.filterLabels && options.filterLabels[f] ? options.filterLabels[f] : (FILTER_LABELS[f] || f);
      return createMultiSelect(f, label, values);
    }).join('');
    container.innerHTML = `
      <div class="toolbar">
        <input data-search="${id}" type="search" placeholder="Search all columns" aria-label="Search all columns" />
        ${filterControls}
      </div>
      <div class="table-count" id="${id}-count" role="status"></div>
      <div class="table-wrap" tabindex="0"><table id="${id}"><thead><tr>${columns.map(c => `<th>${htmlEscape(c.label)}</th>`).join('')}</tr></thead><tbody></tbody></table></div>`;

    const draw = () => {
      const q = (container.querySelector(`[data-search="${id}"]`).value || '').toLowerCase();
      const activeFilters = [...container.querySelectorAll('.multi-select[data-filter-field]')].map(component => ({
        field: component.dataset.filterField,
        values: getMultiSelected(component)
      })).filter(x => x.values.length > 0);
      let filtered = (rows || []).filter(r => {
        const blob = JSON.stringify(r).toLowerCase();
        if (q && !blob.includes(q)) return false;
        for (const f of activeFilters) {
          const rowValues = getFilterTokens(r, f.field);
          if (!rowValues.some(v => f.values.includes(v))) return false;
        }
        return true;
      });
      const maxRows = options.maxRows || 1500;
      const renderRows = filtered.slice(0, maxRows);
      const tbody = container.querySelector('tbody');
      tbody.innerHTML = renderRows.map(r => `<tr>${columns.map(c => `<td${c.type !== 'pills' && val(r[c.field]).length < 40 ? ' class="short"' : ''}>${normalizeCell(r, c)}</td>`).join('')}</tr>`).join('');
      byId(`${id}-count`).textContent = `${filtered.length.toLocaleString('en-US')} records` + (filtered.length > maxRows ? ` | showing the first ${maxRows.toLocaleString('en-US')}` : '');
    };
    container.querySelector(`[data-search="${id}"]`).addEventListener('input', draw);
    bindMultiSelects(container, draw);
    draw();
  }

  function layout(title, lead) {
    setActiveNav();
    byId('page-title').textContent = title;
    byId('page-lead').textContent = lead;
    byId('generated').textContent = data.metadata && data.metadata.GeneratedAtLocal ? data.metadata.GeneratedAtLocal : '';
  }
  function renderOverview() {
    layout('Overview', 'How much of the environment is monitored, and where the gaps are.');
    const s = summary();
    renderKpis(byId('content'), [
      { label: 'Diagnostic Settings Coverage', value: `${pct(s.configured.length, s.eligible.length)}%`, hint: `${s.configured.length}/${s.eligible.length} eligible resources`, kind: pct(s.configured.length, s.eligible.length) >= 90 ? 'good' : 'warn' },
      { label: 'Evaluated subscriptions', value: s.subs.length, hint: `${s.rows.length} inventoried resources`, kind: 'info' },
      { label: 'Log Analytics Workspaces', value: s.workspaces.length, hint: `${(data.workspaceTables || []).length} collected tables`, kind: 'purple' },
      { label: 'VM/Arc with AMA', value: `${pct(s.vmAma, s.vmTotal)}%`, hint: `${s.vmAma}/${s.vmTotal} machines`, kind: pct(s.vmAma, s.vmTotal) >= 90 ? 'good' : 'warn' }
    ]);
    renderDashboardCharts(byId('content'), [
      renderDonut('Diagnostic Settings', s.configured.length, s.eligible.length, 'Coverage of eligible resources with at least one Diagnostic Setting'),
      renderDonut('Azure Monitor Agent', s.vmAma, s.vmTotal, 'Azure VM/Arc machines with detected AMA extension'),
      renderDonut('DCR per machine', s.vmDcra, s.vmTotal, 'Azure VM/Arc machines with a Data Collection Rule association')
    ]);
    const below = document.createElement('div');
    below.className = 'grid grid-2 section';
    byId('content').appendChild(below);

    const subCard = document.createElement('div'); subCard.className = 'card'; subCard.innerHTML = '<h2>Coverage by subscription</h2><div id="subbars"></div>';
    const typeCard = document.createElement('div'); typeCard.className = 'card'; typeCard.innerHTML = '<h2>Top resource types without Diagnostic Settings</h2><div id="typebars"></div>';
    below.appendChild(subCard); below.appendChild(typeCard);

    const bySub = (data.subscriptionCoverage || []).slice().sort((a,b) => Number(a.CoveragePercent || 0) - Number(b.CoveragePercent || 0)).slice(0, 20).map(x => ({ name: `${x.SubscriptionName} (${x.CoveragePercent}%)`, count: Number(x.EligibleResources || 0) - Number(x.ConfiguredResources || 0) }));
    renderBars(byId('subbars'), bySub, 'count', 'name', Math.max(...bySub.map(x => x.count), 1), ' gaps');
    const missing = s.eligible.filter(r => Number(r.DiagnosticSettingCount || 0) === 0);
    renderBars(byId('typebars'), countBy(missing, 'ResourceType').slice(0, 20), 'count', 'name');

    const destCard = document.createElement('div'); destCard.className = 'card section'; destCard.innerHTML = '<h2>Diagnostic Settings destinations</h2><div id="destbars"></div>';
    byId('content').appendChild(destCard);
    renderBars(byId('destbars'), countBy(data.diagnosticDestinations || [], 'DestinationType'), 'count', 'name');
  }
  function renderChanges() {
    const c = data.comparison;
    layout('Changes', c ? `Since the report of ${c.PreviousGeneratedAt}` : 'What was added, removed or changed since an earlier report.');
    if (!c) {
      byId('content').innerHTML = '<div class="card"><h2>There is no earlier report to compare with</h2><p>Keep the folder of this report. Next time, run the script with <span class="mono">-CompareWith</span> and that folder.</p></div>';
      return;
    }
    const kpi = (label, field, suffix, moreIsBetter) => {
      const now = Number(c.After[field]), diff = Math.round((now - Number(c.Before[field])) * 100) / 100;
      const kind = !diff || moreIsBetter === undefined ? 'info' : ((diff > 0) === moreIsBetter ? 'good' : 'bad');
      return { label, value: `${now}${suffix}`, hint: diff ? `${diff > 0 ? '+' : '\u2212'}${Math.abs(diff)}${suffix ? ' points' : ''}` : 'No change', kind };
    };
    const kpis = document.createElement('div'), table = document.createElement('div');
    table.className = 'section';
    byId('content').append(kpis, table);
    renderKpis(kpis, [
      kpi('Diagnostic settings coverage', 'CoveragePercent', '%', true),
      kpi('Resources without settings', 'WithoutSettings', '', false),
      kpi('Machines with the current agent', 'AgentPercent', '%', true),
      kpi('Machines with a collection rule', 'RulePercent', '%', true)
    ]);
    if (!c.SameSubscriptions) {
      kpis.insertAdjacentHTML('beforeend', '<div class="notice section">The two reports do not cover the same subscriptions. Resources of a subscription that is only in one of them appear as added or removed.</div>');
    }
    renderTable(table, c.Changes || [], [
      { label: 'Change', field: 'Change', type: 'status' },
      { label: 'Area', field: 'Area' },
      { label: 'Name', field: 'ResourceName' },
      { label: 'What', field: 'Setting' },
      { label: 'Before', field: 'Before' },
      { label: 'Now', field: 'After' },
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Type', field: 'ResourceType' },
      { label: 'Resource Id', field: 'ResourceId', type: 'mono' }
    ], { id: 'changes', filterFields: ['Change', 'Area', 'Setting', 'SubscriptionName'], filterLabels: { Setting: 'What' } });
  }
  function renderResources() {
    layout('Resources', 'Every resource, and whether it has a diagnostic setting.');
    renderTable(byId('content'), data.resourcesCoverage || [], [
      { label: 'Status', field: 'CoverageStatus', type: 'status' },
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Resource', field: 'ResourceName' },
      { label: 'Type', field: 'ResourceType' },
      { label: 'Location', field: 'Location' },
      { label: 'Diag Count', field: 'DiagnosticSettingCount' },
      { label: 'Destinations', field: 'DestinationTypes', type: 'pills', kind: 'info' },
      { label: 'Enabled Categories', field: 'EnabledLogCategories', type: 'pills', kind: 'good' },
      { label: 'Missing Categories', field: 'MissingLogCategories', type: 'pills', kind: 'bad' },
      { label: 'Resource Id', field: 'ResourceId', type: 'mono' }
    ], { id: 'resources', filterFields: ['SubscriptionName', 'ResourceGroup', 'ResourceType', 'CoverageStatus'] });
  }
  function renderDiagnostics() {
    layout('Diagnostic settings', 'Each setting, what it sends and where to.');
    renderTable(byId('content'), data.diagnosticSettings || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Resource', field: 'ResourceName' },
      { label: 'Resource Type', field: 'ResourceType' },
      { label: 'Setting', field: 'DiagnosticSettingName' },
      { label: 'Logs', field: 'EnabledLogCategories', type: 'pills', kind: 'good' },
      { label: 'Log Groups', field: 'EnabledLogCategoryGroups', type: 'pills', kind: 'purple' },
      { label: 'Metrics', field: 'EnabledMetricCategories', type: 'pills', kind: 'info' },
      { label: 'Destinations', field: 'DestinationTypes', type: 'pills', kind: 'info' },
      { label: 'Destination Names', field: 'DestinationNames', type: 'pills' },
      { label: 'LA Destination Type', field: 'LogAnalyticsDestinationType' }
    ], { id: 'diagnostics', filterFields: ['SubscriptionName', 'ResourceGroup', 'ResourceType', 'DestinationTypes'] });
  }
  function renderCategories() {
    layout('Log categories', 'The log and metric categories that each resource supports, and the ones that are on.');
    renderTable(byId('content'), data.categoryMatrix || [], [
      { label: 'Enabled', field: 'Enabled', type: 'bool' },
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Resource', field: 'ResourceName' },
      { label: 'Resource Type', field: 'ResourceType' },
      { label: 'Category Type', field: 'CategoryType' },
      { label: 'Category', field: 'CategoryName' },
      { label: 'Enabled By', field: 'EnabledBy', type: 'pills', kind: 'info' },
      { label: 'Resource Id', field: 'ResourceId', type: 'mono' }
    ], { id: 'categories', filterFields: ['SubscriptionName', 'ResourceGroup', 'ResourceType', 'CategoryType', 'Enabled'] });
  }
  function renderDcr() {
    layout('Collection rules', 'Data collection rules (DCR), and the machines and endpoints (DCE) associated with them.');
    const machineCount = (data.vmAgents || []).length;
    const withDcr = (data.vmAgents || []).filter(v => v.HasDcrAssociation === true || v.HasDcrAssociation === 'True').length;
    const withDce = (data.vmAgents || []).filter(v => v.HasDceAssociation === true || v.HasDceAssociation === 'True').length;
    byId('content').innerHTML = '';
    renderDashboardCharts(byId('content'), [
      renderDonut('Machines with DCR', withDcr, machineCount, 'Data Collection Rule association per VM/Arc machine'),
      renderDonut('Machines with DCE', withDce, machineCount, 'Data Collection Endpoint association per VM/Arc machine'),
      renderDonut('Valid DCRAs', (data.dcrAssociations || []).filter(x => x.DataCollectionRuleId || x.DataCollectionEndpointId).length, (data.dcrAssociations || []).length, 'Associations with resolved DCR or DCE target')
    ]);
    const grid = document.createElement('div');
    grid.className = 'grid grid-2 section';
    grid.innerHTML = '<div class="card"><h2>Data Collection Rules</h2><div id="dcrTable"></div></div><div class="card"><h2>Data Collection Rule Associations</h2><div id="dcraTable"></div></div>';
    byId('content').appendChild(grid);
    renderTable(byId('dcrTable'), data.dcrs || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'DCR', field: 'Name' },
      { label: 'Location', field: 'Location' },
      { label: 'Kind', field: 'Kind' },
      { label: 'Destinations', field: 'DestinationSummary', type: 'pills', kind: 'info' },
      { label: 'Data Flows', field: 'DataFlowSummary', type: 'pills', kind: 'purple' },
      { label: 'Id', field: 'Id', type: 'mono' }
    ], { id: 'dcrs', filterFields: ['SubscriptionName', 'ResourceGroup', 'Location', 'Kind'], maxRows: 800 });
    renderTable(byId('dcraTable'), data.dcrAssociations || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Target Resource', field: 'TargetResourceName' },
      { label: 'Target Type', field: 'TargetResourceType' },
      { label: 'Association', field: 'AssociationName' },
      { label: 'Kind', field: 'AssociationKind', type: 'status' },
      { label: 'DCR Name', field: 'DataCollectionRuleName' },
      { label: 'DCE Name', field: 'DataCollectionEndpointName' },
      { label: 'DCR Id', field: 'DataCollectionRuleId', type: 'mono' },
      { label: 'DCE Id', field: 'DataCollectionEndpointId', type: 'mono' },
      { label: 'Target Id', field: 'TargetResourceId', type: 'mono' }
    ], { id: 'dcras', filterFields: ['SubscriptionName', 'TargetResourceType', 'AssociationKind', 'DataCollectionRuleName'], maxRows: 1500 });
  }
  function renderVms() {
    layout('Machines and agents', 'Azure and Arc machines, with the Azure Monitor Agent (AMA), the old agents and the data collection rules (DCR) of each one.');
    const machines = data.vmAgents || [];
    byId('content').innerHTML = '';
    renderDashboardCharts(byId('content'), [
      renderDonut('AMA installed', machines.filter(v => v.HasAMA === true || v.HasAMA === 'True').length, machines.length, 'Machines with the Azure Monitor Agent'),
      renderDonut('DCR associated', machines.filter(v => v.HasDcrAssociation === true || v.HasDcrAssociation === 'True').length, machines.length, 'Machines linked to a data collection rule'),
      renderDonut('DCE associated', machines.filter(v => v.HasDceAssociation === true || v.HasDceAssociation === 'True').length, machines.length, 'Machines linked to a data collection endpoint')
    ]);
    const tableCard = document.createElement('div');
    tableCard.className = 'card section';
    byId('content').appendChild(tableCard);
    renderTable(tableCard, data.vmAgents || [], [
      { label: 'AMA', field: 'HasAMA', type: 'bool' },
      { label: 'Old agents', field: 'HasLegacyAgent', type: 'boolBad' },
      { label: 'DCRA', field: 'HasDcrAssociation', type: 'bool' },
      { label: 'DCE', field: 'HasDceAssociation', type: 'bool' },
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Machine', field: 'Name' },
      { label: 'Type', field: 'ResourceType' },
      { label: 'OS', field: 'OsType' },
      { label: 'Location', field: 'Location' },
      { label: 'AMA Extensions', field: 'AmaExtensions', type: 'pills', kind: 'good' },
      { label: 'AMA State', field: 'AmaProvisioning', type: 'pills', kind: 'info' },
      { label: 'Old Agent Names', field: 'LegacyAgents', type: 'pills', kind: 'warn' },
      { label: 'All Extensions', field: 'Extensions', type: 'pills', kind: 'info' },
      { label: 'DCRs', field: 'DcrNames', type: 'pills', kind: 'purple' },
      { label: 'DCEs', field: 'DceNames', type: 'pills', kind: 'info' },
      { label: 'Id', field: 'Id', type: 'mono' }
    ], { id: 'vms', filterFields: ['SubscriptionName', 'ResourceGroup', 'ResourceType', 'HasAMA', 'HasDcrAssociation', 'HasDceAssociation'] });
  }

  function truthy(v) { return v === true || v === 'True' || v === 'true' || v === 1 || v === '1'; }
  function resourceNameFromId(id) {
    const parts = val(id).split('/').filter(Boolean);
    return parts.length ? parts[parts.length - 1] : '';
  }
  function uniqueKey(prefix, id, fallback) {
    const value = val(id || fallback || '').toLowerCase();
    return `${prefix}:${value || Math.random().toString(36).slice(2)}`;
  }
  function getTopologyModel() {
    const machines = data.vmAgents || [];
    const associations = data.dcrAssociations || [];
    const dcrRows = data.dcrs || [];
    const dcrById = new Map();
    dcrRows.forEach(d => {
      const id = val(d.Id).toLowerCase();
      if (id) dcrById.set(id, d);
    });
    const machineNodes = machines.map(m => ({
      id: uniqueKey('machine', m.Id, `${m.SubscriptionId}/${m.ResourceGroup}/${m.Name}`),
      kind: 'machine',
      label: val(m.Name) || resourceNameFromId(m.Id),
      title: val(m.Name) || resourceNameFromId(m.Id),
      subscription: val(m.SubscriptionName),
      subscriptionId: val(m.SubscriptionId),
      resourceGroup: val(m.ResourceGroup),
      resourceType: val(m.ResourceType),
      resourceId: val(m.Id),
      location: val(m.Location),
      osType: val(m.OsType),
      hasAma: truthy(m.HasAMA),
      hasLegacy: truthy(m.HasLegacyAgent),
      hasDcr: truthy(m.HasDcrAssociation),
      hasDce: truthy(m.HasDceAssociation),
      amaExtensions: val(m.AmaExtensions),
      amaProvisioning: val(m.AmaProvisioning),
      legacyAgents: val(m.LegacyAgents),
      dcrNames: val(m.DcrNames),
      dceNames: val(m.DceNames),
      raw: m
    }));
    const machineByResourceId = new Map(machineNodes.map(n => [n.resourceId.toLowerCase(), n]));
    const dcrNodes = new Map();
    const dceNodes = new Map();
    const edges = [];
    associations.forEach(a => {
      const targetId = val(a.TargetResourceId).toLowerCase();
      const machine = machineByResourceId.get(targetId);
      if (!machine) return;
      const dcrId = val(a.DataCollectionRuleId);
      const dceId = val(a.DataCollectionEndpointId);
      if (dcrId) {
        const key = uniqueKey('dcr', dcrId, a.DataCollectionRuleName);
        if (!dcrNodes.has(key)) {
          const dcr = dcrById.get(dcrId.toLowerCase()) || {};
          dcrNodes.set(key, {
            id: key,
            kind: 'dcr',
            label: val(a.DataCollectionRuleName) || resourceNameFromId(dcrId),
            title: val(a.DataCollectionRuleName) || resourceNameFromId(dcrId),
            subscription: val(a.SubscriptionName) || val(dcr.SubscriptionName) || machine.subscription,
            resourceGroup: val(dcr.ResourceGroup) || val(a.ResourceGroup),
            resourceId: dcrId,
            location: val(dcr.Location),
            dataFlowSummary: val(dcr.DataFlowSummary),
            destinationSummary: val(dcr.DestinationSummary),
            raw: dcr
          });
        }
        edges.push({ from: machine.id, to: key, kind: 'dcr', label: val(a.AssociationName) || 'DCRA', association: a });
      }
      if (dceId) {
        const key = uniqueKey('dce', dceId, a.DataCollectionEndpointName);
        if (!dceNodes.has(key)) {
          dceNodes.set(key, {
            id: key,
            kind: 'dce',
            label: val(a.DataCollectionEndpointName) || resourceNameFromId(dceId),
            title: val(a.DataCollectionEndpointName) || resourceNameFromId(dceId),
            subscription: val(a.SubscriptionName) || machine.subscription,
            resourceGroup: val(a.ResourceGroup),
            resourceId: dceId,
            raw: a
          });
        }
        edges.push({ from: machine.id, to: key, kind: 'dce', label: val(a.AssociationName) || 'DCE', association: a });
      }
    });
    dcrRows.forEach(d => {
      const key = uniqueKey('dcr', d.Id, d.Name);
      if (!dcrNodes.has(key)) {
        dcrNodes.set(key, {
          id: key,
          kind: 'dcr',
          label: val(d.Name) || resourceNameFromId(d.Id),
          title: val(d.Name) || resourceNameFromId(d.Id),
          subscription: val(d.SubscriptionName),
          resourceGroup: val(d.ResourceGroup),
          resourceId: val(d.Id),
          location: val(d.Location),
          dataFlowSummary: val(d.DataFlowSummary),
          destinationSummary: val(d.DestinationSummary),
          orphan: true,
          raw: d
        });
      }
    });
    return { machines: machineNodes, dcrs: [...dcrNodes.values()], dces: [...dceNodes.values()], edges };
  }
  function optionList(values, label) {
    return `<option value="">${htmlEscape(label)}: All</option>${uniq(values).map(v => `<option value="${htmlEscape(v)}">${htmlEscape(v)}</option>`).join('')}`;
  }
  function renderNodeDetails(node) {
    const target = byId('topologyDetails');
    if (!target) return;
    if (!node) {
      target.innerHTML = '<h2>Node details</h2><p class="small">Select a VM, Arc machine, DCR, or DCE node to inspect details.</p>';
      return;
    }
    const rows = [
      ['Type', node.kind === 'machine' ? (node.resourceType.includes('hybridcompute') ? 'Azure Arc Machine' : 'Azure VM') : node.kind.toUpperCase()],
      ['Name', node.title],
      ['Subscription', node.subscription],
      ['Resource Group', node.resourceGroup],
      ['Location', node.location],
      ['Resource Id', node.resourceId]
    ];
    if (node.kind === 'machine') {
      rows.push(['AMA Installed', node.hasAma ? 'Yes' : 'No']);
      rows.push(['DCR Associated', node.hasDcr ? 'Yes' : 'No']);
      rows.push(['DCE Associated', node.hasDce ? 'Yes' : 'No']);
      rows.push(['AMA Extensions', node.amaExtensions || '-']);
      rows.push(['AMA Provisioning', node.amaProvisioning || '-']);
      rows.push(['Legacy Agents', node.legacyAgents || '-']);
      rows.push(['DCRs', node.dcrNames || '-']);
      rows.push(['DCEs', node.dceNames || '-']);
    } else if (node.kind === 'dcr') {
      rows.push(['Data Flows', node.dataFlowSummary || '-']);
      rows.push(['Destinations', node.destinationSummary || '-']);
      rows.push(['Orphan in current filter', node.orphan ? 'Yes' : 'No']);
    }
    target.innerHTML = `<h2>Node details</h2><dl>${rows.map(([k,v]) => `<dt>${htmlEscape(k)}</dt><dd class="${k === 'Resource Id' ? 'mono' : ''}">${htmlEscape(v)}</dd>`).join('')}</dl>`;
  }
  function drawTopology(model) {
    const canvas = byId('topologyCanvas');
    if (!canvas) return;
    const subscriptions = byId('topologySubscription').value;
    const rg = byId('topologyResourceGroup').value;
    const status = byId('topologyStatus').value;
    const kindFilter = byId('topologyKind').value;
    const q = (byId('topologySearch').value || '').toLowerCase();
    const includeOrphans = byId('topologyIncludeOrphans').checked;

    let machines = model.machines.filter(m => {
      if (subscriptions && m.subscription !== subscriptions) return false;
      if (rg && m.resourceGroup !== rg) return false;
      if (kindFilter && kindFilter === 'vm' && m.resourceType.includes('hybridcompute')) return false;
      if (kindFilter && kindFilter === 'arc' && !m.resourceType.includes('hybridcompute')) return false;
      if (status === 'ama-dcr' && !(m.hasAma && m.hasDcr)) return false;
      if (status === 'ama-no-dcr' && !(m.hasAma && !m.hasDcr)) return false;
      if (status === 'no-ama' && m.hasAma) return false;
      const blob = JSON.stringify(m).toLowerCase();
      return !q || blob.includes(q);
    });
    const machineIds = new Set(machines.map(m => m.id));
    const edges = model.edges.filter(e => machineIds.has(e.from));
    const linkedNodeIds = new Set(edges.map(e => e.to));
    let dcrs = model.dcrs.filter(d => linkedNodeIds.has(d.id) || (includeOrphans && (!subscriptions || d.subscription === subscriptions) && (!rg || d.resourceGroup === rg)));
    let dces = model.dces.filter(d => linkedNodeIds.has(d.id));
    const nodes = [...machines, ...dcrs, ...dces];
    const nodeById = new Map(nodes.map(n => [n.id, n]));
    const visibleEdges = edges.filter(e => nodeById.has(e.from) && nodeById.has(e.to));

    const rowGap = 82;
    const topPad = 66;
    const col = { machine: 52, dcr: 414, dce: 776 };
    const height = Math.max(560, topPad + Math.max(machines.length, dcrs.length, dces.length, 1) * rowGap + 80);
    canvas.style.height = `${height}px`;
    const columnNodes = { machine: machines, dcr: dcrs, dce: dces };
    Object.entries(columnNodes).forEach(([kind, arr]) => {
      arr.forEach((n, i) => { n.x = col[kind]; n.y = topPad + i * rowGap; });
    });

    if (!nodes.length) {
      canvas.innerHTML = '<div class="topology-empty"><div><strong>No topology data for the current filter.</strong><br><span class="small">Try another subscription, resource group, or status filter.</span></div></div>';
      byId('topologyCount').textContent = '0 nodes | 0 edges';
      renderNodeDetails(null);
      return;
    }

    const svgLines = visibleEdges.map(e => {
      const a = nodeById.get(e.from), b = nodeById.get(e.to);
      const x1 = a.x + 235, y1 = a.y + 29, x2 = b.x, y2 = b.y + 29;
      const mx = Math.round((x1 + x2) / 2);
      return `<path class="topology-edge ${e.kind}" d="M ${x1} ${y1} C ${mx} ${y1}, ${mx} ${y2}, ${x2} ${y2}" />`;
    }).join('');
    const nodeHtml = nodes.map(n => {
      const isArc = n.resourceType && n.resourceType.includes('hybridcompute');
      const cls = n.kind === 'machine'
        ? `node-machine ${isArc ? 'arc' : ''} ${!n.hasAma ? 'no-ama' : (!n.hasDcr ? 'ama-no-dcr' : '')}`
        : (n.kind === 'dcr' ? `node-dcr ${n.orphan && !linkedNodeIds.has(n.id) ? 'node-orphan' : ''}` : 'node-dce');
      const icon = n.kind === 'machine' ? (isArc ? 'A' : 'VM') : (n.kind === 'dcr' ? 'DCR' : 'DCE');
      const meta = n.kind === 'machine'
        ? `${n.subscription} / ${n.resourceGroup}`
        : `${n.resourceGroup || n.subscription || 'Azure Monitor'}`;
      return `<button type="button" class="topology-node ${cls}" data-node-id="${htmlEscape(n.id)}" style="left:${n.x}px;top:${n.y}px" title="${htmlEscape(n.resourceId)}"><span class="topology-node-title"><span class="node-icon">${htmlEscape(icon)}</span>${htmlEscape(n.label)}</span><span class="topology-node-meta">${htmlEscape(meta)}</span></button>`;
    }).join('');
    canvas.innerHTML = `
      <div class="topology-column-label" style="left:${col.machine}px">VMs / Arc Machines</div>
      <div class="topology-column-label" style="left:${col.dcr}px">Data Collection Rules</div>
      <div class="topology-column-label" style="left:${col.dce}px">Data Collection Endpoints</div>
      <svg class="topology-svg" viewBox="0 0 1060 ${height}" preserveAspectRatio="none">${svgLines}</svg>
      ${nodeHtml}`;
    byId('topologyCount').textContent = `${nodes.length.toLocaleString('en-US')} nodes | ${visibleEdges.length.toLocaleString('en-US')} edges | ${machines.length.toLocaleString('en-US')} machines`;
    canvas.querySelectorAll('.topology-node').forEach(el => {
      el.addEventListener('click', () => {
        canvas.querySelectorAll('.topology-node').forEach(n => n.classList.remove('selected'));
        el.classList.add('selected');
        renderNodeDetails(nodeById.get(el.dataset.nodeId));
      });
    });
    renderNodeDetails(null);
  }
  function renderTopology() {
    layout('Topology', 'From each machine to its data collection rules (DCR) and endpoints (DCE). Select an item to see its details.');
    const model = getTopologyModel();
    byId('content').innerHTML = `
      <div class="grid grid-4">
        <div class="card kpi"><div><div class="label">Machines</div><div class="value">${model.machines.length.toLocaleString('en-US')}</div><div class="hint">Azure VMs and Arc machines</div></div><span class="dot info"></span></div>
        <div class="card kpi"><div><div class="label">With AMA</div><div class="value">${model.machines.filter(m => m.hasAma).length.toLocaleString('en-US')}</div><div class="hint">Azure Monitor Agent detected</div></div><span class="dot good"></span></div>
        <div class="card kpi"><div><div class="label">With DCR</div><div class="value">${model.machines.filter(m => m.hasDcr).length.toLocaleString('en-US')}</div><div class="hint">Machine-level DCRA detected</div></div><span class="dot purple"></span></div>
        <div class="card kpi"><div><div class="label">Topology Edges</div><div class="value">${model.edges.length.toLocaleString('en-US')}</div><div class="hint">VM/Arc to DCR/DCE links</div></div><span class="dot info"></span></div>
      </div>
      <div class="card section">
        <h2>Topology filters</h2>
        <div class="topology-controls">
          <input id="topologySearch" type="search" placeholder="Search machines and rules" aria-label="Search machines and rules" />
          <select id="topologySubscription" aria-label="Subscription">${optionList(model.machines.map(m => m.subscription), 'Subscription')}</select>
          <select id="topologyResourceGroup" aria-label="Resource group">${optionList(model.machines.map(m => m.resourceGroup), 'Resource Group')}</select>
          <select id="topologyKind" aria-label="Machine type"><option value="">Machine Type: All</option><option value="vm">Azure VM only</option><option value="arc">Azure Arc only</option></select>
          <select id="topologyStatus" aria-label="Status"><option value="">Status: All</option><option value="ama-dcr">AMA + DCR</option><option value="ama-no-dcr">AMA without DCR</option><option value="no-ama">No AMA</option></select>
        </div>
        <div class="topology-actions">
          <label class="small"><input id="topologyIncludeOrphans" type="checkbox" /> Include DCRs without machines in current filter</label>
          <button class="button" type="button" id="topologyFit">Back to the start</button>
        </div>
        <div class="small" id="topologyCount"></div>
      </div>
      <div class="topology-layout section">
        <div class="card">
          <h2>VM / Arc to DCR topology</h2>
          <div class="topology-canvas-wrap" id="topologyCanvasWrap"><div class="topology-canvas" id="topologyCanvas"></div></div>
          <div class="legend"><span class="legend-item"><span class="legend-dot" style="background:var(--good)"></span>AMA + DCR</span><span class="legend-item"><span class="legend-dot" style="background:var(--warn)"></span>AMA without DCR</span><span class="legend-item"><span class="legend-dot" style="background:var(--bad)"></span>No AMA / orphan</span><span class="legend-item"><span class="legend-dot" style="background:var(--purple)"></span>DCR</span><span class="legend-item"><span class="legend-dot" style="background:var(--cyan)"></span>DCE</span></div>
        </div>
        <div class="card topology-details" id="topologyDetails"></div>
      </div>
      <div class="card section"><h2>Association records</h2><div id="topologyAssociations"></div></div>`;
    const redraw = () => drawTopology(model);
    ['topologySearch','topologySubscription','topologyResourceGroup','topologyKind','topologyStatus','topologyIncludeOrphans'].forEach(id => byId(id).addEventListener(id === 'topologySearch' ? 'input' : 'change', redraw));
    byId('topologyFit').addEventListener('click', () => { const w = byId('topologyCanvasWrap'); w.scrollTop = 0; w.scrollLeft = 0; });
    redraw();
    renderTable(byId('topologyAssociations'), data.dcrAssociations || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Target Machine', field: 'TargetResourceName' },
      { label: 'Target Type', field: 'TargetResourceType' },
      { label: 'Association', field: 'AssociationName' },
      { label: 'Kind', field: 'AssociationKind', type: 'status' },
      { label: 'DCR', field: 'DataCollectionRuleName' },
      { label: 'DCE', field: 'DataCollectionEndpointName' },
      { label: 'Target Id', field: 'TargetResourceId', type: 'mono' },
      { label: 'DCR Id', field: 'DataCollectionRuleId', type: 'mono' }
    ], { id: 'topology-dcra', filterFields: ['SubscriptionName', 'ResourceGroup', 'TargetResourceType', 'AssociationKind'] });
  }

  function renderWorkspaces() {
    layout('Log Analytics', 'Workspaces, with price tier, retention and public access.');
    byId('content').innerHTML = '<div class="card"><h2>Workspaces</h2><div id="workspaceTable"></div></div><div class="card section"><h2>Log Analytics Tables</h2><div id="workspaceTables"></div></div>';
    renderTable(byId('workspaceTable'), data.workspaces || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Workspace', field: 'Name' },
      { label: 'Location', field: 'Location' },
      { label: 'SKU', field: 'Sku' },
      { label: 'Retention', field: 'RetentionInDays' },
      { label: 'Daily Cap GB', field: 'DailyQuotaGb' },
      { label: 'Public Ingestion', field: 'PublicNetworkAccessForIngestion' },
      { label: 'Public Query', field: 'PublicNetworkAccessForQuery' },
      { label: 'Id', field: 'Id', type: 'mono' }
    ], { id: 'workspaces', filterFields: ['SubscriptionName', 'ResourceGroup', 'Location', 'Sku'] });
    renderTable(byId('workspaceTables'), data.workspaceTables || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Workspace', field: 'WorkspaceName' },
      { label: 'Table', field: 'Name' },
      { label: 'Plan', field: 'Plan' },
      { label: 'Retention', field: 'RetentionInDays' },
      { label: 'Total Retention', field: 'TotalRetentionInDays' },
      { label: 'Archive Retention', field: 'ArchiveRetentionInDays' }
    ], { id: 'tables', filterFields: ['SubscriptionName', 'WorkspaceName', 'Plan'], maxRows: 2000 });
  }
  function renderAppInsights() {
    layout('Application Insights', 'Resources, and the workspace of each one.');
    renderTable(byId('content'), data.appInsights || [], [
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource Group', field: 'ResourceGroup' },
      { label: 'Name', field: 'Name' },
      { label: 'Location', field: 'Location' },
      { label: 'App Type', field: 'ApplicationType' },
      { label: 'Workspace Based', field: 'WorkspaceBased', type: 'bool' },
      { label: 'Workspace', field: 'WorkspaceResourceId', type: 'mono' },
      { label: 'Retention', field: 'RetentionInDays' },
      { label: 'Ingestion Mode', field: 'IngestionMode' },
      { label: 'Id', field: 'Id', type: 'mono' }
    ], { id: 'appinsights', filterFields: ['SubscriptionName', 'ResourceGroup', 'Location', 'WorkspaceBased'] });
  }
  function renderErrors() {
    layout('Errors', 'What could not be read, and why. A missing permission looks like a gap in the other pages.');
    renderTable(byId('content'), data.errors || [], [
      { label: 'Stage', field: 'Stage', type: 'status' },
      { label: 'Subscription', field: 'SubscriptionName' },
      { label: 'Resource', field: 'ResourceName' },
      { label: 'Type', field: 'ResourceType' },
      { label: 'Message', field: 'Message' },
      { label: 'Resource Id', field: 'ResourceId', type: 'mono' }
    ], { id: 'errors', filterFields: ['Stage', 'SubscriptionName', 'ResourceType'] });
  }

  const renderers = {
    overview: renderOverview,
    changes: renderChanges,
    resources: renderResources,
    diagnostics: renderDiagnostics,
    categories: renderCategories,
    dcr: renderDcr,
    vms: renderVms,
    topology: renderTopology,
    workspaces: renderWorkspaces,
    appinsights: renderAppInsights,
    errors: renderErrors
  };
  if (renderers[page]) renderers[page]();
})();
'@

    $themeJs = @'
(function () {
  var KEY = 'azure-observability-report.theme', meta = document.querySelector('meta[name="color-scheme"]'), system = matchMedia('(prefers-color-scheme: dark)');
  function apply(choice) { meta.content = choice === 'light' || choice === 'dark' ? choice : 'light dark'; }
  try { apply(localStorage.getItem(KEY)); } catch (e) {}
  document.addEventListener('click', function (event) {
    if (!event.target.closest('.theme-btn')) return;
    var preferred = system.matches ? 'dark' : 'light', current = meta.content === 'light dark' ? preferred : meta.content;
    var next = current === 'dark' ? 'light' : 'dark', choice = next === preferred ? '' : next;
    apply(choice);
    try { localStorage.setItem(KEY, choice); } catch (e) {}
  });
})();
'@

    $themeJs | Out-File -FilePath (Join-Path $AssetsPath "theme.js") -Encoding utf8
    $css | Out-File -FilePath (Join-Path $AssetsPath "style.css") -Encoding utf8
    $js | Out-File -FilePath (Join-Path $AssetsPath "app.js") -Encoding utf8

    $reportDataPath = Join-Path $AssetsPath "report-data.js"
    try {
        $jsonTempPath = Join-Path $AssetsPath "report-data.tmp.json"
        Export-ReportJson -ReportObject $ReportObject -Path $jsonTempPath -Compress
        $json = Get-Content -Path $jsonTempPath -Raw -ErrorAction Stop
        Remove-Item -Path $jsonTempPath -Force -ErrorAction SilentlyContinue
        "window.AzureObsReport = $json;" | Out-File -FilePath $reportDataPath -Encoding utf8
    }
    catch {
        $fallback = [pscustomobject]@{
            metadata = [pscustomobject]@{ GeneratedAtLocal = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss zzz") }
            errors   = @([pscustomobject]@{ Stage = "WriteHtmlReportData"; Message = $_.Exception.Message })
        }
        $fallbackJson = (ConvertTo-JsonSafeObject -InputObject $fallback -Depth 8) | ConvertTo-Json -Depth 20 -Compress
        "window.AzureObsReport = $fallbackJson;" | Out-File -FilePath $reportDataPath -Encoding utf8
    }
}

function New-ReportPage {
    param(
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $true)][string]$Page,
        [Parameter(Mandatory = $true)][string]$FileName
    )

    # The icons are from Lucide (https://lucide.dev), Copyright (c) 2026 Lucide Icons and Contributors, ISC license:
    # permission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby
    # granted, provided that the above copyright notice and this permission notice appear in all copies.
    # THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
    $navHtml = @'
        <a href="index.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><rect width="7" height="9" x="3" y="3" rx="1"/><rect width="7" height="5" x="14" y="3" rx="1"/><rect width="7" height="9" x="14" y="12" rx="1"/><rect width="7" height="5" x="3" y="16" rx="1"/></svg>Overview</a>
        <a href="changes.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><circle cx="18" cy="18" r="3"/><circle cx="6" cy="6" r="3"/><path d="M13 6h3a2 2 0 0 1 2 2v7"/><path d="M11 18H8a2 2 0 0 1-2-2V9"/></svg>Changes</a>
        <div class="nav-category">Resources</div>
        <a href="resources.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M11 21.73a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73z"/><path d="M12 22V12"/><polyline points="3.29 7 12 12 20.71 7"/><path d="m7.5 4.27 9 5.15"/></svg>Resources</a>
        <a href="diagnostics.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M11 2v2"/><path d="M5 2v2"/><path d="M5 3H4a2 2 0 0 0-2 2v4a6 6 0 0 0 12 0V5a2 2 0 0 0-2-2h-1"/><path d="M8 15a6 6 0 0 0 12 0v-3"/><circle cx="20" cy="10" r="2"/></svg>Diagnostic settings</a>
        <a href="categories.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><rect width="8" height="4" x="8" y="2" rx="1" ry="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/><path d="M12 11h4"/><path d="M12 16h4"/><path d="M8 11h.01"/><path d="M8 16h.01"/></svg>Log categories</a>
        <div class="nav-category">Machines</div>
        <a href="vms.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><rect width="20" height="14" x="2" y="3" rx="2"/><line x1="8" x2="16" y1="21" y2="21"/><line x1="12" x2="12" y1="17" y2="21"/></svg>Machines and agents</a>
        <a href="dcr.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M18 12a6 6 0 0 0-6-6"/><path d="M2.824 10.459a8 8 0 0 0 10.717 10.717c.558-.276.623-1.012.183-1.452l-9.448-9.448c-.44-.44-1.176-.375-1.452.183"/><path d="M22 12A10 10 0 0 0 12 2"/><path d="m9 15 4-4"/></svg>Collection rules</a>
        <a href="topology.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><circle cx="18" cy="5" r="3"/><circle cx="6" cy="12" r="3"/><circle cx="18" cy="19" r="3"/><line x1="8.59" x2="15.42" y1="13.51" y2="17.49"/><line x1="15.41" x2="8.59" y1="6.51" y2="10.49"/></svg>Topology</a>
        <div class="nav-category">Where the data goes</div>
        <a href="workspaces.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/><path d="M3 12a9 3 0 0 0 18 0"/></svg>Log Analytics</a>
        <a href="appinsights.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M22 12h-2.48a2 2 0 0 0-1.93 1.46l-2.35 8.36a.25.25 0 0 1-.48 0L9.24 2.18a.25.25 0 0 0-.48 0l-2.35 8.36A2 2 0 0 1 4.49 12H2"/></svg>Application Insights</a>
        <div class="nav-category">Collection</div>
        <a href="errors.html"><svg class="icon" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="M19.07 4.93A10 10 0 0 0 6.99 3.34"/><path d="M4 6h.01"/><path d="M2.29 9.62a10 10 0 1 0 19.02-1.27"/><path d="M16.24 7.76a6 6 0 1 0-8.01 8.91"/><path d="M12 18h.01"/><path d="M17.99 11.66a6 6 0 0 1-2.22 5.01"/><circle cx="12" cy="12" r="2"/><path d="m13.41 10.59 5.66-5.66"/></svg>Errors</a>
'@

    $html = @"
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="color-scheme" content="light dark">
  <title>Azure Observability Report</title>
  <script src="assets/theme.js"></script>
  <link rel="stylesheet" href="assets/style.css">
</head>
<body data-page="$Page">
  <div class="layout">
    <aside class="sidebar">
      <div class="brand-wrap">
        <svg width="34" height="34" aria-hidden="true" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><defs><linearGradient id="g" x1="0" y1="1" x2="1" y2="0"><stop offset="0" stop-color="#4210c7"/><stop offset=".48" stop-color="#0957f5"/><stop offset="1" stop-color="#008cf5"/></linearGradient></defs><rect width="32" height="32" rx="8" fill="url(#g)"/><path d="M5.5 16S9.5 9 16 9s10.5 7 10.5 7-4 7-10.5 7S5.5 16 5.5 16z" fill="#fff"/><path d="M10.5 16h2.8l1.7-3.2 2.3 6 1.5-2.8h2.7" fill="none" stroke="#0957f5" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/></svg>
        <div>
          <div class="brand">Observability Report</div>
          <div class="brand-sub">for Azure, by Kutia</div>
        </div>
        <button class="nav-toggle" type="button" aria-expanded="false"><svg class="icon" viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><path d="M4 5h16"/><path d="M4 12h16"/><path d="M4 19h16"/></svg><span class="sr">Menu</span></button>
      </div>
      <nav class="nav" aria-label="Pages">
$navHtml
      </nav>
      <div class="sidebar-footer">
        <div>Generated at</div>
        <div id="generated"></div>
        <p>The raw data is in the <span class="mono">data</span> folder.</p>
      </div>
    </aside>
    <main class="main">
      <div class="header">
        <div>
          <h1 id="page-title">Azure Observability Report</h1>
          <p class="lead" id="page-lead"></p>
        </div>
        <button class="theme-btn" type="button"><span class="on-light"><svg class="icon" viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><path d="M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401"/></svg><span class="sr">Switch to the dark theme</span></span><span class="on-dark"><svg class="icon" viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/></svg><span class="sr">Switch to the light theme</span></span></button>
      </div>
      <div id="content"></div>
      <div class="footer">Azure Observability Report $script:reportVersion. Read-only: nothing changed in your environment.</div>
    </main>
  </div>
  <script src="assets/report-data.js"></script>
  <script src="assets/app.js"></script>
</body>
</html>
"@

    $html | Out-File -FilePath (Join-Path $OutputPath $FileName) -Encoding utf8
}
#endregion HTML assets

#region Sample data
if ($SampleData) {
    # A made-up environment
    $DiscoveryMode = 'ResourceGraphRest'
    $IncludeWorkspaceTables = $true
    $sampleSubs = [ordered]@{
        '00000000-0000-0000-0000-000000000001' = 'Contoso Platform'
        '00000000-0000-0000-0000-000000000002' = 'Contoso Apps Production'
        '00000000-0000-0000-0000-000000000003' = 'Contoso Data Production'
        '00000000-0000-0000-0000-000000000004' = 'Contoso Sandbox'
    }
    $sampleSubIds = @($sampleSubs.Keys)
    $sampleTenantId = '00000000-0000-0000-0000-00000000000a'
    $sampleWorkspace = "/subscriptions/$($sampleSubIds[0])/resourceGroups/rg-monitor/providers/Microsoft.OperationalInsights/workspaces/log-contoso-prod"
    $sampleArchive = "/subscriptions/$($sampleSubIds[0])/resourceGroups/rg-monitor/providers/Microsoft.Storage/storageAccounts/stcontosoarchive"
    $sampleEventHub = "/subscriptions/$($sampleSubIds[0])/resourceGroups/rg-monitor/providers/Microsoft.EventHub/namespaces/evh-contoso-siem/authorizationRules/send"
    $dcrBase = "/subscriptions/$($sampleSubIds[0])/resourceGroups/rg-monitor/providers/Microsoft.Insights/dataCollectionRules"
    $endpoint = "/subscriptions/$($sampleSubIds[0])/resourceGroups/rg-monitor/providers/Microsoft.Insights/dataCollectionEndpoints/dce-contoso-brazilsouth"

    # Log categories of each type. A type that is not here has metrics only, or nothing.
    $sampleLogCategories = @{
        'microsoft.keyvault/vaults'                  = @('AuditEvent', 'AzurePolicyEvaluationDetails')
        'microsoft.web/sites'                        = @('AppServiceHTTPLogs', 'AppServiceConsoleLogs', 'AppServiceAppLogs', 'AppServiceAuditLogs')
        'microsoft.sql/servers/databases'            = @('SQLInsights', 'Errors', 'Timeouts', 'Blocks', 'Deadlocks')
        'microsoft.containerservice/managedclusters' = @('kube-apiserver', 'kube-audit', 'kube-audit-admin', 'guard')
        'microsoft.network/networksecuritygroups'    = @('NetworkSecurityGroupEvent', 'NetworkSecurityGroupRuleCounter')
        'microsoft.network/applicationgateways'      = @('ApplicationGatewayAccessLog', 'ApplicationGatewayFirewallLog')
        'microsoft.eventhub/namespaces'              = @('OperationalLogs', 'RuntimeAuditLogs')
        'microsoft.operationalinsights/workspaces'   = @('Audit', 'SummaryLogs')
        'microsoft.resources/subscriptions'          = @('Administrative', 'Security', 'ServiceHealth', 'Alert', 'Policy')
    }
    $sampleMetricsOnly = @('microsoft.storage/storageaccounts', 'microsoft.compute/virtualmachines', 'microsoft.network/publicipaddresses', 'microsoft.network/loadbalancers')

    $sampleResources = [System.Collections.Generic.List[object]]::new()
    function Add-SampleResource([int]$Sub, [string]$Group, [string]$Type, [string]$Name, [string]$Location = 'brazilsouth', $Properties = $null, [string]$Kind = '', $Sku = $null) {
        $provider, $rest = $Type -split '/', 2
        $types = $rest -split '/'
        $names = $Name -split '/'
        $path = (0..($types.Count - 1) | ForEach-Object { "$($types[$_])/$($names[$_])" }) -join '/'
        $script:sampleResources.Add([pscustomobject]@{
            id = "/subscriptions/$($sampleSubIds[$Sub])/resourceGroups/$Group/providers/$provider/$path"
            name = $names[-1]; type = $Type.ToLowerInvariant(); resourceGroup = $Group; subscriptionId = $sampleSubIds[$Sub]
            location = $Location; kind = $Kind; properties = $Properties; sku = $Sku
            osType = if ($Type -eq 'Microsoft.Compute/virtualMachines') { $Properties.os } else { '' }
            osName = if ($Type -eq 'Microsoft.HybridCompute/machines') { $Properties.os } else { '' }
            osSku = ''
        })
    }

    Add-SampleResource 0 'rg-monitor' 'Microsoft.OperationalInsights/workspaces' 'log-contoso-prod' -Sku @{ name = 'PerGB2018' } -Properties @{ retentionInDays = 90; publicNetworkAccessForIngestion = 'Enabled'; publicNetworkAccessForQuery = 'Enabled' }
    Add-SampleResource 0 'rg-monitor' 'Microsoft.OperationalInsights/workspaces' 'log-contoso-security' -Sku @{ name = 'PerGB2018' } -Properties @{ retentionInDays = 365; publicNetworkAccessForIngestion = 'Disabled'; publicNetworkAccessForQuery = 'Disabled' }
    Add-SampleResource 3 'rg-sandbox' 'Microsoft.OperationalInsights/workspaces' 'log-sandbox' -Location 'eastus2' -Sku @{ name = 'PerGB2018' } -Properties @{ retentionInDays = 30; publicNetworkAccessForIngestion = 'Enabled'; publicNetworkAccessForQuery = 'Enabled' }
    Add-SampleResource 0 'rg-monitor' 'Microsoft.Storage/storageAccounts' 'stcontosoarchive'
    Add-SampleResource 0 'rg-monitor' 'Microsoft.EventHub/namespaces' 'evh-contoso-siem'
    Add-SampleResource 0 'rg-hub' 'Microsoft.Network/virtualNetworks' 'vnet-hub'
    Add-SampleResource 0 'rg-hub' 'Microsoft.Network/applicationGateways' 'agw-public'
    Add-SampleResource 0 'rg-hub' 'Microsoft.KeyVault/vaults' 'kv-platform'
    foreach ($n in 'snet-app', 'snet-data', 'snet-mgmt') { Add-SampleResource 0 'rg-hub' 'Microsoft.Network/networkSecurityGroups' "nsg-$n" }
    foreach ($n in 'agw', 'vpn') { Add-SampleResource 0 'rg-hub' 'Microsoft.Network/publicIPAddresses' "pip-$n" }
    foreach ($n in 'store', 'checkout', 'catalog', 'account', 'backoffice', 'webhooks') { Add-SampleResource 1 'rg-apps' 'Microsoft.Web/sites' "app-$n" -Kind 'app,linux' }
    foreach ($n in 'store', 'checkout', 'partners') { Add-SampleResource 1 'rg-apps' 'Microsoft.KeyVault/vaults' "kv-$n" }
    foreach ($n in 'store', 'checkout', 'catalog') { Add-SampleResource 1 'rg-apps' 'Microsoft.Insights/components' "appi-$n" -Kind 'web' -Properties @{ Application_Type = 'web'; WorkspaceResourceId = $sampleWorkspace; RetentionInDays = 90; IngestionMode = 'LogAnalytics' } }
    Add-SampleResource 1 'rg-apps' 'Microsoft.Insights/components' 'appi-legacy-crm' -Kind 'web' -Properties @{ Application_Type = 'web'; RetentionInDays = 90; IngestionMode = 'ApplicationInsights' }
    foreach ($n in 'aks-prod', 'aks-shared') { Add-SampleResource 1 'rg-aks' 'Microsoft.ContainerService/managedClusters' $n }
    Add-SampleResource 1 'rg-aks' 'Microsoft.Network/loadBalancers' 'lb-aks-prod'
    foreach ($n in 'assets', 'uploads', 'logs') { Add-SampleResource 1 'rg-apps' 'Microsoft.Storage/storageAccounts' "stcontoso$n" }
    foreach ($n in 'orders', 'customers', 'catalog', 'billing', 'reporting') { Add-SampleResource 2 'rg-data' 'Microsoft.Sql/servers/databases' "sql-contoso/sqldb-$n" }
    foreach ($n in 'lake', 'landing') { Add-SampleResource 2 'rg-data' 'Microsoft.Storage/storageAccounts' "stcontoso$n" }
    Add-SampleResource 2 'rg-data' 'Microsoft.KeyVault/vaults' 'kv-data'
    foreach ($n in 'demo1', 'demo2') { Add-SampleResource 3 'rg-sandbox' 'Microsoft.Web/sites' "app-$n" -Location 'eastus2' }
    foreach ($r in 'windows-baseline', 'linux-baseline', 'sql-performance') {
        $stream = if ($r -eq 'linux-baseline') { 'Microsoft-Syslog' } else { 'Microsoft-Event' }
        Add-SampleResource 0 'rg-monitor' 'Microsoft.Insights/dataCollectionRules' "dcr-$r" -Properties @{
            destinations = @{ logAnalytics = @(@{ name = 'central'; workspaceResourceId = $sampleWorkspace }) }
            dataFlows = @(@{ streams = @($stream, 'Microsoft-Perf'); destinations = @('central') })
        }
    }

    # agent: ama, mma (the legacy one) or none. rules: the DCRs associated with the machine.
    $sampleMachines = @(
        @{ sub = 0; group = 'rg-hub'; name = 'vm-dc-01'; os = 'Windows'; agent = 'ama'; rules = @('windows-baseline') }
        @{ sub = 0; group = 'rg-hub'; name = 'vm-dc-02'; os = 'Windows'; agent = 'ama'; rules = @('windows-baseline') }
        @{ sub = 0; group = 'rg-hub'; name = 'vm-jumpbox'; os = 'Windows'; agent = 'none'; rules = @() }
        @{ sub = 1; group = 'rg-apps'; name = 'vm-crm-01'; os = 'Windows'; agent = 'mma'; rules = @() }
        @{ sub = 1; group = 'rg-apps'; name = 'vm-crm-02'; os = 'Windows'; agent = 'mma'; rules = @() }
        @{ sub = 1; group = 'rg-apps'; name = 'vm-worker-01'; os = 'Linux'; agent = 'ama'; rules = @('linux-baseline') }
        @{ sub = 1; group = 'rg-apps'; name = 'vm-worker-02'; os = 'Linux'; agent = 'ama'; rules = @('linux-baseline') }
        @{ sub = 1; group = 'rg-apps'; name = 'vm-worker-03'; os = 'Linux'; agent = 'ama'; rules = @() }
        @{ sub = 2; group = 'rg-data'; name = 'vm-sql-01'; os = 'Windows'; agent = 'ama'; rules = @('windows-baseline', 'sql-performance') }
        @{ sub = 2; group = 'rg-data'; name = 'vm-sql-02'; os = 'Windows'; agent = 'ama'; rules = @('windows-baseline', 'sql-performance') }
        @{ sub = 3; group = 'rg-sandbox'; name = 'vm-lab-01'; os = 'Linux'; agent = 'none'; rules = @() }
        @{ sub = 2; group = 'rg-arc'; name = 'srv-branch-01'; os = 'linux'; agent = 'ama'; rules = @('linux-baseline'); arc = $true }
        @{ sub = 2; group = 'rg-arc'; name = 'srv-branch-02'; os = 'windows'; agent = 'none'; rules = @(); arc = $true }
    )
    $sampleExtensions = [System.Collections.Generic.List[object]]::new()
    $sampleAssociations = @{}
    foreach ($m in $sampleMachines) {
        $type = if ($m['arc']) { 'Microsoft.HybridCompute/machines' } else { 'Microsoft.Compute/virtualMachines' }
        Add-SampleResource $m.sub $m.group $type $m.name -Properties @{ os = $m.os }
        $machineId = $sampleResources[-1].id
        $extension = switch ($m.agent) {
            'ama' { @{ type = "AzureMonitor$(if ($m.os -eq 'windows') { 'Windows' } else { 'Linux' })Agent"; publisher = 'Microsoft.Azure.Monitor'; version = '1.0' } }
            'mma' { @{ type = 'MicrosoftMonitoringAgent'; publisher = 'Microsoft.EnterpriseCloud.Monitoring'; version = '1.0' } }
        }
        if ($extension) {
            $sampleExtensions.Add([pscustomobject]@{
                id = "$machineId/extensions/$($extension.type)"; name = $extension.type; type = "$($type.ToLowerInvariant())/extensions"
                resourceGroup = $m.group; subscriptionId = $sampleSubIds[$m.sub]; location = 'brazilsouth'
                properties = @{ type = $extension.type; publisher = $extension.publisher; typeHandlerVersion = $extension.version; provisioningState = 'Succeeded' }
            })
        }
        $sampleAssociations[$machineId] = @(
            foreach ($rule in $m.rules) {
                [pscustomobject]@{ Id = "$machineId/providers/Microsoft.Insights/dataCollectionRuleAssociations/dcra-$rule"; Name = "dcra-$rule"; DataCollectionRuleId = "$dcrBase/dcr-$rule"; DataCollectionEndpointId = '' }
            }
            if ($m['arc'] -and $m.rules) {
                [pscustomobject]@{ Id = "$machineId/providers/Microsoft.Insights/dataCollectionRuleAssociations/configurationAccessEndpoint"; Name = 'configurationAccessEndpoint'; DataCollectionRuleId = ''; DataCollectionEndpointId = $endpoint }
            }
        )
    }

    # Diagnostic Settings by resource name: all (every log), some (the first category), metrics.
    $sampleSettings = @{
        'log-contoso-prod' = 'all'; 'log-contoso-security' = 'all'; 'agw-public' = 'all'; 'kv-platform' = 'all'; 'evh-contoso-siem' = 'all'
        'nsg-snet-app' = 'all'; 'nsg-snet-data' = 'some'; 'app-store' = 'all'; 'app-checkout' = 'all'; 'app-catalog' = 'some'; 'app-account' = 'some'
        'kv-store' = 'all'; 'kv-checkout' = 'all'; 'aks-prod' = 'some'; 'sqldb-orders' = 'all'; 'sqldb-customers' = 'all'; 'sqldb-billing' = 'metrics'
        'stcontosoarchive' = 'metrics'; 'stcontosolake' = 'metrics'; 'Contoso Platform' = 'all'; 'Contoso Apps Production' = 'some'
    }

    # Stand-ins for the Azure PowerShell commands that the script calls
    function Get-SampleResource([string]$Id) {
        if ($Id -match '^/subscriptions/([^/]+)$') { return [pscustomobject]@{ name = $sampleSubs[$Matches[1]]; type = 'microsoft.resources/subscriptions' } }
        $sampleResources | Where-Object id -EQ $Id
    }
    function Import-Module { }
    function Update-AzConfig { }
    function Set-AzContext { }
    function Get-AzContext { [pscustomobject]@{ Account = [pscustomobject]@{ Id = 'reader@contoso.example' }; Tenant = [pscustomobject]@{ Id = $sampleTenantId } } }
    function Get-AzSubscription { foreach ($id in $sampleSubIds) { [pscustomobject]@{ Id = $id; Name = $sampleSubs[$id]; State = 'Enabled'; TenantId = $sampleTenantId } } }
    function Invoke-AzRestMethod {
        param($Method, $Path, $Payload)
        if ($Path -like '/batch*') {
            $responses = foreach ($request in ($Payload | ConvertFrom-Json).requests) {
                $id, $kind = ($request.url -replace '\?.*$') -split '/providers/Microsoft.Insights/(?=[^/]+$)'
                $value = switch ($kind) {
                    'diagnosticSettings' { Get-AzDiagnosticSetting -ResourceId $id | ForEach-Object { @{ name = $_.Name; properties = $_ } } }
                    'diagnosticSettingsCategories' { Get-AzDiagnosticSettingCategory -ResourceId $id | ForEach-Object { @{ name = $_.Name; properties = $_ } } }
                    'dataCollectionRuleAssociations' { $sampleAssociations[$id] | Where-Object { $_ } | ForEach-Object { @{ id = $_.Id; name = $_.Name; properties = $_ } } }
                }
                @{ name = $request.name; httpStatusCode = 200; content = @{ value = @($value) } }
            }
            return [pscustomobject]@{ StatusCode = 200; Content = (@{ responses = @($responses) } | ConvertTo-Json -Depth 20) }
        }
        $query = ($Payload | ConvertFrom-Json).query
        $rows = switch -Regex ($query) {
            'datacollectionruleassociations' { break }
            'datacollectionrules' { $sampleResources | Where-Object type -EQ 'microsoft.insights/datacollectionrules'; break }
            "=~ 'microsoft.compute/virtualmachines/extensions'" { $sampleExtensions; break }
            "=~ 'microsoft.compute/virtualmachines'" { $sampleResources | Where-Object type -In 'microsoft.compute/virtualmachines', 'microsoft.hybridcompute/machines'; break }
            "=~ 'microsoft.operationalinsights/workspaces'" { $sampleResources | Where-Object type -EQ 'microsoft.operationalinsights/workspaces'; break }
            "=~ 'microsoft.insights/components'" { $sampleResources | Where-Object type -EQ 'microsoft.insights/components'; break }
            default { $sampleResources }
        }
        [pscustomobject]@{ StatusCode = 200; Content = (@{ data = @($rows) } | ConvertTo-Json -Depth 20) }
    }
    function Get-AzDiagnosticSettingCategory {
        [CmdletBinding()] param($ResourceId)
        $type = (Get-SampleResource $ResourceId).type
        foreach ($name in $sampleLogCategories[$type]) { [pscustomobject]@{ Name = $name; CategoryType = 'Logs' } }
        if ($type -in $sampleMetricsOnly -or ($sampleLogCategories.ContainsKey($type) -and $type -ne 'microsoft.resources/subscriptions')) { [pscustomobject]@{ Name = 'AllMetrics'; CategoryType = 'Metrics' } }
    }
    function Get-AzDiagnosticSetting {
        [CmdletBinding()] param($ResourceId)
        $resource = Get-SampleResource $ResourceId
        $kind = $sampleSettings[$resource.name]
        if (-not $kind) { return }
        $log = switch ($kind) {
            'all' { [pscustomobject]@{ CategoryGroup = 'allLogs'; Enabled = $true } }
            'some' { [pscustomobject]@{ Category = $sampleLogCategories[$resource.type][0]; Enabled = $true } }
        }
        [pscustomobject]@{
            Name = 'send-to-central'; Log = @($log); Metric = @([pscustomobject]@{ Category = 'AllMetrics'; Enabled = $true })
            WorkspaceId = $sampleWorkspace
            StorageAccountId = if ($resource.type -like '*subscriptions') { $sampleArchive } else { '' }
            EventHubAuthorizationRuleId = if ($resource.type -like '*vaults') { $sampleEventHub } else { '' }
            EventHubName = if ($resource.type -like '*vaults') { 'siem' } else { '' }
        }
    }
    function Get-AzDataCollectionRuleAssociation { [CmdletBinding()] param($ResourceUri) $sampleAssociations[$ResourceUri] }
    function Get-AzOperationalInsightsWorkspace {
        [CmdletBinding()] param($ResourceGroupName, $Name)
        [pscustomobject]@{ Sku = 'PerGB2018'; RetentionInDays = ($sampleResources | Where-Object name -EQ $Name).properties.retentionInDays; CustomerId = $sampleTenantId }
    }
    function Get-AzOperationalInsightsTable {
        [CmdletBinding()] param($ResourceGroupName, $WorkspaceName)
        foreach ($t in @('Heartbeat', 'Analytics', 90), @('Perf', 'Analytics', 90), @('AzureDiagnostics', 'Analytics', 90), @('ContainerLogV2', 'Basic', 30), @('Syslog', 'Analytics', 90)) {
            [pscustomobject]@{ Name = $t[0]; Plan = $t[1]; RetentionInDays = $t[2]; TotalRetentionInDays = 365; ArchiveRetentionInDays = 365 - $t[2] }
        }
    }
    function Get-AzApplicationInsights { [CmdletBinding()] param($ResourceGroupName, $Name, [switch]$Full) [pscustomobject]@{ Name = $Name } }
}
#endregion Sample data

#region Start
$startedAt = Get-Date
$previousReport = if ($CompareWith) { Import-EarlierReport -Path $CompareWith } else { $null }
Write-Log "Starting Azure observability inventory" "INFO"
Write-Log "OutputPath: $OutputPath" "INFO"

$requiredModules = @("Az.Accounts", "Az.Monitor", "Az.OperationalInsights", "Az.ApplicationInsights")
if ($DiscoveryMode -eq "ResourceGraph") { $requiredModules += "Az.ResourceGraph" }
Ensure-Module -Name $requiredModules

if (-not $ShowAzBreakingChangeWarnings) {
    try {
        Update-AzConfig -DisplayBreakingChangeWarning $false -AppliesTo Az.Monitor -Scope Process -ErrorAction Stop | Out-Null
        Write-Log "Az.Monitor breaking-change warnings are suppressed only in this PowerShell process. Use -ShowAzBreakingChangeWarnings to display them." "DEBUG"
    }
    catch {
        Write-Log "Could not suppress breaking-change warnings through Update-AzConfig. The report will continue normally. Detail: $($_.Exception.Message)" "WARN"
    }
}

$context = Get-AzContext
if ($null -eq $context -or $null -eq $context.Account) {
    throw "No Azure context was found. Run Connect-AzAccount before running the report."
}

New-DirectoryIfNeeded -Path $OutputPath
New-DirectoryIfNeeded -Path (Join-Path $OutputPath "assets")
New-DirectoryIfNeeded -Path (Join-Path $OutputPath "data")

$errors = New-Object System.Collections.Generic.List[object]
$subscriptionMap = @{}
$script:errors = $errors
$script:subscriptionMap = $subscriptionMap

Write-Log "Getting enabled subscriptions" "INFO"
$subscriptions = @(Get-AzSubscription | Where-Object { $_.State -eq "Enabled" })
if ($SubscriptionId -and $SubscriptionId.Count -gt 0) {
    $wanted = @($SubscriptionId | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $subscriptions = @($subscriptions | Where-Object { $wanted -contains $_.Id.ToLowerInvariant() })
}

if (-not [string]::IsNullOrWhiteSpace($TestSubscription)) {
    $testFilter = $TestSubscription.Trim()
    $testFilterLower = $testFilter.ToLowerInvariant()
    Write-Log "TEST MODE enabled. Limiting collection to one subscription that matches: '$testFilter'" "WARN"

    $matchedSubscriptions = @(
        $subscriptions | Where-Object {
            $_.Id.ToLowerInvariant() -eq $testFilterLower -or
            $_.Name.ToLowerInvariant().Contains($testFilterLower)
        }
    )

    if ((Get-SafeCount $matchedSubscriptions) -eq 0) {
        $availablePreview = ($subscriptions | Select-Object -First 20 | ForEach-Object { "$($_.Name) [$($_.Id)]" }) -join "; "
        throw "TestSubscription '$testFilter' did not find any enabled subscription in the current context. First available subscriptions: $availablePreview"
    }

    if ((Get-SafeCount $matchedSubscriptions) -gt 1) {
        $matchList = ($matchedSubscriptions | ForEach-Object { "$($_.Name) [$($_.Id)]" }) -join "; "
        throw "TestSubscription '$testFilter' matched more than one subscription. Use the exact SubscriptionId or a more specific substring. Matches: $matchList"
    }

    $subscriptions = @($matchedSubscriptions)
    Write-Log "TEST MODE: selected subscription: $($subscriptions[0].Name) [$($subscriptions[0].Id)]" "WARN"
}

if ($ExcludeSubscriptionNameContains -and $ExcludeSubscriptionNameContains.Count -gt 0) {
    foreach ($pattern in $ExcludeSubscriptionNameContains) {
        if (-not [string]::IsNullOrWhiteSpace($pattern)) {
            $subscriptions = @($subscriptions | Where-Object { $_.Name -notlike "*$pattern*" })
        }
    }
}
if ((Get-SafeCount $subscriptions) -eq 0) { throw "No subscription found after filters." }

foreach ($s in $subscriptions) {
    $subscriptionMap[$s.Id.ToLowerInvariant()] = $s.Name
}
$subscriptionIds = @($subscriptions | ForEach-Object { $_.Id })
Write-Log "Subscriptions in scope: $((Get-SafeCount $subscriptions))" "SUCCESS"
#endregion Start

#region Resource discovery
Write-Log "Discovering resources. Backend: $DiscoveryMode" "INFO"
$resourceTypeFilters = ""
if ($IncludeResourceType -and $IncludeResourceType.Count -gt 0) {
    $include = ($IncludeResourceType | ForEach-Object { "'" + $_.ToLowerInvariant() + "'" }) -join ","
    $resourceTypeFilters += " | where tolower(type) in ($include)"
}
if ($ExcludeResourceType -and $ExcludeResourceType.Count -gt 0) {
    $exclude = ($ExcludeResourceType | ForEach-Object { "'" + $_.ToLowerInvariant() + "'" }) -join ","
    $resourceTypeFilters += " | where tolower(type) !in ($exclude)"
}

$resourceQuery = @"
resources
$resourceTypeFilters
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, kind
| order by subscriptionId asc, type asc, resourceGroup asc, name asc
"@

$resources = New-Object System.Collections.Generic.List[object]
foreach ($row in (Invoke-ArgQuery -Query $resourceQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize)) {
    $subName = $subscriptionMap[$row.subscriptionId.ToString().ToLowerInvariant()]
    $resources.Add([pscustomobject]@{
        Id               = [string]$row.id
        Name             = [string]$row.name
        Type             = ([string]$row.type).ToLowerInvariant()
        ResourceGroup    = [string]$row.resourceGroup
        SubscriptionId   = [string]$row.subscriptionId
        SubscriptionName = [string]$subName
        Location         = [string]$row.location
        Kind             = [string]$row.kind
        IsSynthetic      = $false
    })
}

foreach ($sub in $subscriptions) {
    if (-not $IncludeResourceType -or $IncludeResourceType.Count -eq 0 -or @($IncludeResourceType | ForEach-Object { $_.ToLowerInvariant() }) -contains "microsoft.resources/subscriptions") {
        $resources.Add([pscustomobject]@{
            Id               = "/subscriptions/$($sub.Id)"
            Name             = $sub.Name
            Type             = "microsoft.resources/subscriptions"
            ResourceGroup    = "(subscription)"
            SubscriptionId   = $sub.Id
            SubscriptionName = $sub.Name
            Location         = "global"
            Kind             = "subscription"
            IsSynthetic      = $true
        })
    }
}
Write-Log "Inventoried resources: $((Get-SafeCount $resources))" "SUCCESS"
#endregion Resource discovery

#region Diagnostic Settings collection
$coverageRows = New-Object System.Collections.Generic.List[object]
$diagnosticRows = New-Object System.Collections.Generic.List[object]
$destinationRows = New-Object System.Collections.Generic.List[object]
$categoryRows = New-Object System.Collections.Generic.List[object]

if (-not $SkipDiagnosticSettings) {
    Write-Log "Collecting Diagnostic Settings and categories per resource" "INFO"
} else {
    Write-Log "SkipDiagnosticSettings enabled: skipping Diagnostic Settings collection" "WARN"
}

$currentSubscriptionId = ""
$processed = 0
$totalResources = Get-SafeCount $resources
$batch = @{}
$batchSize = 200
$settingsPath = "{0}/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview"
$categoriesPath = "{0}/providers/Microsoft.Insights/diagnosticSettingsCategories?api-version=2021-05-01-preview"
foreach ($resource in $resources) {
    $processed++
    if ($processed -eq 1 -or $processed % 100 -eq 0 -or $processed -eq $totalResources) {
        Write-Log "Diagnostic inventory: $processed/$totalResources" "INFO"
    }

    if (($processed - 1) % $batchSize -eq 0) {
        $block = @($resources | Select-Object -Skip ($processed - 1) -First $batchSize)
        $paths = @(
            if (-not $SkipDiagnosticCategories) { $block | ForEach-Object { $categoriesPath -f $_.Id } }
            if (-not $SkipDiagnosticSettings) { $block | ForEach-Object { $settingsPath -f $_.Id } }
        )
        $batch = Get-ArmBatchResult -Path $paths
    }
    $usedCommand = $false

    if ($currentSubscriptionId -ne $resource.SubscriptionId) {
        try {
            Set-AzContext -SubscriptionId $resource.SubscriptionId | Out-Null
            $currentSubscriptionId = $resource.SubscriptionId
        }
        catch {
            $errors.Add([pscustomobject]@{
                Stage            = "SetContext"
                SubscriptionName = $resource.SubscriptionName
                ResourceName     = $resource.Name
                ResourceType     = $resource.Type
                ResourceId       = $resource.Id
                Message          = $_.Exception.Message
            })
            continue
        }
    }

    $supportedCategories = @()
    $categoryError = ""
    if (-not $SkipDiagnosticCategories) {
        try {
            $fromBatch = $batch[($categoriesPath -f $resource.Id)]
            if ($fromBatch) {
                if ($fromBatch.Error) { throw $fromBatch.Error }
                $supportedCategories = @($fromBatch.Items | ForEach-Object {
                    [pscustomobject]@{ Name = $_.name; CategoryType = Get-ObjValue -Object $_.properties -Names @("categoryType") }
                })
            }
            else {
                $usedCommand = $true
                $supportedCategories = @(Get-AzDiagnosticSettingCategory -ResourceId $resource.Id -ErrorAction Stop -WarningAction SilentlyContinue)
            }
        }
        catch {
            $categoryError = $_.Exception.Message
            $errors.Add([pscustomobject]@{
                Stage            = "GetDiagnosticSettingCategory"
                SubscriptionName = $resource.SubscriptionName
                ResourceName     = $resource.Name
                ResourceType     = $resource.Type
                ResourceId       = $resource.Id
                Message          = $categoryError
            })
        }
    }

    $settings = @()
    $settingError = ""
    if (-not $SkipDiagnosticSettings) {
        try {
            $fromBatch = $batch[($settingsPath -f $resource.Id)]
            if ($fromBatch) {
                if ($fromBatch.Error) { throw $fromBatch.Error }
                $settings = @($fromBatch.Items | ForEach-Object {
                    $_.properties | Add-Member -NotePropertyName Name -NotePropertyValue $_.name -Force -PassThru
                })
            }
            else {
                $usedCommand = $true
                $settings = @(Get-AzDiagnosticSetting -ResourceId $resource.Id -ErrorAction Stop -WarningAction SilentlyContinue)
            }
        }
        catch {
            $settingError = $_.Exception.Message
            $errors.Add([pscustomobject]@{
                Stage            = "GetDiagnosticSetting"
                SubscriptionName = $resource.SubscriptionName
                ResourceName     = $resource.Name
                ResourceType     = $resource.Type
                ResourceId       = $resource.Id
                Message          = $settingError
            })
        }
    }

    $enabledLogCategories = New-Object System.Collections.Generic.List[string]
    $enabledLogCategoryGroups = New-Object System.Collections.Generic.List[string]
    $enabledMetricCategories = New-Object System.Collections.Generic.List[string]
    $destinationTypes = New-Object System.Collections.Generic.List[string]
    $destinationNames = New-Object System.Collections.Generic.List[string]

    foreach ($setting in $settings) {
        $settingName = Get-ObjValue -Object $setting -Names @("Name", "name")
        $logAnalyticsDestinationType = Get-ObjValue -Object $setting -Names @("LogAnalyticsDestinationType", "logAnalyticsDestinationType")
        $logs = @(Get-ObjValue -Object $setting -Names @("Log", "Logs", "log", "logs") -Default @())
        $metrics = @(Get-ObjValue -Object $setting -Names @("Metric", "Metrics", "metric", "metrics") -Default @())
        try {
            $destinations = @(Get-DestinationSummary -DiagnosticSetting $setting)
        }
        catch {
            $errors.Add([pscustomobject]@{
                Stage            = "GetDestinationSummary"
                SubscriptionName = $resource.SubscriptionName
                ResourceName     = $resource.Name
                ResourceType     = $resource.Type
                ResourceId       = $resource.Id
                Message          = $_.Exception.Message
            })
            $destinations = @([pscustomobject]@{
                DestinationType = "UnknownOrParseError"
                DestinationId   = ""
                DestinationName = ""
            })
        }

        foreach ($d in $destinations) {
            $dType = ConvertTo-FlatString (Get-ObjValue -Object $d -Names @("DestinationType") -Default "UnknownOrNone")
            $dName = ConvertTo-FlatString (Get-ObjValue -Object $d -Names @("DestinationName") -Default "")
            $dId   = ConvertTo-FlatString (Get-ObjValue -Object $d -Names @("DestinationId") -Default "")
            if ($destinationTypes -notcontains $dType) { $destinationTypes.Add([string]$dType) }
            if (-not [string]::IsNullOrWhiteSpace([string]$dName) -and $destinationNames -notcontains $dName) { $destinationNames.Add([string]$dName) }
            $destinationRows.Add([pscustomobject]@{
                SubscriptionName       = $resource.SubscriptionName
                SubscriptionId         = $resource.SubscriptionId
                ResourceGroup          = $resource.ResourceGroup
                ResourceName           = $resource.Name
                ResourceType           = $resource.Type
                ResourceId             = $resource.Id
                DiagnosticSettingName  = $settingName
                DestinationType        = [string]$dType
                DestinationName        = [string]$dName
                DestinationId          = [string]$dId
            })
        }

        $settingEnabledLogs = New-Object System.Collections.Generic.List[string]
        $settingEnabledGroups = New-Object System.Collections.Generic.List[string]
        $settingEnabledMetrics = New-Object System.Collections.Generic.List[string]

        foreach ($log in $logs) {
            $isEnabled = [bool](Get-ObjValue -Object $log -Names @("Enabled", "enabled") -Default $false)
            if ($isEnabled) {
                $cat = ConvertTo-FlatString (Get-ObjValue -Object $log -Names @("Category", "category") -Default "")
                $catGroup = ConvertTo-FlatString (Get-ObjValue -Object $log -Names @("CategoryGroup", "categoryGroup") -Default "")
                if (-not [string]::IsNullOrWhiteSpace([string]$cat)) {
                    if ($enabledLogCategories -notcontains $cat) { $enabledLogCategories.Add([string]$cat) }
                    if ($settingEnabledLogs -notcontains $cat) { $settingEnabledLogs.Add([string]$cat) }
                }
                if (-not [string]::IsNullOrWhiteSpace([string]$catGroup)) {
                    if ($enabledLogCategoryGroups -notcontains $catGroup) { $enabledLogCategoryGroups.Add([string]$catGroup) }
                    if ($settingEnabledGroups -notcontains $catGroup) { $settingEnabledGroups.Add([string]$catGroup) }
                }
            }
        }

        foreach ($metric in $metrics) {
            $isEnabled = [bool](Get-ObjValue -Object $metric -Names @("Enabled", "enabled") -Default $false)
            if ($isEnabled) {
                $cat = ConvertTo-FlatString (Get-ObjValue -Object $metric -Names @("Category", "category") -Default "")
                if (-not [string]::IsNullOrWhiteSpace([string]$cat)) {
                    if ($enabledMetricCategories -notcontains $cat) { $enabledMetricCategories.Add([string]$cat) }
                    if ($settingEnabledMetrics -notcontains $cat) { $settingEnabledMetrics.Add([string]$cat) }
                }
            }
        }

        $diagnosticRows.Add([pscustomobject]@{
            SubscriptionName             = $resource.SubscriptionName
            SubscriptionId               = $resource.SubscriptionId
            ResourceGroup                = $resource.ResourceGroup
            ResourceName                 = $resource.Name
            ResourceType                 = $resource.Type
            ResourceId                   = $resource.Id
            DiagnosticSettingName        = $settingName
            EnabledLogCategories         = ($settingEnabledLogs -join "; ")
            EnabledLogCategoryGroups     = ($settingEnabledGroups -join "; ")
            EnabledMetricCategories      = ($settingEnabledMetrics -join "; ")
            DestinationTypes             = ($destinations | ForEach-Object { ConvertTo-FlatString (Get-ObjValue -Object $_ -Names @("DestinationType") -Default "") } | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object -Unique) -join "; "
            DestinationNames             = ($destinations | ForEach-Object { ConvertTo-FlatString (Get-ObjValue -Object $_ -Names @("DestinationName") -Default "") } | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object -Unique) -join "; "
            LogAnalyticsDestinationType  = ConvertTo-FlatString $logAnalyticsDestinationType
        })
    }

    $supportedLogCategoryNames = New-Object System.Collections.Generic.List[string]
    $supportedMetricCategoryNames = New-Object System.Collections.Generic.List[string]
    foreach ($catObject in $supportedCategories) {
        $catName = ConvertTo-FlatString (Get-ObjValue -Object $catObject -Names @("Name", "Category", "category", "name") -Default "")
        $catType = ConvertTo-FlatString (Get-ObjValue -Object $catObject -Names @("CategoryType", "categoryType", "Type", "type") -Default "")
        if ([string]::IsNullOrWhiteSpace([string]$catType)) { $catType = "Unknown" }
        if (-not [string]::IsNullOrWhiteSpace([string]$catName)) {
            if ($catType -match "(?i)metric") {
                if ($supportedMetricCategoryNames -notcontains $catName) { $supportedMetricCategoryNames.Add([string]$catName) }
            }
            else {
                if ($supportedLogCategoryNames -notcontains $catName) { $supportedLogCategoryNames.Add([string]$catName) }
            }
        }
    }

    $hasAllLogs = (Get-SafeCount (@($enabledLogCategoryGroups | Where-Object { $_ -eq "allLogs" }))) -gt 0
    $hasAudit = (Get-SafeCount (@($enabledLogCategoryGroups | Where-Object { $_ -eq "audit" }))) -gt 0
    $missingLogs = New-Object System.Collections.Generic.List[string]
    foreach ($catName in $supportedLogCategoryNames) {
        $enabled = $hasAllLogs -or ($enabledLogCategories -contains $catName)
        if (-not $enabled) { $missingLogs.Add($catName) }
        $enabledBy = New-Object System.Collections.Generic.List[string]
        if ($enabledLogCategories -contains $catName) { $enabledBy.Add("Category") }
        if ($hasAllLogs) { $enabledBy.Add("allLogs") }
        if ($hasAudit) { $enabledBy.Add("audit-group-present") }
        $categoryRows.Add([pscustomobject]@{
            SubscriptionName = $resource.SubscriptionName
            SubscriptionId   = $resource.SubscriptionId
            ResourceGroup    = $resource.ResourceGroup
            ResourceName     = $resource.Name
            ResourceType     = $resource.Type
            ResourceId       = $resource.Id
            CategoryType     = "Logs"
            CategoryName     = $catName
            Enabled          = $enabled
            EnabledBy        = ($enabledBy -join "; ")
        })
    }
    foreach ($catName in $supportedMetricCategoryNames) {
        $enabled = $enabledMetricCategories -contains $catName
        $categoryRows.Add([pscustomobject]@{
            SubscriptionName = $resource.SubscriptionName
            SubscriptionId   = $resource.SubscriptionId
            ResourceGroup    = $resource.ResourceGroup
            ResourceName     = $resource.Name
            ResourceType     = $resource.Type
            ResourceId       = $resource.Id
            CategoryType     = "Metrics"
            CategoryName     = $catName
            Enabled          = $enabled
            EnabledBy        = if ($enabled) { "MetricCategory" } else { "" }
        })
    }

    $supportedCategoryCount = Get-SafeCount $supportedCategories
    $settingCount = Get-SafeCount $settings
    $missingLogCount = Get-SafeCount $missingLogs
    $supportedLogCount = Get-SafeCount $supportedLogCategoryNames
    $enabledLogCount = Get-SafeCount $enabledLogCategories
    $supportsDiagnostics = ($supportedCategoryCount -gt 0) -or ($settingCount -gt 0)
    $coverageEligible = $supportsDiagnostics
    $coverageStatus = if (-not $coverageEligible) {
        "NotSupportedOrUnknown"
    }
    elseif ($settingCount -gt 0 -and $hasAllLogs) {
        "Configured-AllLogs"
    }
    elseif ($settingCount -gt 0 -and $missingLogCount -eq 0 -and $supportedLogCount -gt 0) {
        "Configured-AllSupportedLogs"
    }
    elseif ($settingCount -gt 0) {
        "Configured-PartialOrMetricsOnly"
    }
    else {
        "MissingDiagnosticSettings"
    }

    $coverageRows.Add([pscustomobject]@{
        SubscriptionName           = $resource.SubscriptionName
        SubscriptionId             = $resource.SubscriptionId
        ResourceGroup              = $resource.ResourceGroup
        ResourceName               = $resource.Name
        ResourceType               = $resource.Type
        ResourceId                 = $resource.Id
        Location                   = $resource.Location
        Kind                       = $resource.Kind
        CoverageEligible           = $coverageEligible
        SupportsDiagnosticSettings = $supportsDiagnostics
        CoverageStatus             = $coverageStatus
        DiagnosticSettingCount     = $settingCount
        SupportedLogCategoryCount  = $supportedLogCount
        EnabledLogCategoryCount    = $enabledLogCount
        MissingLogCategoryCount    = $missingLogCount
        EnabledLogCategories       = ($enabledLogCategories -join "; ")
        EnabledLogCategoryGroups   = ($enabledLogCategoryGroups -join "; ")
        EnabledMetricCategories    = ($enabledMetricCategories -join "; ")
        MissingLogCategories       = ($missingLogs -join "; ")
        DestinationTypes           = ($destinationTypes -join "; ")
        DestinationNames           = ($destinationNames -join "; ")
        CategoryCollectionError    = $categoryError
        SettingCollectionError     = $settingError
    })

    if ($usedCommand -and $ThrottleDelayMs -gt 0) { Start-Sleep -Milliseconds $ThrottleDelayMs }
}
#endregion Diagnostic Settings collection

#region DCR and agents
Write-Log "Collecting DCRs, DCRAs, VMs/Arc, and agent extensions" "INFO"
$dcrRows = New-Object System.Collections.Generic.List[object]
$dcraRows = New-Object System.Collections.Generic.List[object]
$vmAgentRows = New-Object System.Collections.Generic.List[object]

try {
    $dcrQuery = @"
resources
| where type =~ 'microsoft.insights/datacollectionrules'
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, kind, properties
| order by subscriptionId asc, resourceGroup asc, name asc
"@
    $dcrRaw = @(ConvertTo-ObjectArray (Invoke-ArgQuery -Query $dcrQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize))
    foreach ($dcr in $dcrRaw) {
        $propsJson = ($dcr.properties | ConvertTo-Json -Depth 30 -Compress)
        $destSummary = @()
        $flowSummary = @()
        try {
            if ($dcr.properties.destinations) {
                $destinationsObj = $dcr.properties.destinations.PSObject.Properties
                foreach ($p in $destinationsObj) { $destSummary += $p.Name }
            }
            if ($dcr.properties.dataFlows) {
                foreach ($flow in @($dcr.properties.dataFlows)) {
                    $streams = ConvertTo-FlatString (Get-ObjValue -Object $flow -Names @("streams"))
                    $dests = ConvertTo-FlatString (Get-ObjValue -Object $flow -Names @("destinations"))
                    $flowSummary += "$streams -> $dests"
                }
            }
        } catch { }
        $dcrRows.Add([pscustomobject]@{
            SubscriptionName   = $subscriptionMap[$dcr.subscriptionId.ToString().ToLowerInvariant()]
            SubscriptionId     = [string]$dcr.subscriptionId
            ResourceGroup      = [string]$dcr.resourceGroup
            Name               = [string]$dcr.name
            Id                 = [string]$dcr.id
            Location           = [string]$dcr.location
            Kind               = [string]$dcr.kind
            DestinationSummary = ($destSummary | Sort-Object -Unique) -join "; "
            DataFlowSummary    = ($flowSummary | Sort-Object -Unique) -join "; "
            PropertiesJson     = $propsJson
        })
    }
}
catch {
    $errors.Add([pscustomobject]@{ Stage = "GetDcrResourceGraph"; SubscriptionName = ""; ResourceName = ""; ResourceType = "microsoft.insights/datacollectionrules"; ResourceId = ""; Message = $_.Exception.Message })
}

try {
    $dcraQuery = @"
resources
| where type =~ 'microsoft.insights/datacollectionruleassociations'
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, properties
| order by subscriptionId asc, resourceGroup asc, name asc
"@
    $dcraRaw = @(ConvertTo-ObjectArray (Invoke-ArgQuery -Query $dcraQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize))
    foreach ($dcra in $dcraRaw) {
        $row = New-DcraInventoryRow -Association $dcra
        if ($null -ne $row) { $dcraRows.Add($row) | Out-Null }
    }
}
catch {
    $errors.Add([pscustomobject]@{ Stage = "GetDcraResourceGraph"; SubscriptionName = ""; ResourceName = ""; ResourceType = "microsoft.insights/datacollectionruleassociations"; ResourceId = ""; Message = $_.Exception.Message })
}

$machineQuery = @"
resources
| where type =~ 'microsoft.compute/virtualmachines' or type =~ 'microsoft.hybridcompute/machines'
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, osType=tostring(properties.storageProfile.osDisk.osType), osName=tostring(properties.osName), osSku=tostring(properties.osSku)
| order by subscriptionId asc, resourceGroup asc, name asc
"@
$machines = @(ConvertTo-ObjectArray (Invoke-ArgQuery -Query $machineQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize))

$extensionQuery = @"
resources
| where type =~ 'microsoft.compute/virtualmachines/extensions' or type =~ 'microsoft.hybridcompute/machines/extensions'
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, properties
"@
$extensions = @(ConvertTo-ObjectArray (Invoke-ArgQuery -Query $extensionQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize))
$extensionMap = @{}
foreach ($ext in $extensions) {
    $parentId = Get-ParentResourceIdFromExtensionId ([string]$ext.id)
    $key = $parentId.ToLowerInvariant()
    if (-not $extensionMap.ContainsKey($key)) { $extensionMap[$key] = New-Object System.Collections.Generic.List[object] }
    $extensionName = Get-NameFromResourceId ([string]$ext.id)
    $extensionType = [string](Get-ObjValue -Object $ext.properties -Names @("type", "Type"))
    if ([string]::IsNullOrWhiteSpace($extensionType)) { $extensionType = $extensionName }
    $extensionMap[$key].Add([pscustomobject]@{
        Name              = $extensionName
        TypeHandlerVersion = [string](Get-ObjValue -Object $ext.properties -Names @("typeHandlerVersion", "TypeHandlerVersion"))
        Publisher         = [string](Get-ObjValue -Object $ext.properties -Names @("publisher", "Publisher"))
        ProvisioningState = [string](Get-ObjValue -Object $ext.properties -Names @("provisioningState", "ProvisioningState"))
        ExtensionType     = $extensionType
        Id                = [string]$ext.id
    })
}

$machineDcraScanEnabled = (-not $SkipMachineDcrAssociationScan) -or $DeepDcrAssociationScan
if ($machineDcraScanEnabled) {
    if ($DeepDcrAssociationScan) {
        Write-Log "DeepDcrAssociationScan enabled: querying DCRA per machine" "WARN"
    }
    else {
        Write-Log "Machine-level DCRA scan is enabled by default to validate real VM/Arc associations. Use -SkipMachineDcrAssociationScan to disable it." "INFO"
    }
    $existingAssociationIds = @{}
    foreach ($row in $dcraRows) { $existingAssociationIds[$row.Id.ToLowerInvariant()] = $true }
    $associationsPath = "{0}/providers/Microsoft.Insights/dataCollectionRuleAssociations?api-version=2022-06-01"
    $batch = Get-ArmBatchResult -Path @($machines | ForEach-Object { $associationsPath -f $_.id })
    $machineIndex = 0
    foreach ($m in $machines) {
        $machineIndex++
        if ($machineIndex -eq 1 -or $machineIndex % 100 -eq 0 -or $machineIndex -eq (Get-SafeCount $machines)) {
            Write-Log "Data collection rules of machines: $machineIndex/$((Get-SafeCount $machines))" "INFO"
        }
        try {
            $fromBatch = $batch[($associationsPath -f $m.id)]
            if ($fromBatch) {
                if ($fromBatch.Error) { throw $fromBatch.Error }
                $associations = $fromBatch.Items
            }
            else {
                Set-AzContext -SubscriptionId ([string]$m.subscriptionId) | Out-Null
                $associations = @(Get-AzDataCollectionRuleAssociation -ResourceUri ([string]$m.id) -ErrorAction Stop)
                if ($ThrottleDelayMs -gt 0) { Start-Sleep -Milliseconds $ThrottleDelayMs }
            }
            foreach ($assoc in $associations) {
                $assocId = [string](Get-ObjValue -Object $assoc -Names @("Id", "id"))
                if ([string]::IsNullOrWhiteSpace($assocId) -or $existingAssociationIds.ContainsKey($assocId.ToLowerInvariant())) { continue }
                $row = New-DcraInventoryRow `
                    -Association $assoc `
                    -TargetResourceId ([string]$m.id) `
                    -FallbackSubscriptionId ([string]$m.subscriptionId) `
                    -FallbackResourceGroup ([string]$m.resourceGroup) `
                    -FallbackTargetName ([string]$m.name) `
                    -FallbackTargetType (([string]$m.type).ToLowerInvariant())
                if ($null -ne $row) {
                    $dcraRows.Add($row) | Out-Null
                    if (-not [string]::IsNullOrWhiteSpace($assocId)) { $existingAssociationIds[$assocId.ToLowerInvariant()] = $true }
                }
            }
        }
        catch {
            $errors.Add([pscustomobject]@{
                Stage            = "GetDcraDeepScan"
                SubscriptionName = $subscriptionMap[$m.subscriptionId.ToString().ToLowerInvariant()]
                ResourceName     = [string]$m.name
                ResourceType     = ([string]$m.type).ToLowerInvariant()
                ResourceId       = [string]$m.id
                Message          = $_.Exception.Message
            })
        }
    }
}

$dcraByTarget = @{}
foreach ($dcra in $dcraRows) {
    if ([string]::IsNullOrWhiteSpace($dcra.TargetResourceId)) { continue }
    $key = $dcra.TargetResourceId.ToLowerInvariant()
    if (-not $dcraByTarget.ContainsKey($key)) { $dcraByTarget[$key] = New-Object System.Collections.Generic.List[object] }
    $dcraByTarget[$key].Add($dcra)
}

foreach ($m in $machines) {
    $id = [string]$m.id
    $key = $id.ToLowerInvariant()
    $exts = if ($extensionMap.ContainsKey($key)) { @(ConvertTo-ObjectArray $extensionMap[$key]) } else { @() }
    $extNames = @($exts | ForEach-Object { $_.Name })
    $amaExts = @($exts | Where-Object {
        $n = ([string]$_.Name).Trim()
        $t = ([string]$_.ExtensionType).Trim()
        $p = ([string]$_.Publisher).Trim()
        $n -in @("AzureMonitorWindowsAgent", "AzureMonitorLinuxAgent") -or
        $t -in @("AzureMonitorWindowsAgent", "AzureMonitorLinuxAgent") -or
        ($p -match "(?i)Microsoft\.Azure\.Monitor" -and $t -match "(?i)AzureMonitor")
    })
    $legacyExts = @($exts | Where-Object {
        $n = ([string]$_.Name).Trim()
        $t = ([string]$_.ExtensionType).Trim()
        $n -in @("MicrosoftMonitoringAgent", "OmsAgentForLinux", "DependencyAgentWindows", "DependencyAgentLinux") -or
        $t -in @("MicrosoftMonitoringAgent", "OmsAgentForLinux", "DependencyAgentWindows", "DependencyAgentLinux")
    })
    $hasAma = (Get-SafeCount $amaExts) -gt 0
    $hasLegacy = (Get-SafeCount $legacyExts) -gt 0
    $assocs = if ($dcraByTarget.ContainsKey($key)) { @(ConvertTo-ObjectArray $dcraByTarget[$key]) } else { @() }
    $osType = [string]$m.osType
    if ([string]::IsNullOrWhiteSpace($osType)) { $osType = [string]$m.osName }
    if ([string]::IsNullOrWhiteSpace($osType)) { $osType = [string]$m.osSku }
    $vmAgentRows.Add([pscustomobject]@{
        SubscriptionName   = $subscriptionMap[$m.subscriptionId.ToString().ToLowerInvariant()]
        SubscriptionId     = [string]$m.subscriptionId
        ResourceGroup      = [string]$m.resourceGroup
        Name               = [string]$m.name
        Id                 = $id
        ResourceType       = ([string]$m.type).ToLowerInvariant()
        Location           = [string]$m.location
        OsType             = $osType
        HasAMA             = $hasAma
        HasLegacyAgent     = $hasLegacy
        HasDcrAssociation  = (Get-SafeCount (@($assocs | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.DataCollectionRuleId) }))) -gt 0
        HasDceAssociation  = (Get-SafeCount (@($assocs | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.DataCollectionEndpointId) }))) -gt 0
        Extensions         = ($extNames | Sort-Object -Unique) -join "; "
        AmaExtensions      = ($amaExts | ForEach-Object { $_.Name } | Sort-Object -Unique) -join "; "
        AmaPublishers      = ($amaExts | ForEach-Object { $_.Publisher } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique) -join "; "
        AmaProvisioning    = ($amaExts | ForEach-Object { $_.ProvisioningState } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique) -join "; "
        LegacyAgents       = ($legacyExts | ForEach-Object { $_.Name } | Sort-Object -Unique) -join "; "
        DcrNames           = ($assocs | ForEach-Object { $_.DataCollectionRuleName } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique) -join "; "
        DceNames           = ($assocs | ForEach-Object { $_.DataCollectionEndpointName } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique) -join "; "
    })
}
#endregion DCR and agents

#region Workspaces and Application Insights
Write-Log "Collecting Log Analytics Workspaces" "INFO"
$workspaceRows = New-Object System.Collections.Generic.List[object]
$workspaceTableRows = New-Object System.Collections.Generic.List[object]
try {
    $workspaceQuery = @"
resources
| where type =~ 'microsoft.operationalinsights/workspaces'
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, properties, sku
| order by subscriptionId asc, resourceGroup asc, name asc
"@
    $workspaces = @(ConvertTo-ObjectArray (Invoke-ArgQuery -Query $workspaceQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize))
    foreach ($w in $workspaces) {
        $subId = [string]$w.subscriptionId
        $subName = $subscriptionMap[$subId.ToLowerInvariant()]
        $workspaceDetail = $null
        try {
            Set-AzContext -SubscriptionId $subId | Out-Null
            $workspaceDetail = Get-AzOperationalInsightsWorkspace -ResourceGroupName ([string]$w.resourceGroup) -Name ([string]$w.name) -ErrorAction Stop
        }
        catch {
            $errors.Add([pscustomobject]@{ Stage = "GetOperationalInsightsWorkspace"; SubscriptionName = $subName; ResourceName = [string]$w.name; ResourceType = "microsoft.operationalinsights/workspaces"; ResourceId = [string]$w.id; Message = $_.Exception.Message })
        }

        $sku = Get-ObjValue -Object $w.sku -Names @("name", "Name")
        if ([string]::IsNullOrWhiteSpace($sku)) { $sku = Get-ObjValue -Object $workspaceDetail -Names @("Sku", "SkuName") }
        $retention = Get-ObjValue -Object $workspaceDetail -Names @("RetentionInDays")
        if ($null -eq $retention) { $retention = Get-ObjValue -Object $w.properties -Names @("retentionInDays") }

        $workspaceRows.Add([pscustomobject]@{
            SubscriptionName                 = $subName
            SubscriptionId                   = $subId
            ResourceGroup                    = [string]$w.resourceGroup
            Name                             = [string]$w.name
            Id                               = [string]$w.id
            Location                         = [string]$w.location
            Sku                              = [string]$sku
            RetentionInDays                  = [string]$retention
            DailyQuotaGb                     = [string](Get-ObjValue -Object (Get-ObjValue -Object $w.properties -Names @("workspaceCapping")) -Names @("dailyQuotaGb") -Default "")
            PublicNetworkAccessForIngestion  = [string](Get-ObjValue -Object $w.properties -Names @("publicNetworkAccessForIngestion"))
            PublicNetworkAccessForQuery      = [string](Get-ObjValue -Object $w.properties -Names @("publicNetworkAccessForQuery"))
            CustomerId                       = [string](Get-ObjValue -Object $workspaceDetail -Names @("CustomerId"))
        })

        if ($IncludeWorkspaceTables) {
            try {
                $tables = @(Get-AzOperationalInsightsTable -ResourceGroupName ([string]$w.resourceGroup) -WorkspaceName ([string]$w.name) -ErrorAction Stop)
                foreach ($t in $tables) {
                    $workspaceTableRows.Add([pscustomobject]@{
                        SubscriptionName       = $subName
                        SubscriptionId         = $subId
                        ResourceGroup          = [string]$w.resourceGroup
                        WorkspaceName          = [string]$w.name
                        WorkspaceId            = [string]$w.id
                        Name                   = [string](Get-ObjValue -Object $t -Names @("Name", "name"))
                        Plan                   = [string](Get-ObjValue -Object $t -Names @("Plan", "plan"))
                        RetentionInDays        = [string](Get-ObjValue -Object $t -Names @("RetentionInDays", "retentionInDays"))
                        TotalRetentionInDays   = [string](Get-ObjValue -Object $t -Names @("TotalRetentionInDays", "totalRetentionInDays"))
                        ArchiveRetentionInDays = [string](Get-ObjValue -Object $t -Names @("ArchiveRetentionInDays", "archiveRetentionInDays"))
                    })
                }
            }
            catch {
                $errors.Add([pscustomobject]@{ Stage = "GetOperationalInsightsTable"; SubscriptionName = $subName; ResourceName = [string]$w.name; ResourceType = "microsoft.operationalinsights/workspaces"; ResourceId = [string]$w.id; Message = $_.Exception.Message })
            }
        }
    }
}
catch {
    $errors.Add([pscustomobject]@{ Stage = "GetWorkspacesResourceGraph"; SubscriptionName = ""; ResourceName = ""; ResourceType = "microsoft.operationalinsights/workspaces"; ResourceId = ""; Message = $_.Exception.Message })
}

Write-Log "Collecting Application Insights" "INFO"
$appInsightsRows = New-Object System.Collections.Generic.List[object]
try {
    $appInsightsQuery = @"
resources
| where type =~ 'microsoft.insights/components'
| project id, name, type=tolower(type), resourceGroup, subscriptionId, location, kind, properties
| order by subscriptionId asc, resourceGroup asc, name asc
"@
    $apps = @(ConvertTo-ObjectArray (Invoke-ArgQuery -Query $appInsightsQuery -SubscriptionIds $subscriptionIds -First $AzGraphPageSize))
    foreach ($app in $apps) {
        $subId = [string]$app.subscriptionId
        $subName = $subscriptionMap[$subId.ToLowerInvariant()]
        # Only the classic resources have no workspace here, so the extra request is only for them.
        $workspaceId = [string](Get-ObjValue -Object $app.properties -Names @("WorkspaceResourceId", "workspaceResourceId"))
        if ([string]::IsNullOrWhiteSpace($workspaceId)) {
            try {
                Set-AzContext -SubscriptionId $subId | Out-Null
                $detail = Get-AzApplicationInsights -ResourceGroupName ([string]$app.resourceGroup) -Name ([string]$app.name) -Full -ErrorAction Stop
                $workspaceId = [string](Get-ObjValue -Object $detail -Names @("WorkspaceResourceId"))
            }
            catch {
                $errors.Add([pscustomobject]@{ Stage = "GetApplicationInsights"; SubscriptionName = $subName; ResourceName = [string]$app.name; ResourceType = "microsoft.insights/components"; ResourceId = [string]$app.id; Message = $_.Exception.Message })
            }
        }
        $appInsightsRows.Add([pscustomobject]@{
            SubscriptionName   = $subName
            SubscriptionId     = $subId
            ResourceGroup      = [string]$app.resourceGroup
            Name               = [string]$app.name
            Id                 = [string]$app.id
            Location           = [string]$app.location
            Kind               = [string]$app.kind
            ApplicationType    = [string](Get-ObjValue -Object $app.properties -Names @("Application_Type", "application_Type", "ApplicationType"))
            WorkspaceBased     = -not [string]::IsNullOrWhiteSpace($workspaceId)
            WorkspaceResourceId = $workspaceId
            RetentionInDays    = [string](Get-ObjValue -Object $app.properties -Names @("RetentionInDays", "retentionInDays"))
            IngestionMode      = [string](Get-ObjValue -Object $app.properties -Names @("IngestionMode", "ingestionMode"))
        })
    }
}
catch {
    $errors.Add([pscustomobject]@{ Stage = "GetApplicationInsightsResourceGraph"; SubscriptionName = ""; ResourceName = ""; ResourceType = "microsoft.insights/components"; ResourceId = ""; Message = $_.Exception.Message })
}
#endregion Workspaces and Application Insights

#region Summary
Write-Log "Calculating summaries" "INFO"
$subscriptionCoverageRows = New-Object System.Collections.Generic.List[object]

$coverageRowsArray = @(ConvertTo-ObjectArray $coverageRows)
$subscriptionsArray = @(ConvertTo-ObjectArray $subscriptions)
foreach ($sub in $subscriptionsArray) {
    try {
        $summarySubId = Get-SafePropertyString -Object $sub -Names @("Id", "SubscriptionId", "subscriptionId")
        $summarySubName = Get-SafePropertyString -Object $sub -Names @("Name", "SubscriptionName", "name")
        if ([string]::IsNullOrWhiteSpace($summarySubName)) { $summarySubName = $summarySubId }
        Write-Log "Calculating subscription coverage: $summarySubName" "DEBUG"

        $subRows = @(ConvertTo-ObjectArray ($coverageRowsArray | Where-Object { [string](Get-ObjValue -Object $_ -Names @("SubscriptionId") -Default "") -eq $summarySubId }))
        $eligible = @(ConvertTo-ObjectArray ($subRows | Where-Object { Get-SafeBool (Get-ObjValue -Object $_ -Names @("CoverageEligible") -Default $false) }))
        $configured = @(ConvertTo-ObjectArray ($eligible | Where-Object { [int](Get-ObjValue -Object $_ -Names @("DiagnosticSettingCount") -Default 0) -gt 0 }))

        $subRowsCount = Get-SafeCount $subRows
        $eligibleCount = Get-SafeCount $eligible
        $configuredCount = Get-SafeCount $configured
        $coveragePercent = if ($eligibleCount -gt 0) { [math]::Round(([double]$configuredCount / [double]$eligibleCount) * 100, 2) } else { 0 }

        $subscriptionCoverageRows.Add([pscustomobject]@{
            SubscriptionName    = $summarySubName
            SubscriptionId      = $summarySubId
            TotalResources      = $subRowsCount
            EligibleResources   = $eligibleCount
            ConfiguredResources = $configuredCount
            CoveragePercent     = $coveragePercent
        }) | Out-Null
    }
    catch {
        $errors.Add([pscustomobject]@{
            Stage            = "CalculateSubscriptionSummary"
            SubscriptionName = Get-SafePropertyString -Object $sub -Names @("Name", "SubscriptionName", "name")
            ResourceName     = ""
            ResourceType     = ""
            ResourceId       = ""
            Message          = $_.Exception.Message
        }) | Out-Null
    }
}

$tenantIdValue = ""
try { $tenantIdValue = [string](Get-ObjValue -Object (Get-ObjValue -Object $context -Names @("Tenant") -Default $null) -Names @("Id") -Default "") } catch { }
$accountValue = ""
try { $accountValue = [string](Get-ObjValue -Object (Get-ObjValue -Object $context -Names @("Account") -Default $null) -Names @("Id") -Default "") } catch { }

$metadata = [pscustomobject]@{
    GeneratedAtLocal = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss zzz")
    StartedAtLocal   = $startedAt.ToString("yyyy-MM-dd HH:mm:ss zzz")
    TenantId         = $tenantIdValue
    Account          = $accountValue
    Host             = if ($SampleData) { "sample" } else { [System.Environment]::MachineName }
    Version          = $script:reportVersion
    PowerShell       = $PSVersionTable.PSVersion.ToString()
    SubscriptionCount = (Get-SafeCount $subscriptions)
    ResourceCount    = (Get-SafeCount $resources)
    DurationSeconds  = [math]::Round(((Get-Date) - $startedAt).TotalSeconds, 2)
    Parameters       = [pscustomobject]@{
        OutputPath = $OutputPath
        SubscriptionId = @($SubscriptionId)
        TestSubscription = $TestSubscription
        ExcludeSubscriptionNameContains = @($ExcludeSubscriptionNameContains)
        IncludeResourceType = @($IncludeResourceType)
        ExcludeResourceType = @($ExcludeResourceType)
        SkipDiagnosticCategories = [bool]$SkipDiagnosticCategories
        SkipDiagnosticSettings = [bool]$SkipDiagnosticSettings
        IncludeWorkspaceTables = [bool]$IncludeWorkspaceTables
        DeepDcrAssociationScan = [bool]$DeepDcrAssociationScan
        AzGraphPageSize = [int]$AzGraphPageSize
        DiscoveryMode = [string]$DiscoveryMode
        ThrottleDelayMs = [int]$ThrottleDelayMs
    }
}

$subscriptionOutputRows = @($subscriptionsArray | ForEach-Object {
    [pscustomobject]@{
        Name     = Get-SafePropertyString -Object $_ -Names @("Name", "name")
        Id       = Get-SafePropertyString -Object $_ -Names @("Id", "SubscriptionId", "subscriptionId")
        State    = Get-SafePropertyString -Object $_ -Names @("State", "state")
        TenantId = Get-SafePropertyString -Object $_ -Names @("TenantId", "tenantId")
    }
})

$report = [pscustomobject]@{
    metadata               = $metadata
    subscriptions          = $subscriptionOutputRows
    subscriptionCoverage   = @(ConvertTo-ObjectArray $subscriptionCoverageRows)
    resourcesCoverage      = @(ConvertTo-ObjectArray $coverageRows)
    diagnosticSettings     = @(ConvertTo-ObjectArray $diagnosticRows)
    diagnosticDestinations = @(ConvertTo-ObjectArray $destinationRows)
    categoryMatrix         = @(ConvertTo-ObjectArray $categoryRows)
    dcrs                   = @(ConvertTo-ObjectArray $dcrRows)
    dcrAssociations        = @(ConvertTo-ObjectArray $dcraRows)
    vmAgents               = @(ConvertTo-ObjectArray $vmAgentRows)
    workspaces             = @(ConvertTo-ObjectArray $workspaceRows)
    workspaceTables        = @(ConvertTo-ObjectArray $workspaceTableRows)
    appInsights            = @(ConvertTo-ObjectArray $appInsightsRows)
    errors                 = @(ConvertTo-ObjectArray $errors)
    comparison             = $null
}

if ($SampleData -and -not $previousReport) { $previousReport = New-SampleEarlierReport -Report $report }
if ($previousReport) { $report.comparison = Compare-Report -Current $report -Previous $previousReport }
if ($Anonymize) {
    Write-Log "Replacing names, IDs and addresses with labels" "INFO"
    $report = ConvertTo-AnonymousReport -Report $report
    $metadata = $report.metadata
    $errors = New-Object System.Collections.Generic.List[object]
    foreach ($item in $report.errors) { $errors.Add($item) }
}
#endregion Summary

#region Export raw data and HTML
Write-Log "Exporting raw data" "INFO"
$dataDir = Join-Path $OutputPath "data"
$assetsDir = Join-Path $OutputPath "assets"
New-DirectoryIfNeeded -Path $OutputPath
New-DirectoryIfNeeded -Path $dataDir
New-DirectoryIfNeeded -Path $assetsDir
Write-Log "Output directories validated: OutputPath='$OutputPath', DataPath='$dataDir', AssetsPath='$assetsDir'" "DEBUG"

$csvExports = @(
    @{ Name = "resources-coverage";            Object = $report.resourcesCoverage; File = "resources-coverage.csv" }
    @{ Name = "diagnostic-settings";           Object = $report.diagnosticSettings; File = "diagnostic-settings.csv" }
    @{ Name = "diagnostic-destinations";       Object = $report.diagnosticDestinations; File = "diagnostic-destinations.csv" }
    @{ Name = "category-matrix";               Object = $report.categoryMatrix; File = "category-matrix.csv" }
    @{ Name = "dcrs";                          Object = $report.dcrs; File = "dcrs.csv" }
    @{ Name = "dcr-associations";              Object = $report.dcrAssociations; File = "dcr-associations.csv" }
    @{ Name = "vm-agents";                     Object = $report.vmAgents; File = "vm-agents.csv" }
    @{ Name = "log-analytics-workspaces";      Object = $report.workspaces; File = "log-analytics-workspaces.csv" }
    @{ Name = "log-analytics-tables";          Object = $report.workspaceTables; File = "log-analytics-tables.csv" }
    @{ Name = "application-insights";          Object = $report.appInsights; File = "application-insights.csv" }
    if ($report.comparison) { @{ Name = "changes"; Object = $report.comparison.Changes; File = "changes.csv" } }
)

foreach ($export in $csvExports) {
    Export-ReportCsv -Name ([string]$export.Name) -InputObject $export.Object -Path (Join-Path $dataDir ([string]$export.File)) -ErrorList $errors
}

try { $report.errors = @(ConvertTo-ObjectArray $errors) } catch { }
Export-ReportCsv -Name "collection-errors" -InputObject $errors -Path (Join-Path $dataDir "collection-errors.csv") -ErrorList $null

try {
    Write-Log "Exporting consolidated JSON" "DEBUG"
    Export-ReportJson -ReportObject $report -Path (Join-Path $dataDir "observability-report.json")
}
catch {
    $jsonErrorMessage = $_.Exception.Message
    Write-Log "Failed to export consolidated JSON. Generating minimum JSON with the error. Error: $jsonErrorMessage" "WARN"
    try {
        $errors.Add([pscustomobject]@{
            Stage            = "ExportJson:observability-report"
            SubscriptionName = ""
            ResourceName     = "observability-report.json"
            ResourceType     = "json"
            ResourceId       = "observability-report.json"
            Message          = $jsonErrorMessage
        }) | Out-Null
    }
    catch { }
    $minimalReport = [pscustomobject]@{
        metadata = $metadata
        errors   = @(ConvertTo-ObjectArray $errors)
    }
    Export-ReportJson -ReportObject $minimalReport -Path (Join-Path $dataDir "observability-report.json")
}

try { $report.errors = @(ConvertTo-ObjectArray $errors) } catch { }

Write-Log "Generating HTML" "INFO"
Write-HtmlAssets -AssetsPath $assetsDir -DataPath $dataDir -ReportObject $report
New-ReportPage -OutputPath $OutputPath -Page "overview" -FileName "index.html"
New-ReportPage -OutputPath $OutputPath -Page "changes" -FileName "changes.html"
New-ReportPage -OutputPath $OutputPath -Page "resources" -FileName "resources.html"
New-ReportPage -OutputPath $OutputPath -Page "diagnostics" -FileName "diagnostics.html"
New-ReportPage -OutputPath $OutputPath -Page "categories" -FileName "categories.html"
New-ReportPage -OutputPath $OutputPath -Page "dcr" -FileName "dcr.html"
New-ReportPage -OutputPath $OutputPath -Page "vms" -FileName "vms.html"
New-ReportPage -OutputPath $OutputPath -Page "topology" -FileName "topology.html"
New-ReportPage -OutputPath $OutputPath -Page "workspaces" -FileName "workspaces.html"
New-ReportPage -OutputPath $OutputPath -Page "appinsights" -FileName "appinsights.html"
New-ReportPage -OutputPath $OutputPath -Page "errors" -FileName "errors.html"
#endregion Export raw data and HTML

$indexPath = Join-Path $OutputPath "index.html"
Write-Log "Report generated: $indexPath" "SUCCESS"
Write-Log "Total duration: $([math]::Round(((Get-Date) - $startedAt).TotalMinutes, 2)) minutes" "SUCCESS"

if ($OpenReport) {
    try {
        Invoke-Item $indexPath
    }
    catch {
        Write-Log "Could not open the report automatically. Open it manually: $indexPath" "WARN"
    }
}

[pscustomobject]@{
    OutputPath = (Resolve-Path $OutputPath).Path
    IndexHtml  = (Resolve-Path $indexPath).Path
    Resources  = (Get-SafeCount $coverageRows)
    DiagnosticSettings = (Get-SafeCount $diagnosticRows)
    Dcrs = (Get-SafeCount $dcrRows)
    DcrAssociations = (Get-SafeCount $dcraRows)
    VmAgents = (Get-SafeCount $vmAgentRows)
    Workspaces = (Get-SafeCount $workspaceRows)
    ApplicationInsights = (Get-SafeCount $appInsightsRows)
    Errors = (Get-SafeCount $errors)
}
