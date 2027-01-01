# Flexible Contracts for Farming Simulator 25

By Surfin Cowboy Modding.

## [⬇ Download here (FS25_SCG_FlexibleContracts.zip)](https://github.com/SurfinCowboy/FS25_FlexibleContracts/releases/latest/download/FS25_SCG_FlexibleContracts.zip)

**Use only that link.** The green "Code" button and the "Source code" files on the release page do not work as a mod.

The link starts working with the first public release. Until then the mod is in testing.

## What it does

Take a baling contract with a round baler, a square baler or a forage wagon, whichever you own. The base game only lets you use the exact bale shape the contract asks for.

- **Baling contracts** accept round balers, square balers, forage wagons and windrowers. Always on.
- **Contract bales belong to your farm** as soon as they are made, so you can load and sell them, and they stay yours after you collect the money. On at first.
- **A finished contract you have not collected** keeps its field open after you save and reload. On at first.

These are all off until you turn them on:

- Work a finished field, until you collect
- Contract payout: 100% (no change) to 500%, or Deactivated
- Harvest: keep the straw, or allow swathing
- Mowing: keep the grass
- Tedding: keep the hay
- Pick stones on plowing, cultivating and sowing contracts
- Cultivate again on a sowing contract, if you sowed the wrong crop

## Borrowed machines

This part needs our [Store Options](https://github.com/SurfinCowboy/FS25_StoreOptions) mod, 0.9.16.0 or newer.

Press Borrow Items on a contract, and a window opens where you set up the machines before they arrive: trailer size or tank capacity, a crop tank for a forage harvester, working width, working speed and usage.

- On harvest and chaff contracts one big trailer can take the place of several of the same kind. "Fits the crop" picks the size for that field.
- Every change adds a little to the lease cost. The window shows the cost before you borrow.
- "Save this setup" remembers it for your farm, also for the next contract.
- Plowing contracts can also lend a cultivator that works as a real plow, 4 m to 18 m wide by field size.

## How to install

1. Back up your savegame.
2. Download `FS25_SCG_FlexibleContracts.zip` with the link at the top.
3. Put the zip in your mods folder. Do not unzip it. The folder is normally `Documents\My Games\FarmingSimulator2025\mods`.
4. If you have the older `FS25_FlexibleContracts.zip`, delete it. Old and new must not be switched on together.
5. Start the game and tick Flexible Contracts in the mod list **before** you load your savegame.

**To update:** replace the old zip with the new one, with the game closed.

## Settings

Press ESC, then Settings, General, and look for the section "Flexible Contracts". If you use the ModSettingsHub mod, look under its ModHub tab instead. The settings are saved with each savegame.

## Multiplayer

- Every player and the server need **the exact same zip**. Download it from the same release.
- Only the host or an admin can change the settings, and they apply to everyone.
- Bales that belong to another farm are never touched.

## With BetterContracts

- Contract payout multiplies with its own Reward setting: 200% here and 150% there pays 300%.
- Click a line in its list of machines to set them up. Continue brings you back to the list, OK borrows.
- If its Complete contract field option is on, that one is used, and "Work a finished field" here is greyed out.

## Good to know

- Type `fcInfo` in the console before you close the game to write the state of your contracts to `log.txt`. `fcWhy` tells you why work is or isn't allowed where you stand.
- You can remove the mod at any time. Your contracts go back to the base game's rules.

## Found a problem?

Open the [Issues page](https://github.com/SurfinCowboy/FS25_FlexibleContracts/issues), click "New issue", and write:

1. What you did, and on which kind of contract.
2. What happened, and what you expected.
3. The mod version, and whether you were in single player or multiplayer.

Please add your `log.txt` from `Documents\My Games\FarmingSimulator2025`. Copy it **before you start the game again**, because the game replaces it every time it starts. The log can show your Windows user name and your list of mods, so look through it first if that matters to you.

## Licence

All rights reserved. You may play the mod, put the unchanged zip on your server and show it in videos and streams. Please don't upload it anywhere else, change and re-release it, or sell it: share a link to this page instead. The details are in [LICENSE](LICENSE).

Flexible Contracts is a fan-made mod. It is not made or supported by GIANTS Software.

What changed in each version: [CHANGELOG.md](CHANGELOG.md)
