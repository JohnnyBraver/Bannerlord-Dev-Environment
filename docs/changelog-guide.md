# Writing release notes

Compare the tagged source with the previous public release of this module.
Start with what players can do, what changed for an existing save and any
action required after installation. Mention implementation details when
they explain a compatibility, safety or performance change.

## From changelog to GitHub draft

Keep the newest release near the top of `CHANGELOG.md`. Give the manifest
version exactly one nonempty level-two section. An unreleased section may
precede it. The [draft generator](../scripts/Bannerlord.Provenance.ps1)
selects the matching version at the source commit, omits its heading and
stops at the next level-two heading. Use level-three headings inside the
release. Older repositories can use `publish/<Id>_CHANGELOG.md` when the
root changelog is absent.

```markdown
## [v0.8.1] - 2026-06-12

### Changed

- **Donation limit** now follows the settlement's capacity. Existing profiles can keep their other settings.

### Fixed

- **Locked supplies** stay in inventory when automatic sales run twice during one visit.
```

The example is illustrative. Include only applicable sections. Use one
concrete outcome per bullet. Explain changed defaults and profile resets.
Omit build logs, test counts, abandoned experiments and routine refactors.
Distinguish a recommendation from an action that actually spends gold.

## Choose and review the version

- For a pre-1.0 module, a compatible fix generally warrants a patch.
  A new player workflow, material change of defaults or required provider
  migration generally warrants a minor release. Follow the module's own
  version policy and review the entire pending change together.
- Check previous public releases and tags before choosing a number.
  Align the manifest, project, file and assembly versions. Keep working
  dependency minimums unless a new API or behavior requires a higher one.
- Review compatibility in both directions for shared libraries. Document
  changed contracts, callback order and behavior even when signatures stay
  the same. Show what existing callers must change. Record tested versions
  separately from minimum requirements.
- Check the [settings review](settings-design-guidelines.md) when changing
  configuration. Verify the draft, ZIP and metadata before publishing.
  For a separate distribution site, summarize changes since its own last
  release, including any intervening GitHub-only patches.
