import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class Goal {
  String title;
  bool done;
  Goal(this.title, {this.done = false});

  Map<String, dynamic> toJson() => {'t': title, 'd': done};
  factory Goal.fromJson(Map<String, dynamic> j) =>
      Goal(j['t'] as String? ?? '', done: j['d'] as bool? ?? false);
}

class WeeklyScore {
  final int total;
  final int? screen;
  final int? focus;
  final int? goals;
  final int? previousTotal;
  WeeklyScore(this.total, this.screen, this.focus, this.goals, this.previousTotal);
}

/// Local storage for focus sessions and daily goals, plus the weekly score maths.
class WellnessStore {
  static const int sessionTarget = 4;

  static String dateKey(DateTime d) =>
      "${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}";

  static Future<int> sessionsFor(DateTime day) async {
    final p = await SharedPreferences.getInstance();
    return p.getInt('focus_sessions_${dateKey(day)}') ?? 0;
  }

  static Future<int> addSession() async {
    final p = await SharedPreferences.getInstance();
    final k = 'focus_sessions_${dateKey(DateTime.now())}';
    final n = (p.getInt(k) ?? 0) + 1;
    await p.setInt(k, n);
    return n;
  }

  /// Finished focus sessions of a day, oldest first. Each is a plain map:
  /// {start, end, planned, pauses: [[s,e]], apps: [{name, start, end}]} (times in ms).
  static Future<List<Map<String, dynamic>>> focusLog(DateTime day) async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('focus_log_${dateKey(day)}');
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> addFocusLog(Map<String, dynamic> entry) async {
    final day = DateTime.fromMillisecondsSinceEpoch((entry['start'] as num).toInt());
    final list = await focusLog(day)..add(entry);
    final p = await SharedPreferences.getInstance();
    await p.setString('focus_log_${dateKey(day)}', jsonEncode(list));
  }

  static Future<List<Goal>> goalsFor(DateTime day) async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('goals_${dateKey(day)}');
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Goal.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveGoals(DateTime day, List<Goal> goals) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('goals_${dateKey(day)}', jsonEncode(goals.map((g) => g.toJson()).toList()));
  }

  static Future<WeeklyScore?> weeklyScore(Map<String, int> weeklyTotals) async {
    final now = DateTime.now();
    final cur = await _scoreForRange(weeklyTotals, now, 7);
    if (cur == null) return null;
    final prev = await _scoreForRange(weeklyTotals, now.subtract(const Duration(days: 7)), 7);
    return WeeklyScore(cur.total, cur.screen, cur.focus, cur.goals, prev?.total);
  }

  static Future<WeeklyScore?> _scoreForRange(
      Map<String, int> totals, DateTime end, int days) async {
    final screenMins = <int>[];
    var sessions = 0;
    var goalsTotal = 0, goalsDone = 0;
    for (var i = 0; i < days; i++) {
      final d = end.subtract(Duration(days: i));
      final t = totals[dateKey(d)];
      if (t != null && t > 0) screenMins.add(t);
      sessions += await sessionsFor(d);
      final g = await goalsFor(d);
      goalsTotal += g.length;
      goalsDone += g.where((x) => x.done).length;
    }
    final parts = <int>[];
    int? screen, focus, goals;
    if (screenMins.isNotEmpty) {
      final avg = screenMins.reduce((a, b) => a + b) / screenMins.length;
      screen = (100 - ((avg - 120) / (360 - 120)) * 100).clamp(0, 100).round();
      parts.add(screen);
    }
    if (sessions > 0 || screenMins.isNotEmpty) {
      focus = ((sessions / (sessionTarget * days)) * 100).clamp(0, 100).round();
      parts.add(focus);
    }
    if (goalsTotal > 0) {
      goals = ((goalsDone / goalsTotal) * 100).round();
      parts.add(goals);
    }
    if (parts.isEmpty) return null;
    final total = (parts.reduce((a, b) => a + b) / parts.length).round();
    return WeeklyScore(total, screen, focus, goals, null);
  }
}
