import type { IncomingMessage, ServerResponse } from 'node:http';
import { sha256Hex } from './auth.ts';

export function sendJson(res: ServerResponse, status: number, body: unknown, headers: Record<string, string> = {}): void {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    'referrer-policy': 'no-referrer',
    ...headers,
  });
  res.end(payload);
}

export class PayloadTooLargeError extends Error {}
export class BadJsonError extends Error {}

export async function readJson(req: IncomingMessage, limit: number): Promise<unknown> {
  const declared = req.headers['content-length'];
  if (declared !== undefined) {
    const size = Number.parseInt(declared, 10);
    if (Number.isFinite(size) && size > limit) {
      req.resume();
      throw new PayloadTooLargeError('body too large');
    }
  }
  const chunks: Buffer[] = [];
  let total = 0;
  for await (const chunk of req) {
    const buf = typeof chunk === 'string' ? Buffer.from(chunk) : (chunk as Buffer);
    total += buf.length;
    if (total > limit) {
      req.resume();
      throw new PayloadTooLargeError('body too large');
    }
    chunks.push(buf);
  }
  if (total === 0) throw new BadJsonError('empty body');
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    throw new BadJsonError('invalid json');
  }
}

export function parseCookies(header: string | undefined): Map<string, string> {
  const out = new Map<string, string>();
  if (!header) return out;
  for (const part of header.split(';')) {
    const index = part.indexOf('=');
    if (index <= 0) continue;
    const name = part.slice(0, index).trim();
    const value = part.slice(index + 1).trim();
    if (name) out.set(name, decodeURIComponent(value));
  }
  return out;
}

export function clientKey(req: IncomingMessage): string {
  // nginx overwrites x-real-ip with the Cloudflare client address; only the
  // hash is kept in memory for rate limiting, never written to disk or logs.
  const forwarded = req.headers['x-real-ip'];
  const address = (Array.isArray(forwarded) ? forwarded[0] : forwarded)?.trim() || req.socket.remoteAddress || 'unknown';
  return sha256Hex(address).slice(0, 16);
}

/** Small fixed-window limiter: enough for a single-node personal service. */
export class RateLimiter {
  private readonly hits = new Map<string, { windowStart: number; count: number }>();
  private readonly limit: number;
  private readonly windowMs: number;

  constructor(limit: number, windowMs: number) {
    this.limit = limit;
    this.windowMs = windowMs;
  }

  allow(key: string, now = Date.now(), limitOverride?: number): boolean {
    if (this.hits.size > 4096) this.sweep(now);
    const limit = limitOverride ?? this.limit;
    const entry = this.hits.get(key);
    if (!entry || now - entry.windowStart >= this.windowMs) {
      this.hits.set(key, { windowStart: now, count: 1 });
      return true;
    }
    entry.count += 1;
    return entry.count <= limit;
  }

  remaining(key: string, limitOverride?: number, now = Date.now()): number {
    const entry = this.hits.get(key);
    const limit = limitOverride ?? this.limit;
    if (!entry || now - entry.windowStart >= this.windowMs) return limit;
    return Math.max(0, limit - entry.count);
  }

  retryAfterSeconds(key: string, now = Date.now()): number {
    const entry = this.hits.get(key);
    if (!entry) return 0;
    return Math.max(1, Math.ceil((entry.windowStart + this.windowMs - now) / 1000));
  }

  private sweep(now: number): void {
    for (const [key, entry] of this.hits) {
      if (now - entry.windowStart >= this.windowMs) this.hits.delete(key);
    }
  }
}
