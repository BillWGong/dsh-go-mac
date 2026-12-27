// Strict validation of everything that arrives over the wire. No coercion of
// surprising shapes; unknown keys are a 400 so new client fields cannot leak
// into storage unnoticed.

import {
  ARCH_WHITELIST,
  EVENT_TYPES,
  FEATURE_WHITELIST,
  MODEL_WHITELIST,
  SCHEMA_VERSION,
  STABILITY_NAMES,
  TRANSLATION_WHITELIST,
  UPDATE_STAGES,
  type ActiveReport,
  type DeleteRequest,
  type EventType,
  type WireBatch,
  type WireEvent,
} from './types.ts';

export class ValidationError extends Error {}

const INSTALL_ID_RE = /^[A-Za-z0-9_-]{16,64}$/;
const DELETE_TOKEN_RE = /^[A-Za-z0-9_-]{32,128}$/;
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const VERSION_RE = /^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$/;
const MACOS_RE = /^\d{1,2}(\.\d{1,2}){0,2}$/;
const KEY_RE = /^[A-Za-z0-9_.:-]{1,80}$/;
const CLIENT_RE = /^[a-z0-9-]+\/[0-9A-Za-z.+_-]{1,32}$/;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function checkKeys(value: Record<string, unknown>, allowed: readonly string[], what: string): void {
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) throw new ValidationError(`${what}: unknown field`);
  }
}

function boundedString(value: unknown, re: RegExp, what: string): string {
  if (typeof value !== 'string' || !re.test(value)) throw new ValidationError(`${what}: invalid value`);
  return value;
}

function validDay(value: unknown, what: string): string {
  const day = boundedString(value, DAY_RE, what);
  const date = new Date(`${day}T00:00:00Z`);
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== day) {
    throw new ValidationError(`${what}: not a calendar day`);
  }
  return day;
}

export function earliestAllowedDay(now: Date, retentionDays: number): string {
  const d = new Date(now.getTime() - retentionDays * 86_400_000);
  return d.toISOString().slice(0, 10);
}

function parseActive(raw: unknown, now: Date, retentionDays: number): ActiveReport {
  if (!isRecord(raw)) throw new ValidationError('active: expected object');
  checkKeys(raw, ['day', 'version', 'macos', 'arch', 'hardware_arch', 'process_arch', 'translation'], 'active');
  const day = validDay(raw.day, 'active.day');
  if (day > now.toISOString().slice(0, 10)) throw new ValidationError('active.day: future day');
  if (day < earliestAllowedDay(now, retentionDays)) throw new ValidationError('active.day: too old');
  const arch = raw.arch;
  if (typeof arch !== 'string' || !(ARCH_WHITELIST as readonly string[]).includes(arch)) {
    throw new ValidationError('active.arch: not allowed');
  }
  const optionalArch = (key: 'hardware_arch' | 'process_arch'): ActiveReport['hardwareArch'] => {
    const value = raw[key];
    if (value === undefined) return undefined;
    if (typeof value !== 'string' || !(ARCH_WHITELIST as readonly string[]).includes(value)) {
      throw new ValidationError(`active.${key}: not allowed`);
    }
    return value as ActiveReport['hardwareArch'];
  };
  let translation: ActiveReport['translation'];
  if (raw.translation !== undefined) {
    const value = raw.translation;
    if (typeof value !== 'string' || !(TRANSLATION_WHITELIST as readonly string[]).includes(value)) {
      throw new ValidationError('active.translation: not allowed');
    }
    translation = value as ActiveReport['translation'];
  }
  return {
    day,
    version: boundedString(raw.version, VERSION_RE, 'active.version'),
    macos: boundedString(raw.macos, MACOS_RE, 'active.macos'),
    arch: arch as ActiveReport['arch'],
    ...(raw.hardware_arch !== undefined ? { hardwareArch: optionalArch('hardware_arch') } : {}),
    ...(raw.process_arch !== undefined ? { processArch: optionalArch('process_arch') } : {}),
    ...(translation !== undefined ? { translation } : {}),
  };
}

