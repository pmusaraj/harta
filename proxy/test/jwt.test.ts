import assert from "node:assert/strict";
import test from "node:test";
import { signSessionToken, verifySessionToken } from "../src/jwt.ts";

test("HS256 session token signs, verifies, and rejects tampering or expiry", async () => {
  const secret = "test-secret-key-32-bytes-minimum";
  const t0 = new Date("2026-12-14T18:00:00Z");

  const token = await signSessionToken({
    sub: "attest:abc123",
    ttlSeconds: 1800,
    secret,
    now: t0,
  });

  const valid = await verifySessionToken(token, secret, new Date("2026-12-14T18:10:00Z"));
  assert.deepEqual(valid, {
    sub: "attest:abc123",
    iat: Math.floor(t0.getTime() / 1000),
    exp: Math.floor(t0.getTime() / 1000) + 1800,
  });

  assert.equal(await verifySessionToken(token, "wrong-secret", t0), null);
  assert.equal(
    await verifySessionToken(token, secret, new Date("2026-12-14T18:30:00Z")),
    null,
  );

  const parts = token.split(".");
  const tampered = `${parts[0]}.${parts[1]}.AAAA`;
  assert.equal(await verifySessionToken(tampered, secret, t0), null);
});
