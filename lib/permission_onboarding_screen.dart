import 'safe_channel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import 'dashboard.dart';

/// Shown once right after login (and again on app start if something is
/// still missing) so every permission the app needs is requested together,
/// in one place — instead of the app discovering mid-use that Usage Access,
/// the Accessibility Service (needed for app-timer blocking), battery
/// optimization exemption, or notifications were never granted, with no
/// guidance on how to fix it.
///
/// Android requires a human tap on the real Settings toggle for Usage
/// Access, the Accessibility Service and (on the exemption dialog) battery
/// optimization — no app can grant these to itself. This screen gets you to
/// the right screen in one tap each; it can't skip the tap itself.
class PermissionOnboardingScreen extends StatefulWidget {
  final String userEmail;
  final String userName;

  const PermissionOnboardingScreen({
    super.key,
    required this.userEmail,
    required this.userName,
  });

  @override
  State<PermissionOnboardingScreen> createState() => _PermissionOnboardingScreenState();
}

enum _PermStatus { checking, granted, notGranted }

class _PermissionOnboardingScreenState extends State<PermissionOnboardingScreen>
    with WidgetsBindingObserver {
  static const _usageChannel = SafeChannel('com.example.untitled5/usage');
  static const _contentChannel = SafeChannel('com.example.untitled5/contentAnalysis');
  static const _insightsChannel = SafeChannel('com.example.untitled5/notificationInsights');

  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  _PermStatus _notifications = _PermStatus.checking;
  _PermStatus _usageAccess = _PermStatus.checking;
  _PermStatus _accessibility = _PermStatus.checking;
  _PermStatus _battery = _PermStatus.checking;
  _PermStatus _notifAccess = _PermStatus.checking; // optional: not required to continue

  bool _resolvedInitialState = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshAll(isInitial: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshAll();
  }

  bool _allHandled() =>
      _notifications != _PermStatus.checking &&
      _usageAccess != _PermStatus.checking &&
      _accessibility != _PermStatus.checking &&
      _battery != _PermStatus.checking;

  bool _allGranted() =>
      _notifications == _PermStatus.granted &&
      _usageAccess == _PermStatus.granted &&
      _accessibility == _PermStatus.granted &&
      _battery == _PermStatus.granted;

  Future<void> _refreshAll({bool isInitial = false}) async {
    if (!_isAndroid) {
      _goToDashboard();
      return;
    }
    final results = await Future.wait([
      _safeBool(_contentChannel, 'hasNotificationPermission', fallback: true),
      _safeBool(_usageChannel, 'hasUsagePermission'),
      _safeBool(_usageChannel, 'isAccessibilityServiceEnabled'),
      _safeBool(_usageChannel, 'isIgnoringBatteryOptimizations'),
      _safeBool(_insightsChannel, 'hasListenerAccess'),
    ]);
    if (!mounted) return;
    setState(() {
      _notifications = results[0] ? _PermStatus.granted : _PermStatus.notGranted;
      _usageAccess = results[1] ? _PermStatus.granted : _PermStatus.notGranted;
      _accessibility = results[2] ? _PermStatus.granted : _PermStatus.notGranted;
      _battery = results[3] ? _PermStatus.granted : _PermStatus.notGranted;
      _notifAccess = results[4] ? _PermStatus.granted : _PermStatus.notGranted;
    });

    // Skip the whole screen silently if everything was already granted —
    // this only needs to be seen once (or whenever something's missing).
    if (isInitial && !_resolvedInitialState) {
      _resolvedInitialState = true;
      if (_allGranted()) {
        _goToDashboard();
      }
    }
  }

  Future<bool> _safeBool(MethodChannel channel, String method, {bool fallback = false}) async {
    try {
      final r = await channel.invokeMethod<bool>(method);
      return r ?? fallback;
    } catch (_) {
      return fallback;
    }
  }

  void _goToDashboard() {
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => Dashboard(userEmail: widget.userEmail, userName: widget.userName),
      ),
    );
  }

  Future<void> _requestNotifications() async {
    try {
      await _contentChannel.invokeMethod('requestNotificationPermission');
    } catch (_) {}
    await Future.delayed(const Duration(milliseconds: 800));
    _refreshAll();
  }

  Future<void> _openNotificationAccess() async {
    try {
      await _insightsChannel.invokeMethod('openListenerSettings');
    } catch (_) {}
  }

  Future<void> _openUsageSettings() async {
    try {
      await _usageChannel.invokeMethod('openUsageSettings');
    } catch (_) {}
  }

  Future<void> _openAccessibilitySettings() async {
    try {
      await _usageChannel.invokeMethod('openAccessibilitySettings');
    } catch (_) {}
  }

  Future<void> _requestBatteryExemption() async {
    try {
      await _usageChannel.invokeMethod('requestBatteryExemption');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAndroid) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_allHandled()) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text("Set up permissions", style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(
                "ScreeBit needs these to track screen time and enforce app timers accurately. "
                "Android requires you to confirm each one yourself — tap a card to go straight to it.",
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.textTheme.bodyMedium?.color?.withOpacity(0.7)),
              ),
              const SizedBox(height: 24),
              Expanded(
                child: ListView(
                  children: [
                    _PermCard(
                      icon: Icons.bar_chart_rounded,
                      title: "Usage Access",
                      subtitle: "Required to measure any screen time at all.",
                      status: _usageAccess,
                      onTap: _openUsageSettings,
                    ),
                    _PermCard(
                      icon: Icons.accessibility_new_rounded,
                      title: "Accessibility Service",
                      subtitle: "Required for app timers to actually block an app once its limit is hit.",
                      status: _accessibility,
                      onTap: _openAccessibilitySettings,
                    ),
                    _PermCard(
                      icon: Icons.battery_charging_full_rounded,
                      title: "Battery optimization exemption",
                      subtitle: "Stops Android from pausing tracking in the background.",
                      status: _battery,
                      onTap: _requestBatteryExemption,
                    ),
                    _PermCard(
                      icon: Icons.notifications_active_rounded,
                      title: "Notifications",
                      subtitle: "For wellness alerts and shared-report updates.",
                      status: _notifications,
                      onTap: _requestNotifications,
                    ),
                    _PermCard(
                      icon: Icons.notifications_paused_rounded,
                      title: "Notification access (optional)",
                      subtitle: "Lets Notification insights count which apps pull you in. Only counts are saved, never the message.",
                      status: _notifAccess,
                      onTap: _openNotificationAccess,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _goToDashboard,
                  child: Text(_allGranted() ? "Continue" : "Continue anyway"),
                ),
              ),
              if (!_allGranted())
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Center(
                    child: Text(
                      "You can finish this later from Settings — some features just won't work until then.",
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.textTheme.bodySmall?.color?.withOpacity(0.6)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PermCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final _PermStatus status;
  final VoidCallback onTap;

  const _PermCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final granted = status == _PermStatus.granted;
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: granted ? null : onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(icon, size: 28, color: granted ? Colors.green : theme.colorScheme.primary),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.textTheme.bodySmall?.color?.withOpacity(0.7))),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              granted
                  ? const Icon(Icons.check_circle_rounded, color: Colors.green)
                  : const Icon(Icons.chevron_right_rounded),
            ],
          ),
        ),
      ),
    );
  }
}
