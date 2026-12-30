# Friends: a friends list addon for HorizonXI (Ashita v4)

FFXI's built-in Friend List runs through PlayOnline, so it doesn't work on private servers. This addon gives you a friends list back. It has three layers:

1. **Last seen.** It notices friends when they talk where you can see it (say, shout, yell, tell, party, linkshell), when they're in your party or alliance, or when they're standing near you (within 50 yalms, so only players the game has drawn on your screen). It shows when and where you last saw them.
2. **One-click search.** **Sea** runs `/sea all <name>` and the game's search window opens. **Tell** puts `/tell <name>` in your chat line.
3. **Live status (optional).** If you and a friend both run the addon, have added each other, and confirmed it once with a `/tell`, you see each other online or offline, with zone and job/level. This goes through a small relay hosted on Cloudflare. It's off unless it's turned on.

It works on any Ashita v4 server. It was built with HorizonXI in mind.

**Version 2.2.1** reduces repeated TLS setup and improves status updates during zoning. See the [changelog](CHANGELOG.md) for details. To update an existing installation, unload Friends and copy the new files into the existing `HorizonXI/Game/addons/friends/` directory. Keep your separate `config/addons/friends/friends.json` file. Reload Friends and run `/fl diagnose` to check the version.

This addon works with the existing relay. No Cloudflare deployment or new friend verification is needed. The [relay publishing instructions](relay/README.md#publishing-updates) describe the optional update notification for users of older versions.

**Download:** get `friends-addon.zip` from the [latest release](https://github.com/anemoneffxi/horizon-friends/releases/latest).

```
horizon-friends/
  addon/friends/   the addon (this is the folder players install)
  relay/           the Cloudflare Worker relay (only needed to run your own; see relay/README.md)
  tests/           tests for the addon code (LuaJIT)
```

---

## Install the addon (everyone)

1. Download `friends-addon.zip` from the [latest release](https://github.com/anemoneffxi/horizon-friends/releases/latest), extract it, and copy the `friends` folder into `HorizonXI/Game/addons/`.
2. Add this line to `HorizonXI/Game/scripts/default.txt` so it loads every time:
   ```
   /addon load friends
   ```
   Or type it in game once to try it.
3. Type `/fl` to show or hide the window, then `/fl add Name` to add people.
4. Optional: live status is off until you turn it on in **Settings** → **Live status** (or `/fl relay on`). The download is already set up for the public relay, so that's the only step.

On Linux with Proton, the steps are the same. The addon is plain Lua, so there's nothing to compile.

## Commands

| Command | What it does |
|---|---|
| `/fl` | Show or hide the window |
| `/fl add <name> [name...]` | Add friends |
| `/fl remove <name>` | Remove a friend (you can also right-click a name in the window) |
| `/fl list` | Print your list with status to chat |
| `/fl sea <name>` | Run `/sea all <name>` |
| `/fl tell <name>` | Put `/tell <name>` in your chat line (it goes in when you open the chat line) |
| `/fl status <text>` / `off` | Set a short status friends see next to your name, like `LFG Kuftal` or `AFK` (it clears when you log out) |
| `/fl status invisible` | Appear offline to friends (the same switch as `/fl hide on`) |
| `/fl verify <name>` | Put a `/tell` with a one-time link code in your chat line (same as the **Verify** button) |
| `/fl note <name> [text]` | Set a note for a friend, shown when you hover their name (no text clears it) |
| `/fl pin <name>` / `/fl unpin <name>` | Keep a friend at the top of the list, or stop |
| `/fl group <name> [group]` | Put a friend in a group, like `Linkshell` (no group takes them out) |
| `/fl groups` | List your groups and how many friends are in each |
| `/fl groups add <group>` | Create a group (it can start empty) |
| `/fl groups rename "<old>" "<new>"` | Rename a group (renaming onto another group merges them) |
| `/fl groups delete <group>` | Delete a group; its members move to Other |
| `/fl overlay` | Show or hide a small box with just your online friends |
| `/fl overlay min` | Fold the overlay down to one line, keeping your live status controls, or open it up again |
| `/fl overlay size <70-150>` | Overlay text size in percent (100 is normal) |
| `/fl overlay style full` / `names` / `row` | How compact the overlay is: zone and job too, names only, or names in a row |
| `/fl overlay seen on` / `off` | Whether the overlay includes friends seen in the last 10 minutes |
| `/fl color <name>` | Window color: `navy`, `midnight`, `crimson`, `forest`, `bronze`, `violet`, `teal`, `slate` or `custom` |
| `/fl block <name>` | Remove someone and ignore their link codes |
| `/fl unblock <name>` | Undo a block (`/fl blocked` lists them) |
| `/fl notify online on` / `off` | Chat message when a friend comes online |
| `/fl notify links on` / `off` | Chat message when someone sends you a link code |
| `/fl notify summary on` / `off` | List online friends when you log in |
| `/fl notify sound on` / `off` | Play a sound when a friend comes online |
| `/fl notify pinned on` / `off` | Only alert (message and sound) for pinned friends |
| `/fl sound [name]` | List the online sounds, or pick one (`/fl sound on` / `off` works too) |
| `/fl diagnose` | Check the installed version, recent syncs, TLS timing, zoning interruptions, last offline report and save state without names, addresses, keys or messages |
| `/fl relay` | Show live-status settings and state |
| `/fl relay on` / `off` | Turn live status on or off |
| `/fl relay url <address>` | Set the relay address |
| `/fl relay key <key>` / `none` | Set or clear the relay key |
| `/fl relay server <name>` / `auto` | Override the detected game server |
| `/fl relay share zone on` / `off` | Share your zone or not |
| `/fl relay share job on` / `off` | Share your job and level or not |
| `/fl relay share times on` / `off` | Share how long you've been on and when you were last on, or not |
| `/fl hide on` / `off` | Appear offline (you still see friends); your status shows as Invisible |
| `/fl relay retry` | Try again after fixing a relay problem |
| `/fl relay forget` | Delete this character's data from the relay and turn live status off |
| `/fl admin key <key>` | Relay owner only: save your admin key |
| `/fl admin purge <name>` | Relay owner only: delete a character's data from the relay |
| `/fl admin info` | Relay owner only: install, character and online counts |

`/friends` works anywhere `/fl` does.

**Quick views:** **All** shows your entire list. **Online** includes friends confirmed by live status or standing nearby. **Recent** shows other friends seen in the last ten minutes. **Pinned** includes pinned friends regardless of status. Counts describe the whole list before search. Filters temporarily expand matching groups without changing the overlay or saved group layout.

**Compact list:** Narrow windows stack details under Status. For the same layout at any size, turn on **Settings ? Window ? Always use compact list**. Right-click a name to add a note in compact mode.

**In the window:** the **Note** column shows each friend's note. Click it to type one (Enter saves, clicking away cancels). Click a column header to sort by it, again to reverse, and a third time for the normal order (online first). Drag the edges between columns to resize them, and right-click the header row to hide columns you don't use; ImGui remembers all of this, like the window's size and position. The search box filters the selected view by name, note, group, zone or job. Click **x** beside it to clear the search. Right-click a name to pin them to the top (pinned friends get a `*`), put them in a **Group**, block or remove them.

**Groups:** click **Groups** next to the search box to create a group, then right-click a name and choose **Group** to put someone in it (typing a new name there creates the group too). In the Groups panel, each group has **Rename** and **Delete** buttons; deleting a group with people in it asks once, and its members move to **Other**. Groups stay until you delete them, even when empty.

Once you have a group, the list splits into a section per group (A to Z, empty ones shown as `(empty)`) plus **Other** for friends without one. Each header shows how many are in the group and how many are online; click it to fold the group away, or right-click it to rename or delete the group. A search shows matches even in folded groups. `Other` is reserved for friends without a group, so it can't be used as a group name.

**Settings** are split into foldable sections: Live status, Alerts, Window, Overlay, Blocked players, and Relay connection. The window and overlay also step aside during cutscenes, NPC conversations and zoning (Settings → Window → **Hide during cutscenes and zoning**). **Overlay:** `/fl overlay` (or the checkbox in Settings) shows a small always-on box with the friends online right now (in green, with zone and job), plus anyone you've heard from in chat or your party in the last 10 minutes (in yellow, as "seen 3m ago"), since they're probably still on. It stays up even when the main window is closed. Once anyone it shows is in a group, it splits into the same sections as the list (a small label for each group with someone on, then Other). The **–** button in its corner folds it down to one line (like "Friends online: 2, 1 seen"), and **+** opens it back up. Settings → **Overlay** (or right-clicking the overlay) has more: **Size** (70% to 150%), **Style** (**Full** with zone and job, **Names only** with one name per line, or **Names in a row** with one line per group; hover a name for its details), and whether to include friends seen recently.

**Window look:** by default the window uses a game-style theme: a dark translucent panel, a pale beveled border, and shadowed text. In the **Settings** tab, the **Color** dropdown picks Navy (the default), Midnight, Crimson, Forest, Bronze, Violet, Teal or Slate, or **Custom** with a color picker for any tint you like (the window uses a dark shade of it, so text stays readable). The overlay uses the same color. There's also a **Game-style look** toggle (turn it off for plain ImGui), an **Opacity** slider, and **Lock window position**. The colors are drawn by the addon; no game artwork is copied. Ashita remembers the window's size and position.

---

## Live status: how it works

**Your status on the overlay:** With live status enabled, click **Set status** or **Me: …** to choose LFG, AFK, Busy or Invisible, or type a message and press Enter. Hover over a shortened message to read it in full. Click **x** to clear it. Clearing Invisible makes you visible again. These controls also work when the overlay is minimized.

- **Add each other, then link once.** You `/fl add Selene`, Selene does `/fl add Anemone`. Then one of you clicks **Verify** next to the other's name while they're online. Your chat line gets something like `/tell Selene [friends] verify 7K2M9Q` (if the chat line is closed, it's filled in as soon as you open it with Space), and you press Enter to send it. Selene's addon sees the tell arrive from you and confirms it with the relay. From then on you see each other live. You only do this once per friend.
- **If they haven't added you yet,** they see "Anemone wants to share live status" in a highlighted box at the top of their window, with **Add back**, **Block** and **Dismiss**. (Questions like this pulse for a few seconds when they first show up, and the window scrolls up to show them.) Add back adds you and confirms the code in one click.
- **Why the tell?** Anyone could sign up on a relay under any character name. The tell is the proof: only the real Anemone can send a tell from Anemone. A fake sign-up under your name, or a friend's, never gets linked to anyone, so it sees nothing.
- **Live status always wins.** For friends who share it with you, the relay's online or offline beats anything the addon saw on its own. So if they log out right after talking, or choose to appear offline, they show offline right away.
- **Before you're linked, the relay says nothing about you.** Not your status, and not even whether you use the addon. A friend who doesn't use it looks exactly like one who does.
- **People without the addon** can still be on your list. They get last seen and search, just not live status. (Verify would only send them a puzzling tell, so skip it for them.)
- **Status and online time:** linked friends who are on show as "Online for 2h 15m", plus their status message if they set one. Set yours with **Set status** at the top of the window (LFG, AFK or Busy, or your own text, up to 40 characters) or `/fl status LFG Kuftal`. It lasts until you change it or log out. Click your status to change it, or **x** to clear it.
- **Invisible:** pick **Invisible** as your status (or `/fl status invisible`) to appear offline to friends while you still see them. It's the same switch as Settings → **Appear offline** and `/fl hide on`, so turning on either one shows Invisible as your status. Going invisible replaces any status message. Unlike a message, it stays on after you log out, until you pick another status, clear it, or turn appear offline off. While you're invisible, friends see the zone and job from when you were last visible as "last seen" details (as if you'd logged out); turn off zone or job sharing and that detail is cleared from the relay right away. To keep your times private, turn off **Share how long I've been on and when I was last on**; friends then see only online or offline.
- **What gets sent** to the relay while you're logged in:
  - your character name
  - your friends list (names only)
  - your zone and your job/level, unless you turn those off or choose to appear offline
  - your status message, if you set one
  - link codes you ask for or receive
  - after you block someone, a request to remove your link with them

  Chat text and anything else about other players are never sent. The addon checks incoming tells only for the `[friends] verify` code.
- **How often:** once a minute while a friend you share with is online, every 2 minutes while none of them are, and every 5 minutes while you aren't linked with anyone yet. Zone, shared job and privacy changes request an earlier update, subject to relay limits. After zoning, Friends waits up to 5 seconds for missing job details before sending the update.
- **After a pause:** Friends requests a refresh when the game resumes after 30 seconds or more. The window counts down to the next retry after connection errors. A long pause or outage can still reset your online timer.
- **If the relay can't be reached** for a few minutes, friends stop showing as online and show their last known status instead, with a note at the top of the window, until the relay answers again.
- **Big lists:** the relay takes up to 200 names per character. Past that, live status covers 200 of them (linked friends first, then pinned ones) and you get a note saying so; everyone else still gets last seen and search.
- **Where it's stored:** only on the relay, in the relay owner's Cloudflare account. `/fl relay forget` deletes your character's data from it. The relay also deletes characters that haven't been online for 90 days, or 14 days if they never linked with anyone.
- **Each game server is separate.** The addon reads the server from Ashita's boot settings (the `--server` part of the launch command), and the relay keeps each server in its own bucket. Characters from different servers never mix, even when they share a name.
- **A second PC, or a reinstall:** each install has its own link with each friend. To keep yours, copy `HorizonXI/Game/config/addons/friends/friends.json` to the other PC (or back after reinstalling). Otherwise just press Verify again with each friend.
- **Alerts:** when a friend comes online you get a chat line and a sound, and when you log in you get one line listing who's online. Each one can be turned off in **Settings** or with `/fl notify`, and **Only for pinned friends** limits the online message and sound to your pinned favorites. Pick the sound from the dropdown next to its checkbox (**Play** previews it): Bell, Chime (the default), Harp, Message, Notification, Ping or Pop. To use your own, put a short `.wav` file in the addon's `sounds` folder and it shows up in the list. Keep your own copy somewhere else too, since replacing the addon folder on an update replaces that folder.
- **Spam and blocking:** friend requests arrive as real in-game tells, so they can't be faked through the relay. **Block** (in a request, or by right-clicking a name) removes someone and ignores their codes. You can turn off the chat message for link codes and still see requests in the window.
- **Blocking:** a block removes someone from your list, stops sharing your live status with them, and stops link codes both ways (theirs are ignored, and you can't send them one). Any code you were about to send them is dropped, and your link with them on the relay is removed, so if you unblock them later you'd link again with Verify. (Just removing someone keeps the link, so adding them back picks up where you left off.) If live status is off when you block someone, the link is removed the next time you're on with it. Unblock with `/fl unblock`, Settings → Blocked players, or by adding them again.
- **The game's blacklist:** a block only affects the addon. Right after you block someone, a highlighted box at the top of the window asks **Add them to your game blacklist too?** **Add to blacklist** runs `/blacklist add <name>` for you, which hides their chat and actions in game; **No thanks** skips it (you can always type `/blist add <name>` later). Unblocking someone, or adding them back, asks the opposite: **Remove from blacklist** runs `/blacklist delete <name>`. If you unblock before answering the first question, it doesn't ask. Using `/blist` yourself doesn't change anything in the addon.

## Running your own relay

Players don't need to: the download already points to the public relay. To run a separate one, or to publish updates as the relay's owner, see [`relay/README.md`](relay/README.md).

---

## HorizonXI rules: get it approved first

Horizon doesn't allow automation, and the wiki tells players to confirm any addon is legal through official Horizon channels (the site or Discord) before using it. So **ask staff before running this on your main**, and send them the repo link (https://github.com/anemoneffxi/horizon-friends) so they can read the source. Points worth making:

- Last seen and search only *read* what your client already receives. "Nearby" only counts players the game has drawn around you, within 50 yalms, so it shows no more than you'd see by looking around. The addon never sends anything to the game server on its own. **Sea** runs one `/sea` per click, and after you block or unblock someone, **Add to blacklist** or **Remove from blacklist** runs one `/blacklist` command per click (only if you click it). **Tell** and **Verify** only put text in your chat line; you press Enter to send it.
- The addon reads incoming tells only to spot the `[friends] verify` code. It doesn't change or hide any chat. When that code comes from someone already on your list, the addon confirms it with the relay without asking (you added them, so the link is expected); from anyone else it waits for you to click **Add back**. Either way, confirming only talks to the relay. Nothing is sent in game.
- Live status never talks to the game server. It talks to the relay over HTTPS (checking the relay's certificate with the bundled `cacert.pem`, and refusing to connect without it), shares only a player's own character, and only with friends who added each other and confirmed it with a tell. It's off by default.
- If staff approve only the first two parts, leave live status off.

People who use it on other servers should check that server's addon rules too.

## Troubleshooting

- **Verify didn't link us:** the friend has to be online, have the addon with live status turned on, and have the tell arrive (check that it didn't bounce). Codes last an hour. Press Verify again to send a fresh one.
- **A name you added never shows up:** the game doesn't give addons a way to check whether a character exists, so the addon only checks that a name is 3 to 15 letters. A misspelled name just stays unseen (or sits in your blocked list doing nothing); remove it and add the right spelling. **Search** (`/sea`) shows whether someone is online right now. The game's blacklist does check: a name that doesn't exist gets an error instead of being added.
- **Nothing showed up after clicking Verify:** press Space to open your chat line and the `/tell` goes in. It also won't overwrite text you'd already started typing. The full `/tell` is printed in chat too, so you can type it in yourself.
- **"Update available" or "too old for the relay":** get the newest copy of the addon.
- **"The relay key is missing or wrong":** `/fl relay key <key>`.
- **"The relay keeps rejecting this character":** wait a bit, then `/fl relay retry`.
- **Friends can't see each other but everything looks fine:** run `/fl relay` and compare the "server" each of you shows. If different launchers report different server names, have everyone set the same one with `/fl relay server horizonxi`, or put `"server": "horizonxi"` in the `defaults.json` you hand out.
- **"cacert.pem is missing", or TLS/certificate errors:** make sure `cacert.pem` is still in the `friends` folder (reinstall the addon if not). It's used to check that you're really talking to the relay, and live status won't connect without it.
- **"Couldn't save your friends list":** the addon keeps your last save and tries again every minute. Check that the `config/addons/friends` folder isn't read-only and the disk isn't full. If a save ever goes missing, `friends.json.bak` in that folder is the one before it, and the addon loads it on its own.
- **Switched relays?** Each relay address keeps its own sign-up, so switching back to an earlier relay picks up your links there again.
- **A red `[friends] Window error: ...` line:** something in the window failed. Copy the line and send it over.

## For developers: running the tests

```bash
cd relay && npm install && cd ..
tests/run_all.sh
```

That runs the relay's end-to-end tests against a local Workers runtime (sign-up, linking by code, privacy before linking, limits, cleanup), then the addon tests under LuaJIT: helpers, saved data, the non-blocking HTTP/TLS client, the relay client against a live local relay with several simulated players, and the whole addon inside a fake Ashita that fails on any unbalanced ImGui call. It needs `luajit`, `lua-socket`, `lua-sec`, `python3` and `openssl`. The TLS checks also need `127.0.0.1 relay.test wrong.test a.wild.test b.c.wild.test` in `/etc/hosts`. Set `ASHITA_REPO` to a clone of Ashita v4 to also check every ImGui call against Ashita's own binding.

## License

MIT, see `LICENSE`. `cacert.pem` is Mozilla's CA certificate bundle (via the `certifi` project), MPL 2.0.
