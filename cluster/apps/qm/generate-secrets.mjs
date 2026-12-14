import { generateKeyPairSync, randomBytes } from "node:crypto";
import { writeFileSync } from "node:fs";

const [emailInput, output, ...extra] = process.argv.slice(2);
const email = emailInput?.trim().toLowerCase();
if (!email || email.length > 254 || !/^[^@\s,;<>"]+@[^@\s,;<>"]+\.[^@\s,;<>"]+$/.test(email) || !output || extra.length) {
  throw new Error("Usage: node generate-secrets.mjs ADMIN_EMAIL NEW_PRIVATE_JSON_FILE");
}
const apiKey = process.env.OPENROUTER_API_KEY?.trim();
if (!apiKey) throw new Error("Set a dedicated OPENROUTER_API_KEY in the environment first");

const secrets = { ADMIN_EMAIL: email, OPENROUTER_API_KEY: apiKey };
for (const name of [
  "POSTGRES_PASSWORD",
  "CORE_SIGNING_SECRET",
  "CAPABILITY_SECRET",
  "PORTAL_IDENTITY_SECRET",
  "CONNECTOR_SECRET_KEY",
  "SKILL_SIGNING_SECRET",
  "PORTAL_SESSION_SECRET",
  "AUTH_TOKEN_SECRET",
  "AUTH_CLIENT_SECRET",
]) {
  secrets[name] = randomBytes(32).toString("hex");
}
secrets.AUTH_SIGNING_JWK = JSON.stringify(
  generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ format: "jwk" }),
);
// Refuse overwrites: replacing an existing deployment's keys can make its
// encrypted data unreadable. The operator loads this file into Vault privately.
writeFileSync(output, `${JSON.stringify(secrets, null, 2)}\n`, { mode: 0o600, flag: "wx" });
