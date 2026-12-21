import 'safe_channel.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme_manager.dart';

class _AppCount {
  final String pkg;
  final String name;
  final int count;
  final int opens;
  _AppCount(this.pkg, this.name, this.count, this.opens);
}

class _Day {
  final String date;
  final int total;
  final int openTotal;
  final List<int> hours;
  final List<_AppCount> apps;
  _Day(this.date, this.total, this.openTotal, this.hours, this.apps);

  int get night => [for (var h = 0; h < 24; h++) if (h >= 22 || h < 6) hours[h]].fold(0, (a, b) => a + b);
}

/// Shows how many notifications each app sends and suggests ways to cut distractions.
/// Only counts are collected. Notification text is never read.
class NotificationInsightsScreen extends StatefulWidget {
  const NotificationInsightsScreen({super.key});

  @override
  State<NotificationInsightsScreen> createState() => _NotificationInsightsScreenState();
}

class _NotificationInsightsScreenState extends State<NotificationInsightsScreen> with WidgetsBindingObserver {
  static const _channel = SafeChannel('com.example.untitled5/notificationInsights');

  bool _loading = true;
  bool _hasAccess = false;
  List<_Day> _days = [];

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

  Future<void> _load() async {
    try {
      final access = await _channel.invokeMethod<bool>('hasListenerAccess') ?? false;
      var days = <_Day>[];
      if (access) {
        final raw = await _channel.invokeMethod<String>('getStats', {'days': 7}) ?? '[]';
        days = (jsonDecode(raw) as List).map((e) {
          final m = Map<String, dynamic>.from(e as Map);
          return _Day(
            m['date'] as String,
            (m['total'] as num).toInt(),
            (m['openTotal'] as num?)?.toInt() ?? 0,
            (m['hours'] as List).map((x) => (x as num).toInt()).toList(),
            (m['apps'] as List).map((a) {
              final am = Map<String, dynamic>.from(a as Map);
              return _AppCount(am['pkg'] as String, am['name'] as String, (am['count'] as num).toInt(), (am['opens'] as num?)?.toInt() ?? 0);
            }).toList(),
          );
        }).toList();
      }
      if (!mounted) return;
      setState(() {
        _hasAccess = access;
        _days = days;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _openAccess() async {
    await _channel.invokeMethod('openListenerSettings');
  }

  Future<void> _openAppSettings(String pkg) async {
    await _channel.invokeMethod('openAppNotificationSettings', {'pkg': pkg});
  }

  Widget _box({required Widget child}) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _border),
        ),
        child: child,
      );

  Widget _stat(String value, String label) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _border),
          ),
          child: Column(children: [
            Text(value, style: TextStyle(color: _text, fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(color: _text2, fontSize: 12)),
          ]),
        ),
      );

  Widget _permissionView() => ListView(padding: const EdgeInsets.all(16), children: [
        _box(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.notifications_active_rounded, color: _cyan, size: 32),
            const SizedBox(height: 12),
            Text("See which apps distract you",
                style: TextStyle(color: _text, fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(
              "Allow notification access and ScreeBit will count how many notifications each app sends, including at night, then suggest ways to cut them down.",
              style: TextStyle(color: _text2, fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 14),
            _point("Only counts are saved. ScreeBit never reads or stores what a notification says."),
            _point("Everything stays on your phone."),
            _point("Counting starts after you allow access."),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _openAccess,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _cyan,
                  foregroundColor: _bg,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text("Allow notification access", style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ]),
        ),
      ]);

  Widget _point(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.check_circle_outline_rounded, color: _cyan, size: 16),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: TextStyle(color: _text2, fontSize: 12, height: 1.4))),
        ]),
      );

  List<String> _suggestions(_Day today, double avg) {
    final out = <String>[];
    if (today.total == 0) return out;
    final top = today.apps.isNotEmpty ? today.apps.first : null;
    if (top != null && top.opens >= 3) {
      out.add("You opened ${top.name} ${top.opens} times from its notifications today. Mute it or switch to a daily summary.");
    } else if (top != null && top.count >= 10 && top.count * 100 / today.total >= 35) {
      out.add("${top.name} sent ${top.count} of today's ${today.total} notifications. Turn off its non-essential alerts.");
    }
    if (today.openTotal >= 10) {
      out.add("Notifications pulled you into apps ${today.openTotal} times today. Silence the ones you don't need.");
    }
    if (today.night >= 5) {
      out.add("${today.night} notifications arrived between 10 PM and 6 AM. Use Do Not Disturb at night.");
    }
    if (avg > 0 && today.total > avg * 1.5 && today.total >= 30) {
      out.add("Today is well above your ${avg.round()} a day average. Check which apps changed.");
    }
    if (today.total >= 100) {
      out.add("Over 100 notifications a day pulls your attention constantly. Try batching alerts or muting group chats.");
    }
    if (out.isEmpty) out.add("Your notification volume looks manageable. Nice.");
    return out;
  }

  Widget _dataView() {
    final today = _days.first;
    final past = _days.skip(1).where((d) => d.total > 0).toList();
    final avg = past.isEmpty ? 0.0 : past.map((d) => d.total).reduce((a, b) => a + b) / past.length;
    final maxHour = today.hours.reduce((a, b) => a > b ? a : b);
    final top = today.apps.where((a) => a.opens > 0).take(6).toList();
    final topMax = top.isEmpty ? 1 : top.first.opens;

    return RefreshIndicator(
      color: _cyan,
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), physics: const AlwaysScrollableScrollPhysics(), children: [
        Row(children: [
          _stat("${today.total}", "Received"),
          const SizedBox(width: 10),
          _stat("${today.openTotal}", "Opened"),
          const SizedBox(width: 10),
          _stat("${today.night}", "At night"),
        ]),
        const SizedBox(height: 14),
        _box(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text("Apps that pulled you in today",
                style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            if (top.isEmpty)
              Text("No apps opened from a notification yet today. When you tap a notification to open an app, it shows up here.",
                  style: TextStyle(color: _text2, fontSize: 13, height: 1.5)),
            for (final a in top)
              InkWell(
                onTap: () => _openAppSettings(a.pkg),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text(a.name, style: TextStyle(color: _text, fontSize: 14))),
                      Text("${a.opens} ${a.opens == 1 ? 'open' : 'opens'} · ${a.count} received",
                          style: TextStyle(color: _text2, fontSize: 12)),
                      const SizedBox(width: 4),
                      Icon(Icons.tune_rounded, color: _cyan, size: 16),
                    ]),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: a.opens / topMax,
                        minHeight: 6,
                        backgroundColor: _border,
                        valueColor: AlwaysStoppedAnimation(_cyan),
                      ),
                    ),
                  ]),
                ),
              ),
            if (top.isNotEmpty)
              Text("Tap an app to change its notification settings.", style: TextStyle(color: _text2, fontSize: 11)),
          ]),
        ),
        _box(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text("When they arrive", style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            SizedBox(
              height: 70,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (var h = 0; h < 24; h++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1),
                      child: FractionallySizedBox(
                        heightFactor: maxHour == 0 ? 0.04 : (today.hours[h] / maxHour).clamp(0.04, 1.0),
                        child: Container(
                          decoration: BoxDecoration(
                            color: (h >= 22 || h < 6) ? Colors.purpleAccent.withOpacity(0.8) : _cyan,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text("12 AM", style: TextStyle(color: _text2, fontSize: 10)),
              Text("6 AM", style: TextStyle(color: _text2, fontSize: 10)),
              Text("12 PM", style: TextStyle(color: _text2, fontSize: 10)),
              Text("6 PM", style: TextStyle(color: _text2, fontSize: 10)),
              Text("11 PM", style: TextStyle(color: _text2, fontSize: 10)),
            ]),
            const SizedBox(height: 6),
            Text("Purple bars are night time, 10 PM to 6 AM.", style: TextStyle(color: _text2, fontSize: 11)),
          ]),
        ),
        _box(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.lightbulb_outline_rounded, color: _cyan, size: 20),
              const SizedBox(width: 8),
              Text("Suggestions", style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 10),
            if (today.total == 0)
              Text("Suggestions appear once notifications have been counted.",
                  style: TextStyle(color: _text2, fontSize: 13)),
            for (final s in _suggestions(today, avg))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text("• $s", style: TextStyle(color: _text, fontSize: 13, height: 1.5)),
              ),
          ]),
        ),
        const SizedBox(height: 8),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        iconTheme: IconThemeData(color: _text),
        title: Text("Notification insights",
            style: TextStyle(color: _text, fontSize: 18, fontWeight: FontWeight.w600)),
      ),
      body: SafeArea(
        child: _loading
            ? Center(child: CircularProgressIndicator(color: _cyan))
            : !_hasAccess
                ? _permissionView()
                : _days.isEmpty
                    ? _permissionView()
                    : _dataView(),
      ),
    );
  }
}
