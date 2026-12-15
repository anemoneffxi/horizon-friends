# Friends relay (Cloudflare Worker)

Live status goes through this small relay. Players don't need anything here: the addon download already points to the public relay. These steps are for its owner, and for anyone who wants to run a separate relay (say, for another server or a private group). How live status works and what the relay stores is explained in the [main README](../README.md#live-status-how-it-works).

## Set up (one time, about 10 minutes)

You need Node.js 22.19 or newer and a free Cloudflare account.

In this folder:

```bash
npm install
npx wrangler login      # opens a browser to sign in to Cloudflare
npx wrangler deploy     # prints your relay address, e.g. https://horizon-friends.<you>.workers.dev
```

Optional, but recommended:

```bash
npx wrangler secret put ADMIN_KEY   # a long random string, just for you
npx wrangler secret put RELAY_KEY   # optional; anyone with the addon will have it, so it only keeps out casual traffic
```

To check it's working, open `https://<your relay>/v2/health` in a browser. It should return `{"ok":true,...}`.

Then in game: `/fl admin key <your ADMIN_KEY>` (only if you set one).

The relay keeps error logs but not per-request logs, so it doesn't keep a record of players' IP addresses. It uses IP addresses only in memory, to rate-limit sign-ups and requests.

## Hand it out

Edit `addon/friends/defaults.json` before you zip the `friends` folder:

```json
{
  "relay_enabled": false,
  "relay_url": "https://horizon-friends.<you>.workers.dev",
  "relay_key": "<your RELAY_KEY, or leave empty>",
  "server": ""
}
```

With `relay_enabled` set to `false`, live status is opt-in: players turn it on in the **Settings** tab or with `/fl relay on`. Set it to `true` if you're handing it to a group that all wants it. Anything a player changes in game is saved in `HorizonXI/Game/config/addons/friends/friends.json` and always wins over `defaults.json`.

## Publishing updates

1. Raise `addon.version` in `addon/friends/friends.lua` and share the new zip.
2. In `wrangler.toml`, set `LATEST_ADDON_VERSION` to the new version, then `npx wrangler deploy`. (`UPDATE_URL` is where the update notice sends people; it points to this repo's latest release, so change it if you run your own copy.) Older copies show "Update available" in the window and in chat.
3. Only if old copies must stop working (say, after a protocol change), raise `MIN_ADDON_VERSION` too. Older copies are then told to update and stop syncing.

The limits in the relay (sign-ups per IP, link codes per day, and so on) are listed with their defaults at the bottom of `wrangler.toml`.

## Capacity and cost

On Cloudflare's free plan, the daily limits (100,000 Worker requests, plus caps on Durable Object requests and database reads and writes) work out to roughly 1,000 player-hours a day, more when people are idle. That's plenty for a friend group or a linkshell. For a server-wide release, switch to the Workers Paid plan ($5 a month), which covers far more than a private server will use.
