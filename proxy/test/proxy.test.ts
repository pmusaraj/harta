import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import { createApp, type ProxyEnv } from "../src/app.ts";
import { GatekeeperStore, type SqlExecutor } from "../src/gatekeeper.ts";
import { signSessionToken } from "../src/jwt.ts";

function makeStore(): GatekeeperStore {
  const db = new DatabaseSync(":memory:");
  const sql: SqlExecutor = {
    exec(query: string, ...bindings: unknown[]) {
      const trimmed = query.trim();
      // Handle multi-statement schema setup cleanly in node:sqlite
      if (trimmed.includes(";") && !trimmed.toUpperCase().startsWith("INSERT") && !trimmed.toUpperCase().startsWith("UPDATE") && !trimmed.toUpperCase().startsWith("DELETE") && !trimmed.toUpperCase().startsWith("SELECT")) {
        db.exec(trimmed);
        return { toArray: () => [] };
      }
      const stmt = db.prepare(trimmed);
      if (/\bRETURNING\b/i.test(trimmed) || /^SELECT\b/i.test(trimmed)) {
        const rows = stmt.all(...(bindings as never[])) as Record<string, unknown>[];
        return { toArray: () => rows };
      }
      stmt.run(...(bindings as never[]));
      return { toArray: () => [] };
    },
  };
  return new GatekeeperStore(sql);
}

function makeEnv(overrides: Partial<ProxyEnv> = {}): ProxyEnv {
  return {
    GATEKEEPER: null,
    TOMTOM_API_KEY: "secret-tomtom-key",
    JWT_SECRET: "secret-jwt-key-1234567890",
    APPLE_TEAM_ID: "M4XMDAF939",
    APPLE_BUNDLE_ID: "com.musaraj.harta",
    ALLOW_DEV_ATTEST: "false",
    DAILY_TOMTOM_LIMIT: "2200",
    MONTHLY_TOMTOM_LIMIT: "60000",
    TOMTOM_MAX_QPS: "4",
    PER_CLIENT_PER_MINUTE: "30",
    MAX_EV_NEARBY_LIMIT: "6",
    ...overrides,
  };
}

test("auth challenge is single-use and expires after TTL", async () => {
  const store = makeStore();
  let currentTime = new Date("2026-12-14T18:00:00Z");
  const app = createApp({
    getGatekeeper: () => store,
    now: () => currentTime,
  });
  const env = makeEnv();

  const chalResp = await app(new Request("https://proxy.example/v1/auth/challenge", { method: "POST" }), env);
  assert.equal(chalResp.status, 200);
  const { challenge, expiresIn } = (await chalResp.json()) as { challenge: string; expiresIn: number };
  assert.equal(expiresIn, 120);
  assert.ok(challenge.length > 20);

  // Single-use check directly against store
  assert.equal(await store.consumeChallenge(challenge, currentTime.getTime()), true);
  assert.equal(await store.consumeChallenge(challenge, currentTime.getTime()), false);

  // Expiry check
  const chal2 = await store.issueChallenge(currentTime.getTime());
  currentTime = new Date(currentTime.getTime() + 121_000);
  assert.equal(await store.consumeChallenge(chal2.challenge, currentTime.getTime()), false);
});

