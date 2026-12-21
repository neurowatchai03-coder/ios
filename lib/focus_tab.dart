import 'safe_channel.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme_manager.dart';
import 'wellness_store.dart';

/// Focus tab: Pomodoro timer (25 min focus / 5 min break) and daily goals.
class FocusTab extends StatefulWidget {
  const FocusTab({super.key});

  @override
  State<FocusTab> createState() => _FocusTabState();
}

class _FocusTabState extends State<FocusTab> {
  static const _focusPresets = [15, 25, 30, 45, 60, 90];
  static const _breakPresets = [5, 10, 15];

  int _focusMins = 25;
  int _breakMins = 5;

  Duration get _focusLen => Duration(minutes: _focusMins);
  Duration get _breakLen => Duration(minutes: _breakMins);

  bool _isDark() => Theme.of(context).brightness == Brightness.dark;
  Color get _bg => _isDark() ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _bgDeep => _isDark() ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _cyan => _isDark() ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _text => _isDark() ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _text2 => _isDark() ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _border => _isDark() ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  bool _onBreak = false;
  bool _running = false;
  Duration _remaining = const Duration(minutes: 25);
  DateTime? _endAt;
  Timer? _ticker;
  int _sessions = 0;

  // ── Distraction tracking for the running focus session ─────────────────────
  static const _usageChannel = SafeChannel('com.example.untitled5/focusUsage');
  DateTime? _wallStart; // when this focus session began (wall clock)
  DateTime? _pauseStart;
  final List<List<DateTime>> _pauses = [];
  List<_AppSeg> _segs = [];
  List<List<DateTime>> _calls = []; // time on a call: never counted as a distraction
  Timer? _poll;
  List<Map<String, dynamic>> _log = [];
  final Set<int> _openLog = {}; // sessions (by start time) whose chart is expanded

  List<_AppSeg> _clipToActive(List<_AppSeg> raw, DateTime until, List<List<DateTime>> calls) {
    // Time spent paused doesn't count against the session.
    final paused = [
      ..._pauses.map((p) => [p[0], p[1]]),
      if (_pauseStart != null) [_pauseStart!, until],
      ...calls,
    ];
    final out = <_AppSeg>[];
    for (final s in raw) {
      var pieces = [[s.start, s.end]];
      for (final p in paused) {
        pieces = [
          for (final q in pieces)
            if (p[1].isBefore(q[0]) || p[0].isAfter(q[1]))
              q
            else ...[
              if (p[0].isAfter(q[0])) [q[0], p[0]],
              if (p[1].isBefore(q[1])) [p[1], q[1]],
            ]
        ];
      }
      for (final q in pieces) {
        if (q[1].difference(q[0]).inSeconds >= 3) out.add(_AppSeg(s.name, q[0], q[1]));
      }
    }
    return out;
  }

  Future<List<_AppSeg>> _fetchSegs(DateTime from, DateTime to) async {
    try {
      final raw = await _usageChannel.invokeMethod<String>('getSegments', {
        'start': from.millisecondsSinceEpoch,
        'end': to.millisecondsSinceEpoch,
      });
      return (jsonDecode(raw ?? '[]') as List).map((e) {
        final m = Map<String, dynamic>.from(e as Map);
        return _AppSeg(m['name'] as String, DateTime.fromMillisecondsSinceEpoch((m['start'] as num).toInt()),
            DateTime.fromMillisecondsSinceEpoch((m['end'] as num).toInt()));
      }).toList();
    } catch (_) {
      return [];
    }
  }

