import { base64UrlEncode } from "./jwt.ts";

export interface SqlCursor {
  toArray(): Record<string, unknown>[];
}

export interface SqlExecutor {
  exec(query: string, ...bindings: unknown[]): SqlCursor;
}

export interface AttestKeyRecord {
  keyId: string;
  publicKeySpki: string;
  signCount: number;
  environment: string;
}

export type QuotaCategory = "ev" | "route";

export type QuotaDenyReason = "qps" | "client_rate" | "daily_budget" | "monthly_budget";

export type QuotaResult =
  | { allowed: true }
  | { allowed: false; reason: QuotaDenyReason; retryAfterSeconds: number };

export interface QuotaRequest {
  clientId: string;
  category: QuotaCategory;
  dailyLimit: number;
  monthlyLimit: number;
  perClientPerMinute: number;
  maxQps: number;
  nowMs?: number;
}

export interface GatekeeperClient {
  issueChallenge(nowMs?: number): Promise<{ challenge: string; expiresIn: number }>;
  consumeChallenge(challenge: string, nowMs?: number): Promise<boolean>;
  registerKey(
    keyId: string,
    publicKeySpki: string,
    environment: string,
    nowMs?: number,
  ): Promise<void>;
  getKey(keyId: string): Promise<AttestKeyRecord | null>;
  advanceSignCount(keyId: string, expectedPrev: number, nextCount: number): Promise<boolean>;
  acquireQuota(params: QuotaRequest): Promise<QuotaResult>;
}

const CHALLENGE_TTL_SECONDS = 120;

export class GatekeeperStore implements GatekeeperClient {
  private readonly sql: SqlExecutor;
  private qpsTokens: number | null = null;
  private lastRefillMs = 0;

