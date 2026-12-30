# Changelog

## 2.2.1

- View, set or clear your own live status from the overlay, even when minimized. Click your status to choose a preset, type a message or go Invisible.
- Reuse TLS setup when the relay and certificate bundle are unchanged. Every connection still verifies the certificate chain and hostname. This reduces work on the game thread during repeated syncs.
- Avoid reporting a logout when character data briefly disappears during zoning. Outside zoning, allow roughly three seconds for uncertain reads to recover. A confirmed logout, Invisible or disabling live status still takes priority.
- Allow up to five seconds for incomplete job details after a zone change. If they arrive later, request a correction when the relay allows it. Job privacy and characters without subjobs are supported.
- Send an earlier update when a shared main job or subjob changes, even in the same zone.
- Refresh after a pause of 30 seconds or more, such as waking a Steam Deck. Show a retry countdown during outages and respect relay cooldowns.
- Recheck once after 20 seconds if the last online friend disappears while sharing continues. Keep the original idle poll deadline and show the relay's current answer.
- Add recent sync summaries, timing, zoning interruptions and the reason and result of the last offline report to `/fl diagnose`. These details stay in memory.
- Keep existing settings, links and relay compatibility. The player changing zones needs the update for the outgoing status fixes. Extended outages can still end a session.

## 2.2.0

**Friends window**
- Switch between All, Online, Recent and Pinned. Online includes nearby players; Recent is for unconfirmed sightings in the last ten minutes. Filters temporarily open matching groups without changing the saved layout or overlay.
- Search by zone or job as well as name, note and group. Clear the search with x or reset an empty view with Show all friends.
- Narrow windows stack details under Status, keeping Sea, Tell and Verify accessible. Choose Settings > Window > Always use compact list to use this layout at any width.
- Clearer table headers, alternating rows, wrapped status messages and aligned overlay details. Stale live data is labeled as last known rather than a fresh offline report.

**Diagnostics and reliability**

- Use `/fl diagnose` to check sync, transport, certificate bundle and save state without printing personal details.
- The overlay warns when live status is stale. Settings explain who receives friend names and who can see live status.
- The main window and overlay now share one sorted list per frame.
- Failed DNS lookups are cached for 15 seconds. Unloading skips uncached DNS and gives the offline request one second. If it cannot reach the relay, presence expires normally.
- A failed recovery save no longer overwrites the only valid temporary copy or removes the backup.
- Works with the existing 2.1.1 relay. No re-verification required.

## 2.1.1

A privacy and reliability release, from a review of 2.1.0. No new features.

**Privacy and security**
- Each relay address now keeps its own sign-up token. Before, changing the relay address sent your token for the old relay to the new one once. Existing tokens carry over to the relay in your settings.
- Live status won't connect to an `https` relay if `cacert.pem` is missing. Before, it connected without checking the relay's certificate. The window says what's wrong.
- Blocking someone, appearing offline or turning off sharing now reaches the relay within about 15 seconds, even when a sync was already on its way. Before, it could wait a full sync interval (up to 2 minutes).
- Turning off zone or job sharing while invisible now clears that detail from the relay right away. Before, friends kept seeing the last one as a "last seen" detail until you were visible again.
- Blocking someone also removes your live-status link with them on the relay, so after an unblock you'd link again with Verify. (Removing someone without blocking still keeps the link.)
- "Nearby" now counts only players within 50 yalms, on top of only counting players the game has drawn.

**Reliability**
- Saving no longer risks your previous save: the new file is checked before it replaces the old one, the previous save is kept as `friends.json.bak`, and a save that fails is reported once and retried. A missing or damaged save is restored from the last good copy.
- When the relay can't be reached for a few minutes, friends show their last known status instead of staying "online". When it comes back, friends who were already on don't trigger a second alert.
- Lists over the relay's 200-name limit keep syncing: live status covers 200 names (linked friends first, then pinned ones), with a note. Before, syncing stopped until `/fl relay retry`.
- **Tell** and **Verify** no longer replace something you'd started typing in the chat line.
- Notes and group names count characters, not bytes, so Japanese (or any non-English) text is never cut in half, and the text boxes fit the full length.

**Relay** (redeploy to get these): clears withheld details for invisible players, adds `/v2/unlink`, and reports version 2.1.1. Addons 2.0.0 and newer still work with it.

## 2.1.0

First public release.