  List<List<DateTime>> _parseCalls(String? raw) {
    try {
      return (jsonDecode(raw ?? '[]') as List)
          .map((p) => [
                DateTime.fromMillisecondsSinceEpoch(((p as List)[0] as num).toInt()),
                DateTime.fromMillisecondsSinceEpoch((p[1] as num).toInt()),
              ])
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<List<DateTime>>> _fetchCalls() async {
    try {
      return _parseCalls(await _usageChannel.invokeMethod<String>('getCalls'));
    } catch (_) {
      return [];
    }
  }

  Future<void> _refreshSegs() async {
    final start = _wallStart;
    if (start == null || _onBreak) return;
    final now = DateTime.now();
    final calls = await _fetchCalls();
    final segs = _clipToActive(await _fetchSegs(start, now), now, calls);
    if (mounted && _wallStart == start) {
      setState(() {
        _segs = segs;
        _calls = calls;
      });
    }
  }

  void _clearSession() {
    if (_wallStart != null) {
      try {
        _usageChannel.invokeMethod('stopCallWatch');
      } catch (_) {}
    }
    _poll?.cancel();
    _wallStart = null;
    _pauseStart = null;
    _pauses.clear();
    _segs = [];
    _calls = [];
  }

  List<Goal> _goals = [];
  final _goalInput = TextEditingController();
  final DateTime _today = DateTime.now();

  Duration get _fullLen => _onBreak ? _breakLen : _focusLen;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _focusMins = prefs.getInt('focus_len_mins') ?? 25;
    _breakMins = prefs.getInt('break_len_mins') ?? 5;
    if (mounted && !_running) setState(() => _remaining = _fullLen);
    final s = await WellnessStore.sessionsFor(_today);
    final g = await WellnessStore.goalsFor(_today);
    final l = await WellnessStore.focusLog(_today);
    if (!mounted) return;
    setState(() {
      _sessions = s;
      _goals = g;
      _log = l;
      // The latest session is open by default.
      if (l.isNotEmpty) _openLog.add((l.last['start'] as num).toInt());
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _poll?.cancel();
    _goalInput.dispose();
    super.dispose();
  }

  void _start() {
    if (!_onBreak) {
      final now = DateTime.now();
      if (_wallStart == null) {
        _wallStart = now;
        _pauses.clear();
        _segs = [];
        _calls = [];
        try {
          _usageChannel.invokeMethod('startCallWatch');
        } catch (_) {}
      } else if (_pauseStart != null) {
        _pauses.add([_pauseStart!, now]);
        _pauseStart = null;
      }
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 8), (_) => _refreshSegs());
    }
    _endAt = DateTime.now().add(_remaining);
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    setState(() => _running = true);
  }

  void _pause() {
    _ticker?.cancel();
    if (!_onBreak && _wallStart != null) {
      _pauseStart = DateTime.now();
      _refreshSegs();
    }
    if (_endAt != null) _remaining = _endAt!.difference(DateTime.now());
    setState(() => _running = false);
  }

  void _reset({bool? toBreak}) {
    _ticker?.cancel();
    _clearSession();
    setState(() {
      _running = false;
      if (toBreak != null) _onBreak = toBreak;
      _remaining = _fullLen;
    });
  }

  Future<void> _tick() async {
    final left = _endAt!.difference(DateTime.now());
    if (left > Duration.zero) {
      setState(() => _remaining = left);
      return;
    }
    _ticker?.cancel();
    HapticFeedback.heavyImpact();
    String result = "";
    if (!_onBreak) {
      final n = await WellnessStore.addSession();
      final start = _wallStart;
      if (start != null) {
        final end = DateTime.now();
        final calls = _parseCalls(await _usageChannel.invokeMethod<String>('stopCallWatch'));
        final segs = _clipToActive(await _fetchSegs(start, end), end, calls);
        final entry = {
          'calls': calls.map((c) => [c[0].millisecondsSinceEpoch, c[1].millisecondsSinceEpoch]).toList(),
          'start': start.millisecondsSinceEpoch,
          'end': end.millisecondsSinceEpoch,
          'planned': _focusMins,
          'pauses': _pauses.map((p) => [p[0].millisecondsSinceEpoch, p[1].millisecondsSinceEpoch]).toList(),
          'apps': segs.map((x) => {'name': x.name, 'start': x.start.millisecondsSinceEpoch, 'end': x.end.millisecondsSinceEpoch}).toList(),
        };
        await WellnessStore.addFocusLog(entry);
        final lost = segs.fold<int>(0, (a, x) => a + x.end.difference(x.start).inSeconds);
        result = lost == 0 ? " No distractions." : " You used other apps for ${_dur(lost)}.";
        _log = [..._log, entry];
        _openLog
          ..clear()
          ..add(start.millisecondsSinceEpoch); // show the session that just finished
      }
      if (!mounted) return;
      setState(() => _sessions = n);
    }
    if (!mounted) return;
    final nextBreak = !_onBreak;
    _reset(toBreak: nextBreak);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(nextBreak ? "Focus session done.$result Take a $_breakMins minute break." : "Break over. Ready for the next session?"),
    ));
  }

  String _dur(int secs) {
    if (secs < 60) return "${secs}s";
    final m = secs ~/ 60, s = secs % 60;
    return s == 0 || m >= 10 ? "$m min" : "${m}m ${s}s";
  }

  String _clock(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return "$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}";
  }

  /// Colour-coded timeline of one session: green while the phone was left alone,
  /// red where another app was used, grey while paused.
  Widget _sessionChart({
    required DateTime start,
    required DateTime end,
    required int plannedMins,
    required List<_AppSeg> segs,
    required List<List<DateTime>> pauses,
    required List<List<DateTime>> calls,
    required bool live,
    DateTime? pausedSince,
  }) {
    final callSecs = calls.fold<int>(0, (a, c) => a + c[1].difference(c[0]).inSeconds);
    final lostSecs = segs.fold<int>(0, (a, x) => a + x.end.difference(x.start).inSeconds);
    final grouped = <String, int>{};
    for (final x in segs) {
      grouped[x.name] = (grouped[x.name] ?? 0) + x.end.difference(x.start).inSeconds;
    }
    final apps = grouped.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final clean = lostSecs == 0;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: (clean ? Colors.greenAccent : Colors.redAccent).withOpacity(0.15),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(clean ? (live ? "On track" : "Focused") : "Distracted ${_dur(lostSecs)}",
              style: TextStyle(color: clean ? Colors.greenAccent : Colors.redAccent, fontSize: 11, fontWeight: FontWeight.w600)),
        ),
        const Spacer(),
        Text("${_clock(start)} to ${live ? 'now' : _clock(end)}", style: TextStyle(color: _text2, fontSize: 11)),
      ]),
      const SizedBox(height: 12),
      SizedBox(
        height: 14,
        width: double.infinity,
        child: CustomPaint(
          painter: _TimelinePainter(
            start: start,
            end: end,
            plannedEnd: start.add(Duration(minutes: plannedMins)),
            segs: segs,
            pauses: [...pauses, if (pausedSince != null) [pausedSince, end]],
            calls: calls,
            track: _border,
            ok: Colors.greenAccent,
            bad: Colors.redAccent,
            paused: _text2.withOpacity(0.6),
            call: Colors.lightBlueAccent,
          ),
        ),
      ),
      const SizedBox(height: 6),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text("0 min", style: TextStyle(color: _text2, fontSize: 10)),
        Text("$plannedMins min", style: TextStyle(color: _text2, fontSize: 10)),
      ]),
      if (callSecs >= 3) ...[
        const SizedBox(height: 10),
        Row(children: [
          const Icon(Icons.call_rounded, color: Colors.lightBlueAccent, size: 14),
          const SizedBox(width: 8),
          Expanded(child: Text("On a call (not counted)", style: TextStyle(color: _text, fontSize: 13))),
          Text(_dur(callSecs), style: TextStyle(color: _text2, fontSize: 12)),
        ]),
      ],
      if (apps.isNotEmpty) ...[
        const SizedBox(height: 10),
        for (final a in apps)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              const Icon(Icons.circle, color: Colors.redAccent, size: 9),
              const SizedBox(width: 8),
              Expanded(child: Text(a.key, style: TextStyle(color: _text, fontSize: 13))),
              Text(_dur(a.value), style: TextStyle(color: _text2, fontSize: 12)),
            ]),
          ),
      ] else
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(live ? "No other app used so far. Keep going." : "You didn't open any other app.",
              style: TextStyle(color: _text2, fontSize: 12)),
        ),
    ]);
  }

  List<_AppSeg> _segsFromLog(Map<String, dynamic> e) => (e['apps'] as List).map((a) {
        final m = Map<String, dynamic>.from(a as Map);
        return _AppSeg(m['name'] as String, DateTime.fromMillisecondsSinceEpoch((m['start'] as num).toInt()),
            DateTime.fromMillisecondsSinceEpoch((m['end'] as num).toInt()));
      }).toList();

  List<List<DateTime>> _pausesFromLog(Map<String, dynamic> e) => (e['pauses'] as List)
      .map((p) => [
            DateTime.fromMillisecondsSinceEpoch(((p as List)[0] as num).toInt()),
            DateTime.fromMillisecondsSinceEpoch((p[1] as num).toInt()),
          ])
      .toList();

  /// One finished session: a header you tap to open or close its chart.
  Widget _sessionDropdown(Map<String, dynamic> e) {
    final startMs = (e['start'] as num).toInt();
    final start = DateTime.fromMillisecondsSinceEpoch(startMs);
    final end = DateTime.fromMillisecondsSinceEpoch((e['end'] as num).toInt());
    final planned = (e['planned'] as num).toInt();
    final segs = _segsFromLog(e);
    final lost = segs.fold<int>(0, (a, x) => a + x.end.difference(x.start).inSeconds);
    final open = _openLog.contains(startMs);
    final color = lost == 0 ? Colors.greenAccent : Colors.redAccent;

    return Container(
      decoration: BoxDecoration(
        color: _bgDeep.withOpacity(0.4),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _border),
      ),
      child: Column(children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() {
            if (open) {
              _openLog.remove(startMs);
            } else {
              _openLog.add(startMs);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(children: [
              Icon(Icons.circle, color: color, size: 10),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text("${_clock(start)} to ${_clock(end)}",
                      style: TextStyle(color: _text, fontSize: 13, fontWeight: FontWeight.w600)),
                  Text(lost == 0 ? "$planned min · Focused" : "$planned min · Distracted ${_dur(lost)}",
                      style: TextStyle(color: color, fontSize: 11)),
                ]),
              ),
              Icon(open ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: _text2),
            ]),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
            child: _sessionChart(
              start: start,
              end: end,
              plannedMins: planned,
              segs: segs,
              pauses: _pausesFromLog(e),
              calls: _callsFromLog(e),
              live: false,
            ),
          ),
      ]),
    );
  }

  List<List<DateTime>> _callsFromLog(Map<String, dynamic> e) => ((e['calls'] as List?) ?? [])
      .map((p) => [
            DateTime.fromMillisecondsSinceEpoch(((p as List)[0] as num).toInt()),
            DateTime.fromMillisecondsSinceEpoch((p[1] as num).toInt()),
          ])
      .toList();

  String _fmt(Duration d) {
    final s = d.inSeconds.clamp(0, 99999);
    return "${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}";
  }

  Future<void> _setLength({required bool focus, required int mins}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(focus ? 'focus_len_mins' : 'break_len_mins', mins);
    _ticker?.cancel();
    _clearSession();
    setState(() {
      if (focus) {
        _focusMins = mins;
      } else {
        _breakMins = mins;
      }
      _running = false;
      _remaining = _fullLen;
    });
  }

  Future<void> _pickCustom({required bool focus}) async {
    final c = TextEditingController(text: (focus ? _focusMins : _breakMins).toString());
    String err = "";
    final mins = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: _bg,
          title: Text(focus ? "Custom focus time" : "Custom break time",
              style: TextStyle(color: _text, fontSize: 17, fontWeight: FontWeight.w600)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: TextStyle(color: _text),
              decoration: InputDecoration(
                labelText: "Minutes",
                labelStyle: TextStyle(color: _text2),
                errorText: err.isEmpty ? null : err,
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _border)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _cyan, width: 2)),
              ),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: TextStyle(color: _text2))),
            TextButton(
              onPressed: () {
                final v = int.tryParse(c.text.trim());
                final max = focus ? 180 : 60;
                if (v == null || v < 1 || v > max) {
                  setD(() => err = "Enter 1 to $max minutes");
                  return;
                }
                Navigator.pop(ctx, v);
              },
              child: Text("Set", style: TextStyle(color: _cyan, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
    if (mins != null) await _setLength(focus: focus, mins: mins);
  }

  /// Chip that opens a dropdown of preset lengths plus a custom option.
  Widget _modeDropdown({required bool focus}) {
    final presets = focus ? _focusPresets : _breakPresets;
    final current = focus ? _focusMins : _breakMins;
    final active = focus ? !_onBreak : _onBreak;
    final isCustom = !presets.contains(current);
    const custom = -1, switchMode = -2;

    return PopupMenuButton<int>(
      enabled: !_running,
      tooltip: focus ? "Focus time" : "Break time",
      color: _bg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: _border)),
      offset: const Offset(0, 40),
      onSelected: (v) {
        if (v == switchMode) {
          _reset(toBreak: !focus);
        } else if (v == custom) {
          _pickCustom(focus: focus);
        } else {
          _setLength(focus: focus, mins: v);
        }
      },
      itemBuilder: (_) => [
        if (!active)
          PopupMenuItem(
            value: switchMode,
            child: Row(children: [
              Icon(Icons.swap_horiz_rounded, color: _cyan, size: 18),
              const SizedBox(width: 8),
              Text(focus ? "Switch to focus" : "Switch to break", style: TextStyle(color: _cyan)),
            ]),
          ),
        if (!active) const PopupMenuDivider(),
        for (final m in presets)
          PopupMenuItem(
            value: m,
            child: Row(children: [
              Expanded(child: Text("$m min", style: TextStyle(color: _text))),
              if (m == current) Icon(Icons.check_rounded, color: _cyan, size: 18),
            ]),
          ),
        PopupMenuItem(
          value: custom,
          child: Row(children: [
            Expanded(child: Text(isCustom ? "Custom ($current min)" : "Custom...", style: TextStyle(color: _text))),
            if (isCustom) Icon(Icons.check_rounded, color: _cyan, size: 18),
          ]),
        ),
      ],
      child: Opacity(
        opacity: _running && !active ? 0.5 : 1,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 7, 8, 7),
          decoration: BoxDecoration(
            color: active ? _cyan.withOpacity(0.15) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: active ? _cyan : _border),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text("${focus ? 'Focus' : 'Break'} $current",
                style: TextStyle(color: active ? _cyan : _text2, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down_rounded, color: active ? _cyan : _text2, size: 20),
          ]),
        ),
      ),
    );
  }

  void _deleteGoal(int i) {
    if (i < 0 || i >= _goals.length) return;
    final removed = _goals[i];
    setState(() => _goals.removeAt(i));
    _saveGoals();
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text("Goal deleted"),
      duration: const Duration(seconds: 10),
      persist: false,
      action: SnackBarAction(
        label: "Undo",
        onPressed: () {
          setState(() => _goals.insert(i.clamp(0, _goals.length), removed));
          _saveGoals();
        },
      ),
    ));
  }

  Future<void> _editGoal(int i) async {
    final c = TextEditingController(text: _goals[i].title);
    String err = "";
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: _bg,
          title: Text("Edit goal", style: TextStyle(color: _text, fontSize: 17, fontWeight: FontWeight.w600)),
          content: TextField(
            controller: c,
            autofocus: true,
            maxLength: 80,
            style: TextStyle(color: _text),
            decoration: InputDecoration(
              errorText: err.isEmpty ? null : err,
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _border)),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _cyan, width: 2)),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: TextStyle(color: _text2))),
            TextButton(
              onPressed: () {
                final v = c.text.trim();
                if (v.isEmpty) {
                  setD(() => err = "Goal can't be empty");
                  return;
                }
                Navigator.pop(ctx, v);
              },
              child: Text("Save", style: TextStyle(color: _cyan, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
    if (text != null && i < _goals.length) {
      setState(() => _goals[i].title = text);
      _saveGoals();
    }
  }

  Future<void> _saveGoals() => WellnessStore.saveGoals(_today, _goals);

  void _addGoal() {
    final t = _goalInput.text.trim();
    if (t.isEmpty) return;
    setState(() => _goals.add(Goal(t)));
    _goalInput.clear();
    _saveGoals();
  }

  Widget _card({required Widget child}) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: _bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _border),
        ),
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final progress = 1 - (_remaining.inMilliseconds / _fullLen.inMilliseconds).clamp(0.0, 1.0);
    final done = _goals.where((g) => g.done).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _card(
          child: Column(children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _modeDropdown(focus: true),
              const SizedBox(width: 8),
              _modeDropdown(focus: false),
            ]),
            const SizedBox(height: 18),
            SizedBox(
              width: 190,
              height: 190,
              child: Stack(alignment: Alignment.center, children: [
                SizedBox(
                  width: 190,
                  height: 190,
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 10,
                    backgroundColor: _border,
                    valueColor: AlwaysStoppedAnimation(_onBreak ? Colors.greenAccent : _cyan),
                    strokeCap: StrokeCap.round,
                  ),
                ),
                Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_fmt(_remaining),
                      style: TextStyle(color: _text, fontSize: 40, fontWeight: FontWeight.w600)),
                  Text(_onBreak ? "Break" : "Session ${(_sessions % WellnessStore.sessionTarget) + 1} of ${WellnessStore.sessionTarget}",
                      style: TextStyle(color: _text2, fontSize: 12)),
                ]),
              ]),
            ),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _reset(),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: _cyan),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text("Reset", style: TextStyle(color: _cyan, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: _running ? _pause : _start,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _cyan,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text(_running ? "Pause" : "Start",
                      style: TextStyle(color: _bgDeep, fontWeight: FontWeight.w600)),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Text("$_sessions focus session${_sessions == 1 ? '' : 's'} today",
                style: TextStyle(color: _text2, fontSize: 12)),
          ]),
        ),
        if (_wallStart != null && !_onBreak)
          _card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text("This session", style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              _sessionChart(
                start: _wallStart!,
                end: DateTime.now(),
                plannedMins: _focusMins,
                segs: _segs,
                pauses: _pauses,
                calls: _calls,
                pausedSince: _pauseStart,
                live: true,
              ),
            ]),
          ),
        if (_log.isNotEmpty)
          _card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text("Today's focus sessions", style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600)),
              for (final e in _log.reversed) ...[
                const SizedBox(height: 10),
                _sessionDropdown(e),
              ],
            ]),
          ),
        _card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text("Today's goals",
                      style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600)),
                  Text("$done of ${_goals.length} done", style: TextStyle(color: _text2, fontSize: 12)),
                ]),
              ),
              if (_goals.isNotEmpty)
                Text("${(done * 100 / _goals.length).round()}%",
                    style: TextStyle(color: _cyan, fontWeight: FontWeight.w600)),
            ]),
            if (_goals.isNotEmpty) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: done / _goals.length,
                  minHeight: 6,
                  backgroundColor: _border,
                  valueColor: AlwaysStoppedAnimation(_cyan),
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (_goals.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text("No goals yet. Add one below.", style: TextStyle(color: _text2, fontSize: 13)),
              ),
            for (var i = 0; i < _goals.length; i++)
              Dismissible(
                key: ValueKey("${_goals[i].title}_$i"),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 16),
                  child: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
                ),
                onDismissed: (_) => _deleteGoal(i),
                child: InkWell(
                  onTap: () {
                    setState(() => _goals[i].done = !_goals[i].done);
                    _saveGoals();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(children: [
                      Icon(_goals[i].done ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                          color: _cyan, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(_goals[i].title,
                            style: TextStyle(
                              color: _goals[i].done ? _text2 : _text,
                              fontSize: 14,
                              decoration: _goals[i].done ? TextDecoration.lineThrough : null,
                            )),
                      ),
                      IconButton(
                        tooltip: "Edit",
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _editGoal(i),
                        icon: Icon(Icons.edit_outlined, color: _text2, size: 20),
                      ),
                      IconButton(
                        tooltip: "Delete",
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _deleteGoal(i),
                        icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent, size: 20),
                      ),
                    ]),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _goalInput,
                  style: TextStyle(color: _text),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _addGoal(),
                  decoration: InputDecoration(
                    hintText: "Add a goal or task",
                    hintStyle: TextStyle(color: _text2),
                    filled: true,
                    fillColor: _bgDeep,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _border)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _cyan, width: 2)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _addGoal,
                style: IconButton.styleFrom(backgroundColor: _cyan, foregroundColor: _bgDeep),
                icon: const Icon(Icons.add_rounded),
              ),
            ]),
          ]),
        ),
      ]),
    );
  }
}


