# Changelog

## 1.0.2 (2026-12-02)

- Changed: DpadHeal now uses a list of known healing spells (heals, heals over time, shields, cleanses and a few helpful spells cast on others) to decide what goes to your pick, instead of "any helpful spell". Totems, self-buffs and utility spells stay normal spells.
- Fixed: Lightning Shield, Fire Nova and other non-heals were being swapped and failed to cast. They're put back automatically.
- New: `/dph heals` shows which spells on your bars go to your pick. `/dph heal add <spell>` and `/dph heal remove <spell>` adjust the list, and `/dph heal reset` undoes your changes.
- Added Divine Grace (Priest, WoW Forever) to the healing spell list.
- New settings page, **Options > AddOns > DpadHeal > Healing spells**: tick or untick the helpful spells on your bars to choose which go to your pick, or add one by name.

## 1.0.1

- Fixed: when you picked yourself, the highlight also lit up your buff icons and the box around them. It now appears only on real party, raid and player frames.

## 1.0.0 (2026-12-01)

First release.

- D-pad Up and Down pick a party or raid member to heal. During combat, dead members are skipped.
- DpadHeal puts a Prev/Next party action into your gamepad bar's d-pad slots. It doesn't take over any controller buttons, so trigger combos keep working. While DpadHeal is off, each slot does its original action.
- Heals on your bars automatically go to your pick, using `DH:` macros. Attacks still go to your target.
- Your pick is highlighted (wash, border, pulsing glow and pointer) on the default party and raid frames and on frame addons.
- You can bind an on/off key. Off works any time; turning on during combat waits until the fight ends.
- Settings panel, minimap addon menu entry and `/dph` commands, including `/dph reset` to undo every change and `/dph debug` for diagnostics.
- Optionally hides the default focus frame.
