import { X509Certificate } from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import path from "node:path";

export type DoctorStatus = "ok" | "warn" | "fail";

export interface DoctorResult {
  name: string;
  status: DoctorStatus;
  detail: string;
  /** What to do, shown for warn and fail. */
  fix?: string;
}

type Env = Record<string, string | undefined>;

const PLACEHOLDERS = [/change-me/i, /^secret$/i, /^test/i, /^example/i, /^your[-_]/i];

function isPlaceholder(value: string): boolean {
  return PLACEHOLDERS.some((p) => p.test(value));
}

/** A secret must be set, not an example value, and long enough to resist guessing. */
export function checkSecret(name: string, value: string | undefined, minLength = 32): DoctorResult {
  if (!value) {
    return { name, status: "fail", detail: "not set", fix: `Set ${name} in .env (for example: openssl rand -hex 32).` };
  }
  if (isPlaceholder(value)) {
    return { name, status: "fail", detail: "still the example value", fix: `Replace ${name} in .env with a real random secret.` };
  }
  if (value.length < minLength) {
    return { name, status: "warn", detail: `only ${value.length} characters`, fix: `Use at least ${minLength} characters for ${name}.` };
  }
  return { name, status: "ok", detail: "set" };
}

/** Days until the certificate expires, and whether it already has. */
export function checkCertificate(certPath: string, now: number = Date.now(), warnDays = 14): DoctorResult {
  const name = "TLS certificate";
  let pem: string;
  try {
    pem = fs.readFileSync(certPath, "utf8");
  } catch {
    return { name, status: "fail", detail: `cannot read ${certPath}`, fix: "Create the certificate or fix TLS_CERT_PATH in .env." };
  }
  let validTo: number;
  try {
    validTo = new Date(new X509Certificate(pem).validTo).getTime();
  } catch {
    return { name, status: "fail", detail: "not a valid certificate", fix: "Regenerate the certificate." };
  }
  const days = Math.floor((validTo - now) / 86_400_000);
  if (days < 0) return { name, status: "fail", detail: `expired ${-days} days ago`, fix: "Renew the certificate and restart the bridge." };
  if (days <= warnDays) return { name, status: "warn", detail: `expires in ${days} days`, fix: "Renew the certificate soon." };
  return { name, status: "ok", detail: `valid for ${days} more days` };
}

export function checkFileReadable(name: string, filePath: string, fix: string): DoctorResult {
  try {
    fs.accessSync(filePath, fs.constants.R_OK);
    return { name, status: "ok", detail: filePath };
  } catch {
    return { name, status: "fail", detail: `cannot read ${filePath}`, fix };
  }
}

export function checkWritableDir(name: string, dir: string): DoctorResult {
  try {
    fs.mkdirSync(dir, { recursive: true });
    const probe = path.join(dir, `.doctor-${process.pid}`);
    fs.writeFileSync(probe, "ok");
    fs.rmSync(probe);
    return { name, status: "ok", detail: dir };
  } catch {
    return { name, status: "fail", detail: `cannot write to ${dir}`, fix: "Fix the folder's permissions or point the setting at another folder." };
  }
}

/** Whether a TCP port can be bound. A port in use means a bridge (or something else) already holds it. */
export function checkPortFree(name: string, port: number, host = "127.0.0.1"): Promise<DoctorResult> {
  return new Promise((resolve) => {
    const server = net.createServer();
    server.once("error", () =>
      resolve({ name, status: "warn", detail: `port ${port} is already in use`, fix: "Stop the other process, or ignore this if the bridge is running now." }),
    );
    server.listen(port, host, () => server.close(() => resolve({ name, status: "ok", detail: `port ${port} is free` })));
  });
}

export async function runDoctor(env: Env, now: number = Date.now()): Promise<DoctorResult[]> {
  const num = (key: string, fallback: number): number => {
    const parsed = Number(env[key]);
    return env[key] && Number.isFinite(parsed) ? parsed : fallback;
  };
  const cert = path.resolve(env.TLS_CERT_PATH ?? "./certs/server.crt");
  const key = path.resolve(env.TLS_KEY_PATH ?? "./certs/server.key");
  return [
    checkSecret("HMAC_SECRET", env.HMAC_SECRET),
    checkSecret("JWT_SECRET", env.JWT_SECRET),
    checkCertificate(cert, now),
    checkFileReadable("TLS key", key, "Create the key or fix TLS_KEY_PATH in .env."),
    checkWritableDir("Data folder", path.resolve(env.TRADE_JOURNAL_DIR ?? "./data")),
    await checkPortFree("WSS port", num("WSS_PORT", 8443), "0.0.0.0"),
    await checkPortFree("EA TCP port", num("TCP_PORT", 5555)),
  ];
}

export function formatDoctor(results: DoctorResult[]): string {
  const icon: Record<DoctorStatus, string> = { ok: "OK  ", warn: "WARN", fail: "FAIL" };
  const lines = results.map((r) => `${icon[r.status]} ${r.name}: ${r.detail}${r.fix && r.status !== "ok" ? `\n       -> ${r.fix}` : ""}`);
  const fails = results.filter((r) => r.status === "fail").length;
  const warns = results.filter((r) => r.status === "warn").length;
  lines.push("", fails === 0 && warns === 0 ? "All checks passed." : `${fails} failed, ${warns} warnings.`);
  return lines.join("\n");
}
