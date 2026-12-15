# Podium feed monitoring

This optional Worker serves a private pilot. Use one random pairing code per installation. A second phone with the same code replaces the first registration. No Apple credentials belong in the iPhone app or source control.

## Deployment

For existing installations, reapply the idempotent schema in step 3 to add the polling and feed_changes tables, then deploy the Worker before updating the app. No new pairing or secret changes are needed. Older Workers reject the entire registration if it includes the [public Captivate feed for Nick Abbot – The Whole Show](https://feeds.captivate.fm/b293ecf7-a4de-4662-9e5b-3a609afd75b4/). The app and Worker allow this specific UUID with or without the trailing slash. The separate `nick-abbot-the-whole` feed is an archive.

1. In Apple Developer, enable Push Notifications for `org.philipcook.Podcasts`, refresh the iPhone provisioning profile and create an APNs signing key for this team. Keep the .p8 file in a secure location outside the repository. Check the signed app's APNs entitlement. The sample Worker uses sandbox for development. Use a separate Worker and database with `APNS_ENV = "production"` for distribution builds.
2. From this directory, install Node 24 or later and run the following using the intended Cloudflare account.

```sh
npm ci --ignore-scripts
npx wrangler@4 login
npx wrangler@4 d1 create podium-feeds
```

3. Copy the returned database ID into wrangler.toml and check TEAM_ID. Apply the schema and deploy. Enter the Apple key ID at the first secret prompt and supply the entire .p8 file to the second.

```sh
npx wrangler@4 d1 execute podium-feeds --remote --file=schema.sql
npx wrangler@4 deploy
npx wrangler@4 secret put KEY_ID
npx wrangler@4 secret put APNS_KEY < /secure/path/to/AuthKey.p8
```

4. Issue one invitation on macOS. This copies a bearer secret to the clipboard and stores only its SHA-256 digest in D1. Save the digest for revocation. Keep the code private and clear the clipboard after pairing.

```sh
code=$(openssl rand -hex 32)
digest=$(printf '%s' "$code" | shasum -a 256 | cut -d ' ' -f1)
npx wrangler@4 d1 execute podium-feeds --remote --command "INSERT INTO devices(id) VALUES('$digest')" && printf '%s' "$code" | pbcopy
unset code
```

5. On the signed iPhone build open Settings → Feed Monitoring. Enter the deployed hostname without scheme or path and paste the code. Start Monitoring registers for silent pushes. New Episode Alerts separately requests permission to display episode titles, including on the lock screen if allowed. Coverage distinguishes submitted shows from successful RSS checks. Refresh Coverage requests a new status snapshot. Update Registration also retries unmatched searches.

## Patreon monitoring

Deploy the updated Worker and provision a dedicated random 256-bit secret once before updating the app. From the FeedMonitor directory, use the intended Cloudflare account.

```sh
openssl rand -hex 32 | tr -d '\n' | npx wrangler@4 secret put PRIVATE_FEED_KEY
```

The app checks support with an authenticated GET to /device before sending personal links over HTTPS. With the key configured, existing and new Patreon subscriptions register automatically unless switched off. Only pair with a Worker you trust. Anyone who can read a personal RSS link can access that subscription. Keep request bodies and outbound URLs out of logs, traces and diagnostic exports. Never include a real link in a test or support request.

Supported links use HTTPS on www.patreon.com or patreon.com, the /rss path with an optional creator, an auth parameter and an optional numeric show parameter. The Worker checks redirects against the same rules. It encrypts each link separately per device with AES-256-GCM before writing it to D1 and decrypts it in memory to poll Patreon. It checks the first 32 complete items, stores hashed episode IDs and skips response validators for personal feeds. Unsubscribing or turning monitoring off removes the subscription on sync. The next scheduled cleanup prunes unreferenced feeds.

An older Worker or missing key leaves Patreon shows unregistered. After changing the key, use Update Registration on each phone to re-encrypt its links. Existing episode baselines survive rotation. No database migration is needed for Patreon.

## Behaviour and limits

- The phone sends a push token, eligible public RSS URLs and fallback Apple Podcasts IDs over HTTPS. Public Acast and Omny directory URLs can include UUIDs. For a bare Acast access UUID, the phone first verifies that the public directory redirects to the exact subscribed link. It registers only the public directory URL. The Worker checks the first 32 complete items of newest-first public Acast feeds. Older edits outside this window rely on ordinary app refresh. For ambiguous URLs without IDs it searches Apple by title, compares canonical feed URLs locally and caches exact ID matches separately from library data. Searches run sequentially about four seconds apart. The pairing code lives in Keychain. D1 stores the token and subscription associations, public URLs, validators and hashed episode identifiers. Treat the subscription list as sensitive. Public feeds register automatically. Use the show switch to opt out. Credentials, Patreon links and common private markers are excluded from public registration. Only standard feed-format queries are allowed for direct monitoring. URL checks cannot recognise every custom private path. Disable monitoring before adding a private feed with an unrecognised link format. Public HTTP and HTTPS UTF-8 RSS with audio enclosures are supported. HTTP is vulnerable to observation and modification. HTTPS downgrades are rejected. Apple ID resolution uses the UK directory. Local refresh remains available.
- Every minute the Worker claims up to six due feeds and sends up to eight pending pushes. In Feed Monitoring, choose a polling interval of 15, 30, 60 (default) or 120 minutes. Shared feeds use the shortest requested interval. Changing the interval reschedules active feeds from their last attempt. The first successful poll establishes a baseline. New GUIDs or fallback enclosure URLs queue a generic silent push. Publisher identifier changes can cause extra refresh requests. Successful pushes have a 30-minute per-device cooldown. New changes during that period stay pending. The phone uses authenticated GET /changes to fetch the latest change per registered feed within the past day, so collapsed pushes can cover multiple shows. The payload sent to Apple contains no feed identifiers. Only changed shows bypass the hourly limit. Successful targeted refreshes record the handled timestamp locally and preserve the normal refresh schedule, archive rules, downloads and alerts. Routine, launch and manual refreshes retain the hourly limit. Silent delivery and immediate refresh are not guaranteed.
- Allow headroom below 90, 180, 360 or 720 distinct feeds at 15, 30, 60 or 120 minutes respectively across the pilot. Larger lists can lag. Registration accepts up to 500 sources per phone within 256 KiB. Large feeds may exceed free CPU limits. Inspect Worker errors and CPU use before relying on it. A larger rollout needs partitioned scheduling, batched directory lookups, registration provisioning and load validation.
- Launch renews registration for 30 days. Stop Monitoring requests deletion of the device token and subscriptions. Offline removal retries on launch or manually. Forgetting locally leaves remote data until expiry. The cron job prunes unreferenced feeds and expired registrations. The invitation digest remains reusable until revoked. To revoke it and cascade deletion, run the following with the saved digest.

```sh
npx wrangler@4 d1 execute podium-feeds --remote --command "DELETE FROM devices WHERE id='$digest'"
```

## Updating a pilot

Apply the idempotent schema before deploying this version to add the feed_checks table. Existing registrations and invitation digests are preserved. Old clients still receive HTTP 204. Updated clients submit a direct array (possibly empty) and receive ordered per-source status in the response. Monitoring counts successful checks. Failed checks wait at least an hour before retrying.

## Verification

Run `npm test` for the isolated SQLite and mocked network suite. For live validation use a signed physical phone, enable Background App Refresh, subscribe through search and allow the first poll to complete. Check aggregate state without printing tokens or feed URLs.

```sh
npx wrangler@4 d1 execute podium-feeds --remote --command "SELECT count(*) AS feeds,count(seen) AS baselines FROM feeds"
npx wrangler@4 tail
```

After a publisher adds an episode, check the phone's Feeds log for push receipt, a targeted refresh within the hour, unchanged routine refresh timing, a single Inbox entry, alert preference and automatic download behaviour. Verify unsubscribe and stop remove the associations. Check normal refresh with the Worker unavailable. Never log request headers or APNs device paths.

## Optional Cloudflare usage

Settings → Feed Monitoring → Cloudflare Usage compares account-wide analytics with the
[Workers Free request limit](https://developers.cloudflare.com/workers/platform/limits/)
and [D1 Free daily row limits](https://developers.cloudflare.com/d1/platform/pricing/).
Figures include other projects on the account. They may lag and are estimates, not
billing records. The app does not detect paid plans.

Enable this only if everyone with a valid pairing code may see these three totals.
Create a [read-only Analytics API token](https://developers.cloudflare.com/analytics/graphql-api/getting-started/authentication/api-token-auth/)
with Account → Account Analytics → Read scoped to the intended account. From
`FeedMonitor`, enter the account ID and token at the respective prompts and deploy
the updated Worker. Keep the token out of the app and repository.

```sh
npx wrangler@4 secret put ANALYTICS_ACCOUNT_ID
npx wrangler@4 secret put ANALYTICS_TOKEN
npx wrangler@4 deploy
```

The authenticated `GET /usage` reads the current UTC day's totals independently
of registration and APNs. Select Refresh Usage to fetch a new snapshot. Missing
configuration or incomplete analytics leaves usage unavailable without affecting coverage.