class _AppSeg {
  final String name;
  final DateTime start;
  final DateTime end;
  _AppSeg(this.name, this.start, this.end);
}

/// Draws the session as one line: green where nothing else was used, red where an
/// app was open, grey while paused, and a faint track for time still to come.
class _TimelinePainter extends CustomPainter {
  final DateTime start;
  final DateTime end;
  final DateTime plannedEnd;
  final List<_AppSeg> segs;
  final List<List<DateTime>> pauses;
  final List<List<DateTime>> calls;
  final Color track, ok, bad, paused, call;

  _TimelinePainter({
    required this.start,
    required this.end,
    required this.plannedEnd,
    required this.segs,
    required this.pauses,
    required this.calls,
    required this.track,
    required this.ok,
    required this.bad,
    required this.paused,
    required this.call,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final totalEnd = end.isAfter(plannedEnd) ? end : plannedEnd;
    final total = totalEnd.difference(start).inMilliseconds.toDouble();
    if (total <= 0) return;
    double x(DateTime t) => (t.difference(start).inMilliseconds / total).clamp(0.0, 1.0) * size.width;
    final y = size.height / 2;

    Paint line(Color c) => Paint()
      ..color = c
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(Offset(4, y), Offset(size.width - 4, y), line(track));
    final elapsedX = x(end).clamp(4.0, size.width - 4);
    canvas.drawLine(Offset(4, y), Offset(elapsedX, y), line(ok));
    for (final p in pauses) {
      canvas.drawLine(Offset(x(p[0]).clamp(4.0, size.width - 4), y), Offset(x(p[1]).clamp(4.0, size.width - 4), y), line(paused));
    }
    for (final c in calls) {
      canvas.drawLine(Offset(x(c[0]).clamp(4.0, size.width - 4), y), Offset(x(c[1]).clamp(4.0, size.width - 4), y), line(call));
    }
    for (final s in segs) {
      final a = x(s.start).clamp(4.0, size.width - 4);
      final b = x(s.end).clamp(4.0, size.width - 4);
      canvas.drawLine(Offset(a, y), Offset(b < a + 3 ? a + 3 : b, y), line(bad));
    }
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter old) => true;
}
