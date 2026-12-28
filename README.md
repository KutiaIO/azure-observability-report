# Azure Observability Report

See what you are not monitoring in Azure. One PowerShell script finds the resources that send no logs and the machines without an agent, and writes an HTML report that opens from disk.

Website: https://kutiaio.github.io/azure-observability-report/ · [Guide](https://kutiaio.github.io/azure-observability-report/guide.html) · [Sample report](https://kutiaio.github.io/azure-observability-report/sample/)

- **Read-only.** It lists and queries. It never creates or changes a setting in Azure.
- **Local.** No telemetry and no upload. The report is a folder on your machine.
- **Offline.** The report opens without a server or an internet connection.

![Overview page of the report, with made-up data](site/img/overview.webp)

## Start

Try it first with made-up data. This needs only PowerShell 7:

```powershell
Invoke-WebRequest -OutFile Invoke-AzObservabilityReport.ps1 https://raw.githubusercontent.com/KutiaIO/azure-observability-report/main/Invoke-AzObservabilityReport.ps1
./Invoke-AzObservabilityReport.ps1 -SampleData -OpenReport
```

Then run it in your environment.

You need PowerShell 7 or later, and the Reader role on the subscriptions.

```powershell
Install-Module Az.Accounts, Az.Monitor, Az.OperationalInsights, Az.ApplicationInsights -Scope CurrentUser

Connect-AzAccount
./Invoke-AzObservabilityReport.ps1 -TestSubscription 'Networking' -OpenReport
```

`-TestSubscription` limits it to one subscription, by ID or by a part of the name. Without it, the script reads all the enabled subscriptions, except those with `MSDN` or `Sponsorship` in the name. To include them too, add `-ExcludeSubscriptionNameContains @()`.

The script asks Azure about each resource, so a large environment takes time. The guide explains [how to make it faster](https://kutiaio.github.io/azure-observability-report/guide.html#speed).

## What the report shows

| Page | What it shows |
|---|---|
| Overview | Coverage of diagnostic settings, agents and data collection rules, and where the gaps are |
| Changes | What was added, removed or changed since an earlier report, with `-CompareWith` |
| Resources | Every resource, and whether it sends all logs, some logs or nothing |
| Diagnostic settings | Each setting, with its categories and destinations |
| Categories | The log and metric categories that each resource supports, and the ones that are on |
| Data collection rules | The rules, their data flows and what they are associated with |
| Machines | The agents of each Azure and Arc machine, including the old ones |
| Topology | A map from machines to rules and endpoints |
| Log Analytics | Workspaces, with retention and access. Tables too, with `-IncludeWorkspaceTables` |
| Application Insights | Resources, and the workspace of each one |
| Errors | What the script could not read, and why |

The `data` folder has the same content in CSV and JSON.

The report describes your environment and what you do not monitor in it, so treat it as confidential. To show it to other people, add `-Anonymize`, which [replaces names, IDs and addresses with labels](https://kutiaio.github.io/azure-observability-report/guide.html#share).

## Options

The [guide](https://kutiaio.github.io/azure-observability-report/guide.html#options) has the main options, and `Get-Help ./Invoke-AzObservabilityReport.ps1 -Full` lists all of them. [`examples/sample-execution.ps1`](examples/sample-execution.ps1) is a script to copy and adapt.

## See also

The [Azure Estate Report](https://kutiaio.github.io/azure-estate-report/) covers the whole environment: inventory, network, policy, security and cost, with Excel and PDF files. This one goes deeper into monitoring.

## Contribute

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to test a change without an Azure account. [CHANGELOG.md](CHANGELOG.md) lists what changed in each version, and [SECURITY.md](SECURITY.md) says how to report a vulnerability.

## License

[MIT](LICENSE). By [Kutia](https://kutia.io/en/). Not affiliated with Microsoft.
