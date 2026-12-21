import 'safe_channel.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'theme_manager.dart';

const _channel = SafeChannel('com.example.untitled5/wellbeing');

mixin _Look<T extends StatefulWidget> on State<T> {
  bool get dark => Theme.of(context).brightness == Brightness.dark;
  Color get bg => dark ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get card => dark ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get cyan => dark ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get text1 => dark ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get text2 => dark ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get line => dark ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  Widget box(Widget child, {Color? border}) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: border ?? line),
        ),
        child: child,
      );

  Widget title(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(t, style: TextStyle(color: text1, fontSize: 15, fontWeight: FontWeight.w600)),
      );

  Scaffold page(String name, List<Widget> children) => Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          backgroundColor: bg,
          elevation: 0,
          iconTheme: IconThemeData(color: text1),
          title: Text(name, style: TextStyle(color: text1, fontSize: 18, fontWeight: FontWeight.w600)),
        ),
        body: ListView(padding: const EdgeInsets.all(16), children: children),
      );
}

String _clock(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return "$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}";
}

String _hm(int mins) => mins >= 60 ? "${mins ~/ 60}h ${mins % 60}m" : "$mins min";

String _hour(int h) => "${h % 12 == 0 ? 12 : h % 12} ${h < 12 ? 'AM' : 'PM'}";

// ─────────────────────────────────────────────────────────────────────────────
// 1. Smart break reminder (plus app-limit warnings)
// ─────────────────────────────────────────────────────────────────────────────

class BreakReminderScreen extends StatefulWidget {
  const BreakReminderScreen({super.key});

  @override
  State<BreakReminderScreen> createState() => _BreakReminderState();
}

