import 'safe_channel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme_manager.dart';

/// Lists every permission ScreeBit uses with an on/off switch.
/// Android doesn't let an app grant or revoke these itself, so each switch opens
/// the matching system page. The status refreshes when you come back.
class PermissionsScreen extends StatefulWidget {
  const PermissionsScreen({super.key});

  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _Perm {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool granted;

  /// Called when the switch is flipped. [turnOn] is the new value.
  final Future<void> Function(bool turnOn) change;

  /// True when Android lets the app switch this off itself.
  final bool offInApp;
  _Perm(this.icon, this.title, this.subtitle, this.granted, this.change, {this.offInApp = false});
}

class _PermissionsScreenState extends State<PermissionsScreen> with WidgetsBindingObserver {
  static const _usage = SafeChannel('com.example.untitled5/usage');
  static const _content = SafeChannel('com.example.untitled5/contentAnalysis');
  static const _insights = SafeChannel('com.example.untitled5/notificationInsights');
  static const _perms = SafeChannel('com.example.untitled5/permissions');

  bool _loading = true;
  List<_Perm> _items = [];

  bool _isDark() => Theme.of(context).brightness == Brightness.dark;
  Color get _bg => _isDark() ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _card => _isDark() ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _cyan => _isDark() ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _text => _isDark() ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _text2 => _isDark() ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _border => _isDark() ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<bool> _bool(MethodChannel c, String m, {bool fallback = false}) async {
    try {
      return await c.invokeMethod<bool>(m) ?? fallback;
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _call(MethodChannel c, String m) async {
    try {
      await c.invokeMethod(m);
    } catch (_) {}
  }

  Future<bool> _confirmOff(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _card,
        title: Text(title, style: TextStyle(color: _text, fontSize: 17, fontWeight: FontWeight.w600)),
        content: Text(body, style: TextStyle(color: _text2, fontSize: 13, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text("Cancel", style: TextStyle(color: _text2))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text("Turn off", style: TextStyle(color: Colors.redAccent))),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _load() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final r = await Future.wait([
      _bool(_usage, 'hasUsagePermission'),
      _bool(_usage, 'isAccessibilityServiceEnabled'),
      _bool(_usage, 'isIgnoringBatteryOptimizations'),
      _bool(_content, 'hasNotificationPermission', fallback: true),
      _bool(_insights, 'hasListenerAccess'),
      _bool(_insights, 'isTrackingEnabled', fallback: true),
    ]);
    if (!mounted) return;
    setState(() {
      _items = [
        _Perm(Icons.bar_chart_rounded, "Usage access", "Measures your screen time and app usage.", r[0],
            (_) => _call(_usage, 'openUsageSettings')),
        _Perm(Icons.accessibility_new_rounded, "Accessibility service", "Lets app timers close an app once its limit is reached.", r[1],
            (on) async {
          if (on) {
            await _call(_usage, 'openAccessibilitySettings');
          } else {
            final ok = await _confirmOff("Turn off accessibility?", "App timers will stop closing apps until you turn this back on.");
            if (ok) {
              await _call(_perms, 'disableAccessibility');
              await Future.delayed(const Duration(milliseconds: 600));
              _load();
            }
          }
        }, offInApp: true),
        _Perm(Icons.battery_charging_full_rounded, "Battery optimization exemption", "Stops Android pausing tracking in the background.", r[2],
            (_) => _call(_perms, 'openBatterySettings')),
        _Perm(Icons.notifications_active_rounded, "Notifications", "Wellness alerts, limit alerts and shared-report updates.", r[3],
            (_) => _call(_perms, 'openOwnNotificationSettings')),
        _Perm(Icons.notifications_paused_rounded, "Track notifications", "Counts which apps pull you in. Only counts are saved, never the message.", r[4] && r[5],
            (on) async {
          if (on) {
            await _insights.invokeMethod('setTrackingEnabled', {'enabled': true});
            if (!r[4]) await _call(_insights, 'openListenerSettings');
          } else {
            await _insights.invokeMethod('setTrackingEnabled', {'enabled': false});
          }
          await Future.delayed(const Duration(milliseconds: 300));
          _load();
        }, offInApp: true),
      ];
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        iconTheme: IconThemeData(color: _text),
        title: Text("Permissions", style: TextStyle(color: _text, fontSize: 18, fontWeight: FontWeight.w600)),
      ),
      body: SafeArea(
        child: _loading
            ? Center(child: CircularProgressIndicator(color: _cyan))
            : ListView(padding: const EdgeInsets.all(16), children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    "Accessibility and Track notifications can be switched off right here. Android only lets you turn them back on, and change the other permissions, from its own settings page. The switch opens it for you.",
                    style: TextStyle(color: _text2, fontSize: 13, height: 1.5),
                  ),
                ),
                for (final p in _items)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: _card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: _border),
                    ),
                    child: SwitchListTile(
                      value: p.granted,
                      onChanged: (v) => p.change(v),
                      activeColor: _cyan,
                      secondary: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(color: _cyan.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
                        child: Icon(p.icon, color: _cyan, size: 20),
                      ),
                      title: Text(p.title, style: TextStyle(color: _text, fontSize: 14, fontWeight: FontWeight.w600)),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(p.subtitle, style: TextStyle(color: _text2, fontSize: 12, height: 1.4)),
                      ),
                    ),
                  ),
              ]),
      ),
    );
  }
}
