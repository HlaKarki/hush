// Sign-in redirects carry one-time codes and tokens in their URLs, and a model has no use for them, so rows and results print them as ….
const secret = new Set([
  "code", "state", "nonce", "token", "access_token", "id_token", "refresh_token", "client_secret", "code_verifier",
  "code_challenge", "assertion", "samlrequest", "samlresponse", "relaystate", "ticket", "session", "sessionid", "sid",
  "sig", "signature", "password", "otp", "apikey", "api_key", "x-amz-credential", "x-amz-signature", "x-amz-security-token",
]);
const longest = 100;

export function shownURL(url: string): string {
  const hash = url.indexOf("#");
  const head = hash < 0 ? url : url.slice(0, hash);
  const fragment = hash < 0 ? null : url.slice(hash + 1);
  const query = head.indexOf("?");
  const base = query < 0 ? head : head.slice(0, query);
  const search = query < 0 ? null : head.slice(query + 1);
  return base + (search === null ? "" : `?${pairs(search)}`) + (fragment === null ? "" : `#${fragment.includes("=") ? pairs(fragment) : fragment}`);
}

// Works on the raw text, so a URL with nothing to hide keeps its own encoding.
function pairs(text: string): string {
  return text.split("&").map(pair => {
    const at = pair.indexOf("=");
    if (at < 0) return pair;
    const value = pair.slice(at + 1);
    if (!value) return pair;
    const name = decode(pair.slice(0, at)).toLowerCase();
    return secret.has(name) || value.length > longest ? `${pair.slice(0, at)}=…` : pair;
  }).join("&");
}

function decode(text: string): string {
  try {
    return decodeURIComponent(text.replace(/\+/g, " "));
  } catch {
    return text;
  }
}
