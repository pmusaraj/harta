import assert from "node:assert/strict";
import test from "node:test";
import { BasicConstraintsExtension, Extension, KeyUsagesExtension, KeyUsageFlags, X509CertificateGenerator } from "@peculiar/x509";
import { encode as encodeCbor } from "cbor-x";
import { AppAttestError, derToP1363, verifyAssertion, verifyAttestation } from "../src/appAttest.ts";

const encoder = new TextEncoder();

function encodeDerLength(len: number): Uint8Array {
  if (len < 0x80) return new Uint8Array([len]);
  if (len <= 0xff) return new Uint8Array([0x81, len]);
  return new Uint8Array([0x82, (len >> 8) & 0xff, len & 0xff]);
}

function derTlv(tag: number, value: Uint8Array): Uint8Array<ArrayBuffer> {
  const len = encodeDerLength(value.length);
  const out = new Uint8Array(1 + len.length + value.length);
  out[0] = tag;
  out.set(len, 1);
  out.set(value, 1 + len.length);
  return out;
}

function encodeAppleNonceExtension(nonce32: Uint8Array): Extension {
  const inner = derTlv(0x04, nonce32);
  const tagged = derTlv(0xa1, inner);
  const seq = derTlv(0x30, tagged);
  return new Extension("1.2.840.113635.100.8.2", false, seq.buffer);
}

