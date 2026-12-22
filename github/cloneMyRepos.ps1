<#
.SYNOPSIS
    Clones every GitHub repository owned by marcosolina, public and private, into
    [DRIVE]:\Workspaces\github-marco.

.DESCRIPTION
    Meant to run from one line, without cloning this repository first (see README.md). The file is
    self-contained for that reason: it must not dot-source or download anything else.

    The repository list comes from the GitHub API on every run, using the login that Git Credential
    Manager already holds, so nothing has to be maintained here. Folders that already exist are
    skipped, which makes it safe to run again.

.PARAMETER Drive
    Drive letter to clone into (E, E: or E:\). Asked for when missing.

.PARAMETER Wipe
    Go straight to wiping [DRIVE]:\Workspaces\github-marco before cloning. Work that is not on GitHub
    is listed first, can be saved to wip/ branches, and the wipe still has to be confirmed.

.PARAMETER WhatIf
    Show what would happen and change nothing.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Drive,
    [switch]$Wipe
)

# Keep the syntax readable by Windows PowerShell 5.1 (no ??, ?. or ternaries): it has to parse the
# whole file before it can reach the version check in Invoke-CloneMyRepos and print the fix.

$script:GitHubOwner = 'marcosolina'
$script:FolderName = 'github-marco'

# ---------------------------------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------------------------------

function Read-Answer {
    param([Parameter(Mandatory)][string]$Prompt)

    $answer = Read-Host -Prompt $Prompt
    # Null means the input was closed. Without this the loops that ask again would never end.
    if ($null -eq $answer) { throw 'There is no keyboard input to read an answer from.' }
    return $answer.Trim()
}

function Invoke-Git {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $output = @(& git -C $Path -c core.quotePath=false -c core.longpaths=true @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
    return [pscustomobject]@{
        Ok    = ($exitCode -eq 0)
        Lines = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
        Error = (@($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join ' ').Trim()
    }
}

# Same as Invoke-Git, for the steps where carrying on after a failure could lose work.
function Invoke-GitOrThrow {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $result = Invoke-Git $Path $Arguments
    if (-not $result.Ok) { throw "git $($Arguments[0]) failed: $($result.Error)" }
    return $result
}

# One comparable form for https, https with a user name, and ssh addresses of the same repository.
function Get-NormalizedUrl {
    param([string]$Url)

    $value = "$Url".Trim() -replace '\\', '/'
    $value = $value -replace '^git@([^:/]+):', '$1/' -replace '^[a-z]+://', '' -replace '^[^/@]+@', ''
    return ($value -replace '/+$', '' -replace '\.git$', '').ToLowerInvariant()
}

function Write-ShortList {
    param([string[]]$Lines, [int]$Max = 8, [string]$Indent = '      ')

    $Lines | Select-Object -First $Max | ForEach-Object { Write-Host "$Indent$_" -ForegroundColor DarkGray }
    if ($Lines.Count -gt $Max) { Write-Host "$Indent... and $($Lines.Count - $Max) more" -ForegroundColor DarkGray }
}

# ---------------------------------------------------------------------------------------------------
# Drive, Git and GitHub
# ---------------------------------------------------------------------------------------------------

function Get-LocalDrive {
    # The type is checked first, so a mapped network drive is never contacted.
    return @([System.IO.DriveInfo]::GetDrives() |
            Where-Object { $_.DriveType -in 'Fixed', 'Removable' } |
            Where-Object { $_.IsReady })
}

function Select-DriveLetter {
    param([string]$Requested)

    $drives = Get-LocalDrive
    $letters = @($drives | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })

    if ($Requested) {
        if ($Requested -match '^\s*([A-Za-z])(:\\?)?\s*$' -and $letters -contains $Matches[1]) {
            return $Matches[1].ToUpperInvariant()
        }
        throw "'$Requested' is not a local drive on this PC. Available: $($letters -join ', ')."
    }

    Write-Host ''
    Write-Host 'Local drives:'
    foreach ($item in $drives) {
        Write-Host ('  {0}  {1,8:N1} GB free  {2}' -f $item.Name.Substring(0, 2), ($item.AvailableFreeSpace / 1GB), $item.VolumeLabel)
    }
    while ($true) {
        $answer = Read-Answer "Which drive letter should the repositories be cloned to? ($($letters -join ', '))"
        if ($answer -match '^([A-Za-z])(:\\?)?$' -and $letters -contains $Matches[1]) {
            return $Matches[1].ToUpperInvariant()
        }
        Write-Host "'$answer' is not one of the local drives above (network drives are not accepted)." -ForegroundColor Yellow
    }
}

function Get-TargetRoot {
    param([Parameter(Mandatory)][string]$DriveLetter)
    return "${DriveLetter}:\Workspaces\$script:FolderName"
}

function Assert-Git {
    if (Get-Command git -ErrorAction SilentlyContinue) { return }

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'Git is not installed. Install it from https://git-scm.com/download/win and run this again.'
    }
    if ((Read-Answer 'Git is not installed. Install it now with winget? (y/n)') -ne 'y') {
        throw 'Git is required. Install it with: winget install --id Git.Git --exact'
    }
    winget install --id Git.Git --exact --source winget | Out-Host

    # The installer changes the saved PATH, not the one of this running process.
    $env:Path = @(
        [Environment]::GetEnvironmentVariable('Path', 'Machine')
        [Environment]::GetEnvironmentVariable('Path', 'User')
    ) -join ';'
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw 'Git still cannot be found. Open a new terminal and run this again.'
    }
}

