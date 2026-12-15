import { AppAttestError, verifyAssertion, verifyAttestation } from "./appAttest.ts";
import type { GatekeeperClient, QuotaCategory } from "./gatekeeper.ts";
import { constantTimeEqualString, signSessionToken, verifySessionToken } from "./jwt.ts";
import {
  buildTomTomAvailabilityUrl,
  buildTomTomDrivingRouteUrl,
  buildTomTomNearbySearchUrl,
  fetchTomTom,
  parseAvailabilityId,
  parseDrivingRouteParams,
  parseEvNearbyParams,
  ValidationError,
} from "./tomtom.ts";

export interface ProxyEnv {
  GATEKEEPER: unknown;
  TOMTOM_API_KEY: string;
  JWT_SECRET: string;
  DEV_AUTH_TOKEN?: string;
  APPLE_TEAM_ID: string;
  APPLE_BUNDLE_ID: string;
  ALLOW_DEV_ATTEST?: string;
  DAILY_TOMTOM_LIMIT?: string;
  MONTHLY_TOMTOM_LIMIT?: string;
  TOMTOM_MAX_QPS?: string;
  PER_CLIENT_PER_MINUTE?: string;
  MAX_EV_NEARBY_LIMIT?: string;
}

export interface AppDeps {
  fetchFn?: typeof fetch;
  getGatekeeper?: (env: ProxyEnv) => GatekeeperClient;
  now?: () => Date;
  rootCaPem?: string;
}

const SESSION_TTL_SECONDS = 1800;

function jsonResponse(
  body: unknown,
  status = 200,
  extraHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...extraHeaders,
    },
  });
}

