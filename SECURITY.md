# Security

## Supported versions

Only the latest version gets security fixes.

## Report a vulnerability

Do not open a public issue. Use [Report a vulnerability](https://github.com/KutiaIO/azure-observability-report/security/advisories/new) in the Security tab of this repository, which only the maintainers can read. Include the version, the steps to reproduce it and the impact.

These are examples of what counts as a vulnerability:

- The tool sends a request that changes something in Azure.
- A credential, token or secret appears in the report, in an exported file or in the console.
- Data from Azure, such as the name of a resource, runs as code when the report is opened.
- A report made with `-Anonymize` has a real name, ID or address.
- The report or the tool sends data to somewhere other than Azure.

## What the tool can access

- It uses your Azure PowerShell session, so it can read no more than your account can. The Reader role is enough.
- It only lists and queries. Resource Graph queries and batches of reads use `POST`, because Azure requires it.
- It reads the configuration of Log Analytics workspaces, and never queries the logs in them.
- There is no telemetry.

## Before you share a report

A report has the names, IDs and monitoring configuration of your resources, the tenant ID, the account that ran it and the name of the computer. It shows what you do not monitor. Read it first, share it only with people who may see all of it, and never attach it to a public issue. `-Anonymize` writes a report without the real names, IDs and addresses, but types, regions and counts stay, so read that one too. To show a problem, use `-SampleData`, which has made-up data.