class _BreakReminderState extends State<BreakReminderScreen> with _Look {
  static const _options = [15, 20, 30, 45, 60, 90];
  bool _on = false, _warn = true, _loaded = false;
  int _mins = 45;
  List<Map<String, dynamic>> _stats = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = jsonDecode(await _channel.invokeMethod<String>('getSettings') ?? '{}') as Map;
      final st = jsonDecode(await _channel.invokeMethod<String>('getStats', {'days': 7}) ?? '[]') as List;
      if (!mounted) return;
      setState(() {
        _on = s['breakOn'] == true;
        _mins = (s['breakMins'] as num?)?.toInt() ?? 45;
        _warn = s['limitWarn'] != false;
        _stats = st.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _save({bool? on, int? mins, bool? warn}) async {
    setState(() {
      if (on != null) _on = on;
      if (mins != null) _mins = mins;
      if (warn != null) _warn = warn;
    });
    await _channel.invokeMethod('setSettings', {'breakOn': on, 'breakMins': mins, 'limitWarn': warn});
  }

  Future<void> _custom() async {
    final c = TextEditingController(text: "$_mins");
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: card,
        title: Text("Remind me after", style: TextStyle(color: text1, fontSize: 17)),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: TextStyle(color: text1),
          decoration: InputDecoration(suffixText: "minutes", helperText: "1 to 480", helperStyle: TextStyle(color: text2)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: TextStyle(color: text2))),
          TextButton(
            onPressed: () {
              final n = int.tryParse(c.text.trim());
              Navigator.pop(ctx, n == null ? null : n.clamp(1, 480));
            },
            child: Text("Save", style: TextStyle(color: cyan)),
          ),
        ],
      ),
    );
    if (v != null) await _save(mins: v);
  }

  int _sum(String k) => _stats.fold(0, (a, e) => a + ((e[k] as num?)?.toInt() ?? 0));

  @override
  Widget build(BuildContext context) {
    final reminders = _sum('reminders'), breaks = _sum('breaks');
    final longest = _stats.fold<int>(0, (a, e) {
      final v = (e['longest'] as num?)?.toInt() ?? 0;
      return v > a ? v : a;
    });
    final rate = reminders == 0 ? 0 : (breaks * 100 / reminders).round();
    return page("Break reminders", [
      if (!_loaded) const LinearProgressIndicator(),
      box(Column(children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          activeColor: cyan,
          title: Text("Remind me to take breaks", style: TextStyle(color: text1, fontSize: 14)),
          subtitle: Text("A notification after a long stretch on your phone", style: TextStyle(color: text2, fontSize: 12)),
          value: _on,
          onChanged: (v) => _save(on: v),
        ),
        if (_on) ...[
          Divider(color: line),
          Row(children: [
            Expanded(child: Text("Remind me after", style: TextStyle(color: text1, fontSize: 14))),
            DropdownButton<int>(
              value: _mins,
              dropdownColor: card,
              underline: const SizedBox(),
              style: TextStyle(color: cyan, fontSize: 14, fontWeight: FontWeight.w600),
              items: [
                for (final m in {..._options, _mins}.toList()..sort())
                  DropdownMenuItem(value: m, child: Text(_options.contains(m) ? "$m min" : "$m min (custom)")),
                const DropdownMenuItem(value: -1, child: Text("Custom...")),
              ],
              onChanged: (v) => v == null ? null : (v == -1 ? _custom() : _save(mins: v)),
            ),
          ]),
          Text("You'll get a notification after $_mins min of continuous use, then again every $_mins min until you take a break. Screen off for 3 minutes counts as a break.",
              style: TextStyle(color: text2, fontSize: 12, height: 1.4)),
        ],
      ])),
      box(SwitchListTile(
        contentPadding: EdgeInsets.zero,
        activeColor: cyan,
        title: Text("Warn me before a limit is reached", style: TextStyle(color: text1, fontSize: 14)),
        subtitle: Text("A heads-up when an app with a timer is nearly used up", style: TextStyle(color: text2, fontSize: 12)),
        value: _warn,
        onChanged: (v) => _save(warn: v),
      )),
      title("Your break habits, last 7 days"),
      box(Row(children: [
        _stat("$reminders", "reminders"),
        _stat("$breaks", "breaks taken"),
        _stat(reminders == 0 ? "-" : "$rate%", "followed"),
        _stat(longest == 0 ? "-" : _hm(longest), "longest stretch"),
      ])),
      title("Ideas for a break"),
      for (final t in const [
        (Icons.accessibility_new_rounded, "Stretch", "Roll your shoulders and stretch your back."),
        (Icons.directions_walk_rounded, "Walk", "Walk for 3 to 5 minutes."),
        (Icons.visibility_rounded, "Rest your eyes", "Look 6 metres away for 20 seconds."),
        (Icons.water_drop_rounded, "Drink water", "Refill your glass."),
      ])
        box(Row(children: [
          Icon(t.$1, color: cyan),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t.$2, style: TextStyle(color: text1, fontSize: 14, fontWeight: FontWeight.w600)),
              Text(t.$3, style: TextStyle(color: text2, fontSize: 12)),
            ]),
          ),
        ])),
    ]);
  }

  Widget _stat(String v, String l) => Expanded(
        child: Column(children: [
          Text(v, style: TextStyle(color: text1, fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(l, textAlign: TextAlign.center, style: TextStyle(color: text2, fontSize: 10)),
        ]),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. Sleep behaviour analysis
// ─────────────────────────────────────────────────────────────────────────────

class SleepAnalysisScreen extends StatefulWidget {
  const SleepAnalysisScreen({super.key});

  @override
  State<SleepAnalysisScreen> createState() => _SleepAnalysisState();
}

class _SleepAnalysisState extends State<SleepAnalysisScreen> with _Look {
  List<Map<String, dynamic>>? _nights;
  String _ai = "";
  bool _aiBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = jsonDecode(await _channel.invokeMethod<String>('getSleepNights', {'nights': 7}) ?? '[]') as List;
      if (!mounted) return;
      setState(() => _nights = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    } catch (_) {
      if (mounted) setState(() => _nights = []);
    }
  }

  /// Minutes after 6 PM, so 11:30 PM and 1:00 AM sit close together.
  int _since6pm(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    return ((t.hour * 60 + t.minute) - 18 * 60 + 1440) % 1440;
  }

  String _fromSince(int m) {
    final total = (m + 18 * 60) % 1440;
    final h = total ~/ 60;
    return "${h % 12 == 0 ? 12 : h % 12}:${(total % 60).toString().padLeft(2, '0')} ${h < 12 ? 'AM' : 'PM'}";
  }

  List<String> _tips(List<Map<String, dynamic>> n, int avgLate, int spread, int? avgBed) {
    final out = <String>[];
    if (avgLate >= 30) {
      out.add("You use your phone about ${_hm(avgLate)} between midnight and 5 AM. Charge it away from your bed.");
    } else if (avgLate > 0) {
      out.add("A little late-night use ($avgLate min on average). Try Do Not Disturb at bedtime.");
    }
    if (spread > 90) out.add("Your bedtime varies by about ${_hm(spread)}. A fixed bedtime helps your body clock.");
    if (avgBed != null && avgBed > 6 * 60) out.add("You usually stop using your phone after midnight. Try winding down 30 minutes earlier.");
    final apps = <String, int>{};
    for (final e in n) {
      (e['apps'] as Map).forEach((k, v) => apps[k as String] = (apps[k] ?? 0) + (v as num).toInt());
    }
    if (apps.isNotEmpty) {
      final top = apps.entries.reduce((a, b) => a.value >= b.value ? a : b);
      out.add("${top.key} is your biggest late-night app (${_hm(top.value)} this week). Set a timer for it.");
    }
    if (out.isEmpty) out.add("Your nights look healthy. Keep your routine.");
    return out;
  }

  Future<void> _askAi(String summary) async {
    setState(() {
      _aiBusy = true;
      _ai = "";
    });
    try {
      final r = await AiService.generate(
        "You are a kind sleep coach. Based on this phone usage summary, give 3 short, specific bedtime routine suggestions. No medical claims. Plain text, one per line.\n$summary",
        temperature: 0.5,
        maxTokens: 300,
      );
      if (mounted) setState(() => _ai = r.trim());
    } catch (_) {
      if (mounted) setState(() => _ai = "Couldn't reach the AI. Try again later.");
    }
    if (mounted) setState(() => _aiBusy = false);
  }

  @override
  Widget build(BuildContext context) {
    final nights = _nights;
    if (nights == null) {
      return page("Sleep analysis", [const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))]);
    }
    if (nights.isEmpty) {
      return page("Sleep analysis", [box(Text("No data yet. Make sure Usage access is turned on in Permissions.", style: TextStyle(color: text2)))]);
    }
    final withBed = nights.where((e) => (e['bed'] as num) > 0).toList();
    final beds = withBed.map((e) => _since6pm((e['bed'] as num).toInt())).toList();
    final avgBed = beds.isEmpty ? null : beds.reduce((a, b) => a + b) ~/ beds.length;
    final spread = beds.length < 2 ? 0 : beds.reduce((a, b) => a > b ? a : b) - beds.reduce((a, b) => a < b ? a : b);
    final avgLate = nights.fold<int>(0, (a, e) => a + (e['lateMins'] as num).toInt()) ~/ nights.length;
    final lateNights = nights.where((e) => (e['lateMins'] as num) >= 10).length;
    final avgSleep = withBed.isEmpty ? 0 : withBed.fold<int>(0, (a, e) => a + (e['sleepMins'] as num).toInt()) ~/ withBed.length;
    final tips = _tips(nights, avgLate, spread, avgBed);
    final summary =
        "Average bedtime ${avgBed == null ? 'unknown' : _fromSince(avgBed)}; bedtime varies by $spread min; late-night phone use (12-5 AM) averages $avgLate min; $lateNights of ${nights.length} nights had late use; phone-free stretch averages ${_hm(avgSleep)}.";

    return page("Sleep analysis", [
      box(Row(children: [
        _s(avgBed == null ? "-" : _fromSince(avgBed), "usual bedtime"),
        _s(_hm(avgLate), "late use / night"),
        _s("$lateNights/${nights.length}", "nights with late use"),
      ])),
      title("What to improve"),
      for (final t in tips)
        box(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.lightbulb_rounded, color: cyan, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(t, style: TextStyle(color: text1, fontSize: 13, height: 1.4))),
        ])),
      box(
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("Personal bedtime plan", style: TextStyle(color: text1, fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (_ai.isNotEmpty) Text(_ai, style: TextStyle(color: text2, fontSize: 13, height: 1.5)),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _aiBusy ? null : () => _askAi(summary),
            style: OutlinedButton.styleFrom(side: BorderSide(color: cyan)),
            child: Text(_aiBusy ? "Thinking..." : (_ai.isEmpty ? "Get AI suggestions" : "Refresh"), style: TextStyle(color: cyan)),
          ),
        ]),
      ),
      title("Last nights"),
      for (final e in nights)
        box(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(e['date'] as String, style: TextStyle(color: text1, fontSize: 13, fontWeight: FontWeight.w600)),
            const Spacer(),
            Text((e['lateMins'] as num) == 0 ? "No late use" : "${e['lateMins']} min after midnight",
                style: TextStyle(color: (e['lateMins'] as num) == 0 ? Colors.greenAccent : Colors.orangeAccent, fontSize: 12)),
          ]),
          const SizedBox(height: 6),
          Text(
            (e['bed'] as num) > 0
                ? "Phone down ${_clock((e['bed'] as num).toInt())}, back ${_clock((e['wake'] as num).toInt())} (${_hm((e['sleepMins'] as num).toInt())} quiet)"
                : "No long quiet stretch found",
            style: TextStyle(color: text2, fontSize: 12),
          ),
          if ((e['apps'] as Map).isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text((e['apps'] as Map).entries.map((a) => "${a.key} ${a.value} min").join(", "),
                  style: TextStyle(color: text2, fontSize: 12)),
            ),
        ])),
      Text("Bedtime is estimated from your longest stretch without phone use, so it can differ from when you actually slept.",
          style: TextStyle(color: text2, fontSize: 11, height: 1.4)),
    ]);
  }

  Widget _s(String v, String l) => Expanded(
        child: Column(children: [
          Text(v, style: TextStyle(color: text1, fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(l, textAlign: TextAlign.center, style: TextStyle(color: text2, fontSize: 10)),
        ]),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. Digital detox challenges
// ─────────────────────────────────────────────────────────────────────────────

class _Challenge {
  final String id, type;
  final int days; // days or nights to complete, or hours for 'social'
  final int param; // screen: hour limit; bed: bedtime hour
  final int startMs;
  String status; // active | done | failed
  _Challenge(this.id, this.type, this.days, this.param, this.startMs, [this.status = 'active']);

  Map<String, dynamic> toJson() => {'id': id, 't': type, 'd': days, 'p': param, 's': startMs, 'x': status};
  factory _Challenge.fromJson(Map<String, dynamic> j) => _Challenge(j['id'] as String, j['t'] as String, (j['d'] as num).toInt(),
      (j['p'] as num).toInt(), (j['s'] as num).toInt(), j['x'] as String);

  String get name => switch (type) {
        'social' => "No social media for $days hours",
        'bed' => "Phone away from ${_hour(param)} for $days nights",
        _ => "Under $param hours of screen time for $days days",
      };

  String get badge => switch (type) {
        'social' => "Social Detox",
        'bed' => "Night Owl Tamer",
        _ => "Screen Saver",
      };
}

const _socialPkgs = {
  'com.instagram.android', 'com.facebook.katana', 'com.facebook.lite', 'com.twitter.android', 'com.snapchat.android',
  'com.zhiliaoapp.musically', 'com.ss.android.ugc.trill', 'com.reddit.frontpage', 'com.pinterest',
  'com.linkedin.android', 'com.instagram.barcelona', 'com.tumblr', 'com.discord', 'in.mohalla.sharechat',
  'com.instagram.lite',
};

class DetoxScreen extends StatefulWidget {
  const DetoxScreen({super.key});

  @override
  State<DetoxScreen> createState() => _DetoxState();
}

class _DetoxState extends State<DetoxScreen> with _Look {
  List<_Challenge> _list = [];
  List<String> _badges = [];
  final Map<String, List<String>> _days = {}; // id -> ok / fail / pending for each day
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('detox_list', jsonEncode(_list.map((e) => e.toJson()).toList()));
    await p.setStringList('detox_badges', _badges);
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    try {
      _list = (jsonDecode(p.getString('detox_list') ?? '[]') as List)
          .map((e) => _Challenge.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      _list = [];
    }
    _badges = p.getStringList('detox_badges') ?? [];
    await _refresh();
  }

  Future<Map<String, int>> _usage(int from, int to) async {
    try {
      final m = jsonDecode(await _channel.invokeMethod<String>('getWindowUsage', {'start': from, 'end': to}) ?? '{}') as Map;
      return m.map((k, v) => MapEntry(k as String, ((v as Map)['secs'] as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  Future<void> _refresh() async {
    final now = DateTime.now();
    for (final c in _list.where((c) => c.status == 'active')) {
      final start = DateTime.fromMillisecondsSinceEpoch(c.startMs);
      final res = <String>[];
      if (c.type == 'social') {
        final end = start.add(Duration(hours: c.days));
        final u = await _usage(c.startMs, end.millisecondsSinceEpoch);
        final secs = u.entries.where((e) => _socialPkgs.contains(e.key)).fold(0, (a, e) => a + e.value);
        res.add(secs >= 30 ? 'fail' : (now.isAfter(end) ? 'ok' : 'pending'));
      } else {
        for (var k = 0; k < c.days; k++) {
          final day = DateTime(start.year, start.month, start.day + k);
          final from = c.type == 'bed' ? DateTime(day.year, day.month, day.day, c.param) : day;
          final to = c.type == 'bed' ? DateTime(day.year, day.month, day.day + 1, 6) : DateTime(day.year, day.month, day.day + 1);
          if (now.isBefore(from)) {
            res.add('pending');
            continue;
          }
          final u = await _usage(from.millisecondsSinceEpoch, to.millisecondsSinceEpoch);
          final secs = u.values.fold(0, (a, b) => a + b);
          final over = c.type == 'bed' ? secs >= 60 : secs > c.param * 3600;
          res.add(over ? 'fail' : (now.isAfter(to) ? 'ok' : 'pending'));
        }
      }
      _days[c.id] = res;
      if (res.contains('fail')) {
        c.status = 'failed';
      } else if (res.every((r) => r == 'ok')) {
        c.status = 'done';
        if (!_badges.contains(c.badge)) _badges.add(c.badge);
      }
    }
    await _save();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _start() async {
    var type = 'social';
    var days = 4, param = 22;
    final c = await showModalBottomSheet<_Challenge>(
      context: context,
      backgroundColor: card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        List<int> dayOpts() => type == 'social' ? [2, 4, 8, 24] : [3, 5, 7];
        if (!dayOpts().contains(days)) days = dayOpts().first;
        Widget pick(String label, int value, List<int> opts, String Function(int) fmt, void Function(int) on) => Row(children: [
              Expanded(child: Text(label, style: TextStyle(color: text1, fontSize: 14))),
              DropdownButton<int>(
                value: value,
                dropdownColor: card,
                underline: const SizedBox(),
                style: TextStyle(color: cyan, fontWeight: FontWeight.w600),
                items: [for (final o in opts) DropdownMenuItem(value: o, child: Text(fmt(o)))],
                onChanged: (v) => set(() => on(v!)),
              ),
            ]);
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text("Start a challenge", style: TextStyle(color: text1, fontSize: 17, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            for (final t in const [
              ('social', 'Social media break', 'Stay off social apps for a set time'),
              ('bed', 'Phone away before bed', 'No phone use from a bedtime hour until morning'),
              ('screen', 'Screen time goal', 'Stay under a daily limit'),
            ])
              RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                activeColor: cyan,
                value: t.$1,
                groupValue: type,
                onChanged: (v) => set(() {
                  type = v!;
                  param = type == 'screen' ? 3 : 22;
                }),
                title: Text(t.$2, style: TextStyle(color: text1, fontSize: 14)),
                subtitle: Text(t.$3, style: TextStyle(color: text2, fontSize: 12)),
              ),
            const Divider(),
            pick(type == 'social' ? "Duration" : (type == 'bed' ? "Nights" : "Days"), days, dayOpts(),
                (v) => type == 'social' ? "$v hours" : "$v", (v) => days = v),
            if (type == 'bed') pick("Phone away from", param, const [21, 22, 23], _hour, (v) => param = v),
            if (type == 'screen') pick("Daily limit", param, const [1, 2, 3, 4, 5], (v) => "$v hours", (v) => param = v),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: cyan, foregroundColor: Colors.black),
                onPressed: () {
                  final now = DateTime.now();
                  // A night challenge started after its hour begins tomorrow.
                  var startMs = now.millisecondsSinceEpoch;
                  if (type == 'bed' && now.hour >= param) {
                    startMs = DateTime(now.year, now.month, now.day + 1).millisecondsSinceEpoch;
                  } else if (type != 'social') {
                    startMs = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
                  }
                  Navigator.pop(ctx, _Challenge("${now.millisecondsSinceEpoch}", type, days, param, startMs));
                },
                child: const Text("Start"),
              ),
            ),
          ]),
        );
      }),
    );
    if (c == null) return;
    setState(() {
      _list.insert(0, c);
      _busy = true;
    });
    await _refresh();
  }

  Future<void> _remove(_Challenge c) async {
    setState(() => _list.remove(c));
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final active = _list.where((c) => c.status == 'active').toList();
    final past = _list.where((c) => c.status != 'active').toList();
    return page("Detox challenges", [
      if (_busy) const LinearProgressIndicator(),
      box(
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("Your badges", style: TextStyle(color: text1, fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          if (_badges.isEmpty)
            Text("Finish a challenge to earn your first badge.", style: TextStyle(color: text2, fontSize: 12))
          else
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final b in _badges)
                Chip(
                  avatar: const Icon(Icons.emoji_events_rounded, color: Colors.amber, size: 18),
                  label: Text(b, style: TextStyle(color: text1, fontSize: 12)),
                  backgroundColor: bg,
                  side: BorderSide(color: line),
                ),
            ]),
        ]),
      ),
      SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(backgroundColor: cyan, foregroundColor: Colors.black, padding: const EdgeInsets.symmetric(vertical: 14)),
          onPressed: _start,
          icon: const Icon(Icons.add_rounded),
          label: const Text("Start a challenge"),
        ),
      ),
      const SizedBox(height: 16),
      if (active.isNotEmpty) title("Active"),
      for (final c in active) _tile(c),
      if (past.isNotEmpty) title("Finished"),
      for (final c in past) _tile(c),
      if (_list.isEmpty && !_busy) Text("No challenges yet.", style: TextStyle(color: text2)),
    ]);
  }

  Widget _tile(_Challenge c) {
    final res = _days[c.id] ?? [];
    final failed = c.status == 'failed', done = c.status == 'done';
    final color = failed ? Colors.redAccent : (done ? Colors.greenAccent : cyan);
    return box(
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(c.name, style: TextStyle(color: text1, fontSize: 14, fontWeight: FontWeight.w600))),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, color: text2, size: 18),
            onPressed: () => _remove(c),
          ),
        ]),
        const SizedBox(height: 6),
        if (c.type == 'social')
          LinearProgressIndicator(
            value: done ? 1 : ((DateTime.now().millisecondsSinceEpoch - c.startMs) / (c.days * 3600000)).clamp(0.0, 1.0),
            color: color,
            backgroundColor: line,
          )
        else
          Row(children: [
            for (var i = 0; i < c.days; i++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(
                  i < res.length && res[i] == 'ok'
                      ? Icons.check_circle_rounded
                      : (i < res.length && res[i] == 'fail' ? Icons.cancel_rounded : Icons.radio_button_unchecked_rounded),
                  color: i < res.length && res[i] == 'ok' ? Colors.greenAccent : (i < res.length && res[i] == 'fail' ? Colors.redAccent : text2),
                  size: 20,
                ),
              ),
          ]),
        const SizedBox(height: 8),
        Text(
          failed
              ? (c.type == 'social' ? "You used a social app. Start again when you're ready." : "A day missed the goal. Start again when you're ready.")
              : (done ? "Completed. Badge earned: ${c.badge}" : "In progress. Keep going."),
          style: TextStyle(color: color, fontSize: 12),
        ),
      ]),
      border: done ? Colors.greenAccent.withOpacity(0.5) : null,
    );
  }
}
