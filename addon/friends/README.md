# Friends 2.2.1 for Ashita v4

**Your status on the overlay:** With live status on, click **Set status** or your current **Me:** message to change it. Pick a preset or type a message and press Enter. Hover to read a shortened message. Click **x** to clear your status or leave Invisible mode. This works even when minimized.

This update reduces repeated HTTPS setup work and handles incomplete character and job data during zoning. Each connection still checks the relay certificate and hostname. The first connection can take longer.

**Updating from 2.2.0**  Close the game or unload Friends. Copy the files from the included `friends` folder into `HorizonXI/Game/addons/friends/`. Keep `HorizonXI/Game/config/addons/friends/friends.json`, which holds your friend list, links and settings. You can keep your custom sounds. If you maintain a custom `defaults.json`, keep your local copy. Load Friends and run `/fl diagnose` to confirm it reports `Friends 2.2.1`.

The existing relay works with this update. For more reliable status after a zone change, the player changing zones needs the update. Long interruptions can still expire normally.

Friends also refreshes after a long pause and when you change jobs without changing zones. If a timer resets, run `/fl diagnose` on the player whose timer reset. It shows recent syncs and the last offline report, if any, since loading the addon. An accepted report means the relay received it, not that your character actually logged out.

Install:
1. Copy this `friends` folder into `HorizonXI/Game/addons/`.
2. Add `/addon load friends` to `HorizonXI/Game/scripts/default.txt` (or type it in game).
3. `/fl` shows or hides the window. `/fl add Name` adds a friend. `/fl help` lists every command.

What you get:
- **Last seen:** when and where you last saw each friend (chat you receive, your party, people standing near you).
- **Sea / Tell buttons:** run `/sea all Name`, or put `/tell Name` in your chat line.
- **Live status** (off until you turn it on in **Settings** → **Live status** or with `/fl relay on`; this download is already set up for the public relay): add each other, then one of you clicks **Verify** while the other is online, opens the chat line (Space) and presses Enter to send the `/tell` it fills in. After that you see each other online or offline, with zone and job. Linked friends show how long they've been on and their status message (set yours with **Set status** or `/fl status LFG`). To appear offline, pick **Invisible** as your status (or `/fl hide on`). To stop sharing your zone or job, use `/fl relay share zone off` or `/fl relay share job off`. To block someone, right-click their name (that also removes your live-status link with them, so you'd Verify again after unblocking).

New in 2.2: use **All**, **Online**, **Recent** (unconfirmed sightings in the past ten minutes) or **Pinned** to filter the list. Search also matches zones and jobs. Narrow windows stack details below Status; **Settings > Window > Always use compact list** keeps this layout at any size. Right-click a name to edit its note. Use `/fl diagnose` for a troubleshooting summary without names or keys.

Extras: click the Note column to give a friend a note, click a column header to sort, right-click a name to pin them to the top or put them in a group (make groups with the **Groups** button next to the search box), use the search box for long lists, and `/fl overlay` shows a small box with just your online friends (right-click it to change its size or make it more compact). You get a sound and a chat line when a friend comes online, plus a summary of who's on when you log in (turn these off in Settings). Pick the sound in Settings, or add your own short `.wav` files to the `sounds` folder. Blocking someone only affects the addon; right after, the window asks whether to add them to your game blacklist too (and unblocking asks whether to take them off).

Live status sends your character name, your friends list, and (if you share them) your zone and job/level to the relay set in `defaults.json`. Nobody sees any of it until you've both added each other and confirmed with a tell. It never sends chat. `/fl relay forget` deletes your data from the relay.

Moving to another PC? Copy `HorizonXI/Game/config/addons/friends/friends.json` over to keep your list and links.

Check with HorizonXI staff that this addon is allowed before you use it.