# Returns the request headers. The token stays in memory and is never written anywhere.
function Get-GitHubHeader {
    $answer = @("protocol=https`nhost=github.com`n`n" | git credential fill 2>$null)
    $token = $answer | Where-Object { $_ -like 'password=*' } | Select-Object -First 1
    if (-not $token) { throw 'Git has no GitHub login and the sign-in was not completed. Run this again and finish the sign-in window.' }

    return @{
        Authorization          = 'Bearer ' + $token.Substring('password='.Length)
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
}

function Get-MyRepository {
    $headers = Get-GitHubHeader

    try { $login = (Invoke-RestMethod 'https://api.github.com/user' -Headers $headers).login }
    catch {
        $status = 0
        if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
        if ($status -eq 401) {
            throw 'GitHub rejected the login saved in Git. See the accounts with "git credential-manager github list", remove the old one with "git credential-manager github logout <account>", then run this again.'
        }
        throw "GitHub could not be reached: $($_.Exception.Message)"
    }
    if ($login -ne $script:GitHubOwner) {
        throw "Git is signed in to GitHub as '$login', not '$script:GitHubOwner'. Sign in with: git credential-manager github login --username $script:GitHubOwner"
    }

    $repositories = @()
    $page = 1
    do {
        $uri = "https://api.github.com/user/repos?affiliation=owner&sort=full_name&per_page=100&page=$page"
        $batch = @(Invoke-RestMethod $uri -Headers $headers | ForEach-Object { $_ })
        $repositories += $batch
        $page++
    } while ($batch.Count -eq 100)

    if (-not $repositories.Count) { throw 'GitHub returned no repositories.' }
    return @($repositories | Sort-Object name | Select-Object name, private, fork, size, clone_url)
}

# ---------------------------------------------------------------------------------------------------
# Finding and saving work that exists only on this PC
# ---------------------------------------------------------------------------------------------------

function Test-SecretName {
    param([string]$FileName)

    if ($FileName -match '\.(example|sample|template|pub)"?$') { return $false }
    return $FileName -match '(^|/)\.env(\.[^/]*)?"?$|\.(pem|key|pfx|p12|ppk|jks|keystore|kdbx)"?$|(^|/)id_(rsa|dsa|ecdsa|ed25519)[^/]*$|(secret|credential|password)[^/]*$'
}

# What would be lost if this entry of github-marco were deleted.
#   Problem  why it cannot be saved to GitHub, empty when it can
#   Items    what has to be pushed: the uncommitted changes, branches with unpushed commits, stashes
function Get-LocalWork {
    param(
        [Parameter(Mandatory)][System.IO.FileSystemInfo]$Entry,
        [Parameter(Mandatory)][hashtable]$RepositoriesByUrl,
        [Parameter(Mandatory)][hashtable]$FetchErrors
    )

    $path = $Entry.FullName
    $work = [pscustomobject]@{
        Name = $Entry.Name; Path = $path; Private = $false; Problem = ''; Note = ''
        Changes = @(); Items = @(); Secrets = @(); Ignored = @()
    }

    # Checked by hand, because git run in a plain folder would answer for a repository further up.
    if (-not (Test-Path -LiteralPath (Join-Path $path '.git'))) {
        # An empty folder holds nothing to lose.
        if ($Entry.PSIsContainer -and -not (Get-ChildItem -LiteralPath $path -Force | Select-Object -First 1)) { return $work }
        $work.Problem = 'not a Git repository'
        return $work
    }

    $origin = Invoke-Git $path @('remote', 'get-url', 'origin')
    $repository = $null
    if ($origin.Ok) { $repository = $RepositoriesByUrl[(Get-NormalizedUrl $origin.Lines[0])] }
    if (-not $repository) {
        $work.Problem = 'not in your GitHub list (deleted, renamed, or not yours): this may be the last copy'
        $last = Invoke-Git $path @('log', '-1', '--format=%cs %s')
        if ($last.Ok) { $work.Note = "last commit: $($last.Lines[0])" }
        return $work
    }
    $work.Private = [bool]$repository.private
    if ($FetchErrors[$path]) { $work.Note = 'GitHub could not be asked for its latest state, so this may be incomplete' }

    $status = Invoke-Git $path @('status', '--porcelain=v1', '--untracked-files=all')
    $branches = Invoke-Git $path @('for-each-ref', '--format=%(refname:lstrip=2)', 'refs/heads')
    $stashes = Invoke-Git $path @('stash', 'list', '--format=%H %gs')
    foreach ($result in $status, $branches, $stashes) {
        if (-not $result.Ok) {
            $work.Problem = "Git could not read it: $($result.Error)"
            return $work
        }
    }

    $files = @()
    $head = Invoke-Git $path @('symbolic-ref', '--short', '--quiet', 'HEAD')
    $current = 'detached'
    if ($head.Ok) { $current = $head.Lines[0] }

    if ($status.Lines.Count) {
        $work.Changes = $status.Lines
        $files += $status.Lines | ForEach-Object { $_.Substring(3) }
        $work.Items += [pscustomobject]@{ Kind = 'changes'; Revision = 'HEAD'; Name = $current; Text = "$($status.Lines.Count) uncommitted file(s) on $current" }
    }

    $candidates = @($branches.Lines | ForEach-Object { [pscustomobject]@{ Name = $_; Revision = "refs/heads/$_"; Not = @('--remotes') } })
    if (-not $head.Ok) { $candidates += [pscustomobject]@{ Name = 'detached'; Revision = 'HEAD'; Not = @('--remotes', '--branches', '--tags') } }
    foreach ($candidate in $candidates) {
        $count = Invoke-Git $path (@('rev-list', '--count', $candidate.Revision, '--not') + $candidate.Not)
        if (-not $count.Ok) {
            $work.Problem = "Git could not read $($candidate.Name): $($count.Error)"
            return $work
        }
        if ([int]$count.Lines[0] -eq 0) { continue }

        $files += (Invoke-Git $path (@('log', '--name-only', '--format=', $candidate.Revision, '--not') + $candidate.Not)).Lines
        $text = "$($count.Lines[0]) unpushed commit(s) on $($candidate.Name)"
        $changes = $work.Items | Where-Object { $_.Kind -eq 'changes' -and $_.Name -eq $candidate.Name }
        if ($changes) {
            # The commit made for the uncommitted files sits on top of these, so one branch saves both.
            $changes.Text += ", $text"
        }
        else {
            $work.Items += [pscustomobject]@{ Kind = 'branch'; Revision = $candidate.Revision; Name = $candidate.Name; Text = $text }
        }
    }

    for ($i = 0; $i -lt $stashes.Lines.Count; $i++) {
        $hash, $title = $stashes.Lines[$i] -split ' ', 2
        $files += (Invoke-Git $path @('stash', 'show', '--name-only', '--include-untracked', "stash@{$i}")).Lines
        $work.Items += [pscustomobject]@{ Kind = 'stash'; Revision = $hash; Name = "stash-$i"; Text = "stash: $title" }
    }

    $work.Secrets = @($files | Where-Object { $_ -and (Test-SecretName $_) } | Sort-Object -Unique)
    # Whole ignored folders (node_modules, target) end with a slash and can be built again, so only
    # single files are worth naming.
    $work.Ignored = @((Invoke-Git $path @('ls-files', '--others', '--ignored', '--exclude-standard', '--directory')).Lines | Where-Object { $_ -notlike '*/' })
    return $work
}

# Commits the working tree, new files included, without touching the clone: a copy of the index is
# used and no branch moves. If the wipe is cancelled later, the clone is exactly as it was.
function New-SnapshotCommit {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Message
    )

    $index = (Invoke-GitOrThrow $Path @('rev-parse', '--path-format=absolute', '--git-path', 'index')).Lines[0]
    $copy = "$index.wip-snapshot"
    if (Test-Path -LiteralPath $index) { Copy-Item -LiteralPath $index -Destination $copy -Force }

    $previous = $env:GIT_INDEX_FILE
    $env:GIT_INDEX_FILE = $copy
    try {
        $null = Invoke-GitOrThrow $Path @('add', '--all')

        # Anything still unstaged, or a nested repository, would be left out of the commit silently.
        $left = @((Invoke-GitOrThrow $Path @('status', '--porcelain=v1', '--untracked-files=all')).Lines | Where-Object { $_[1] -ne ' ' })
        if ($left.Count) { throw "these changes cannot be committed from here: $($left -join ', ')" }
        $nested = @((Invoke-GitOrThrow $Path @('diff', '--cached', '--raw')).Lines | Where-Object { $_ -match '^:\d{6} 160000 ' })
        if ($nested.Count) { throw "it contains another Git repository or a changed submodule: $(($nested | ForEach-Object { ($_ -split "`t")[-1] }) -join ', ')" }

        $tree = (Invoke-GitOrThrow $Path @('write-tree')).Lines[0]
        $arguments = @('commit-tree', $tree, '-m', $Message)
        $parent = Invoke-Git $Path @('rev-parse', '--quiet', '--verify', 'HEAD')
        if ($parent.Ok) { $arguments += @('-p', $parent.Lines[0]) }
        return (Invoke-GitOrThrow $Path $arguments).Lines[0]
    }
    finally {
        $env:GIT_INDEX_FILE = $previous
        Remove-Item -LiteralPath $copy, "$copy.lock" -Force -ErrorAction SilentlyContinue
    }
}

# Pushes everything pending in one clone to new wip/ branches and returns their names. Throws unless
# GitHub confirms each of them.
function Save-LocalWork {
    param(
        [Parameter(Mandatory)]$Work,
        [Parameter(Mandatory)][string]$Stamp,
        [Parameter(Mandatory)][string]$Message
    )

    $targets = @(foreach ($item in $Work.Items) {
            if ($item.Kind -eq 'changes') { $hash = New-SnapshotCommit -Path $Work.Path -Message $Message }
            else { $hash = (Invoke-GitOrThrow $Work.Path @('rev-parse', '--verify', $item.Revision)).Lines[0] }
            [pscustomobject]@{ Hash = $hash; Branch = "wip/$Stamp-$($item.Name)" }
        })

    $null = Invoke-GitOrThrow $Work.Path (@('push', '--quiet', 'origin') + @($targets | ForEach-Object { "$($_.Hash):refs/heads/$($_.Branch)" }))

    $remote = (Invoke-GitOrThrow $Work.Path @('ls-remote', '--heads', 'origin')).Lines
    foreach ($target in $targets) {
        if ($remote -notcontains "$($target.Hash)`trefs/heads/$($target.Branch)") { throw "GitHub does not show the branch $($target.Branch) after the push" }
    }
    return @($targets | ForEach-Object { $_.Branch })
}

# ---------------------------------------------------------------------------------------------------
# Wipe
# ---------------------------------------------------------------------------------------------------

function Write-LocalWork {
    param([Parameter(Mandatory)]$Work)

    $visibility = ''
    if (-not $Work.Problem) {
        $visibility = ' [PUBLIC]'
        if ($Work.Private) { $visibility = ' [private]' }
    }
    Write-Host "  $($Work.Name)$visibility" -ForegroundColor White
    if ($Work.Problem) { Write-Host "    $($Work.Problem)" -ForegroundColor Yellow }
    if ($Work.Note) { Write-Host "    $($Work.Note)" -ForegroundColor DarkGray }
    foreach ($item in $Work.Items) {
        Write-Host "    $($item.Text)"
        if ($item.Kind -eq 'changes') { Write-ShortList $Work.Changes }
    }
    if ($Work.Secrets.Count) {
        Write-Host '    These look like secrets, check them before saving to GitHub:' -ForegroundColor Red
        Write-ShortList $Work.Secrets
    }
}

# Asks what to do with each entry and returns the ones to save, or $null when the wipe is cancelled.
function Select-WorkToSave {
    param([object[]]$Pending)

    $toSave = @()
    $forAll = @{}
    foreach ($work in $Pending) {
        $canSave = -not $work.Problem
        # "For all" never crosses from work that can be saved to entries that can only be lost.
        $answer = $forAll[$canSave]
        if ($answer -eq 's' -and $work.Secrets.Count) { $answer = $null }

        while (-not $answer) {
            if ($canSave) { $prompt = "$($work.Name): [S]ave to GitHub, [L]ose it, [C]ancel the wipe (SA or LA for all the remaining)" }
            else { $prompt = "$($work.Name) cannot be saved: [L]ose it, [C]ancel the wipe (LA for all that cannot be saved)" }
            switch (Read-Answer $prompt) {
                's' { if ($canSave) { $answer = 's' } }
                'sa' { if ($canSave) { $answer = 's'; $forAll[$canSave] = 's' } }
                'l' { $answer = 'l' }
                'la' { $answer = 'l'; $forAll[$canSave] = 'l' }
                'c' { return $null }
            }
        }
        if ($answer -eq 's') { $toSave += $work }
    }
    return , $toSave
}

function Remove-TargetRoot {
    param([Parameter(Mandatory)][string]$Root)

    # The only folder this script may ever delete, and only when it is a real folder.
    if ((Split-Path $Root -Leaf) -ne $script:FolderName -or (Split-Path (Split-Path $Root -Parent) -Leaf) -ne 'Workspaces') {
        throw "Refusing to delete $Root."
    }
    if ((Get-Item -LiteralPath $Root -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "$Root is a link to another folder, so it is not deleted."
    }

    # Renaming fails as a whole when anything inside is in use, so a locked file is found before the
    # first file is deleted rather than halfway through.
    $doomed = "$Root.deleting-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    try { [System.IO.Directory]::Move($Root, $doomed) }
    catch {
        throw "$Root is in use, so nothing was deleted. Close the editors, terminals and programs that have it open, then run this again. ($($_.Exception.Message))"
    }
    try { Remove-Item -LiteralPath $doomed -Recurse -Force -ErrorAction Stop }
    catch { Write-Warning "Part of the old folder could not be deleted, remove it by hand: $doomed ($($_.Exception.Message))" }
}

# Returns the wip/ branches that were pushed. Throws when the wipe does not happen.
function Clear-TargetRoot {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][object[]]$Repositories
    )

    $repositoriesByUrl = @{}
    foreach ($repository in $Repositories) { $repositoriesByUrl[(Get-NormalizedUrl $repository.clone_url)] = $repository }

    Write-Host ''
    Write-Host "Checking $Root for work that is not on GitHub..." -ForegroundColor Cyan
    $entries = @(Get-ChildItem -LiteralPath $Root -Force)

    # A branch deleted on GitHub still looks pushed until the clone is told, so ask for the latest state.
    $fetchErrors = @{}
    if (-not $WhatIfPreference) {
        $toFetch = @($entries | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') } | Where-Object {
                $origin = Invoke-Git $_.FullName @('remote', 'get-url', 'origin')
                $origin.Ok -and $repositoriesByUrl.ContainsKey((Get-NormalizedUrl $origin.Lines[0]))
            } | ForEach-Object { $_.FullName })
        $toFetch | ForEach-Object -ThrottleLimit 8 -Parallel {
            $null = git -C $_ fetch --prune --quiet origin 2>&1
            if ($LASTEXITCODE -ne 0) { $_ }
        } | ForEach-Object { $fetchErrors[$_] = $true }
    }

    $all = @($entries | ForEach-Object { Get-LocalWork -Entry $_ -RepositoriesByUrl $repositoriesByUrl -FetchErrors $fetchErrors })
    $savable = @($all | Where-Object { -not $_.Problem -and $_.Items.Count })
    $lost = @($all | Where-Object { $_.Problem })
    $unsure = @($all | Where-Object { -not $_.Problem -and -not $_.Items.Count -and $_.Note })
    $ignored = @($all | Where-Object { $_.Ignored.Count })

    if ($savable.Count) {
        Write-Host ''
        Write-Host 'Work that is only on this PC:' -ForegroundColor Yellow
        $savable | ForEach-Object { Write-LocalWork $_ }
    }
    if ($lost.Count) {
        Write-Host ''
        Write-Host 'Cannot be saved to GitHub, a wipe deletes it for good:' -ForegroundColor Yellow
        $lost | ForEach-Object { Write-LocalWork $_ }
    }
    if ($unsure.Count) {
        Write-Host ''
        Write-Host "Could not be compared with GitHub just now, going by the last known state: $(($unsure | ForEach-Object { $_.Name }) -join ', ')" -ForegroundColor Yellow
    }
    if ($ignored.Count) {
        Write-Host ''
        Write-Host 'Ignored by Git, so never saved and lost in a wipe:' -ForegroundColor Yellow
        foreach ($work in $ignored) {
            Write-Host "  $($work.Name)" -ForegroundColor White
            Write-ShortList $work.Ignored -Max 5
        }
    }
    if (-not ($savable.Count + $lost.Count)) { Write-Host 'Everything committed in these clones is on GitHub.' -ForegroundColor Green }

    if ($WhatIfPreference) {
        Write-Host ''
        Write-Host "What if: $Root would be wiped after asking about the work above. This list uses the last known state of GitHub." -ForegroundColor Magenta
        return
    }

    $toSave = @()
    if ($savable.Count + $lost.Count) {
        Write-Host ''
        $toSave = Select-WorkToSave -Pending ($savable + $lost)
        if ($null -eq $toSave) { throw 'Wipe cancelled, nothing was deleted.' }
    }

    $pushed = @()
    if ($toSave.Count) {
        $message = Read-Answer 'Commit message (Enter for "WIP saved before wiping github-marco")'
        if (-not $message) { $message = 'WIP saved before wiping github-marco' }
        $stamp = Get-Date -Format 'yyyy-MM-dd-HHmmss'
        foreach ($work in $toSave) {
            try {
                foreach ($branch in (Save-LocalWork -Work $work -Stamp $stamp -Message $message)) {
                    $pushed += "$($work.Name): $branch"
                    Write-Host "  Saved $($work.Name) to $branch" -ForegroundColor Green
                }
            }
            catch {
                $already = ''
                if ($pushed.Count) { $already = " Already on GitHub: $($pushed -join '; ')." }
                throw "$($work.Name) could not be saved, so the wipe is cancelled and nothing was deleted.$already Reason: $($_.Exception.Message)"
            }
        }
    }

    Write-Host ''
    Write-Host "This deletes $Root and everything in it ($($entries.Count) entries)." -ForegroundColor Red
    if ((Read-Answer "Type $script:FolderName to confirm") -ne $script:FolderName) {
        $already = ''
        if ($pushed.Count) { $already = " The saved work stays on GitHub: $($pushed -join '; ')." }
        throw "Wipe cancelled, nothing was deleted.$already"
    }

    # Windows refuses to move the folder a process is standing in.
    Set-Location -LiteralPath ([System.IO.Path]::GetPathRoot($Root))
    [Environment]::CurrentDirectory = [System.IO.Path]::GetPathRoot($Root)
    Write-Host 'Deleting...'
    Remove-TargetRoot -Root $Root
    Write-Host 'Folder wiped.' -ForegroundColor Green
    return $pushed
}