test("protected routes enforce auth, strip client headers, clamp EV params, and forward TomTom", async () => {
  const store = makeStore();
  const seenUrls: string[] = [];
  const seenHeaders: Record<string, string>[] = [];
  const now = new Date("2026-12-14T18:00:00Z");

  const app = createApp({
    getGatekeeper: () => store,
    now: () => now,
    fetchFn: async (input, init) => {
      seenUrls.push(String(input));
      const captured: Record<string, string> = {};
      new Headers(init?.headers).forEach((value, key) => {
        captured[key.toLowerCase()] = value;
      });
      seenHeaders.push(captured);
      return new Response(JSON.stringify({ results: [] }), { status: 200 });
    },
  });
  const env = makeEnv();

  // Unauthenticated request rejected
  const unauth = await app(new Request("https://proxy.example/v1/ev/nearby-search?lat=45.5&lon=-73.5"), env);
  assert.equal(unauth.status, 401);

  const token = await signSessionToken({
    sub: "attest:device1",
    ttlSeconds: 1800,
    secret: env.JWT_SECRET,
    now,
  });

  // EV nearby clamps limit=50 to MAX_EV_NEARBY_LIMIT=6 and forces categorySet=7309
  const evResp = await app(
    new Request("https://proxy.example/v1/ev/nearby-search?lat=45.5&lon=-73.5&radius=999999&limit=50", {
      headers: {
        Authorization: `Bearer ${token}`,
        "X-Forwarded-For": "1.2.3.4",
        "CF-Connecting-IP": "1.2.3.4",
        Cookie: "session=secret",
      },
    }),
    env,
  );
  assert.equal(evResp.status, 200);
  assert.equal(evResp.headers.get("Cache-Control"), "no-store");

  const upstream = new URL(seenUrls[0]);
  assert.equal(upstream.origin + upstream.pathname, "https://api.tomtom.com/search/2/nearbySearch/.json");
  assert.equal(upstream.searchParams.get("key"), "secret-tomtom-key");
  assert.equal(upstream.searchParams.get("radius"), "50000");
  assert.equal(upstream.searchParams.get("limit"), "6");
  assert.equal(upstream.searchParams.get("categorySet"), "7309");
  assert.equal(seenHeaders[0]["x-forwarded-for"], undefined);
  assert.equal(seenHeaders[0]["cf-connecting-ip"], undefined);
  assert.equal(seenHeaders[0]["authorization"], undefined);
  assert.equal(seenHeaders[0]["cookie"], undefined);

  // EV availability
  const availResp = await app(
    new Request("https://proxy.example/v1/ev/availability?id=avail-123", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  assert.equal(availResp.status, 200);
  const availUrl = new URL(seenUrls[1]);
  assert.equal(availUrl.searchParams.get("chargingAvailability"), "avail-123");

  // Driving route
  const routeResp = await app(
    new Request("https://proxy.example/v1/route/driving?locations=45.5,-73.57:45.52,-73.55&language=en-CA&vehicleHeading=90", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  assert.equal(routeResp.status, 200);
  const routeUrl = new URL(seenUrls[2]);
  assert.equal(routeUrl.pathname, "/routing/1/calculateRoute/45.5,-73.57:45.52,-73.55/json");
  assert.equal(routeUrl.searchParams.get("traffic"), "true");
  assert.equal(routeUrl.searchParams.get("travelMode"), "car");
  assert.equal(routeUrl.searchParams.get("language"), "en-CA");
  assert.equal(routeUrl.searchParams.get("vehicleHeading"), "90");

  // Invalid coordinates fail with 400 before hitting TomTom
  const badRoute = await app(
    new Request("https://proxy.example/v1/route/driving?locations=99,-73.57:45.52,-73.55", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  assert.equal(badRoute.status, 400);
  assert.equal(seenUrls.length, 3);
});

test("enforces daily budget, per-client rate limits, safe fetch invocation, and never leaks TomTom key", async () => {
  const store = makeStore();
  let upstreamCount = 0;
  let currentTime = new Date("2026-12-14T23:55:00Z");

  const app = createApp({
    getGatekeeper: () => store,
    now: () => currentTime,
    fetchFn: async function (this: unknown) {
      assert.equal(this === undefined || this === globalThis, true);
      upstreamCount += 1;
      await new Promise((resolve) => setTimeout(resolve, 25));
      return new Response(JSON.stringify({ routes: [] }), { status: 200 });
    },
  });
  const env = makeEnv({ DAILY_TOMTOM_LIMIT: "2", PER_CLIENT_PER_MINUTE: "10", TOMTOM_MAX_QPS: "10" });
  const token = await signSessionToken({
    sub: "attest:device1",
    ttlSeconds: 1800,
    secret: env.JWT_SECRET,
    now: currentTime,
  });

  // Two concurrent identical requests execute independently without sharing an in-flight Promise
  const req1 = app(
    new Request("https://proxy.example/v1/ev/availability?id=same-station", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  const req2 = app(
    new Request("https://proxy.example/v1/ev/availability?id=same-station", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  const [r1, r2] = await Promise.all([req1, req2]);
  assert.equal(r1.status, 200);
  assert.equal(r2.status, 200);
  assert.equal(upstreamCount, 2);

  // Daily budget of 2 is now exhausted -> 3rd request hits 429 daily_budget without calling upstream
  const r3 = await app(
    new Request("https://proxy.example/v1/ev/availability?id=other-station", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  assert.equal(r3.status, 429);
  const r3Body = (await r3.json()) as { reason: string };
  assert.equal(r3Body.reason, "daily_budget");
  assert.equal(upstreamCount, 2);

  // Next UTC day resets daily budget (still within the 30-min token TTL)
  currentTime = new Date("2026-12-15T00:05:00Z");
  const r4 = await app(
    new Request("https://proxy.example/v1/ev/availability?id=other-station", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    env,
  );
  assert.equal(r4.status, 200);

  // Per-client rate limit check
  const storeClient = makeStore();
  const appClient = createApp({
    getGatekeeper: () => storeClient,
    now: () => currentTime,
    fetchFn: async () => new Response(JSON.stringify({ ok: true }), { status: 200 }),
  });
  const envClient = makeEnv({ DAILY_TOMTOM_LIMIT: "100", PER_CLIENT_PER_MINUTE: "1", TOMTOM_MAX_QPS: "10" });
  const c1 = await appClient(
    new Request("https://proxy.example/v1/ev/availability?id=s1", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    envClient,
  );
  assert.equal(c1.status, 200);
  const c2 = await appClient(
    new Request("https://proxy.example/v1/ev/availability?id=s2", {
      headers: { Authorization: `Bearer ${token}` },
    }),
    envClient,
  );
  assert.equal(c2.status, 429);
  assert.equal(((await c2.json()) as { reason: string }).reason, "client_rate");

  // Upstream 401/403 maps to 502 without leaking key
  const store2 = makeStore();
  const appErr = createApp({
    getGatekeeper: () => store2,
    now: () => currentTime,
    fetchFn: async () => new Response("Unauthorized key=secret-tomtom-key", { status: 403 }),
  });
  const badUpstream = await appErr(
    new Request("https://proxy.example/v1/ev/availability?id=station-1", {
      headers: { Authorization: "Bearer dev-tok" },
    }),
    makeEnv({ DEV_AUTH_TOKEN: "dev-tok" }),
  );
  assert.equal(badUpstream.status, 502);
  const errText = await badUpstream.text();
  assert.equal(errText.includes("secret-tomtom-key"), false);
});