function parsePositiveInt(raw: string | undefined, fallback: number): number {
  if (!raw) return fallback;
  const parsed = Number.parseInt(raw, 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

function extractBearerToken(request: Request): string | null {
  const auth = request.headers.get("Authorization")?.trim() ?? "";
  const match = /^Bearer\s+(.+)$/i.exec(auth);
  return match ? match[1].trim() : null;
}

async function readJsonBody(request: Request): Promise<Record<string, unknown> | null> {
  try {
    const data = await request.json();
    if (data && typeof data === "object" && !Array.isArray(data)) {
      return data as Record<string, unknown>;
    }
    return null;
  } catch {
    return null;
  }
}

export function createApp(deps: AppDeps = {}) {
  const nowFn = deps.now ?? (() => new Date());

  return async function handleRequest(request: Request, env: ProxyEnv): Promise<Response> {
    const url = new URL(request.url);
    const pathname = url.pathname;

    if (pathname === "/v1/health") {
      if (request.method !== "GET") {
        return jsonResponse({ error: "method_not_allowed" }, 405, { Allow: "GET" });
      }
      return jsonResponse({ ok: true });
    }

    const gatekeeper = deps.getGatekeeper
      ? deps.getGatekeeper(env)
      : (env.GATEKEEPER as GatekeeperClient);

    if (pathname === "/v1/auth/challenge") {
      if (request.method !== "POST") {
        return jsonResponse({ error: "method_not_allowed" }, 405, { Allow: "POST" });
      }
      const issued = await gatekeeper.issueChallenge(nowFn().getTime());
      return jsonResponse(issued);
    }

    if (pathname === "/v1/auth/attest") {
      if (request.method !== "POST") {
        return jsonResponse({ error: "method_not_allowed" }, 405, { Allow: "POST" });
      }
      if (!env.JWT_SECRET) {
        return jsonResponse({ error: "proxy_misconfigured" }, 500);
      }
      const body = await readJsonBody(request);
      if (
        !body ||
        typeof body.keyId !== "string" ||
        typeof body.attestation !== "string" ||
        typeof body.challenge !== "string" ||
        !body.keyId ||
        !body.attestation ||
        !body.challenge
      ) {
        return jsonResponse({ error: "invalid_request" }, 400);
      }

      const now = nowFn();
      const consumed = await gatekeeper.consumeChallenge(body.challenge, now.getTime());
      if (!consumed) {
        return jsonResponse({ error: "invalid_challenge" }, 401);
      }

      try {
        const verified = await verifyAttestation({
          keyId: body.keyId,
          attestationBase64: body.attestation,
          challenge: body.challenge,
          teamId: env.APPLE_TEAM_ID,
          bundleId: env.APPLE_BUNDLE_ID,
          allowDevelopment: env.ALLOW_DEV_ATTEST === "true",
          rootCaPem: deps.rootCaPem,
          now,
        });
        await gatekeeper.registerKey(
          body.keyId,
          verified.publicKeySpkiBase64,
          verified.environment,
          now.getTime(),
        );
        const token = await signSessionToken({
          sub: `attest:${body.keyId}`,
          ttlSeconds: SESSION_TTL_SECONDS,
          secret: env.JWT_SECRET,
          now,
        });
        return jsonResponse({ token, expiresIn: SESSION_TTL_SECONDS });
      } catch (err) {
        if (err instanceof AppAttestError) {
          return jsonResponse({ error: "attestation_failed" }, 401);
        }
        console.error("/v1/auth/attest error:", err instanceof Error ? err.message : String(err));
        return jsonResponse({ error: "auth_error" }, 500);
      }
    }

    if (pathname === "/v1/auth/assert") {
      if (request.method !== "POST") {
        return jsonResponse({ error: "method_not_allowed" }, 405, { Allow: "POST" });
      }
      if (!env.JWT_SECRET) {
        return jsonResponse({ error: "proxy_misconfigured" }, 500);
      }
      const body = await readJsonBody(request);
      if (
        !body ||
        typeof body.keyId !== "string" ||
        typeof body.assertion !== "string" ||
        typeof body.clientData !== "string" ||
        !body.keyId ||
        !body.assertion ||
        !body.clientData
      ) {
        return jsonResponse({ error: "invalid_request" }, 400);
      }

      let clientDataObj: { challenge?: unknown };
      try {
        clientDataObj = JSON.parse(body.clientData) as { challenge?: unknown };
      } catch {
        return jsonResponse({ error: "invalid_client_data" }, 400);
      }
      if (typeof clientDataObj?.challenge !== "string" || !clientDataObj.challenge) {
        return jsonResponse({ error: "invalid_client_data" }, 400);
      }

      const now = nowFn();
      const consumed = await gatekeeper.consumeChallenge(clientDataObj.challenge, now.getTime());
      if (!consumed) {
        return jsonResponse({ error: "invalid_challenge" }, 401);
      }

      const keyRecord = await gatekeeper.getKey(body.keyId);
      if (!keyRecord) {
        return jsonResponse({ error: "unknown_key" }, 401);
      }

      try {
        const verified = await verifyAssertion({
          assertionBase64: body.assertion,
          clientData: body.clientData,
          publicKeySpkiBase64: keyRecord.publicKeySpki,
          previousSignCount: keyRecord.signCount,
          teamId: env.APPLE_TEAM_ID,
          bundleId: env.APPLE_BUNDLE_ID,
        });
        const advanced = await gatekeeper.advanceSignCount(
          body.keyId,
          keyRecord.signCount,
          verified.signCount,
        );
        if (!advanced) {
          return jsonResponse({ error: "replay_detected" }, 401);
        }
        const token = await signSessionToken({
          sub: `attest:${body.keyId}`,
          ttlSeconds: SESSION_TTL_SECONDS,
          secret: env.JWT_SECRET,
          now,
        });
        return jsonResponse({ token, expiresIn: SESSION_TTL_SECONDS });
      } catch (err) {
        if (err instanceof AppAttestError) {
          return jsonResponse({ error: "assertion_failed" }, 401);
        }
        console.error("/v1/auth/assert error:", err instanceof Error ? err.message : String(err));
        return jsonResponse({ error: "auth_error" }, 500);
      }
    }

    const isProtectedTomTomRoute =
      pathname === "/v1/ev/nearby-search" ||
      pathname === "/v1/ev/availability" ||
      pathname === "/v1/route/driving";

    if (!isProtectedTomTomRoute) {
      return jsonResponse({ error: "not_found" }, 404);
    }
    if (request.method !== "GET") {
      return jsonResponse({ error: "method_not_allowed" }, 405, { Allow: "GET" });
    }

    const token = extractBearerToken(request);
    if (!token) {
      return jsonResponse({ error: "unauthorized" }, 401);
    }

    const now = nowFn();
    let clientId: string | null = null;
    if (env.JWT_SECRET) {
      const claims = await verifySessionToken(token, env.JWT_SECRET, now);
      if (claims) {
        clientId = claims.sub;
      }
    }
    if (
      !clientId &&
      env.DEV_AUTH_TOKEN &&
      env.DEV_AUTH_TOKEN.length > 0 &&
      constantTimeEqualString(token, env.DEV_AUTH_TOKEN)
    ) {
      clientId = "dev";
    }
    if (!clientId) {
      return jsonResponse({ error: "unauthorized" }, 401);
    }

    if (!env.TOMTOM_API_KEY) {
      return jsonResponse({ error: "proxy_misconfigured" }, 500);
    }

    let category: QuotaCategory;
    let upstreamUrl: string;

    try {
      if (pathname === "/v1/ev/nearby-search") {
        category = "ev";
        const maxLimit = parsePositiveInt(env.MAX_EV_NEARBY_LIMIT, 6);
        const params = parseEvNearbyParams(url.searchParams, maxLimit);
        upstreamUrl = buildTomTomNearbySearchUrl(params, env.TOMTOM_API_KEY);
      } else if (pathname === "/v1/ev/availability") {
        category = "ev";
        const id = parseAvailabilityId(url.searchParams);
        upstreamUrl = buildTomTomAvailabilityUrl(id, env.TOMTOM_API_KEY);
      } else {
        category = "route";
        const params = parseDrivingRouteParams(url.searchParams);
        upstreamUrl = buildTomTomDrivingRouteUrl(params, env.TOMTOM_API_KEY);
      }
    } catch (err) {
      if (err instanceof ValidationError) {
        return jsonResponse({ error: "invalid_parameters" }, 400);
      }
      return jsonResponse({ error: "invalid_parameters" }, 400);
    }

    const quota = await gatekeeper.acquireQuota({
      clientId,
      category,
      dailyLimit: parsePositiveInt(env.DAILY_TOMTOM_LIMIT, 2200),
      monthlyLimit: parsePositiveInt(env.MONTHLY_TOMTOM_LIMIT, 60000),
      perClientPerMinute: parsePositiveInt(env.PER_CLIENT_PER_MINUTE, 30),
      maxQps: parsePositiveInt(env.TOMTOM_MAX_QPS, 4),
      nowMs: now.getTime(),
    });
    if (!quota.allowed) {
      return jsonResponse(
        { error: "rate_limited", reason: quota.reason },
        429,
        { "Retry-After": String(quota.retryAfterSeconds) },
      );
    }

    return fetchTomTom(upstreamUrl, deps.fetchFn);
  };
}
