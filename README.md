# Real Reg Plates

A Farming Simulator 25 mod by Oscar Mods. Version 1.0.0.0.

Real Reg Plates turns number plates into real items that you buy, carry, fit and store.

In the base game every trailer and implement shows a plate it never earned. With this mod they start with none. A plate only appears when you put one there, and it stays until you take it off.

## Install

1. Download this repository (Code - Download ZIP) or a release.
2. Copy the inner `FS25_RealRegPlates` folder (the one with `modDesc.xml` in it) into your mods folder:
   `Documents\My Games\FarmingSimulator2025\mods`
3. Switch the mod on for your savegame.

Do not use it together with the older True Reg Plate / True Reg Plate Manual mods. They change the same plate code.

## Getting plates

- Every tractor, truck and car keeps its own plate and comes with ONE free spare plate with the same registration. Take it from the vehicle when you need it.
- Need more? Buy them in the shop (Hand Tools - Misc - "Registration Plate"). Pick LONG or SQUARE, then design the plate with the game's own plate designer: style, text and colour. One price, any design.
- Plates use the plates of the map you are playing, so a UK map gives UK plates and a US map gives US plates.

## Using plates

- **Trailers and implements:** stand at the plate position and press the plate key. Holding a plate fits it (or swaps it for the one already there). With empty hands the same key removes the fitted plate and puts it back in your hands.
- **Vehicles:** stand at the door (exit point) and press the key. Holding a plate stores it in the vehicle, with empty hands you take one out. Each vehicle can store up to 20 plates and you choose which one to take.
- **Sizes:** long plates only fit long plate positions and square plates only fit square ones. Try the wrong one and the game tells you which size is needed.
- Plates stay exactly where you leave them. Sell the tractor, change its registration, unhitch the trailer - the plates on your trailers do not move.
- Plates are hand tools: carry as many as you like and switch between them with the normal hand tool keys.

## Plate stand

A buyable stand (construction menu, sheds) holds 6 long and 5 square plates. Stand at it and press the plate key: a plate in your hand goes into the first free slot of its size, with empty hands you pick a plate from a list.

To put a stand INSIDE a building or on a wall, press Left Shift + U on foot. While placing, only the plate stand keys work (you can still walk and look around). Look at the wall or floor and place it.

Placing modes (tap Left Alt to change):

| Mode | What it does |
| --- | --- |
| WALL | Lines up with the wall, at the height you look at. Quarter turns. |
| FREE | Exactly where you look. Free turn. |
| WALL + FLOOR | Lines up with the wall, always on the floor. Quarter turns. |

To take a stand away: empty it of plates, start placing, stand next to it and press Left Shift + R.

## Keys

All keys can be changed in Options - Controls - On Foot.

| Key | Action |
| --- | --- |
| T | Registration plate: fit / remove / store / take |
| Left Shift + U | Plate stand: start / stop placing |
| Enter or left mouse button | Place the stand here |
| Left Alt | Change placing mode |
| Q / E | Turn the stand left / right |
| Left Shift + C or Esc | Stop placing |
| Left Shift + R | Remove the nearest stand (while placing) |

T is also the chat key. If the plate key does nothing in your game, set it yourself under "Registration plate".

## Saving and multiplayer

- Everything is saved with the savegame: fitted plates, stored plates and plates in your hands.
- Multiplayer and dedicated servers are supported. All plate changes are checked by the server.

## For vehicle modders

- Any vehicle that has a plate position in its XML works with no changes. Vehicles with no plate position cannot be given a plate.
- Optional extra XML inside a vehicle's `licensePlates` block lets you place a plate store point and windscreen display spots for plates.
- Vehicles work normally without this mod installed.

## Problems

If something goes wrong, please open an issue with your `log.txt` and a description of what you were doing.
