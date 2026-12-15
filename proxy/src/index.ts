import { DurableObject } from "cloudflare:workers";
import { createApp, type ProxyEnv } from "./app.ts";
import {
  GatekeeperStore,
  type AttestKeyRecord,
  type GatekeeperClient,
  type QuotaRequest,
  type QuotaResult,
} from "./gatekeeper.ts";

export class HartaGatekeeper extends DurableObject implements GatekeeperClient {
  private readonly store: GatekeeperStore;

  constructor(ctx: DurableObjectState, env: ProxyEnv) {
    super(ctx, env);
    this.store = new GatekeeperStore(ctx.storage.sql);
  }

  async issueChallenge(nowMs?: number): Promise<{ challenge: string; expiresIn: number }> {
    return this.store.issueChallenge(nowMs);
  }

  async consumeChallenge(challenge: string, nowMs?: number): Promise<boolean> {
    return this.store.consumeChallenge(challenge, nowMs);
  }

  async registerKey(
    keyId: string,
    publicKeySpki: string,
    environment: string,
    nowMs?: number,
  ): Promise<void> {
    return this.store.registerKey(keyId, publicKeySpki, environment, nowMs);
  }

  async getKey(keyId: string): Promise<AttestKeyRecord | null> {
    return this.store.getKey(keyId);
  }

  async advanceSignCount(
    keyId: string,
    expectedPrev: number,
    nextCount: number,
  ): Promise<boolean> {
    return this.store.advanceSignCount(keyId, expectedPrev, nextCount);
  }

  async acquireQuota(params: QuotaRequest): Promise<QuotaResult> {
    return this.store.acquireQuota(params);
  }
}

interface EnvWithDurableObject extends ProxyEnv {
  GATEKEEPER: DurableObjectNamespace<HartaGatekeeper>;
}

const app = createApp({
  getGatekeeper(env) {
    const typedEnv = env as EnvWithDurableObject;
    const id = typedEnv.GATEKEEPER.idFromName("global");
    return typedEnv.GATEKEEPER.get(id);
  },
});

export default {
  fetch(request: Request, env: EnvWithDurableObject): Promise<Response> {
    return app(request, env);
  },
};
