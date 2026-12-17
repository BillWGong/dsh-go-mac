// Coarse geography only. The raw client IP is never persisted; behind
// Cloudflare the edge stamps the country, which is all the dashboard shows.
// Direct requests without the header become "ZZ" (unknown).

const COUNTRY_RE = /^[A-Z]{2}$/;

export function coarseCountry(headers: NodeJS.Dict<string | string[]>, trustProxy: boolean): string {
  if (!trustProxy) return 'ZZ';
  const raw = headers['cf-ipcountry'];
  const value = Array.isArray(raw) ? raw[0] : raw;
  if (!value) return 'ZZ';
  const code = value.trim().toUpperCase();
  if (!COUNTRY_RE.test(code) || code === 'XX' || code === 'T1') return 'ZZ';
  return code;
}
