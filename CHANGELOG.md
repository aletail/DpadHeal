# Changelog

## Unreleased

- Fixed: self-only spells such as Lightning Shield and Inner Fire were treated as heals and swapped for "cast on my pick" macros, so they failed to cast. Only heals that can target others are swapped now, and spells swapped by mistake are put back when you log in.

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
