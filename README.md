# Familiar

A small addon for *World of Warcraft: Forever* that records what each of your
characters looks like, so tools outside the game can read it after you log out.

It saves, per character: level, XP, zone and position, hearth, money, skills
(professions included), talent points, worn gear, bag contents, the quest log
with objectives, and completed quest ids. The game writes them to
`WTF/Account/<account>/SavedVariables/Familiar.lua` on logout or `/reload`.

It only reads the game's addon API. It never moves, casts, buys, sells, posts
or sends anything, and it talks to nothing outside the game.

## Install

With [WowUp](https://wowup.io): Get Addons, Install from URL, and paste

    https://github.com/bscribner/WoWFamiliar

WowUp then offers each new release as an update.

By hand: download the zip from the latest release and unpack it into
`_forever_/Interface/AddOns/`.

## Use

`/familiar` prints what was recorded and any part this client could not read.

## Licence

MIT. See `LICENSE`.
