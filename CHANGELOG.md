# Changelog

## Unreleased

- Fixed: with WoW Forever's gamepad UI on, the first fight or loot after starting the game could make the game block its own gamepad bindings, loot window and buff timers and blame DpadHeal ("DpadHeal has been blocked"), until a /reload. Early in a fresh login DpadHeal could hit a Lua error while checking your action bars, and the game's error handling then ran as DpadHeal's code. That error is fixed. DpadHeal also no longer adds its Reset confirmation to the game's shared popup list; it's now DpadHeal's own small window.
- The game's keybinding menu now lists DpadHeal's bindings by their raw names ("CLICK DpadHealToggle:LeftButton" and so on). DpadHeal's own settings page is where you set the on/off key.

## 1.1.3 (2026-12-05)

- Changed: switching DpadHeal off now puts the real original actions back in your d-pad slots, instead of leaving DpadHeal's action there dressed up with the original's icon. Switching on records whatever is in the slots at that moment. If you switch off mid-fight, the slots act like the originals straight away and the originals go back in when the fight ends.
- Fixed: while DpadHeal is off, a d-pad slot whose original was a macro (one of DpadHeal's own `DH:` heal macros, or a macro from another addon) did nothing when pressed. WoW won't let one macro start another, and the d-pad slot is itself a macro. DpadHeal now runs a copy of the original macro's text instead.

## 1.1.2 (2026-12-04)

- Fixed: with DpadHeal off, or on with no pick, a swapped heal or buff (for example Power Word: Fortitude) did nothing when you had no friendly hard target. Real spells on the gamepad bar fall back to your soft friendly target or yourself, and a plain macro doesn't. DpadHeal's macros now use the same fallbacks: your pick (when on), then your friendly target, your soft friendly target, then yourself. The same applies to a d-pad slot's original spell while DpadHeal is off.
- Fixed: opening `/dph debug` put the cursor in its text box straight away, which made WoW Forever's gamepad UI react and could trigger a "DpadHeal has been blocked" message. Click the text to copy it.
- `/dph debug`: each blocked-action record now also says what DpadHeal had last done (opened settings, opened the debug window, turned on or off).

## 1.1.1 (2026-12-04)

- Fixed: short stutters, mostly in battlegrounds. Changing target (including the automatic target change when you cast at an enemy) no longer makes DpadHeal look through every frame in the UI. Bursts of group changes are handled once, a moment after they settle. Action bar checks only run when a slot's contents actually change. The full frame search runs far less often.
- Fixed: checking the d-pad slots could take 25 ms or more (a stutter) after the gamepad bar had been hidden, for example while a menu was open. DpadHeal now remembers the d-pad slots instead of searching every frame again.
- Fixed: while DpadHeal is off, a d-pad slot whose original was a macro (for example from another addon) showed a question mark. It now shows that macro's own icon.
- Fixed: a d-pad slot's original action (what it does while DpadHeal is off) could be lost and recorded as "empty". A recorded original is no longer replaced just because its slot was found empty.
- `/dph debug` now lists any action the game blocked DpadHeal from doing, with where it happened, to help track down "blocked" messages.
- `/dph debug` now shows how often DpadHeal's background jobs ran and how long they took.

## 1.1.0 (2026-12-03)

- New: **raid mode**, on automatically in a raid. D-pad Up/Down move between groups (Tanks first, then Group 1 to 8), picking the person you last picked in each. D-pad **Right** goes into the group, where Up/Down move between its members, and **Left** goes back out to the groups. You start in your own group. Dead players are skipped during combat. The current group gets a faint outline, and a short message ("Tanks", "Group 3", "Inside Group 3") confirms each move. In a raid, DpadHeal also uses the d-pad Left and Right slots and gives them back when you leave.
- New: buffs you cast on others go to your pick too, so you can buff a raid member by member: Power Word: Fortitude, Prayer of Fortitude, Divine Spirit, Shadow Protection, Levitate, Mark of the Wild, Thorns, the Paladin Blessings, Arcane Intellect, Amplify / Dampen Magic, Water Walking, Water Breathing and Unending Breath.
- Fixed: finding the party and raid frames no longer tests "secret" values (nameplates and other protected frames), which filled the taint log with thousands of "blocked" lines and wasted time at login and on every group change.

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
