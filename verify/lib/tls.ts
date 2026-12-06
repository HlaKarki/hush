import { createHash, X509Certificate } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// Serves one page over https with a certificate made for this run, so no private key is checked in. A test instance trusts the
// certificate only when a launch passes its spki to --ignore-certificate-errors-spki-list.
export function serveTLS(host: string, title: string) {
  const dir = mkdtempSync(join(tmpdir(), "hush-tls-"));
  const [keyFile, certFile] = [join(dir, "key.pem"), join(dir, "cert.pem")];
  const made = Bun.spawnSync(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", keyFile, "-out", certFile,
    "-days", "2", "-subj", `/CN=${host}`, "-addext", `subjectAltName=DNS:${host}`]);
  if (made.exitCode !== 0) {
    rmSync(dir, { recursive: true, force: true });
    throw new Error(`openssl made no certificate for ${host}: ${made.stderr.toString()}`);
  }
  const [key, cert] = [readFileSync(keyFile, "utf8"), readFileSync(certFile, "utf8")];
  rmSync(dir, { recursive: true, force: true });
  const spki = createHash("sha256").update(new X509Certificate(cert).publicKey.export({ type: "spki", format: "der" })).digest("base64");
  const server = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    tls: { key, cert },
    fetch: () => new Response(`<!doctype html><title>${title}</title><h1>${title}</h1>`, { headers: { "content-type": "text/html" } }),
  });
  return { url: `https://${host}:${server.port}/`, site: `${host}:${server.port}`, spki, stop: () => server.stop(true) };
}