function concatBytes(...parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  const total = parts.reduce((sum, p) => sum + p.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

async function sha256(bytes: Uint8Array): Promise<Uint8Array<ArrayBuffer>> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", Uint8Array.from(bytes)));
}

function toBase64(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString("base64");
}

function p1363ToDer(sig: Uint8Array): Uint8Array {
  const encodeInt = (raw: Uint8Array): Uint8Array => {
    let trimmed = raw;
    while (trimmed.length > 1 && trimmed[0] === 0) {
      trimmed = trimmed.slice(1);
    }
    if ((trimmed[0] & 0x80) !== 0) {
      trimmed = concatBytes(new Uint8Array([0x00]), trimmed);
    }
    return derTlv(0x02, trimmed);
  };
  return derTlv(0x30, concatBytes(encodeInt(sig.slice(0, 32)), encodeInt(sig.slice(32, 64))));
}

async function buildFixture(options: {
  challenge: string;
  teamId: string;
  bundleId: string;
  envType: "production" | "development";
  overrideRpId?: string;
  overrideNonceByte?: boolean;
}) {
  const alg = { name: "ECDSA", namedCurve: "P-256", hash: "SHA-256" };
  const now = new Date("2026-12-14T18:00:00Z");
  const later = new Date("2027-12-14T18:00:00Z");

  const rootKeys = await crypto.subtle.generateKey(alg, true, ["sign", "verify"]);
  const interKeys = await crypto.subtle.generateKey(alg, true, ["sign", "verify"]);
  const leafKeys = await crypto.subtle.generateKey(alg, true, ["sign", "verify"]);

  const rootCert = await X509CertificateGenerator.createSelfSigned({
    serialNumber: "01",
    name: "CN=Test App Attest Root",
    notBefore: now,
    notAfter: later,
    keys: rootKeys,
    signingAlgorithm: alg,
    extensions: [
      new BasicConstraintsExtension(true, 2, true),
      new KeyUsagesExtension(KeyUsageFlags.keyCertSign | KeyUsageFlags.cRLSign, true),
    ],
  });

  const interCert = await X509CertificateGenerator.create({
    serialNumber: "02",
    subject: "CN=Test App Attest Intermediate",
    issuer: rootCert.subject,
    notBefore: now,
    notAfter: later,
    publicKey: interKeys.publicKey,
    signingKey: rootKeys.privateKey,
    signingAlgorithm: alg,
    extensions: [
      new BasicConstraintsExtension(true, 0, true),
      new KeyUsagesExtension(KeyUsageFlags.keyCertSign, true),
    ],
  });

  const rawLeafPoint = new Uint8Array(await crypto.subtle.exportKey("raw", leafKeys.publicKey));
  const keyIdBytes = await sha256(rawLeafPoint);
  const keyId = toBase64(keyIdBytes);

  const rpIdHash = await sha256(
    encoder.encode(options.overrideRpId ?? `${options.teamId}.${options.bundleId}`),
  );
  const flags = new Uint8Array([0x41]);
  const signCount = new Uint8Array(4); // 0
  const aaguid =
    options.envType === "production"
      ? new Uint8Array([0x61, 0x70, 0x70, 0x61, 0x74, 0x74, 0x65, 0x73, 0x74, 0, 0, 0, 0, 0, 0, 0])
      : encoder.encode("appattestdevelop");
  const credLen = new Uint8Array([0x00, 0x20]);
  const authData = concatBytes(rpIdHash, flags, signCount, aaguid, credLen, keyIdBytes);

  const clientDataHash = await sha256(encoder.encode(options.challenge));
  const nonce = await sha256(concatBytes(authData, clientDataHash));
  if (options.overrideNonceByte) {
    nonce[0] ^= 0xff;
  }

  const leafCert = await X509CertificateGenerator.create({
    serialNumber: "03",
    subject: "CN=Test App Attest Leaf",
    issuer: interCert.subject,
    notBefore: now,
    notAfter: later,
    publicKey: leafKeys.publicKey,
    signingKey: interKeys.privateKey,
    signingAlgorithm: alg,
    extensions: [encodeAppleNonceExtension(nonce)],
  });

  const attestationObj = encodeCbor({
    fmt: "apple-appattest",
    attStmt: {
      x5c: [new Uint8Array(leafCert.rawData), new Uint8Array(interCert.rawData)],
    },
    authData,
  });

  return {
    now: new Date("2026-12-14T18:05:00Z"),
    rootCaPem: rootCert.toString("pem"),
    keyId,
    leafKeys,
    attestationBase64: toBase64(new Uint8Array(attestationObj)),
  };
}

test("verifyAttestation validates chain, nonce, rpId, keyId, and environment", async () => {
  const challenge = "random-challenge-123";
  const prod = await buildFixture({
    challenge,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
    envType: "production",
  });

  const result = await verifyAttestation({
    keyId: prod.keyId,
    attestationBase64: prod.attestationBase64,
    challenge,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
    allowDevelopment: false,
    rootCaPem: prod.rootCaPem,
    now: prod.now,
  });
  assert.equal(result.environment, "production");
  assert.ok(result.publicKeySpkiBase64.length > 0);

  // Wrong challenge fails nonce check
  await assert.rejects(
    verifyAttestation({
      keyId: prod.keyId,
      attestationBase64: prod.attestationBase64,
      challenge: "wrong-challenge",
      teamId: "M4XMDAF939",
      bundleId: "com.musaraj.harta",
      allowDevelopment: false,
      rootCaPem: prod.rootCaPem,
      now: prod.now,
    }),
    AppAttestError,
  );

  // Development AAGUID rejected when allowDevelopment=false, accepted when true
  const dev = await buildFixture({
    challenge,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
    envType: "development",
  });
  await assert.rejects(
    verifyAttestation({
      keyId: dev.keyId,
      attestationBase64: dev.attestationBase64,
      challenge,
      teamId: "M4XMDAF939",
      bundleId: "com.musaraj.harta",
      allowDevelopment: false,
      rootCaPem: dev.rootCaPem,
      now: dev.now,
    }),
    AppAttestError,
  );
  const devAccepted = await verifyAttestation({
    keyId: dev.keyId,
    attestationBase64: dev.attestationBase64,
    challenge,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
    allowDevelopment: true,
    rootCaPem: dev.rootCaPem,
    now: dev.now,
  });
  assert.equal(devAccepted.environment, "development");
});

test("verifyAssertion validates DER ECDSA signature and monotonic signCount", async () => {
  const challenge = "attest-challenge";
  const fixture = await buildFixture({
    challenge,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
    envType: "production",
  });
  const attested = await verifyAttestation({
    keyId: fixture.keyId,
    attestationBase64: fixture.attestationBase64,
    challenge,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
    allowDevelopment: false,
    rootCaPem: fixture.rootCaPem,
    now: fixture.now,
  });

  const makeAssertion = async (count: number, clientData: string) => {
    const rpIdHash = await sha256(encoder.encode("M4XMDAF939.com.musaraj.harta"));
    const flags = new Uint8Array([0x01]);
    const countBytes = new Uint8Array(4);
    new DataView(countBytes.buffer).setUint32(0, count, false);
    const authData = concatBytes(rpIdHash, flags, countBytes);
    const clientDataHash = await sha256(encoder.encode(clientData));
    const nonce = await sha256(concatBytes(authData, clientDataHash));
    const sigRaw = new Uint8Array(
      await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, fixture.leafKeys.privateKey, nonce),
    );
    const sigDer = p1363ToDer(sigRaw);
    assert.deepEqual(derToP1363(sigDer), sigRaw);
    return toBase64(new Uint8Array(encodeCbor({ signature: sigDer, authenticatorData: authData })));
  };

  const clientData = JSON.stringify({ challenge: "session-chal-1", keyId: fixture.keyId });
  const assertion1 = await makeAssertion(1, clientData);
  const res1 = await verifyAssertion({
    assertionBase64: assertion1,
    clientData,
    publicKeySpkiBase64: attested.publicKeySpkiBase64,
    previousSignCount: 0,
    teamId: "M4XMDAF939",
    bundleId: "com.musaraj.harta",
  });
  assert.equal(res1.signCount, 1);

  // Replaying signCount=1 when previousSignCount=1 fails
  await assert.rejects(
    verifyAssertion({
      assertionBase64: assertion1,
      clientData,
      publicKeySpkiBase64: attested.publicKeySpkiBase64,
      previousSignCount: 1,
      teamId: "M4XMDAF939",
      bundleId: "com.musaraj.harta",
    }),
    AppAttestError,
  );
});
