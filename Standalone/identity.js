import "reflect-metadata";
import * as x from "@peculiar/x509";
import * as c from "node:crypto";
import fs from "node:fs";
import path from "node:path";

export const id = () => c.randomUUID().toUpperCase(),
  b64 = (b) => b.toString("base64"),
  bytes = (s) => Buffer.from(s, "base64");
export const uuid = (v) =>
  typeof v === "string" &&
  /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(v);
export function check(ok, msg = "身份或授权已变化") {
  if (!ok) throw Error(msg);
}
export const hash = (...parts) =>
  parts.reduce((h, p) => h.update(p), c.createHash("sha256")).digest();
export const pin = (k) => hash(k).toString("hex");
export function token(...parts) {
  const s = pin(Buffer.concat(parts.map((v) => Buffer.from(v))))
    .slice(0, 32)
    .toUpperCase();
  return [
    s.slice(0, 8),
    s.slice(8, 12),
    s.slice(12, 16),
    s.slice(16, 20),
    s.slice(20),
  ].join("-");
}
export function raw(pub) {
  const { x, y, crv } = pub.export({ format: "jwk" });
  check(crv === "P-256");
  return Buffer.concat([Buffer.of(4), bytes(x), bytes(y)]);
}
export function verify(key, signature, data, expected) {
  const k = bytes(key);
  check(k.length === 65 && k[0] === 4 && pin(k) === expected);
  const pub = c.createPublicKey({
    format: "jwk",
    key: {
      kty: "EC",
      crv: "P-256",
      x: k.subarray(1, 33).toString("base64url"),
      y: k.subarray(33).toString("base64url"),
    },
  });
  check(
    c.verify(
      "sha256",
      data,
      { key: pub, dsaEncoding: "ieee-p1363" },
      bytes(signature),
    ),
  );
}
export function statement(body) {
  const sorted = (v) =>
    Array.isArray(v)
      ? v.map(sorted)
      : v && typeof v === "object"
        ? Object.fromEntries(
            Object.keys(v)
              .sort()
              .map((k) => [k, sorted(v[k])]),
          )
        : v;
  return Buffer.from(
    (body.project ? "bro-project-roster-1" : "bro-project-revoke-1") +
      "\n" +
      JSON.stringify(sorted(body)),
  );
}
export const exchange = (person, key) =>
  Buffer.concat([Buffer.from("bro-exchange-8\n" + person + "\n"), bytes(key)]);
export async function identity(dir, person) {
  const file = path.join(dir, "device.pem");
  if (!fs.existsSync(file))
    fs.writeFileSync(
      file,
      c
        .generateKeyPairSync("ec", { namedCurve: "prime256v1" })
        .privateKey.export({ type: "pkcs8", format: "pem" }),
      { flag: "wx", mode: 0o600 },
    );
  const key = fs.readFileSync(file),
    priv = c.createPrivateKey(key),
    pub = c.createPublicKey(priv);
  const wc = c.webcrypto,
    alg = { name: "ECDSA", namedCurve: "P-256" };
  const cert = await x.X509CertificateGenerator.createSelfSigned(
    {
      name: "CN=bro-team.local",
      serialNumber: c.randomBytes(16).toString("hex"),
      notBefore: new Date(Date.now() - 300000),
      notAfter: new Date(Date.now() + 90 * 86400000),
      signingAlgorithm: { name: "ECDSA", hash: "SHA-256" },
      keys: {
        privateKey: await wc.subtle.importKey(
          "jwk",
          priv.export({ format: "jwk" }),
          alg,
          false,
          ["sign"],
        ),
        publicKey: await wc.subtle.importKey(
          "jwk",
          pub.export({ format: "jwk" }),
          alg,
          true,
          ["verify"],
        ),
      },
      extensions: [
        new x.BasicConstraintsExtension(false, undefined, true),
        new x.KeyUsagesExtension(x.KeyUsageFlags.digitalSignature, true),
        new x.ExtendedKeyUsageExtension([x.ExtendedKeyUsage.serverAuth]),
        new x.SubjectAlternativeNameExtension([
          { type: "dns", value: "bro-team.local" },
        ]),
      ],
    },
    wc,
  );
  const sign = (data) =>
    b64(c.sign("sha256", data, { key: priv, dsaEncoding: "ieee-p1363" }));
  const signing = b64(raw(pub)),
    pair = c.generateKeyPairSync("x25519"),
    agreement = b64(bytes(pair.publicKey.export({ format: "jwk" }).x));
  function crypt(q, remote, data, reply = false, open = false) {
    const ctx = Buffer.from(
      [
        "bro-direct-8",
        reply ? "reply" : "ask",
        q.projectID,
        q.id,
        q.from,
        q.to,
        q.fromMembership,
        q.toMembership,
        q.automatic ? "1" : "0",
      ].join("\n"),
    );
    const shared = c.diffieHellman({
      privateKey: pair.privateKey,
      publicKey: c.createPublicKey({
        format: "jwk",
        key: {
          kty: "OKP",
          crv: "X25519",
          x: bytes(remote.agreement).toString("base64url"),
        },
      }),
    });
    const secret = c.hkdfSync("sha256", shared, "bro-direct-8", ctx, 32),
      buf = Buffer.from(data, open ? "base64" : "utf8");
    const nonce = open ? buf.subarray(0, 12) : c.randomBytes(12);
    const cipher = (open ? c.createDecipheriv : c.createCipheriv)(
      "chacha20-poly1305",
      secret,
      nonce,
      { authTagLength: 16 },
    );
    cipher.setAAD(ctx);
    if (open) {
      cipher.setAuthTag(buf.subarray(-16));
      return Buffer.concat([
        cipher.update(buf.subarray(12, -16)),
        cipher.final(),
      ]).toString();
    }
    return b64(
      Buffer.concat([
        nonce,
        cipher.update(buf),
        cipher.final(),
        cipher.getAuthTag(),
      ]),
    );
  }
  return {
    key,
    cert: cert.toString("pem"),
    pin: pin(raw(pub)),
    sign,
    crypt,
    signing,
    signed: (body) => ({
      body: structuredClone(body),
      key: signing,
      signature: sign(statement(body)),
    }),
    envelope: {
      signing,
      agreement,
      signature: sign(exchange(person, agreement)),
    },
  };
}
