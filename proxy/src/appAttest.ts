import { X509Certificate } from "@peculiar/x509";
import { decode as decodeCbor } from "cbor-x";
import { APPLE_APP_ATTEST_ROOT_CA_PEM } from "./appleRootCA.ts";

const encoder = new TextEncoder();
const APPLE_NONCE_OID = "1.2.840.113635.100.8.2";

// 16-byte AAGUIDs padded as specified by Apple App Attest
const PROD_AAGUID = new Uint8Array([
  0x61, 0x70, 0x70, 0x61, 0x74, 0x74, 0x65, 0x73, 0x74, // "appattest"
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
]);
const DEV_AAGUID = encoder.encode("appattestdevelop"); // 16 bytes

export class AppAttestError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "AppAttestError";
  }
}

function base64Decode(input: string): Uint8Array<ArrayBuffer> {
  const normalized = input.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - (normalized.length % 4)) % 4);
  const binary = atob(padded);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

function base64Encode(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary);
}

function toCleanBytes(value: unknown, label: string): Uint8Array<ArrayBuffer> {
  if (value instanceof Uint8Array) {
    return Uint8Array.from(value);
  }
  if (value instanceof ArrayBuffer) {
    return new Uint8Array(value.slice(0));
  }
  throw new AppAttestError(`Expected binary ${label}`);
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

function constantTimeEqualBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}

function readDerTLV(bytes: Uint8Array, offset: number, expectedTag: number): {
  value: Uint8Array;
  nextOffset: number;
} {
  if (offset >= bytes.length || bytes[offset] !== expectedTag) {
    throw new AppAttestError(`Unexpected DER tag at offset ${offset}`);
  }
  const lenByte = bytes[offset + 1];
  if (lenByte === undefined) {
    throw new AppAttestError("Truncated DER length");
  }
  let length = 0;
  let valueStart = offset + 2;
  if ((lenByte & 0x80) === 0) {
    length = lenByte;
  } else {
    const numOctets = lenByte & 0x7f;
    if (numOctets === 0 || numOctets > 4 || offset + 2 + numOctets > bytes.length) {
      throw new AppAttestError("Unsupported DER length encoding");
    }
    for (let i = 0; i < numOctets; i++) {
      length = (length << 8) | bytes[offset + 2 + i];
    }
    valueStart = offset + 2 + numOctets;
  }
  const valueEnd = valueStart + length;
  if (valueEnd > bytes.length) {
    throw new AppAttestError("Truncated DER element");
  }
  return {
    value: bytes.slice(valueStart, valueEnd),
    nextOffset: valueEnd,
  };
}

/**
 * Converts an ASN.1 DER ECDSA P-256 signature to 64-byte IEEE P1363 (r || s)
 * required by WebCrypto `crypto.subtle.verify`. Passes through 64-byte raw inputs.
 */
export function derToP1363(sig: Uint8Array): Uint8Array<ArrayBuffer> {
  if (sig.length === 64 && sig[0] !== 0x30) {
    return Uint8Array.from(sig);
  }
  const seq = readDerTLV(sig, 0, 0x30);
  if (seq.nextOffset !== sig.length) {
    throw new AppAttestError("Trailing bytes after ECDSA DER sequence");
  }
  const rTlv = readDerTLV(seq.value, 0, 0x02);
  const sTlv = readDerTLV(seq.value, rTlv.nextOffset, 0x02);
  if (sTlv.nextOffset !== seq.value.length) {
    throw new AppAttestError("Trailing bytes after ECDSA integers");
  }

  const normalizeCoord = (coord: Uint8Array): Uint8Array => {
    let trimmed = coord;
    while (trimmed.length > 0 && trimmed[0] === 0x00) {
      trimmed = trimmed.slice(1);
    }
    if (trimmed.length > 32) {
      throw new AppAttestError("ECDSA coordinate exceeds 32 bytes");
    }
    const out = new Uint8Array(32);
    out.set(trimmed, 32 - trimmed.length);
    return out;
  };

  return concatBytes(normalizeCoord(rTlv.value), normalizeCoord(sTlv.value));
}

