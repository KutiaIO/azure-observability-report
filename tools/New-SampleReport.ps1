<#
.SYNOPSIS
    Generates a sample report from made-up data, without connecting to Azure.

.DESCRIPTION
    Runs the real Invoke-AzObservabilityReport.ps1 with stand-ins for the Azure PowerShell commands it calls.
    The website publishes the result as its sample report, so running this also checks that the script works
    from start to finish. The Az modules are not needed.

.EXAMPLE
    ./tools/New-SampleReport.ps1 -OutputPath ./sample
#>
[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path $PSScriptRoot '../sample')
)

$ErrorActionPreference = 'Stop'

#region Made-up environment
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
$machines = @(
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
foreach ($m in $machines) {
    $type = if ($m.arc) { 'Microsoft.HybridCompute/machines' } else { 'Microsoft.Compute/virtualMachines' }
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
        if ($m.arc -and $m.rules) {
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
#endregion

#region Stand-ins for the Azure PowerShell commands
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
#endregion

& (Join-Path $PSScriptRoot '../Invoke-AzObservabilityReport.ps1') -OutputPath $OutputPath -DiscoveryMode ResourceGraphRest -IncludeWorkspaceTables

$errorFile = Join-Path $OutputPath 'data/collection-errors.csv'
if (Import-Csv $errorFile | Where-Object Stage) { Get-Content $errorFile; throw 'The sample report has collection errors.' }
