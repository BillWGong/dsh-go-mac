// Skydive for Mac — build-time feature switch.
//
// v2.4.0 ships with Skydive disabled: the code stays in the tree (OAuth,
// WebRTC pipeline, ScreenCaptureKit capture, session controller, captions,
// Live Island, annotations, permissions, desktop page and tests) for a later
// release, but release builds neither show an entry nor start any connection,
// OAuth flow, permission request, capture task or timer.
//
// A debug build can opt in with `--dart-define=DSH_SKYDIVE_ENABLED=true`; the
// native side reads the `DSHSkydiveEnabled` Info.plist key (or the same
// environment variable) in MacHost.swift. Remote announcements and user
// settings cannot turn it on.

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Compile-time switch: false unless the build passes the define.
const bool _buildSkydiveEnabled = bool.fromEnvironment('DSH_SKYDIVE_ENABLED');

/// Test-only override so the retained Skydive tests keep exercising the code.
@visibleForTesting
bool debugSkydiveEnabled = false;

/// Whether Skydive may be shown and started in this build.
bool get skydiveEnabled => _buildSkydiveEnabled || debugSkydiveEnabled;