  constructor(sql: SqlExecutor) {
    this.sql = sql;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS challenges (
        challenge TEXT PRIMARY KEY,
        expires_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS attest_keys (
        key_id TEXT PRIMARY KEY,
        public_key_spki TEXT NOT NULL,
        sign_count INTEGER NOT NULL,
        environment TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS daily_usage (
        day TEXT PRIMARY KEY,
        total_calls INTEGER NOT NULL,
        ev_calls INTEGER NOT NULL,
        route_calls INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS monthly_usage (
        month TEXT PRIMARY KEY,
        total_calls INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS client_windows (
        client_id TEXT PRIMARY KEY,
        window_start INTEGER NOT NULL,
        count INTEGER NOT NULL
      );
    `);
  }

  async issueChallenge(nowMs = Date.now()): Promise<{ challenge: string; expiresIn: number }> {
    const nowSec = Math.floor(nowMs / 1000);
    const random = new Uint8Array(32);
    crypto.getRandomValues(random);
    const challenge = base64UrlEncode(random);
    const expiresAt = nowSec + CHALLENGE_TTL_SECONDS;

    this.sql.exec("DELETE FROM challenges WHERE expires_at <= ?", nowSec);
    this.sql.exec(
      "INSERT INTO challenges (challenge, expires_at) VALUES (?, ?)",
      challenge,
      expiresAt,
    );
    return { challenge, expiresIn: CHALLENGE_TTL_SECONDS };
  }

  async consumeChallenge(challenge: string, nowMs = Date.now()): Promise<boolean> {
    if (!challenge) return false;
    const nowSec = Math.floor(nowMs / 1000);
    this.sql.exec("DELETE FROM challenges WHERE expires_at <= ?", nowSec);
    const deleted = this.sql
      .exec(
        "DELETE FROM challenges WHERE challenge = ? AND expires_at > ? RETURNING challenge",
        challenge,
        nowSec,
      )
      .toArray();
    return deleted.length === 1;
  }

  async registerKey(
    keyId: string,
    publicKeySpki: string,
    environment: string,
    nowMs = Date.now(),
  ): Promise<void> {
    const nowSec = Math.floor(nowMs / 1000);
    this.sql.exec(
      `INSERT OR REPLACE INTO attest_keys
        (key_id, public_key_spki, sign_count, environment, created_at)
       VALUES (?, ?, 0, ?, ?)`,
      keyId,
      publicKeySpki,
      environment,
      nowSec,
    );
  }

  async getKey(keyId: string): Promise<AttestKeyRecord | null> {
    const rows = this.sql
      .exec(
        "SELECT key_id, public_key_spki, sign_count, environment FROM attest_keys WHERE key_id = ?",
        keyId,
      )
      .toArray();
    if (rows.length === 0) return null;
    const row = rows[0];
    return {
      keyId: String(row.key_id),
      publicKeySpki: String(row.public_key_spki),
      signCount: Number(row.sign_count),
      environment: String(row.environment),
    };
  }

  async advanceSignCount(
    keyId: string,
    expectedPrev: number,
    nextCount: number,
  ): Promise<boolean> {
    if (nextCount <= expectedPrev) return false;
    const updated = this.sql
      .exec(
        "UPDATE attest_keys SET sign_count = ? WHERE key_id = ? AND sign_count = ? RETURNING sign_count",
        nextCount,
        keyId,
        expectedPrev,
      )
      .toArray();
    return updated.length === 1;
  }

  async acquireQuota(params: QuotaRequest): Promise<QuotaResult> {
    const nowMs = params.nowMs ?? Date.now();
    const nowSec = Math.floor(nowMs / 1000);
    const date = new Date(nowMs);
    const day = date.toISOString().slice(0, 10);
    const month = date.toISOString().slice(0, 7);

    // 1. Global QPS token bucket
    if (params.maxQps > 0) {
      if (this.qpsTokens === null) {
        this.qpsTokens = params.maxQps;
        this.lastRefillMs = nowMs;
      } else {
        const elapsedSec = Math.max(0, (nowMs - this.lastRefillMs) / 1000);
        this.qpsTokens = Math.min(params.maxQps, this.qpsTokens + elapsedSec * params.maxQps);
        this.lastRefillMs = nowMs;
      }
      if (this.qpsTokens < 1) {
        return { allowed: false, reason: "qps", retryAfterSeconds: 1 };
      }
    }

    // 2. Daily budget check
    const dailyRows = this.sql
      .exec("SELECT total_calls FROM daily_usage WHERE day = ?", day)
      .toArray();
    const currentDaily = dailyRows.length > 0 ? Number(dailyRows[0].total_calls) : 0;
    if (currentDaily >= params.dailyLimit) {
      const nextDayMs = Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + 1);
      return {
        allowed: false,
        reason: "daily_budget",
        retryAfterSeconds: Math.max(1, Math.ceil((nextDayMs - nowMs) / 1000)),
      };
    }

    // 3. Monthly budget check
    const monthlyRows = this.sql
      .exec("SELECT total_calls FROM monthly_usage WHERE month = ?", month)
      .toArray();
    const currentMonthly = monthlyRows.length > 0 ? Number(monthlyRows[0].total_calls) : 0;
    if (currentMonthly >= params.monthlyLimit) {
      const nextMonthMs = Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 1);
      return {
        allowed: false,
        reason: "monthly_budget",
        retryAfterSeconds: Math.max(1, Math.ceil((nextMonthMs - nowMs) / 1000)),
      };
    }

    // 4. Per-client 60s window check
    const clientRows = this.sql
      .exec("SELECT window_start, count FROM client_windows WHERE client_id = ?", params.clientId)
      .toArray();
    let nextClientWindowStart = nowSec;
    let nextClientCount = 1;
    if (clientRows.length > 0) {
      const windowStart = Number(clientRows[0].window_start);
      const count = Number(clientRows[0].count);
      if (nowSec - windowStart < 60) {
        if (count >= params.perClientPerMinute) {
          return {
            allowed: false,
            reason: "client_rate",
            retryAfterSeconds: Math.max(1, 60 - (nowSec - windowStart)),
          };
        }
        nextClientWindowStart = windowStart;
        nextClientCount = count + 1;
      }
    }

    // 5. Commit all increments together
    if (params.maxQps > 0 && this.qpsTokens !== null) {
      this.qpsTokens -= 1;
    }

    const evInc = params.category === "ev" ? 1 : 0;
    const routeInc = params.category === "route" ? 1 : 0;

    this.sql.exec(
      `INSERT INTO daily_usage (day, total_calls, ev_calls, route_calls)
       VALUES (?, 1, ?, ?)
       ON CONFLICT(day) DO UPDATE SET
         total_calls = total_calls + 1,
         ev_calls = ev_calls + excluded.ev_calls,
         route_calls = route_calls + excluded.route_calls`,
      day,
      evInc,
      routeInc,
    );

    this.sql.exec(
      `INSERT INTO monthly_usage (month, total_calls)
       VALUES (?, 1)
       ON CONFLICT(month) DO UPDATE SET
         total_calls = total_calls + 1`,
      month,
    );

    this.sql.exec(
      `INSERT INTO client_windows (client_id, window_start, count)
       VALUES (?, ?, ?)
       ON CONFLICT(client_id) DO UPDATE SET
         window_start = excluded.window_start,
         count = excluded.count`,
      params.clientId,
      nextClientWindowStart,
      nextClientCount,
    );

    this.sql.exec("DELETE FROM client_windows WHERE window_start <= ?", nowSec - 120);
    return { allowed: true };
  }
}
