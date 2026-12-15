export class ValidationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ValidationError";
  }
}

export interface EvNearbyParams {
  lat: number;
  lon: number;
  radius: number;
  limit: number;
}

export interface DrivingRouteParams {
  locations: string;
  language: string;
  vehicleHeading: number | null;
}

function parseFiniteCoord(raw: string | null, min: number, max: number, name: string): number {
  if (raw === null || raw.trim() === "") {
    throw new ValidationError(`Missing ${name}`);
  }
  const num = Number(raw);
  if (!Number.isFinite(num) || num < min || num > max) {
    throw new ValidationError(`Invalid ${name}`);
  }
  return num;
}

function parseClampedInt(
  raw: string | null,
  fallback: number,
  min: number,
  max: number,
  name: string,
): number {
  if (raw === null || raw.trim() === "") return fallback;
  if (!/^-?\d+$/.test(raw.trim())) {
    throw new ValidationError(`Invalid ${name}`);
  }
  const parsed = Number.parseInt(raw.trim(), 10);
  if (!Number.isFinite(parsed)) {
    throw new ValidationError(`Invalid ${name}`);
  }
  return Math.max(min, Math.min(max, parsed));
}

export function parseEvNearbyParams(searchParams: URLSearchParams, maxLimit: number): EvNearbyParams {
  const safeMax = Math.max(1, Math.min(20, maxLimit));
  const lat = parseFiniteCoord(searchParams.get("lat"), -90, 90, "lat");
  const lon = parseFiniteCoord(searchParams.get("lon"), -180, 180, "lon");
  const radius = parseClampedInt(searchParams.get("radius"), 5000, 100, 50000, "radius");
  const limit = parseClampedInt(searchParams.get("limit"), safeMax, 1, safeMax, "limit");
  return { lat, lon, radius, limit };
}

export function buildTomTomNearbySearchUrl(params: EvNearbyParams, apiKey: string): string {
  const url = new URL("https://api.tomtom.com/search/2/nearbySearch/.json");
  url.searchParams.set("key", apiKey);
  url.searchParams.set("lat", String(params.lat));
  url.searchParams.set("lon", String(params.lon));
  url.searchParams.set("radius", String(params.radius));
  url.searchParams.set("limit", String(params.limit));
  url.searchParams.set("categorySet", "7309");
  return url.toString();
}

export function parseAvailabilityId(searchParams: URLSearchParams): string {
  const id = searchParams.get("id")?.trim() ?? "";
  if (!/^[A-Za-z0-9._:-]{1,128}$/.test(id)) {
    throw new ValidationError("Invalid charging availability id");
  }
  return id;
}

export function buildTomTomAvailabilityUrl(id: string, apiKey: string): string {
  const url = new URL("https://api.tomtom.com/search/2/chargingAvailability.json");
  url.searchParams.set("key", apiKey);
  url.searchParams.set("chargingAvailability", id);
  return url.toString();
}

export function parseDrivingRouteParams(searchParams: URLSearchParams): DrivingRouteParams {
  const rawLocations = searchParams.get("locations")?.trim() ?? "";
  if (!rawLocations) {
    throw new ValidationError("Missing locations");
  }
  const pairs = rawLocations.split(":");
  if (pairs.length < 2 || pairs.length > 10) {
    throw new ValidationError("Expected 2 to 10 location coordinates");
  }
  const normalizedPairs: string[] = [];
  for (const pair of pairs) {
    const parts = pair.split(",");
    if (parts.length !== 2) {
      throw new ValidationError("Malformed coordinate pair");
    }
    const lat = parseFiniteCoord(parts[0], -90, 90, "latitude");
    const lon = parseFiniteCoord(parts[1], -180, 180, "longitude");
    normalizedPairs.push(`${lat},${lon}`);
  }

  const rawLang = searchParams.get("language")?.trim();
  const language = rawLang && rawLang.length > 0 ? rawLang : "en-US";
  if (!/^[A-Za-z0-9-]{2,16}$/.test(language)) {
    throw new ValidationError("Invalid language");
  }

  const rawHeading = searchParams.get("vehicleHeading");
  let vehicleHeading: number | null = null;
  if (rawHeading !== null && rawHeading.trim() !== "") {
    if (!/^\d{1,3}$/.test(rawHeading.trim())) {
      throw new ValidationError("Invalid vehicleHeading");
    }
    const heading = Number.parseInt(rawHeading.trim(), 10);
    if (heading < 0 || heading > 359) {
      throw new ValidationError("Invalid vehicleHeading range");
    }
    vehicleHeading = heading;
  }

  return {
    locations: normalizedPairs.join(":"),
    language,
    vehicleHeading,
  };
}

export function buildTomTomDrivingRouteUrl(params: DrivingRouteParams, apiKey: string): string {
  const url = new URL(
    `https://api.tomtom.com/routing/1/calculateRoute/${params.locations}/json`,
  );
  url.searchParams.set("key", apiKey);
  url.searchParams.set("traffic", "true");
  url.searchParams.set("routeType", "fastest");
  url.searchParams.set("travelMode", "car");
  url.searchParams.set("instructionsType", "text");
  url.searchParams.set("language", params.language);
  if (params.vehicleHeading !== null) {
    url.searchParams.set("vehicleHeading", String(params.vehicleHeading));
  }
  return url.toString();
}

/**
 * Fetches an upstream TomTom URL cleanly without leaking client headers or binding `this` on `fetch`.
 */
export async function fetchTomTom(
  upstreamUrl: string,
  fetchFn?: typeof fetch,
): Promise<Response> {
  const baseHeaders: Record<string, string> = {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
  };
  const doFetch: typeof fetch = fetchFn
    ? (input, init) => fetchFn(input, init)
    : (input, init) => globalThis.fetch(input, init);

  let status: number;
  let body: ArrayBuffer;
  let retryAfter: string | null;

  try {
    // Strip client IP / authorization headers; send only minimal request headers.
    const upstreamResponse = await doFetch(upstreamUrl, {
      method: "GET",
      headers: {
        Accept: "application/json",
        "User-Agent": "Harta-Proxy/0.1",
      },
    });
    body = await upstreamResponse.arrayBuffer();
    status = upstreamResponse.status;
    retryAfter = upstreamResponse.headers.get("Retry-After");
  } catch {
    return new Response(JSON.stringify({ error: "upstream_unavailable" }), {
      status: 502,
      headers: baseHeaders,
    });
  }

  if (status === 401 || status === 403) {
    return new Response(JSON.stringify({ error: "upstream_auth_error" }), {
      status: 502,
      headers: baseHeaders,
    });
  }
  if (status === 429) {
    return new Response(JSON.stringify({ error: "upstream_rate_limited" }), {
      status: 429,
      headers: {
        ...baseHeaders,
        "Retry-After": retryAfter ?? "60",
      },
    });
  }
  if (status >= 500) {
    return new Response(JSON.stringify({ error: "upstream_unavailable" }), {
      status: 502,
      headers: baseHeaders,
    });
  }

  return new Response(body, {
    status,
    headers: baseHeaders,
  });
}