export function extractAppleNonce(cert: X509Certificate): Uint8Array {
  const ext = cert.extensions.find((item) => item.type === APPLE_NONCE_OID);
  if (!ext) {
    throw new AppAttestError("Missing Apple App Attest nonce extension");
  }
  const raw = new Uint8Array(ext.value);
  const seq = readDerTLV(raw, 0, 0x30);
  const tagged = readDerTLV(seq.value, 0, 0xa1);
  const octet = readDerTLV(tagged.value, 0, 0x04);
  if (octet.value.length !== 32) {
    throw new AppAttestError("Invalid Apple App Attest nonce length");
  }
  return octet.value;
}

function checkCertValidity(cert: X509Certificate, now: Date, label: string): void {
  if (now < cert.notBefore || now > cert.notAfter) {
    throw new AppAttestError(`${label} certificate is expired or not yet valid`);
  }
}

export async function verifyAttestation(params: {
  keyId: string;
  attestationBase64: string;
  challenge: string;
  teamId: string;
  bundleId: string;
  allowDevelopment: boolean;
  rootCaPem?: string;
  now?: Date;
}): Promise<{ publicKeySpkiBase64: string; environment: "production" | "development" }> {
  const now = params.now ?? new Date();
  let attestationBytes: Uint8Array;
  let keyIdBytes: Uint8Array;
  try {
    attestationBytes = base64Decode(params.attestationBase64);
    keyIdBytes = base64Decode(params.keyId);
  } catch {
    throw new AppAttestError("Malformed base64 attestation or keyId");
  }
  if (keyIdBytes.length !== 32) {
    throw new AppAttestError("Invalid keyId length");
  }

  let decoded: {
    fmt?: unknown;
    attStmt?: { x5c?: unknown[] };
    authData?: unknown;
  };
  try {
    decoded = decodeCbor(attestationBytes) as typeof decoded;
  } catch {
    throw new AppAttestError("Malformed CBOR attestation object");
  }

  if (decoded?.fmt !== "apple-appattest") {
    throw new AppAttestError("Unsupported attestation format");
  }
  const x5c = decoded.attStmt?.x5c;
  if (!Array.isArray(x5c) || x5c.length < 2) {
    throw new AppAttestError("Missing x5c certificate chain");
  }
  const authData = toCleanBytes(decoded.authData, "authData");
  if (authData.length < 87) {
    throw new AppAttestError("Truncated authData");
  }

  // 1. Verify X.509 certificate chain up to Apple App Attestation Root CA
  const leafCert = new X509Certificate(toCleanBytes(x5c[0], "leaf cert"));
  const intermediateCert = new X509Certificate(toCleanBytes(x5c[1], "intermediate cert"));
  const rootCert = new X509Certificate(params.rootCaPem ?? APPLE_APP_ATTEST_ROOT_CA_PEM);

  checkCertValidity(leafCert, now, "Leaf");
  checkCertValidity(intermediateCert, now, "Intermediate");
  checkCertValidity(rootCert, now, "Root CA");

  if (leafCert.issuer !== intermediateCert.subject) {
    throw new AppAttestError("Leaf certificate issuer mismatch");
  }
  if (intermediateCert.issuer !== rootCert.subject) {
    throw new AppAttestError("Intermediate certificate issuer mismatch");
  }

  const leafOk = await leafCert.verify({ publicKey: intermediateCert, date: now });
  if (!leafOk) {
    throw new AppAttestError("Leaf certificate signature invalid");
  }
  const intermediateOk = await intermediateCert.verify({ publicKey: rootCert, date: now });
  if (!intermediateOk) {
    throw new AppAttestError("Intermediate certificate signature invalid");
  }

  // 2. Verify Apple nonce = SHA256(authData || SHA256(challenge))
  const clientDataHash = await sha256(encoder.encode(params.challenge));
  const expectedNonce = await sha256(concatBytes(authData, clientDataHash));
  const certNonce = extractAppleNonce(leafCert);
  if (!constantTimeEqualBytes(certNonce, expectedNonce)) {
    throw new AppAttestError("Attestation nonce mismatch");
  }

  // 3. Verify keyId == SHA256(uncompressed EC point) and export SPKI
  const leafCryptoKey = await leafCert.publicKey.export(
    { name: "ECDSA", namedCurve: "P-256" },
    ["verify"],
    crypto,
  );
  const rawPoint = new Uint8Array(await crypto.subtle.exportKey("raw", leafCryptoKey));
  const rawHash = await sha256(rawPoint);
  if (!constantTimeEqualBytes(rawHash, keyIdBytes)) {
    throw new AppAttestError("keyId does not match credential public key");
  }
  const spkiBytes = new Uint8Array(await crypto.subtle.exportKey("spki", leafCryptoKey));

  // 4. Verify authData: rpIdHash, signCount == 0, AAGUID, credentialId
  const expectedRpIdHash = await sha256(encoder.encode(`${params.teamId}.${params.bundleId}`));
  const rpIdHash = authData.slice(0, 32);
  if (!constantTimeEqualBytes(rpIdHash, expectedRpIdHash)) {
    throw new AppAttestError("RP ID hash mismatch");
  }

  const view = new DataView(authData.buffer, authData.byteOffset, authData.byteLength);
  const signCount = view.getUint32(33, false);
  if (signCount !== 0) {
    throw new AppAttestError("Initial attestation signCount must be zero");
  }

  const aaguid = authData.slice(37, 53);
  let environment: "production" | "development";
  if (constantTimeEqualBytes(aaguid, PROD_AAGUID)) {
    environment = "production";
  } else if (constantTimeEqualBytes(aaguid, DEV_AAGUID)) {
    if (!params.allowDevelopment) {
      throw new AppAttestError("Development App Attest environment is disabled");
    }
    environment = "development";
  } else {
    throw new AppAttestError("Unrecognized App Attest AAGUID");
  }

  const credIdLen = view.getUint16(53, false);
  if (credIdLen !== 32 || authData.length < 55 + credIdLen) {
    throw new AppAttestError("Invalid credentialId length in authData");
  }
  const credId = authData.slice(55, 87);
  if (!constantTimeEqualBytes(credId, keyIdBytes)) {
    throw new AppAttestError("Credential ID in authData does not match keyId");
  }

  return {
    publicKeySpkiBase64: base64Encode(spkiBytes),
    environment,
  };
}

