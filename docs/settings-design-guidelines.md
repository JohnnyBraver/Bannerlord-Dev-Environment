# Designing settings for Bannerlord mods

Start with the decision a player needs to make. For example, a player who
wants to keep valuable prisoners needs to see which prisoners are eligible,
when the action runs and how to switch it off. Keep the scheduling and
implementation details in the developer guide.

## Organize the Mod Configuration Menu (MCM)

- Keep a small feature's switch and tuning controls together. Put the
  switch first. For several independent actions, show their switches
  together and move less common options to detail groups.
- Declare a setting in the parent group before the first child path.
  MCM can infer a parent from a slash-delimited path and give it an
  unintended order. Give sibling groups distinct `GroupOrder` values
  and declare them in display order.
- Make the layout usable with every section expanded. Check it in the
  game with a long translated label and the smallest supported window.

A prisoner management menu could use these groups.

| Group path | Controls |
| --- | --- |
| `Prisoners/Actions` | Enable ransom, donation and excess prisoner release independently |
| `Prisoners/Actions/Donation` | Minimum tier and ordering |
| `Prisoners/Actions/Release` | Tier limit and perk exceptions |

## Make scope and defaults predictable

Use a checkbox for a binary choice and a single selector for mutually
exclusive policies. State units, thresholds and how equality works.
For “Keep at least 10”, check stocks of 9, 10 and 11. Align slider steps,
stored values and runtime bounds. Give zero a single documented meaning.

Check related defaults together. A parent switch should enable a usable
combination of child actions. Show when a parent prevents an action from
running. Choose useful defaults for ordinary play. Require an explicit choice for
costly or irreversible actions. Explain whether a rule applies in battle,
in town, or in both. Show perk requirements and the precedence of locks,
exclusions and overrides in the hint. Preserve manual protections across
automatic and manual execution paths.

## Review before shipping

1. Trace each visible setting to a single policy used by every relevant
   entry point. Test enabled, disabled, boundary and conflicting cases.
2. Load an existing profile. Preserve the settings ID, folder, serialized
   keys and the meaning of saved dropdown indices. Append options or
   explicitly migrate old values before reordering them.
3. Test a fresh profile and a saved one after restarting the game. Check
   labels, hints, ranges, defaults and whether restart requirements are true.
4. Record changed behavior and any profile migration in the
   [changelog](changelog-guide.md).
