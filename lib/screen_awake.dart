import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the screen on (no screensaver, no display sleep) while a channel
/// is playing - on all systems.
///
/// * Windows, macOS, Android: wakelock_plus (system "display required").
/// * Linux: wakelock_plus only asks the xdg-desktop-portal, which many
///   desktops (e.g. Linux Mint / Cinnamon, MATE, XFCE without a portal
///   backend) ignore. So SlaxxTV also asks the screensaver and the session
///   manager directly over D-Bus and, as a last resort, resets the X11
///   screensaver every 50 seconds.
class ScreenAwake {
  ScreenAwake._();
  static final instance = ScreenAwake._();

  bool _on = false;

  Future<void> set(bool on) async {
    if (on == _on) return;
    _on = on;
    try {
      on ? await WakelockPlus.enable() : await WakelockPlus.disable();
    } catch (e) {
      debugPrint('SlaxxTV: wakelock: $e');
    }
    if (Platform.isLinux) {
      on ? await _linuxOn() : await _linuxOff();
    }
  }

  // ---------------- Linux ----------------

  DBusClient? _bus;
  final _cookies = <(String, String, String, String, int)>[];
  Timer? _resetTimer;

  static const _screensavers = [
    ('org.freedesktop.ScreenSaver', '/org/freedesktop/ScreenSaver'),
    ('org.freedesktop.ScreenSaver', '/ScreenSaver'),
    ('org.cinnamon.ScreenSaver', '/org/cinnamon/ScreenSaver'),
    ('org.mate.ScreenSaver', '/org/mate/ScreenSaver'),
  ];
  static const _sessionManagers = [
    ('org.gnome.SessionManager', '/org/gnome/SessionManager'),
    ('org.mate.SessionManager', '/org/mate/SessionManager'),
    ('org.xfce.SessionManager', '/org/xfce/SessionManager'),
  ];

  Future<void> _linuxOn() async {
    try {
      final bus = _bus ??= DBusClient.session();
      // Screensaver services: Inhibit(app, reason) -> cookie.
      for (final (name, path) in _screensavers) {
        if (_cookies.any((c) => c.$1 == name)) continue;
        try {
          final r = await bus.callMethod(
            destination: name,
            path: DBusObjectPath(path),
            interface: name,
            name: 'Inhibit',
            values: [DBusString('SlaxxTV'), DBusString('Watching TV')],
            replySignature: DBusSignature('u'),
            noAutoStart: true,
          );
          _cookies.add((name, path, name, 'UnInhibit',
              r.returnValues.first.asUint32()));
        } catch (_) {/* not on this desktop */}
      }
      // Session managers: Inhibit(app, xid, reason, flags 8 = idle).
      for (final (name, path) in _sessionManagers) {
        if (_cookies.any((c) => c.$1 == name)) continue;
        try {
          final r = await bus.callMethod(
            destination: name,
            path: DBusObjectPath(path),
            interface: name,
            name: 'Inhibit',
            values: [
              DBusString('SlaxxTV'),
              DBusUint32(0),
              DBusString('Watching TV'),
              DBusUint32(8),
            ],
            replySignature: DBusSignature('u'),
            noAutoStart: true,
          );
          _cookies.add((name, path, name, 'Uninhibit',
              r.returnValues.first.asUint32()));
        } catch (_) {/* not on this desktop */}
      }
    } catch (e) {
      debugPrint('SlaxxTV: D-Bus not available: $e');
    }
    debugPrint('SlaxxTV: screen kept on via '
        '${_cookies.map((c) => c.$1).join(', ')} + screensaver reset');
    // Last resort for screensavers without D-Bus (xscreensaver, X11 blank).
    _resetTimer?.cancel();
    _resetTimer =
        Timer.periodic(const Duration(seconds: 50), (_) => _resetScreensaver());
    _resetScreensaver();
  }

  Future<void> _linuxOff() async {
    _resetTimer?.cancel();
    _resetTimer = null;
    final bus = _bus;
    if (bus == null) return;
    for (final (name, path, iface, method, cookie) in List.of(_cookies)) {
      try {
        await bus.callMethod(
          destination: name,
          path: DBusObjectPath(path),
          interface: iface,
          name: method,
          values: [DBusUint32(cookie)],
          noAutoStart: true,
        );
      } catch (_) {}
    }
    _cookies.clear();
  }

  bool _xdgMissing = false;
  bool _xsetMissing = false;

  Future<void> _resetScreensaver() async {
    if (!_xdgMissing) {
      try {
        await Process.run('xdg-screensaver', const ['reset']);
        return;
      } catch (_) {
        _xdgMissing = true;
      }
    }
    if (!_xsetMissing) {
      try {
        await Process.run('xset', const ['s', 'reset']);
      } catch (_) {
        _xsetMissing = true;
      }
    }
  }
}
