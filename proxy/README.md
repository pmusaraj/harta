# Harta TomTom Proxy

Minimal Cloudflare Worker that sits in front of Harta's two TomTom features:

- Live EV charging station search and connector availability (`/v1/ev/nearby-search`, `/v1/ev/availability`)
- Live-traffic driving routes (`/v1/route/driving`)

## Protection & cost controls

- **No API key in the iOS app:** `TOMTOM_API_KEY` lives only in Cloudflare secrets.
- **Apple App Attest + short-lived session JWTs:** Devices attest via `DCAppAttestService` (`com.musaraj.harta`) and exchange assertions for 30-minute HS256 Bearer tokens.
- **SQLite Durable Object gatekeeper (`HartaGatekeeper`):** Enforces a global daily cap (`2,200/day` default), monthly cap (`60,000/month` default), global upstream QPS ceiling (`4 QPS` default), and per-client minute rate limit (`30/min` default).
- **Automatic iOS fallback:** When the proxy returns `429`, Harta's driving routes fall back cleanly to Stadia Maps Valhalla and EV checks show an unavailable notice.
- **Privacy & ToS compliance:** Client IPs and proxy auth headers are stripped before calling TomTom, and no TomTom payloads are persisted (`Cache-Control: no-store`).

## Local development

```sh
cd proxy
npm install
cp .dev.vars.example .dev.vars
npm run dev
```

In `Configuration/Local.xcconfig` (repo root), point Simulator builds at local Wrangler dev:

```ini
HARTA_PROXY_BASE_URL = http:/$()/127.0.0.1:8787
HARTA_PROXY_DEV_TOKEN = local-dev-token
```

*(Xcode `.xcconfig` treats `//` as a comment, so write `http:/$()/...` or omit `https://` for HTTPS hostnames like `harta-proxy.example.workers.dev`.)*

## Deploy to Cloudflare Workers

```sh
cd proxy
npx wrangler secret put TOMTOM_API_KEY
npx wrangler secret put JWT_SECRET   # e.g. openssl rand -hex 32
npm run deploy
```

Note: Keep `ALLOW_DEV_ATTEST` set to `"false"` and do **not** set `DEV_AUTH_TOKEN` in production.

## Configure Harta for Release

In `Configuration/Local.xcconfig`:

```ini
HARTA_PROXY_BASE_URL = harta-proxy.your-subdomain.workers.dev
```

Omit `TOMTOM_API_KEY` (and `HARTA_PROXY_DEV_TOKEN`) so Release builds contain no TomTom key.