function validName(type: EventType, name: unknown): string {
  if (typeof name !== 'string') throw new ValidationError('event.name: invalid');
  const ok = (() => {
    switch (type) {
      case 'model_use':
        return (MODEL_WHITELIST as readonly string[]).includes(name);
      case 'feature_use':
        return (FEATURE_WHITELIST as readonly string[]).includes(name);
      case 'update_event':
        return (UPDATE_STAGES as readonly string[]).includes(name);
      case 'stability':
        return (STABILITY_NAMES as readonly string[]).includes(name);
    }
  })();
  if (!ok) throw new ValidationError('event.name: not in whitelist');
  return name;
}

function parseEvent(raw: unknown, now: Date, retentionDays: number): WireEvent {
  if (!isRecord(raw)) throw new ValidationError('event: expected object');
  checkKeys(raw, ['key', 'day', 'type', 'name', 'count', 'version'], 'event');
  const key = boundedString(raw.key, KEY_RE, 'event.key');
  const day = validDay(raw.day, 'event.day');
  if (day > now.toISOString().slice(0, 10)) throw new ValidationError('event.day: future day');
  if (day < earliestAllowedDay(now, retentionDays)) throw new ValidationError('event.day: too old');
  const type = raw.type;
  if (typeof type !== 'string' || !(EVENT_TYPES as readonly string[]).includes(type)) {
    throw new ValidationError('event.type: not allowed');
  }
  const name = validName(type as EventType, raw.name);
  let count = 1;
  if (raw.count !== undefined) {
    if (typeof raw.count !== 'number' || !Number.isInteger(raw.count) || raw.count < 1 || raw.count > 100_000) {
      throw new ValidationError('event.count: invalid');
    }
    count = raw.count;
  }
  let version: string | undefined;
  if (raw.version !== undefined) {
    version = boundedString(raw.version, VERSION_RE, 'event.version');
  } else if (type === 'update_event') {
    throw new ValidationError('event.version: required for update events');
  }
  return { key, day, type: type as EventType, name, count, version };
}

export function parseBatch(raw: unknown, now = new Date(), retentionDays = 400): WireBatch {
  if (!isRecord(raw)) throw new ValidationError('batch: expected object');
  checkKeys(
    raw,
    ['schema', 'client', 'appVersion', 'installId', 'deleteToken', 'privacyVersion', 'active', 'events'],
    'batch',
  );
  if (raw.schema !== SCHEMA_VERSION) throw new ValidationError('batch.schema: unsupported');
  const client = boundedString(raw.client, CLIENT_RE, 'batch.client');
  const appVersion = boundedString(raw.appVersion, VERSION_RE, 'batch.appVersion');
  const installId = boundedString(raw.installId, INSTALL_ID_RE, 'batch.installId');
  const deleteToken = boundedString(raw.deleteToken, DELETE_TOKEN_RE, 'batch.deleteToken');
  if (typeof raw.privacyVersion !== 'string' || raw.privacyVersion.length < 4 || raw.privacyVersion.length > 32) {
    throw new ValidationError('batch.privacyVersion: invalid');
  }
  const active = raw.active === undefined ? undefined : parseActive(raw.active, now, retentionDays);
  let events: WireEvent[] = [];
  if (raw.events !== undefined) {
    if (!Array.isArray(raw.events) || raw.events.length > 64) throw new ValidationError('batch.events: invalid');
    events = raw.events.map((event) => parseEvent(event, now, retentionDays));
    const keys = new Set<string>();
    for (const event of events) {
      if (keys.has(event.key)) throw new ValidationError('batch.events: duplicate key');
      keys.add(event.key);
    }
  }
  if (active === undefined && events.length === 0) throw new ValidationError('batch: empty');
  return { schema: SCHEMA_VERSION, client, appVersion, installId, deleteToken, privacyVersion: raw.privacyVersion, active, events };
}

export function parseDeleteRequest(raw: unknown): DeleteRequest {
  if (!isRecord(raw)) throw new ValidationError('delete: expected object');
  checkKeys(raw, ['installId', 'deleteToken'], 'delete');
  return {
    installId: boundedString(raw.installId, INSTALL_ID_RE, 'delete.installId'),
    deleteToken: boundedString(raw.deleteToken, DELETE_TOKEN_RE, 'delete.deleteToken'),
  };
}
