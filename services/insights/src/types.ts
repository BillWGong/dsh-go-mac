// Shared wire types between the DSH Go Mac client and the Insights server.
// Everything the server accepts is listed here; unknown fields are rejected.

export const SCHEMA_VERSION = 1;
export const PRIVACY_VERSION = '2027-01-01';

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

/** Fixed, privacy-preserving diagnostic codes (client: diagnostics/diagnostic_codes.dart). */
export const DIAGNOSTIC_CODES = [
  'diag_runtime_arch_mismatch',
  'diag_runtime_install_failed',
  'diag_runtime_extraction_failed',
  'diag_runtime_checksum_mismatch',
  'diag_runtime_download_failed',
  'diag_runtime_disk_space',
  'diag_engine_start_failed',
  'diag_engine_start_timeout',
  'diag_engine_exited_early',
  'diag_engine_exited_late',
  'diag_bridge_connect_failed',
  'diag_bridge_reconnect_timeout',
  'diag_chat_stream_interrupted',
  'diag_model_request_failed',
  'diag_network_unavailable',
  'diag_storage_write_failed',
  'diag_update_check_failed',
  'diag_update_download_failed',
  'diag_update_install_failed',
  'diag_platform_channel_unavailable',
  'diag_native_exception',
  'diag_flutter_framework_exception',
  'diag_dart_unhandled_exception',
  'diag_unexpected_termination',
  'diag_unknown',
] as const;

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
  'error_runtime_install',
  'error_engine_process',
  'error_bridge',
  'error_model_request',
  'error_dart',
  'error_native',
  'clean_exit',
  'user_cancelled',
  /** System-initiated quit (logout, restart, shutdown); never counted as abnormal. */
  'system_quit',
  ...DIAGNOSTIC_CODES,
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
