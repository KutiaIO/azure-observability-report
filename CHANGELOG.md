# Changelog

Versions follow [Semantic Versioning](https://semver.org/). Before 1.0, a minor version can change options and pages.

## Unreleased

- The website moved to [kutia.io/azure-observability-report](https://kutia.io/azure-observability-report/). The old addresses redirect to it.

## v0.4.0

New:

- `-CompareWith` compares the report with an earlier one. The new Changes page and `data/changes.csv` show what was added, removed or changed.
- `-Anonymize` replaces names, IDs and addresses with labels, so that you can share a report.
- `-SampleData` shows a report from made-up data, without Azure and without the Az modules.
- The script reads 20 resources or machines in each request, in place of one at a time. If Azure refuses that, it goes back to one at a time. This was tested with made-up answers, not in a large environment yet.
- New look, with a light and a dark theme, icons in place of symbols, and a menu that fits on a phone.
- The script has the header that the PowerShell Gallery needs, and complete help: `Get-Help ./Invoke-AzObservabilityReport.ps1 -Full`.

Fixed:

- The daily cap of a workspace appeared as raw text.
- Old agents appeared in green, and resources without support for diagnostic settings appeared in red.
- Some messages were in Portuguese.

Other changes:

- `-ThrottleDelayMs` waits between requests, not between resources.
- Tests run on every pull request.
- The project is now part of [Kutia](https://kutia.io/en/). It has a [website](https://kutia.io/azure-observability-report/) with a guide and a sample report.
- The script moved from `AzObservabilityReport-v0.3.3/` to the root of the repository, so its address no longer changes with each version.
- Fixed the lines of the topology, which appeared as black shapes.
- Fixed the numbers beside the bars of the overview, which went out of their box on smaller screens.

## v0.3.3

- Added `topology.html`, an interactive offline topology view for VM/Arc to DCR/DCE associations.
- Added topology filters by subscription, resource group, machine type, association status, and free-text search.
- Added node details panel for machines, DCRs, and DCEs.
- Added topology KPIs and legend for AMA + DCR, AMA without DCR, no AMA, DCR, and DCE states.
- Fixed remaining Portuguese labels in the generated JavaScript UI so the report is fully en-US.

## v0.3.2

- Translated the HTML report, PowerShell output, comments, README, and sample execution file to en-US.
- Updated the generated HTML language tag to `en-US`.
- Kept the v0.3.1 technical behavior unchanged.

## v0.3.1

- Added output directory validation immediately before CSV/JSON/HTML export.
- Recreates or validates `OutputPath`, `data/`, and `assets/` before writing files.
- Ensures export helper functions create their parent directories before writing.

## v0.3.0

- Improved AMA detection for Azure VMs and Azure Arc machines by resolving VM/Arc parent resource IDs from extension resource IDs.
- Enabled machine-level DCRA scanning by default to validate real VM/Arc associations.
- Added dashboard-oriented HTML improvements, including charts and a more visual layout.

## v0.2.7

- Fixed `Argument types do not match` during raw data export.
- Replaced direct export with defensive `Export-ReportCsv` and `Export-ReportJson` helpers.
- Normalized scalars, lists, `Generic.List`, hashtables, and complex objects before CSV/JSON generation.
- Added `DEBUG` logs per exported CSV file.
- If a specific CSV fails, the script records the error in `collection-errors.csv` and continues report generation.
- The HTML `report-data.js` file now also uses safe serialization.

## v0.2.6

- Added scalar-safe count handling for DCR, VM, and Application Insights inventory paths under StrictMode.
- Normalized Resource Graph query outputs with `ConvertTo-ObjectArray` to avoid `.Count` failures when the result has a single object.

## v0.2.4

- Added temporary `-TestSubscription` parameter to accelerate testing with a single subscription.
- `-TestSubscription` accepts either an exact SubscriptionId or a substring of the subscription name.
- Added validation to stop execution when the filter finds no subscription or more than one subscription.
- Updated `config/sample-execution.ps1` with the `$TestSubscription` variable.

## v0.2.3

- Fixed `Get-DestinationSummary` to normalize destination properties returned by `Get-AzDiagnosticSetting`.
- Added handling to avoid `Argument types do not match` when fields such as `WorkspaceId`, `StorageAccountId`, `EventHubAuthorizationRuleId`, `EventHubName`, `MarketplacePartnerId`, `Category`, or `CategoryGroup` are returned as list/object values.
- Added `UnknownOrParseError` fallback to prevent one problematic Diagnostic Setting from stopping the full report.

## v0.2.2

- Changed the default discovery mode to `Auto`.
- Added `ResourceGraphRest`, using `Invoke-AzRestMethod` against the Azure Resource Graph REST endpoint.
- Avoided the `Search-AzGraph` `Argument types do not match` issue by using REST as the first backend.
- Fixed the ARM fallback to avoid `Get-AzResource -ExpandProperties`, preventing failures such as `ResourceNotFound` in orphaned/deleted snapshots and `ApiVersionNotRegistered` in specific providers.
- Fixed `System.Collections.Generic.List` return/cache behavior to arrays to avoid an internal error after ARM collection.

## v0.2.0

- Changed the default backend to `AzResource`/ARM, removing Azure Resource Graph from the critical path.
- Added `-DiscoveryMode` with `AzResource`, `Auto`, and `ResourceGraph` options.
- Added local resource cache to avoid multiple ARM enumerations during the same execution.

## v0.1.3

- Fixed Azure Resource Graph calls by explicitly normalizing SubscriptionIds to `string[]`.
- Removed splatting from the `Search-AzGraph` call to avoid `Argument types do not match` in some versions of the `Az.ResourceGraph` module.

## v0.1.1

- Fixed Azure Resource Graph pagination so it does not send `-Skip 0`.
