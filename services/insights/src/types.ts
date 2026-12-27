// Shared wire types between the DSH Go Mac client and the Insights server.
// Everything the server accepts is listed here; unknown fields are rejected.

export const SCHEMA_VERSION = 1;
export const PRIVACY_VERSION = '2026-12-17';

export const EVENT_TYPES = ['model_use', 'feature_use', 'update_event', 'stability'] as const;
export type EventType = (typeof EVENT_TYPES)[number];

/** Model families only. The client maps vendor model ids to these buckets. */
export const MODEL_WHITELIST = [
  'deepseek-chat',
  'deepseek-reasoner',
  'deepseek-other',
  'openai',
  'anthropic',
  'google',
  'qwen',
  'other',
] as const;

export const FEATURE_WHITELIST = [
  'chat',
  'voice',
  'image',
  'share',
  'plugins',
  'workshop',
  'market',
  'community',
  'pet',
  'remote',
  'cua',
  'terminal',
  'tavern',
  'search',
  'insights',
  // Activation funnel and task outcomes: only the event happening, never what it was about.
  'first_send',
  'first_reply',
  'engine_install_ok',
  'engine_start_ok',
  'model_configured',
  'task_done',
  'task_failed',
  'task_cancelled',
  'first_task_done',
  'remote_try',
  'remote_ok',
  'remote_task_ok',
  'cua_auth',
  'cua_exec',
  'cua_ok',
  'quick_task',
  'menu_bar',
  'deliverable_verified',
  'skydive_start',
] as const;

export const UPDATE_STAGES = ['detected', 'notice_shown', 'clicked', 'upgraded'] as const;

export const STABILITY_NAMES = [
  'session_start',
  'abnormal_exit',
  'error_network',
  'error_auth',
  'error_storage',
  'error_runtime',
  'error_plugin',
  'error_file',
  'error_voice',
  'error_update',
  'error_unknown',
  'error_flutter',
  'error_platform',
  'error_engine_start',
  'error_engine_run',
  'clean_exit',
  'user_cancelled',
] as const;

export const ARCH_WHITELIST = ['arm64', 'x64', 'unknown'] as const;
export const TRANSLATION_WHITELIST = ['native', 'rosetta', 'unknown'] as const;

export interface ActiveReport {
  day: string;
  version: string;
  macos: string;
  arch: (typeof ARCH_WHITELIST)[number];
  /** Native-detected hardware architecture. Absent from older clients. */
  hardwareArch?: (typeof ARCH_WHITELIST)[number];
  /** Architecture of the running process. Absent from older clients. */
  processArch?: (typeof ARCH_WHITELIST)[number];
  /** Whether the process runs natively or translated (Rosetta). Absent from older clients. */
  translation?: (typeof TRANSLATION_WHITELIST)[number];
}

export interface WireEvent {
  key: string;
  day: string;
  type: EventType;
  name: string;
  count?: number;
  version?: string;
}

export interface WireBatch {
  schema: number;
  client: string;
  appVersion: string;
  installId: string;
  deleteToken: string;
  privacyVersion: string;
  active?: ActiveReport;
  events?: WireEvent[];
}

export interface DeleteRequest {
  installId: string;
  deleteToken: string;
}
