// How this launch started. The login item starts the app in the background
// (window hidden, menu bar only); features that greet the person on a normal
// open (the 2027 New Year moment) stay quiet for those launches.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// True once the native side reports that the app was opened at login.
class OpenedAtLogin extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) {
    if (state != value) state = value;
  }
}

final openedAtLoginProvider = NotifierProvider<OpenedAtLogin, bool>(OpenedAtLogin.new);