# ---------------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------------

function Invoke-CloneMyRepos {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Drive, [switch]$Wipe)

    # Through iex a #Requires line is only a comment, so the version is checked here instead.
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        throw 'This ran in Windows PowerShell 5.1, and PowerShell 7 is required: run the line again starting with pwsh instead of powershell. If pwsh is not found, install it first with winget install Microsoft.PowerShell.'
    }

    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $previousPrompt = $env:GIT_TERMINAL_PROMPT
    $previousEncoding = [Console]::OutputEncoding
    try {
        # Git writes UTF-8, and its sign-in window is wanted here, never a prompt in the terminal.
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()
        $env:GIT_TERMINAL_PROMPT = '0'

        Assert-Git
        $root = Get-TargetRoot -DriveLetter (Select-DriveLetter -Requested $Drive)

        Write-Host ''
        Write-Host 'Reading your repositories from GitHub...' -ForegroundColor Cyan
        $repositories = @(Get-MyRepository)
        $privateCount = @($repositories | Where-Object { $_.private }).Count
        Write-Host ('{0} repositories: {1} public, {2} private, about {3:N1} GB.' -f $repositories.Count, ($repositories.Count - $privateCount), $privateCount, (($repositories | Measure-Object size -Sum).Sum / 1MB))
        Write-Host "Destination: $root"

        $saved = @()
        $hasContent = (Test-Path -LiteralPath $root) -and (Get-ChildItem -LiteralPath $root -Force | Select-Object -First 1)
        $wipeNow = $Wipe -and $hasContent
        if ($hasContent -and -not $Wipe -and -not $WhatIfPreference) {
            do {
                $answer = Read-Answer "$root already has content. [K]eep it and add what is missing, or [W]ipe it and start fresh? (Enter = K)"
            } until ($answer -in '', 'k', 'w')
            $wipeNow = $answer -eq 'w'
        }
        if ($wipeNow) { $saved = @(Clear-TargetRoot -Root $root -Repositories $repositories) }

        if (-not (Test-Path -LiteralPath $root)) { $null = New-Item -ItemType Directory -Path $root -Force }

        $cloned = @(); $skipped = @(); $failed = @(); $notClones = @()
        $position = 0
        foreach ($repository in $repositories) {
            $position++
            $destination = Join-Path $root $repository.name
            $kind = 'public'
            if ($repository.private) { $kind = 'private' }

            if (-not ($WhatIfPreference -and $wipeNow) -and (Test-Path -LiteralPath $destination)) {
                if (Test-Path -LiteralPath (Join-Path $destination '.git')) { $skipped += $repository.name; continue }
                if (Get-ChildItem -LiteralPath $destination -Force | Select-Object -First 1) { $notClones += $repository.name; continue }
            }
            if ($WhatIfPreference) {
                Write-Host "What if: clone $($repository.name) ($kind)" -ForegroundColor Magenta
                $cloned += $repository.name
                continue
            }

            Write-Host ''
            Write-Host "[$position/$($repositories.Count)] $($repository.name) ($kind)" -ForegroundColor Cyan
            # No --branch: some repositories use main and some master, and Git picks the default one.
            git clone --config core.longpaths=true $repository.clone_url $destination | Out-Host
            if ($LASTEXITCODE -eq 0) { $cloned += $repository.name } else { $failed += $repository.name }
        }

        $strangers = @()
        if (-not $wipeNow -and (Test-Path -LiteralPath $root)) {
            $names = @($repositories | ForEach-Object { $_.name })
            $strangers = @(Get-ChildItem -LiteralPath $root -Force | Where-Object { $names -notcontains $_.Name } | ForEach-Object { $_.Name })
        }

        $clonedLabel = 'Cloned'
        if ($WhatIfPreference) { $clonedLabel = 'Would be cloned' }
        Write-Host ''
        Write-Host "$clonedLabel`: $($cloned.Count)   Already there: $($skipped.Count)   Failed: $($failed.Count)" -ForegroundColor Green
        if ($failed.Count) {
            Write-Host 'Failed (the reason is shown above, run this again to retry; delete the folder first if one was left behind):' -ForegroundColor Red
            Write-ShortList $failed -Max 100 -Indent '  '
        }
        if ($notClones.Count) {
            Write-Host 'Not cloned, because a folder with that name exists and is not a Git clone:' -ForegroundColor Yellow
            Write-ShortList $notClones -Max 100 -Indent '  '
        }
        if ($strangers.Count) {
            Write-Host 'In the folder but not in your GitHub list (deleted, renamed, or added by hand). Left as they are:' -ForegroundColor Yellow
            Write-ShortList $strangers -Max 100 -Indent '  '
        }
        if ($saved.Count) {
            Write-Host 'Work saved on GitHub before the wipe, to merge when you want it back:' -ForegroundColor Yellow
            Write-ShortList $saved -Max 100 -Indent '  '
        }
    }
    finally {
        $env:GIT_TERMINAL_PROMPT = $previousPrompt
        [Console]::OutputEncoding = $previousEncoding
    }
}

# Dot-sourcing loads the functions without running anything, which is how they are tested.
if ($MyInvocation.InvocationName -ne '.') {
    try { Invoke-CloneMyRepos @PSBoundParameters }
    catch {
        Write-Host ''
        Write-Host $_.Exception.Message -ForegroundColor Red
    }
}
