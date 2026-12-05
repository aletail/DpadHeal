# DpadHeal

Controller healing for **WoW Forever**'s gamepad UI. D-pad **Up / Down** pick the party member you want to heal. Your heals go to that person, while your attacks still go to your target.

> **Disclaimer:** DpadHeal was coded by Claude, an AI that has never pressed a d-pad, held a controller, or been yelled at for letting the tank die. It got here through about 40 rounds of "that didn't work, here's my `/dph debug`" from someone who had. All bugs are lovingly AI-generated; all fixes were earned in combat.

DpadHeal adds to the game's own UI instead of replacing it. It uses your existing party frames and gamepad bar, and it doesn't take over any controller buttons, so trigger combos on the d-pad keep working.

## Features

- **D-pad party selection:** Up and Down move your heal pick through you and your party. During combat, dead members are skipped. Out of combat you can still pick them, so you can resurrect them.
- **Raid mode** (automatic in a raid): Up/Down move between groups (Tanks first, then Group 1 to 8). **Right** goes into a group, where Up/Down move between its members, and **Left** goes back out. Each group remembers who you last picked in it, and you start in your own group.
- **Heals go to your pick automatically:** heals on your bars are sent to the member you picked. If you have no friendly pick, they go to your target as usual. Attacks always go to your target.
- **Highlight on your party frames:** your pick gets a soft green highlight, a pulsing glow and a pointer. This works on the default party and raid frames and on frame addons such as Cell, Grid2, VuhDo and ElvUI.
- **On/off key:** bind any key or controller button (for example a stick click). You can turn DpadHeal **off** any time. If you turn it **on** during combat, it switches on once the fight ends.
- **Tidy UI:** it optionally hides the default focus frame. Settings are under **Options → AddOns → DpadHeal** and in the minimap addon menu.

## Important: what DpadHeal changes

DpadHeal makes two changes to your action bars. Both can be undone in one step.

1. **Your d-pad Up and Down slots** (plus Left and Right while you're in a raid) on the gamepad bar get small DpadHeal actions with arrow icons. Whatever was in those slots before is remembered. While DpadHeal is off, the slots do that original action again.
2. **Your healing spells** are replaced by small macros named `DH:<spell>` that cast on your d-pad pick first, then (like the gamepad bar's own spells) on your friendly target, your soft friendly target, or yourself. They keep the same icon and tooltip, and they're how heals reach your pick. Only spells on DpadHeal's list of known spells are swapped: heals, heals over time, shields, cleanses, buffs you cast on others (Fortitude, Mark of the Wild, Blessings, Arcane Intellect...) and a few other helpful spells. Totems, self-buffs and other spells are never touched. Spells that can both heal and damage, such as Holy Shock and Penance, are left alone. Choose which spells are swapped under **Options → AddOns → DpadHeal → Healing spells**: tick or untick spells, or add one by name. The commands `/dph heals` and `/dph heal add|remove <spell>` do the same from chat.

**To undo everything,** type `/dph reset` or click **Reset DpadHeal...** in the settings. Your d-pad slots and heals go back to how they were, DpadHeal's macros are deleted, and DpadHeal is turned off. The d-pad slots are also put back when you log out, so disabling the addon leaves your bars as they were.

DpadHeal uses your **focus** as the heal pick, so it isn't a good fit if you also use focus for other things, such as interrupts.

## Install

1. Download the latest release and unzip it into:
   `World of Warcraft\_forever_\Interface\AddOns\`
2. Make sure the folder is called `DpadHeal` and contains `DpadHeal.toc`.
3. Turn on the gamepad UI, log in, and press d-pad Up or Down.

## Commands

| Command | What it does |
| --- | --- |
| `/dph` | Open settings |
| `/dph toggle` | Turn DpadHeal on or off (out of combat) |
| `/dph heals` | List the spells on your bars that go to your pick |
| `/dph heal add <spell>` / `/dph heal remove <spell>` | Send a spell to your pick, or keep it a normal spell (`/dph heal reset` undoes your changes) |
| `/dph reset` | Undo all of DpadHeal's changes and turn it off |
| `/dph debug` | Show diagnostic info (selectable text, handy for bug reports) |

## Settings

- **Enabled:** on or off.
- **On/off key:** click it, then press a key or controller button.
- **Selection:** *Focus* (heals go to your pick, attacks to your target) or *Target* (your pick becomes your target).
- **Buttons:** d-pad Up/Down, Down/Up (reversed) or Left/Right.
- **Send heals to my pick automatically.**
- **Hide the default focus frame.**

## Known limitations

- Built for WoW Forever's **gamepad UI**. It finds the d-pad slots on that bar, so it won't set up the d-pad without it.
- Addons can't change your bars during combat. Icons may only update after a fight, and new heals you add are switched after combat.
- Offline party members can't be skipped. The game doesn't let secure addon code check that.
- In a raid, DpadHeal also uses your d-pad Left and Right slots, and gives them back when you leave the raid. Tanks are found from the raid's Main Tank assignments or players' tank role. Changes to the raid during a fight are picked up when it ends.

## Reporting bugs

Please open an issue with:
- what you did and what happened instead,
- the output of `/dph debug` (click it, then Ctrl+A and Ctrl+C),
- any Lua error text (`/console scriptErrors 1` shows errors in game).

## Updating for new patches

Each WoW Forever patch changes the interface number. If the game lists DpadHeal as *out of date*, update the `## Interface:` line in `DpadHeal.toc`. You can find the current number with:

```
/run print(select(4, GetBuildInfo()))
```

## License

MIT. See [LICENSE](LICENSE).
