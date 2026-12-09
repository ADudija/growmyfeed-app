# GrowMyFeed sign-in and picture hosting

Cloudflare Pages Functions in the existing Pages project `growmyfeed-auth` (https://growmyfeed-auth.pages.dev).
Code: `web/functions/` (all logic in `_lib/core.ts`). Static pages (`web/oauth/*`, `web/terms`, `web/privacy`) sit beside it.
Tests: `cd server && npm install && npm test` (also `npm run typecheck`).

Routes: `GET /health`, `GET /oauth/{tiktok|instagram}/start`, `GET /oauth/{p}/callback`, `POST /oauth/{p}/token`,
`POST /oauth/{p}/refresh`, `PUT /upload/<uuid>.jpg`, `GET /i/<uuid>.jpg`, `POST /feedback`, `GET /admin/feedback`.
For Instagram, `refresh_token` in the refresh body is the long-lived access token.

## Deploy (once)

```sh
cd web
npx wrangler r2 bucket create growmyfeed-posts
# plain pictures live under uploads/ and are deleted after 1 day (scheduled/ has its own 40-day rule, see below)
npx wrangler r2 bucket lifecycle add growmyfeed-posts delete-after-1-day --prefix uploads/ --expire-days 1
for n in TIKTOK_CLIENT_KEY TIKTOK_CLIENT_SECRET IG_APP_ID IG_APP_SECRET LICENSE_ALLOWLIST; do
  npx wrangler pages secret put $n --project-name growmyfeed-auth
done
npx wrangler pages deploy . --project-name growmyfeed-auth --branch=main
curl https://growmyfeed-auth.pages.dev/health   # {"tiktok":true,"instagram":true,"upload":true}
```

The R2 binding `POSTS` comes from `web/wrangler.toml` (check it shows under the project's Settings > Bindings).
Without keys, `/health` reports the platform as false and the app shows "Coming soon".

## Scheduled posts (job storage; set up before the first deploy that includes it)

Code: `web/functions/_lib/jobs.ts` (endpoints, lock, rotation sync), `_lib/envelope.ts` (AES-GCM), schema `web/migrations/0001_jobs.sql`, `0002_account_tokens.sql`, `0003_account_refs.sql`.
There is ONE sealed refresh token per account (table `account_tokens`), not one per job, so a refresh for one job never leaves another job with a dead token.
The row exists only while the account has a queued or posting job: finishing, failing or cancelling the last one deletes it.
Routes, all gated by `X-License-Key`. The job secret travels in `X-Job-Secret`, the account secret in `X-Account-Secret` (only their SHA-256 is stored):
- `POST /jobs` (body: jobID uuid, platform, mode direct|drafts, visibility PUBLIC_TO_EVERYONE|MUTUAL_FOLLOW_FRIENDS|SELF_ONLY, caption, imageKeys, dueAt epoch ms from 5 minutes ago to 30 days ahead, refreshToken, and for TikTok an accessToken). The server asks the platform whose token it is (TikTok `user/info` open_id, Instagram `/me` user_id; the access token is only used for that check, never stored) and derives `accountRef = HMAC-SHA256(SCHEDULE_REF_KEY, sha256(license) + ":" + platform + ":" + open_id)`; the client never picks it. Answers `{jobID, secret, accountRef}`, plus `accountSecret` the first time (when the account row is created). Later jobs for that account must send `X-Account-Secret` (without it the answer is 404, same as an unknown account), and the refreshToken sent replaces the stored one. Job and token row are written in one D1 batch. 409 `{rotated: true}`: a token the worker rotated is waiting, call `GET /accounts/<ref>/rotated` first.
- `GET /accounts/<ref>/rotated` (`X-Account-Secret`): the refresh token the worker obtained, once (`{rotatedToken}` or `{}`). A token row kept only for this is deleted once collected. There is no endpoint that creates a token row without a job.
- `GET /jobs/<id>` (state, result), `DELETE /jobs/<id>` (cancel), `POST /jobs/<id>/claim` (queued to posting, 409 if taken), `POST /jobs/<id>/done` (`{state: done|failed|pending, result}`).
- `PUT /jobs/<id>/images/<uuid>.jpg`: stored at `scheduled/<id>/<uuid>.jpg`, served from `/i/scheduled/<id>/<uuid>.jpg`.
- `jobs.claimedAt` (epoch ms) is set when a job goes queued to posting. The server never times a posting job out; the worker decides when one is stuck.
- `POST /oauth/tiktok/refresh` also accepts `accountRef` + `accountSecret`: the account's sealed token is replaced with the new refresh token.

Order the app must follow (TikTok invalidates the old refresh token at once): before any TikTok refresh for an account with waiting jobs, call
`GET /accounts/<ref>/rotated` and, if it returns a token, use that as the current refresh token. Then refresh through `/oauth/tiktok/refresh` with `accountRef` + `accountSecret`.
The worker refreshes once per account per run (`refreshAccount` in `jobs.ts`) and gives every due job of that account the same access token.

```sh
cd web
npx wrangler d1 create growmyfeed-jobs            # then uncomment [[d1_databases]] in wrangler.toml with the printed id
npx wrangler d1 migrations apply growmyfeed-jobs --remote
# a 32-byte key per id; the active id is a plain variable
openssl rand -base64 32 | npx wrangler pages secret put SCHEDULE_KEY_k1 --project-name growmyfeed-auth
# set SCHEDULE_KEY_ACTIVE=k1 as a plain variable, and these two secrets (random strings):
openssl rand -base64 32 | npx wrangler pages secret put SCHEDULE_REF_KEY --project-name growmyfeed-auth   # account references; changing it orphans waiting jobs
openssl rand -base64 32 | npx wrangler pages secret put ADMIN_SECRET --project-name growmyfeed-auth       # for key rotation
# pictures for scheduled posts live 40 days; the 1-day rule above keeps applying to the rest
npx wrangler r2 bucket lifecycle add growmyfeed-posts scheduled-40-days --prefix scheduled/ --expire-days 40
```

R2 lifecycle, explicit steps (rules are per prefix; plain pictures are stored as `uploads/<uuid>.jpg`, scheduled ones as `scheduled/<id>/...`):
1. `npx wrangler r2 bucket lifecycle list growmyfeed-posts`. If a bucket-wide `delete-after-1-day` rule exists (no prefix), remove it: `npx wrangler r2 bucket lifecycle remove growmyfeed-posts delete-after-1-day`.
2. Add `delete-after-1-day` with `--prefix uploads/ --expire-days 1` (command above) and `scheduled-40-days` with `--prefix scheduled/ --expire-days 40` (command above).
3. List again and check that no rule is without a prefix and that `scheduled/` shows 40 days. Pictures uploaded before this change sit at the bucket root; no rule covers them, so delete them once by hand. Until then `GET /i/<uuid>.jpg` falls back to the root key when `uploads/` misses; remove that fallback in `image()` (core.ts) a week after deploy.
Key rotation: put `SCHEDULE_KEY_k2`, set `SCHEDULE_KEY_ACTIVE=k2`, redeploy, then `curl -X POST -H "X-Admin-Secret: $ADMIN_SECRET" https://growmyfeed-auth.pages.dev/admin/rotate-keys` (answers `{"rotated": n}`; run it again if it answers 500). Only when it reports 0 on a second call, remove `SCHEDULE_KEY_k1`. Each row is re-sealed only if unchanged since it was read.
Tokens, secrets and captions are never logged.

## Cron worker (TikTok scheduled posts; code only, not deployed)

Code: `worker/` (own `wrangler.toml`, cron `* * * * *`), `worker/src/run.ts` (due jobs), `tiktok.ts` (port of `TikTokPoster.swift`), `housekeeping.ts`. It shares the D1 database and R2 bucket with the Pages project and imports the same `web/functions/_lib` code. Migration `0004_paused_license.sql` adds the `paused` state and the sealed license copy per job.
Each run (default at most 5 jobs, `MAX_JOBS_PER_RUN`): stuck jobs first (posting for over 15 minutes becomes pending "Interrupted. Check TikTok before trying again.", never run again), housekeeping (rotated-only token rows older than 30 days are deleted; pictures of jobs that ended over 2 days ago are deleted; paused jobs 30 days after they were due are cancelled), then due TikTok jobs: license check (invalid: state `paused`, token kept, looked at again every 5 minutes), claim (`queued` to `posting`, the same lock as the Mac), one token refresh per account per run (`refreshAccount`), post, record, release the account.
Rules as in the app: direct jobs check the privacy level with creator_info; daily limit retries once as MEDIA_UPLOAD; only 429 on init is retried (5 s, 15 s, 45 s); a 5xx or lost connection on init is pending "TikTok didn't answer. Check TikTok before trying again."; after the publish id, polling continues through errors and ends pending "still processing"; there is never a second automatic attempt. A drafts job (or the daily-limit fallback) is `done` when TikTok reports the post in the inbox.
`POST /jobs` for TikTok now needs `openId` (from `/oauth/tiktok/token`) next to `accessToken`; it must equal the user id TikTok gives for that access token (400 otherwise). A missing or wrong account secret on a verified account is a lost secret: a new `accountSecret` is returned and replaces the old one (a 409 `rotated` answer carries it too).

Deploy steps (NOT run; do them after the Pages part above is deployed and migrations are applied):

```sh
cd worker
# fill in database_id (same as web/wrangler.toml), then:
npx wrangler secret put TIKTOK_CLIENT_KEY
npx wrangler secret put TIKTOK_CLIENT_SECRET
npx wrangler secret put SCHEDULE_REF_KEY          # the same value as on the Pages project
npx wrangler secret put SCHEDULE_KEY_k1           # the same 32-byte key as on the Pages project (every key id in use)
npx wrangler secret put LICENSE_ALLOWLIST         # only if the Pages project uses it
# plain variables in worker/wrangler.toml: SCHEDULE_KEY_ACTIVE, PUBLIC_ORIGIN, DODO_LICENSE_BASE (same as Pages)
npx wrangler deploy
npx wrangler tail growmyfeed-worker               # watch the first runs; nothing sensitive is logged
```
Key rotation: put the new `SCHEDULE_KEY_<id>` on the worker too before rotating on Pages, or the worker cannot open re-sealed rows.
The license copy on each job is sealed under the same key, but `rotate-keys` only re-seals `account_tokens`: keep old key ids on both sides until no job rows with that `licenseKeyId` remain.

## Register in the portals

- TikTok (Login Kit + Content Posting API; products and scopes `user.info.basic`, `video.upload`, `video.publish`, `video.list`):
  redirect URI `https://growmyfeed-auth.pages.dev/oauth/tiktok/callback`;
  Terms `https://growmyfeed-auth.pages.dev/terms/`, Privacy `https://growmyfeed-auth.pages.dev/privacy/`;
  verify the URL prefix `https://growmyfeed-auth.pages.dev/i/` (pictures are fetched from there). TikTok gives a
  verification file: set `TIKTOK_VERIFY_FILE` and `TIKTOK_VERIFY_CONTENT` as plain variables on the Pages project.
  Public posting needs TikTok's audit; until then posts are only visible to the user.
- Meta (Instagram API with Instagram Login): redirect URI `https://growmyfeed-auth.pages.dev/oauth/instagram/callback`;
  permissions `instagram_business_basic`, `instagram_business_content_publish`, `instagram_business_manage_insights`; same Terms and Privacy URLs.
- Reading views back (Results) needs `video.list` (TikTok) and `instagram_business_manage_insights` (Instagram). Accounts
  connected before these were added reconnect once (Settings, Accounts, Reconnect); until then Results says "Reconnect to
  see views" and typed numbers keep working.

## License check

The app sends `X-License-Key` on `/oauth/{p}/token`, `/oauth/{p}/refresh` and `/upload`; anything else answers 402.
`licenseOK` in `web/functions/_lib/core.ts` accepts the keys in the `LICENSE_ALLOWLIST` variable (comma-separated),
`GMF-TEST-TEST-TEST` only with `ALLOW_TEST_LICENSE=1`, and any key Dodo Payments says is valid: it calls
`POST {DODO_LICENSE_BASE}/licenses/validate` (public, no API key) and caches the answer (10 min valid, 1 min not).
Set `DODO_LICENSE_BASE` to `https://live.dodopayments.com` (or `https://test.dodopayments.com`); unset, only the allowlist works.

## Feedback

`POST /feedback` (no license needed): `{kind: idea|bug|other, message 10-4000 chars, email?, appVersion?, osVersion?, model?}`. 5 per hour per IP.
Stored as R2 objects `feedback/<ISO timestamp>-<uuid>.json` in the `POSTS` bucket. The `feedback/` prefix has no lifecycle rule and must NEVER get one (the 1-day rule is for `uploads/` only, never bucket-wide). The message and email are never logged.
`GET /admin/feedback` with header `X-Admin-Secret` (same secret as key rotation) lists the newest 100 as `{items: [...]}`; a wrong or missing secret answers 404.
