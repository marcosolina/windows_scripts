# Clone all my GitHub repositories

`cloneMyRepos.ps1` clones every repository I own, public and private, into `[DRIVE]:\Workspaces\github-marco`. It asks for the drive letter, reads the list from GitHub on every run, and skips what is already there.

## Run it

One line, from cmd or PowerShell, with nothing cloned first:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/marcosolina/windows_scripts/main/github/cloneMyRepos.ps1 | iex"
```

It needs PowerShell 7 (`winget install Microsoft.PowerShell`). It offers to install Git if it is missing. On a new PC, Git opens a browser window once to sign in to GitHub.

## Options

| Option | What it does |
|---|---|
| `-Drive E` | Uses that drive without asking |
| `-Wipe` | Goes straight to wiping `github-marco` before cloning |
| `-WhatIf` | Shows what would happen and changes nothing |

To pass options, use this form:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((irm https://raw.githubusercontent.com/marcosolina/windows_scripts/main/github/cloneMyRepos.ps1))) -Drive E -WhatIf"
```

## Starting fresh

When the folder already has content, the script asks whether to keep it or wipe it. Before a wipe it lists the uncommitted files, unpushed commits and stashes of every clone, and asks for each one whether to save it, lose it, or cancel.

- Saved work goes to new branches named `wip/<date>-<branch>`. The original branches are not touched.
- Nothing is deleted until every push is confirmed on GitHub and you have typed `github-marco`.
- Clones of repositories that are no longer on GitHub cannot be saved. They are always listed, because they may be the last copy.
- Files ignored by Git, such as `.env`, are never saved. Local tags are not checked.

GitHub caches the script for about 5 minutes, so a change pushed to `main` takes that long to reach the one-line command.