export async function verifyAssertion(params: {
  assertionBase64: string;
  clientData: string;
  publicKeySpkiBase64: string;
  previousSignCount: number;
  teamId: string;
  bundleId: string;
}): Promise<{ signCount: number }> {
  let assertionBytes: Uint8Array<ArrayBuffer>;
  let spkiBytes: Uint8Array<ArrayBuffer>;
  try {
    assertionBytes = base64Decode(params.assertionBase64);
    spkiBytes = base64Decode(params.publicKeySpkiBase64);
  } catch {
    throw new AppAttestError("Malformed base64 assertion or stored key");
  }

  let decoded: {
    signature?: unknown;
    authenticatorData?: unknown;
  };
  try {
    decoded = decodeCbor(assertionBytes) as typeof decoded;
  } catch {
    throw new AppAttestError("Malformed CBOR assertion object");
  }

  const authenticatorData = toCleanBytes(decoded?.authenticatorData, "authenticatorData");
  const signatureDer = toCleanBytes(decoded?.signature, "signature");
  if (authenticatorData.length < 37) {
    throw new AppAttestError("Truncated assertion authenticatorData");
  }

  const clientDataHash = await sha256(encoder.encode(params.clientData));
  const nonce = await sha256(concatBytes(authenticatorData, clientDataHash));

  const publicKey = await crypto.subtle.importKey(
    "spki",
    spkiBytes,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["verify"],
  );

  const signatureP1363 = derToP1363(signatureDer);
  const sigValid = await crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    publicKey,
    signatureP1363,
    nonce,
  );
  if (!sigValid) {
    throw new AppAttestError("Invalid assertion signature");
  }

  const expectedRpIdHash = await sha256(encoder.encode(`${params.teamId}.${params.bundleId}`));
  const rpIdHash = authenticatorData.slice(0, 32);
  if (!constantTimeEqualBytes(rpIdHash, expectedRpIdHash)) {
    throw new AppAttestError("Assertion RP ID hash mismatch");
  }

  const view = new DataView(
    authenticatorData.buffer,
    authenticatorData.byteOffset,
    authenticatorData.byteLength,
  );
  const signCount = view.getUint32(33, false);
  if (signCount <= params.previousSignCount) {
    throw new AppAttestError("Assertion signCount did not advance");
  }

  return { signCount };
}
