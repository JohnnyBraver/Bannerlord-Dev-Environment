# Bannerlord development environment

Build, test and package independent Mount & Blade II: Bannerlord modules on
Windows. A workspace can be private while its mods and the reusable GitHub
workflow are public. Each child keeps its own Git history.

See [MCM settings design](docs/settings-design-guidelines.md) for configuration changes and [writing release notes](docs/changelog-guide.md) for versioning and GitHub draft examples.

## Start a workspace

Install Git, PowerShell 7.3+, the .NET 8 SDK, .NET Framework 4.7.2 or later,
Bannerlord and any third-party modules your projects require. Use a short
checkout path for .NET Framework test tools.

1. Use this repository as a template, or clone it if you want to merge
   upstream updates later. For a clone, rename the original remote to
   `upstream` and add your own empty repository as `origin`.
2. Open `Bannerlord-Dev-Environment.code-workspace` from the new checkout.
3. In PowerShell, replace the example path with your installation directory.

```powershell
./scripts/setup.ps1 -GameRoot 'C:\Games\Mount & Blade II Bannerlord' -WhatIf
./scripts/setup.ps1 -GameRoot 'C:\Games\Mount & Blade II Bannerlord'
./scripts/new-mod.ps1 -Id CaravanTools -Name 'Caravan Tools'
./scripts/test-all.ps1
```

Setup uses [workspace.example.json](workspace.example.json) unless you create
`workspace.json`. The example clones the module starter. The generator
creates an independent Git repository, stages the starter files, builds
and tests the module. Review its staged changes and commit inside the
new folder. The parent ignores child repositories and `config/local.props`.

## Recreate a workspace

Copy the example to `workspace.json` and add a row per checkout. Each
`name` is a direct child folder beginning with `Bannerlord-`. Each
`remote` is a GitHub owner/repository pair. Choose the visibility of the
workspace before committing your inventory. The optional modes are

| Mode | Setup behavior |
| --- | --- |
| `remote` (default) | Clone a missing repository from GitHub |
| `local` | Keep a local checkout or restore it from an explicit source directory |
| `pending` | Skip this entry until its repository is ready |

Run `./scripts/setup.ps1 -WhatIf` to preview and `./scripts/setup.ps1` to
apply. Setup checks existing origins and leaves branches, local edits and
game settings intact. Use `-SkipRepositories` for configuration only.
`-SourceRoot` clones from same-named local repositories instead of GitHub.
These clones use their source paths as origins and copy committed work only.
Supply the same source root when rerunning setup for local clones.

## Work on modules

```powershell
./scripts/build-all.ps1
./scripts/test-all.ps1
./scripts/new-mod.ps1 -Id MarketNotes -Name 'Market Notes' -Local CaravanTools -External Harmony
$repo = './Bannerlord-Market-Notes'
./scripts/test.ps1 -Repository $repo
./scripts/package.ps1 -Repository $repo
./scripts/deploy.ps1 -Repository $repo -WhatIf
```

Keep the ID, assembly, namespace and manifest in sync. Local dependencies
come from sibling projects. External dependencies resolve from the game
installation. Inspect [common aliases](config/dependencies.json) for examples.
The workspace discovers tracked manifests and builds dependencies first.
If a workspace also contains a combined solution, set `combinedRepository`
in its inventory and use `-Layout Split` to select individual repos.
Workspace-specific verification can live in `workspace/verify.ps1`, receiving
`-Catalog`, `-WorkspaceRoot` and `-NoRestore`. Only run trusted scripts.

Build and test leave the game installation alone. Packaging writes a ZIP
under `artifacts/`. Generated manifests omit native game version pins by
default. Use `-GameVersionMode Installed` to use installed versions.
Deployment writes to the game directory when you omit `-WhatIf`.
Keep machine paths, game assemblies, player data and generated output out
of commits. Test changes to save formats and dependencies with a backup.

## Release a module

Review the module workflow reference before enabling Actions. The shared
[workflow](.github/workflows/mod-release.yml) checks version changes and
tags validated releases on main. The first push to a new branch has no
comparison base. The workflow reads the section matching each planned
version from the source commit before pushing tags. A missing, empty or
duplicate section blocks tagging. After the push, it creates an unpublished
GitHub draft for each tag. Reruns preserve existing releases and edited notes.

For a single module, write full notes under a heading such as
`## v1.2.3` in CHANGELOG.md. Fetch the version tag, check out its source
on a clean branch and verify that the environment and dependencies are clean.

```powershell
./scripts/release.ps1 -Repository $repo
# Review the local inventory commit and the ZIP before uploading a draft.
./scripts/release.ps1 -Repository $repo -Draft
```

Preparation tests isolated checkouts and commits `releases/<version>.json`
locally. Push that commit separately. The draft step uses GitHub CLI to
attach the verified ZIP and full release.json. If no draft exists, this
also creates one from the tagged changelog section. Review any existing
files before retrying a partial upload. Publishing remains manual.

## Verify changes to this template

Run `tests/Test-Provision.ps1`, `tests/Test-Workspace.ps1` and
`tests/Test-Release.ps1` with Git and PowerShell. With the starter and
game configured, also run `tests/Test-Template.ps1` and
`tests/Test-ReleaseRecords.ps1`. The latter uses a mock GitHub upload.
