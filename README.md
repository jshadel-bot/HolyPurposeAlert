Holy Purpose Alert 1.1.0

First public release.



Shows a big, animated popup in the middle of your screen when Searing Light procs and you gain Holy Purpose (your next Holy Nova costs no mana).



Features

Center-screen alert with the buff icon, a pulsing golden glow, a spinning light burst, and "HOLY PURPOSE!" text

Countdown timer showing how long the buff has left

Golden flash around the edges of the screen

Louder alert sound played on the Master channel (Raid Warning, Ready Check or Alarm), which you can turn off

Hides automatically when the proc is used or runs out

Movable (/hpa unlock) and resizable (/hpa scale)

/hpa test shows a preview of the alert

Only turns on for priests

Combat detection

Detects the proc in combat even though the client hides buff data from addons there. It watches Holy Nova's mana cost drop to zero, the proc highlight on the Holy Nova button, the buff itself when it can be read, and Blizzard's Cooldown Manager tracked buffs.

Learns the buff's spell ID and duration the first time it can read them

Known issues

Inner Focus also makes Holy Nova free and can trigger the alert. Use /hpa cost to turn that check off.

Non-English clients need to set the buff and spell names once with /hpa name and /hpa nova.

Changelog

1.1.0



Added in-combat detection through Holy Nova's free mana cost and the Holy Nova button proc highlight

Holy Purpose's spell ID is now known in advance, so the buff can be found before it has been seen once

/hpa status now shows each detection signal, for easier troubleshooting

Added /hpa cost and /hpa nova

1.0.1



Fixed an "addon blocked from an action only available to the Blizzard UI" popup on login

1.0.0



Initial version

