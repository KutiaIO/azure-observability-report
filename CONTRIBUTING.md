# Contributing

Bug reports, fixes, new pages and documentation are welcome. For a new page or a large change, open an issue first, so that we can agree on the scope.

## Scope

These promises do not change:

- The script is read-only in Azure.
- The report opens offline and loads nothing from the internet.
- There is no telemetry.

For an inventory of the whole environment, see the [Azure Estate Report](https://github.com/KutiaIO/azure-estate-report). This project is about monitoring.

## Report a problem

Open an [issue](https://github.com/KutiaIO/azure-observability-report/issues) with the version of the script (in its first lines), the version of PowerShell, the command you ran, and what you expected. For an error with an Azure command, add the versions of the modules: `Get-Module Az.* -ListAvailable`. Issues are public: remove the names and IDs of your environment, and do not attach a report.

For a security problem, follow [SECURITY.md](SECURITY.md) instead.

## Change and test

You need PowerShell 7 or later. This runs the real script with made-up data. It needs no Azure account and no Az module:

```powershell
git clone https://github.com/KutiaIO/azure-observability-report.git
cd azure-observability-report
./tools/New-SampleReport.ps1 -OutputPath ./sample
```

It fails if the collection has an error. Then open `sample/index.html` and look at the pages that you changed. If your change calls another Azure command, add a stand-in for it in `tools/New-SampleReport.ps1`. Test with a real subscription too, with `-TestSubscription`.

Test data must not have names, addresses or IDs from a real environment.

## Pull requests

- Branch off `main` and open the pull request into `main`.
- Keep each pull request to one change, and say how you tested it.
- Write code, commits and documentation in English.
- Add a line under "Unreleased" in [CHANGELOG.md](CHANGELOG.md) when users will notice the change.
- If you change an option, a permission or a page, update the website in `site/`. It is plain HTML, and a push to `main` publishes it.

Contributions are under the [MIT](LICENSE) license.
