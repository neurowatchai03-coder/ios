import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'theme_manager.dart';
import 'wellness_store.dart';

class _Task {
  String title;
  int minutes;
  int? start; // preferred start, minutes after midnight; null = any time
  _Task(this.title, this.minutes, [this.start]);

  Map<String, dynamic> toJson() => {'t': title, 'm': minutes, 's': start};
  factory _Task.fromJson(Map<String, dynamic> j) =>
      _Task(j['t'] as String, (j['m'] as num).toInt(), (j['s'] as num?)?.toInt());
}

enum _Status { pending, done, missed }

class _Slot {
  int start;
  int end;
  String title;
  String type;
  String task; // the user's task this block belongs to, or "" for meals, breaks and sleep
  _Status status;
  _Slot(this.start, this.end, this.title, this.type, {this.task = "", this.status = _Status.pending});

  Map<String, dynamic> toJson() => {'s': start, 'e': end, 't': title, 'y': type, 'k': task, 'x': status.index};
  factory _Slot.fromJson(Map<String, dynamic> j) => _Slot((j['s'] as num).toInt(), (j['e'] as num).toInt(),
      j['t'] as String, j['y'] as String,
      task: j['k'] as String? ?? "", status: _Status.values[(j['x'] as num).toInt()]);
}

/// AI personal routine generator: enter tasks, get a timetable for today,
/// tick blocks off and ask the AI to reschedule what was missed.
class RoutineView extends StatefulWidget {
  /// Plain-text summary of today's phone usage, given to the AI.
  final String usageContext;

  const RoutineView({super.key, this.usageContext = ""});

  @override
  State<RoutineView> createState() => _RoutineViewState();
}

class _RoutineViewState extends State<RoutineView> with WidgetsBindingObserver {
  static const int _maxPerDay = 3;

  bool _loading = true;
  bool _busy = false;
  bool _editing = false;
  String _error = "";
  String _notice = "";

  List<_Task> _tasks = [];
  int _wake = 6 * 60 + 30;
  int _sleep = 22 * 60 + 45;
  bool _lessSocial = true;
  List<_Slot> _slots = [];
  int _uses = 0;
  String _day = "";

  bool _isDark() => Theme.of(context).brightness == Brightness.dark;
  Color get _bg => _isDark() ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _bgDeep => _isDark() ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _cyan => _isDark() ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _text => _isDark() ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _text2 => _isDark() ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _border => _isDark() ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  int get _left => (_maxPerDay - _uses).clamp(0, _maxPerDay);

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
    // A new day starts with a fresh routine and a fresh limit.
    if (state == AppLifecycleState.resumed && _day != WellnessStore.dateKey(DateTime.now())) _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final day = WellnessStore.dateKey(DateTime.now());
    List<T> read<T>(String key, T Function(Map<String, dynamic>) from) {
      try {
        final raw = p.getString(key);
        if (raw == null) return [];
        return (jsonDecode(raw) as List).map((e) => from(Map<String, dynamic>.from(e as Map))).toList();
      } catch (_) {
        return [];
      }
    }

    if (!mounted) return;
    setState(() {
      _day = day;
      _tasks = read('routine_tasks', _Task.fromJson);
      _slots = read('routine_slots_$day', _Slot.fromJson);
      _wake = p.getInt('routine_wake') ?? _wake;
      _sleep = p.getInt('routine_sleep') ?? _sleep;
      _lessSocial = p.getBool('routine_less_social') ?? true;
      _uses = p.getInt('routine_uses_$day') ?? 0;
      _loading = false;
    });
  }

  Future<void> _saveSetup() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('routine_tasks', jsonEncode(_tasks.map((t) => t.toJson()).toList()));
    await p.setInt('routine_wake', _wake);
    await p.setInt('routine_sleep', _sleep);
    await p.setBool('routine_less_social', _lessSocial);
  }

  Future<void> _saveSlots() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('routine_slots_$_day', jsonEncode(_slots.map((s) => s.toJson()).toList()));
  }

  // ── Time helpers ──────────────────────────────────────────────────────────

  String _fmt(int mins) {
    final h = (mins ~/ 60) % 24, m = mins % 60;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return "$h12:${m.toString().padLeft(2, '0')} ${h < 12 ? 'AM' : 'PM'}";
  }

  String _hhmm(int mins) => "${((mins ~/ 60) % 24).toString().padLeft(2, '0')}:${(mins % 60).toString().padLeft(2, '0')}";

  String _dur(int m) {
    if (m < 60) return "$m min";
    return m % 60 == 0 ? "${m ~/ 60}h" : "${m ~/ 60}h ${m % 60}m";
  }

  /// Sort key, so blocks after midnight come at the end of the day.
  int _order(int mins) => mins < _wake - 60 ? mins + 1440 : mins;

  // ── AI ────────────────────────────────────────────────────────────────────

  List<_Slot> _parse(String reply) {
    final from = reply.indexOf('['), to = reply.lastIndexOf(']');
    if (from < 0 || to <= from) throw const FormatException('no list');
    int time(Object? v) {
      final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch('$v'.trim());
      if (m == null) throw const FormatException('bad time');
      final h = int.parse(m[1]!), min = int.parse(m[2]!);
      if (h > 24 || min > 59) throw const FormatException('bad time');
      return (h % 24) * 60 + min;
    }

    final out = (jsonDecode(reply.substring(from, to + 1)) as List).map((e) {
      final j = e as Map;
      final title = '${j['title'] ?? ''}'.trim();
      if (title.isEmpty) throw const FormatException('no title');
      return _Slot(time(j['start']), time(j['end']), title, '${j['type'] ?? 'personal'}', task: '${j['task'] ?? ''}'.trim());
    }).toList();
    if (out.isEmpty) throw const FormatException('empty');
    return out;
  }

  Future<String> _facts() async {
    final sessions = await WellnessStore.sessionsFor(DateTime.now());
    final goals = await WellnessStore.goalsFor(DateTime.now());
    final tasks = _tasks
        .map((t) => "- ${t.title}: ${t.minutes} minutes, ${t.start == null ? 'any time' : 'preferably from ${_hhmm(t.start!)}'}")
        .join("\n");
    return '''
Wake up: ${_hhmm(_wake)}. Sleep: ${_hhmm(_sleep)}.
Tasks:
$tasks
Open goals: ${goals.where((g) => !g.done).map((g) => g.title).join(', ')}
Focus sessions completed today: $sessions
Phone usage today: ${widget.usageContext.isEmpty ? 'not available' : widget.usageContext}
Wants to reduce social media: ${_lessSocial ? 'yes' : 'no'}''';
  }

  static const _format = '''
Reply with ONLY a JSON array, no other text. Each item is:
{"start":"HH:MM","end":"HH:MM","title":"short name","type":"work|study|exercise|break|personal|focus|sleep","task":"exact task name, or empty"}
Use 24-hour times. Blocks must not overlap and must follow each other without gaps. Use at most 20 blocks.''';

  String get _rules => '''
STRICT RULES:
- The ONLY activities allowed are the user's tasks: ${_tasks.map((t) => '"${t.title}"').join(', ')}.
- Never add study, work, exercise or any other task the user did not list.
- Besides the tasks you may add only: wake-up routine, meals, short breaks, personal time, a wind-down and sleep.
- Every block of type work, study, focus or exercise must set "task" to exactly one task name above. All other blocks leave "task" empty.
- Each task's blocks must add up to its duration. Split tasks longer than 2 hours into blocks with a break between.
- Respect preferred start times. Plan from the wake time to the sleep time. Sleep is the last block.''';

  // ── Checks ────────────────────────────────────────────────────────────────

  static final _studyRe = RegExp(r'\b(study|studying|homework|revis\w*|exam\w*|learn\w*|lecture|class(es)?|course)\b', caseSensitive: false);
  static final _workRe = RegExp(r'\b(office|work|working|meeting|job|project|coding)\b', caseSensitive: false);
  static final _exerciseRe = RegExp(r'\b(exercise|workout|gym|yoga|run|running|jog\w*|sports?|training)\b', caseSensitive: false);

  bool _userHas(RegExp re) => _tasks.any((t) => re.hasMatch(t.title));

  int _len(_Slot s) => (s.end <= s.start ? s.end + 1440 : s.end) - s.start;

  /// True when a block mentions an activity the user never asked for.
  bool _invented(_Slot s) {
    for (final re in [_studyRe, _workRe, _exerciseRe]) {
      if (re.hasMatch(s.title) && !_userHas(re)) return true;
    }
    return false;
  }

  /// True when a task block doesn't belong to one of the user's tasks.
  bool _unknownTask(_Slot s) {
    final names = _tasks.map((t) => t.title.toLowerCase()).toSet();
    if (s.task.isNotEmpty) return !names.contains(s.task.toLowerCase());
    return const {'work', 'study', 'focus', 'exercise'}.contains(s.type);
  }

  List<String> _problems(List<_Slot> slots) {
    final out = <String>[];
    final sorted = [...slots]..sort((a, b) => _order(a.start).compareTo(_order(b.start)));
    final sleepAt = _sleep <= _wake ? _sleep + 1440 : _sleep;
    for (final s in sorted) {
      if (_invented(s)) out.add('"${s.title}" is an activity the user did not ask for. Remove it.');
      if (_unknownTask(s)) out.add('"${s.title}" must belong to one of the user\'s tasks.');
      if (s.type != 'sleep' && s.end <= s.start) out.add('"${s.title}" ends before it starts.');
      if (s.type != 'sleep' && (_order(s.start) < _wake - 5 || _order(s.end) > sleepAt + 5)) {
        out.add('"${s.title}" is outside the waking hours.');
      }
    }
    for (var i = 1; i < sorted.length; i++) {
      final prev = sorted[i - 1];
      if (prev.type != 'sleep' && _order(prev.start) + _len(prev) > _order(sorted[i].start) + 1) {
        out.add('"${prev.title}" overlaps "${sorted[i].title}".');
      }
    }
    if (!slots.any((s) => s.type == 'sleep')) out.add('There is no sleep block.');
    for (final t in _tasks) {
      final total = slots.where((s) => s.task.toLowerCase() == t.title.toLowerCase()).fold(0, (a, s) => a + _len(s));
      if (total < t.minutes * 0.9) out.add('"${t.title}" needs ${t.minutes} minutes but only has $total.');
      if (total > t.minutes * 1.3) out.add('"${t.title}" has $total minutes but should have ${t.minutes}.');
    }
    return out;
  }

  // ── Fallback planner (no AI) ───────────────────────────────────────────────

  /// Used when the AI's plan keeps failing the checks. Always follows the rules.
  (List<_Slot>, List<String>) _localPlan() {
    final sleepAt = _sleep <= _wake ? _sleep + 1440 : _sleep;
    final slots = <_Slot>[];
    final busy = <List<int>>[];
    final skipped = <String>[];

    void put(int start, int len, String title, String type, [String task = ""]) {
      slots.add(_Slot(start % 1440, (start + len) % 1440, title, type, task: task));
      busy.add([start, start + len]);
    }

    int? gap(int from, int len, int limit) {
      var t = from;
      while (t + len <= limit) {
        final c = busy.where((b) => t < b[1] && t + len > b[0]).toList();
        if (c.isEmpty) return t;
        t = c.map((b) => b[1]).reduce((a, b) => a > b ? a : b);
      }
      return null;
    }

    put(_wake, 30, "Wake up and get ready", 'personal');
    put(_wake + 30, 30, "Breakfast", 'break');
    put(sleepAt - 45, 45, "Wind down, no screens", 'personal');
    put(sleepAt, (_wake + 1440 - sleepAt).clamp(60, 720), "Sleep", 'sleep');
    for (final meal in [(13 * 60, "Lunch"), (20 * 60, "Dinner")]) {
      final at = gap(meal.$1, 45, sleepAt - 45);
      if (at != null && at - meal.$1 < 120) put(at, 45, meal.$2, 'break');
    }

    final limit = sleepAt - 45;
    final ordered = [..._tasks.where((t) => t.start != null), ..._tasks.where((t) => t.start == null)];
    for (final t in ordered) {
      var left = t.minutes;
      var first = true;
      var cursor = _wake + 60;
      while (left > 0) {
        final chunk = left > 90 ? 90 : left;
        final from = (first && t.start != null) ? t.start! : cursor;
        final at = gap(from, chunk, limit);
        if (at == null) {
          skipped.add("${t.title} (${left} min)");
          break;
        }
        put(at, chunk, chunk == t.minutes ? t.title : "${t.title}, part ${((t.minutes - left) ~/ 90) + 1}", _typeFor(t.title), t.title);
        left -= chunk;
        first = false;
        cursor = at + chunk;
        if (left > 0) {
          final b = gap(cursor, 15, limit);
          if (b != null) {
            put(b, 15, "Short break", 'break');
            cursor = b + 15;
          }
        }
      }
    }
    if (_lessSocial) {
      final at = gap(19 * 60, 30, limit);
      if (at != null) put(at, 30, "Social media, 30 min max", 'personal');
    }
    slots.sort((a, b) => _order(a.start).compareTo(_order(b.start)));
    return (slots, skipped);
  }

  String _typeFor(String title) {
    if (_studyRe.hasMatch(title)) return 'study';
    if (_exerciseRe.hasMatch(title)) return 'exercise';
    return 'work';
  }

  // ── Asking the AI ─────────────────────────────────────────────────────────

  Future<List<_Slot>> _callAi(String prompt) async {
    final reply = await AiService.generate(prompt, temperature: 0.3, maxTokens: 1500, timeout: const Duration(seconds: 45));
    return _parse(reply);
  }

  Future<void> _countUse() async {
    final p = await SharedPreferences.getInstance();
    _uses += 1;
    await p.setInt('routine_uses_$_day', _uses);
  }

  void _fail(String msg) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = msg;
    });
  }

  Future<void> _generate() async {
    if (_busy || _left == 0) return;
    if (_tasks.isEmpty) {
      setState(() => _error = "Add at least one task first.");
      return;
    }
    if (_slots.any((s) => s.status != _Status.pending)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _bg,
          title: Text("Replace today's routine?", style: TextStyle(color: _text, fontSize: 17)),
          content: Text("Your done and missed marks will be cleared.", style: TextStyle(color: _text2)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text("Cancel", style: TextStyle(color: _text2))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text("Replace", style: TextStyle(color: _cyan))),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() {
      _busy = true;
      _error = "";
      _notice = "";
    });

    final facts = await _facts();
    final base = '''
You plan a balanced daily timetable.
$facts
$_rules
Keep the hour before sleep free of screens. Add short breaks and meals.
$_format''';

    List<_Slot>? good;
    var feedback = "";
    var reachedAi = false;
    for (var attempt = 0; attempt < 2 && good == null; attempt++) {
      try {
        final slots = await _callAi(feedback.isEmpty ? base : "$base\n\nYour previous plan had these problems. Fix them all:\n$feedback");
        reachedAi = true;
        final problems = _problems(slots);
        if (problems.isEmpty) {
          good = slots;
        } else {
          feedback = problems.take(8).map((e) => "- $e").join("\n");
        }
      } catch (_) {
        feedback = "- The reply was not a valid JSON list. Reply with only the JSON array.";
      }
    }

    if (good != null) {
      await _countUse();
      _slots = good..sort((a, b) => _order(a.start).compareTo(_order(b.start)));
      _notice = "";
    } else if (_tasks.isNotEmpty) {
      // The AI couldn't produce a correct plan twice: build one that follows the rules.
      final (plan, skipped) = _localPlan();
      _slots = plan;
      _notice = (reachedAi ? "The AI plan didn't pass the checks, so this plan was built from your tasks directly. This didn't use up an AI plan." : "Couldn't reach the AI, so this plan was built from your tasks directly. This didn't use up an AI plan.") +
          (skipped.isEmpty ? "" : " Not enough time today for: ${skipped.join(', ')}.");
    }
    await _saveSlots();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _editing = false;
    });
  }

  Future<void> _adjust() async {
    if (_busy || _left == 0) return;
    if (!_slots.any((s) => s.status == _Status.missed)) {
      setState(() => _error = "Mark a block as missed first (tap it twice).");
      return;
    }
    setState(() {
      _busy = true;
      _error = "";
      _notice = "";
    });
    final n = TimeOfDay.now();
    final now = n.hour * 60 + n.minute;
    String line(_Slot s) => "${_hhmm(s.start)}-${_hhmm(s.end)} ${s.title}${s.task.isEmpty ? '' : ' (task: ${s.task})'}";
    final done = _slots.where((s) => s.status == _Status.done).toList();
    final missed = _slots.where((s) => s.status == _Status.missed).toList();
    final pending = _slots.where((s) => s.status == _Status.pending && _order(s.start) >= _order(now)).toList();
    final facts = await _facts();
    try {
      final fresh = await _callAi('''
You update the rest of today's timetable.
$facts
$_rules

Current time: ${_hhmm(now)}.
Already done (do not repeat): ${done.map(line).join('; ')}
Missed (fit these in again if there is time): ${missed.map(line).join('; ')}
Still planned: ${pending.map(line).join('; ')}

Return only blocks starting at or after the current time. Keep the sleep time.
$_format''');
      // Keep anything that follows the rules; drop invented or unknown activities.
      final valid = fresh.where((s) => !_invented(s) && !_unknownTask(s) && _order(s.start) >= _order(now)).toList();
      final dropped = fresh.length - valid.length;
      if (valid.isEmpty || !valid.any((s) => s.type == 'sleep')) {
        _fail("The AI's new plan wasn't usable. Try again. This didn't use up a try.");
        return;
      }
      final kept = _slots.where((s) => s.status == _Status.done || _order(s.start) < _order(now)).toList();
      _slots = [...kept, ...valid]..sort((a, b) => _order(a.start).compareTo(_order(b.start)));
      await _countUse();
      _notice = dropped > 0 ? "Left out $dropped block${dropped == 1 ? '' : 's'} that didn't match your tasks." : "";
      await _saveSlots();
      if (!mounted) return;
      setState(() => _busy = false);
    } catch (_) {
      _fail("Couldn't adjust your routine. Check your connection and try again. This didn't use up a try.");
    }
  }

  // ── Editing ───────────────────────────────────────────────────────────────

  Future<void> _pickTime(bool wake) async {
    final current = wake ? _wake : _sleep;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60));
    if (t == null) return;
    setState(() {
      if (wake) {
        _wake = t.hour * 60 + t.minute;
      } else {
        _sleep = t.hour * 60 + t.minute;
      }
    });
    _saveSetup();
  }

  Future<void> _editTask([int? index]) async {
    final old = index == null ? null : _tasks[index];
    final name = TextEditingController(text: old?.title ?? "");
    var minutes = old?.minutes ?? 30;
    var start = old?.start;
    var err = "";
    final durations = {15, 30, 45, 60, 90, 120, 180, 240, 300, 360, 480, minutes}.toList()..sort();

    final task = await showDialog<_Task>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: _bg,
          title: Text(old == null ? "Add task" : "Edit task", style: TextStyle(color: _text, fontSize: 17)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: name,
                autofocus: old == null,
                maxLength: 40,
                style: TextStyle(color: _text),
                decoration: InputDecoration(labelText: "Task", labelStyle: TextStyle(color: _text2), errorText: err.isEmpty ? null : err),
              ),
              Row(children: [
                Expanded(child: Text("Duration", style: TextStyle(color: _text2))),
                DropdownButton<int>(
                  value: minutes,
                  dropdownColor: _bg,
                  style: TextStyle(color: _text),
                  items: [for (final d in durations) DropdownMenuItem(value: d, child: Text(_dur(d)))],
                  onChanged: (v) => setD(() => minutes = v ?? minutes),
                ),
              ]),
              Row(children: [
                Expanded(child: Text("Preferred time", style: TextStyle(color: _text2))),
                TextButton(
                  onPressed: () async {
                    final t = await showTimePicker(
                      context: ctx,
                      initialTime: TimeOfDay(hour: (start ?? 540) ~/ 60, minute: (start ?? 540) % 60),
                    );
                    if (t != null) setD(() => start = t.hour * 60 + t.minute);
                  },
                  child: Text(start == null ? "Any time" : _fmt(start!), style: TextStyle(color: _cyan)),
                ),
                if (start != null)
                  IconButton(
                    tooltip: "Any time",
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setD(() => start = null),
                    icon: Icon(Icons.close_rounded, color: _text2, size: 18),
                  ),
              ]),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: TextStyle(color: _text2))),
            TextButton(
              onPressed: () {
                if (name.text.trim().isEmpty) {
                  setD(() => err = "Enter a task name");
                  return;
                }
                Navigator.pop(ctx, _Task(name.text.trim(), minutes, start));
              },
              child: Text("Save", style: TextStyle(color: _cyan, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
    if (task == null) return;
    setState(() {
      if (index == null) {
        _tasks.add(task);
      } else {
        _tasks[index] = task;
      }
      _error = "";
    });
    _saveSetup();
  }

  static const _types = {
    'work': 'Work',
    'study': 'Study',
    'focus': 'Focus',
    'exercise': 'Exercise',
    'break': 'Break',
    'personal': 'Personal',
    'sleep': 'Sleep',
  };

  void _sortSlots() => _slots.sort((a, b) => _order(a.start).compareTo(_order(b.start)));

  /// Edit a block, or add one when [slot] is null. Manual changes don't use an AI plan.
  Future<void> _editSlot([_Slot? slot]) async {
    final name = TextEditingController(text: slot?.title ?? "");
    var start = slot?.start ?? 9 * 60;
    var end = slot?.end ?? 10 * 60;
    var type = slot?.type ?? 'personal';
    if (!_types.containsKey(type)) type = 'personal';
    var err = "";

    Future<int?> pick(BuildContext ctx, int current) async {
      final t = await showTimePicker(context: ctx, initialTime: TimeOfDay(hour: (current ~/ 60) % 24, minute: current % 60));
      return t == null ? null : t.hour * 60 + t.minute;
    }

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: _bg,
          title: Text(slot == null ? "Add block" : "Edit block", style: TextStyle(color: _text, fontSize: 17)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: name,
                autofocus: slot == null,
                maxLength: 40,
                style: TextStyle(color: _text),
                decoration: InputDecoration(labelText: "Activity", labelStyle: TextStyle(color: _text2), errorText: err.isEmpty ? null : err),
              ),
              Row(children: [
                Expanded(child: Text("Starts", style: TextStyle(color: _text2))),
                TextButton(
                  onPressed: () async {
                    final v = await pick(ctx, start);
                    if (v != null) setD(() => start = v);
                  },
                  child: Text(_fmt(start), style: TextStyle(color: _cyan)),
                ),
              ]),
              Row(children: [
                Expanded(child: Text("Ends", style: TextStyle(color: _text2))),
                TextButton(
                  onPressed: () async {
                    final v = await pick(ctx, end);
                    if (v != null) setD(() => end = v);
                  },
                  child: Text(_fmt(end), style: TextStyle(color: _cyan)),
                ),
              ]),
              Row(children: [
                Expanded(child: Text("Type", style: TextStyle(color: _text2))),
                DropdownButton<String>(
                  value: type,
                  dropdownColor: _bg,
                  style: TextStyle(color: _text),
                  items: [for (final e in _types.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => setD(() => type = v ?? type),
                ),
              ]),
            ]),
          ),
          actionsAlignment: MainAxisAlignment.spaceBetween,
          actions: [
            if (slot != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'delete'),
                child: const Text("Delete", style: TextStyle(color: Colors.redAccent)),
              )
            else
              const SizedBox.shrink(),
            Row(mainAxisSize: MainAxisSize.min, children: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: TextStyle(color: _text2))),
              TextButton(
                onPressed: () {
                  if (name.text.trim().isEmpty) {
                    setD(() => err = "Enter an activity");
                    return;
                  }
                  if (end <= start && type != 'sleep') {
                    setD(() => err = "End time must be after the start time");
                    return;
                  }
                  Navigator.pop(ctx, 'save');
                },
                child: Text("Save", style: TextStyle(color: _cyan, fontWeight: FontWeight.w600)),
              ),
            ]),
          ],
        ),
      ),
    );
    if (action == null) return;
    setState(() {
      if (action == 'delete') {
        _slots.remove(slot);
      } else if (slot == null) {
        _slots.add(_Slot(start, end, name.text.trim(), type, task: _tasks.any((t) => t.title.toLowerCase() == name.text.trim().toLowerCase()) ? name.text.trim() : ""));
      } else {
        slot
          ..start = start
          ..end = end
          ..title = name.text.trim()
          ..type = type;
      }
      _sortSlots();
      _error = "";
    });
    _saveSlots();
  }

  // ── UI ────────────────────────────────────────────────────────────────────

  Widget _card({required Widget child, Color? border}) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: border ?? _border),
        ),
        child: child,
      );

  Widget _title(String t) => Text(t, style: TextStyle(color: _text, fontSize: 15, fontWeight: FontWeight.w600));

  Widget _mainButton(String label, IconData icon, VoidCallback? onTap) => SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: onTap,
          icon: _busy
              ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: _cyan))
              : Icon(icon, size: 18),
          label: Text(_busy ? "Planning your day..." : label, style: const TextStyle(fontWeight: FontWeight.w600)),
          style: ElevatedButton.styleFrom(
            backgroundColor: _cyan,
            foregroundColor: _bgDeep,
            elevation: 0,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );

  List<Widget> _footer() => [
        const SizedBox(height: 8),
        Center(
          child: Text(
            _left == 0 ? "You've used all $_maxPerDay AI plans today. Come back tomorrow." : "$_left of $_maxPerDay AI plans left today",
            style: TextStyle(color: _left == 0 ? Colors.orangeAccent : _text2, fontSize: 11),
          ),
        ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error, textAlign: TextAlign.center, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
          ),
      ];

  List<Widget> _setup() => [
        _card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _title("Your day"),
            const SizedBox(height: 6),
            Row(children: [
              for (final wake in [true, false])
                Expanded(
                  child: InkWell(
                    onTap: () => _pickTime(wake),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(wake ? "Wake up" : "Sleep", style: TextStyle(color: _text2, fontSize: 12)),
                        Text(_fmt(wake ? _wake : _sleep), style: TextStyle(color: _cyan, fontSize: 16)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ]),
        ),
        _card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _title("Tasks and preferred time"),
            const SizedBox(height: 4),
            if (_tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text("For example: study 3h, exercise 30 min, office work.", style: TextStyle(color: _text2, fontSize: 12)),
              ),
            for (var i = 0; i < _tasks.length; i++)
              Row(children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_tasks[i].title, style: TextStyle(color: _text, fontSize: 14)),
                      Text("${_dur(_tasks[i].minutes)} · ${_tasks[i].start == null ? 'Any time' : _fmt(_tasks[i].start!)}",
                          style: TextStyle(color: _text2, fontSize: 11)),
                    ]),
                  ),
                ),
                IconButton(
                  tooltip: "Edit",
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _editTask(i),
                  icon: Icon(Icons.edit_outlined, color: _text2, size: 20),
                ),
                IconButton(
                  tooltip: "Delete",
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    setState(() => _tasks.removeAt(i));
                    _saveSetup();
                  },
                  icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent, size: 20),
                ),
              ]),
            TextButton.icon(
              onPressed: () => _editTask(),
              icon: Icon(Icons.add_rounded, color: _cyan),
              label: Text("Add task", style: TextStyle(color: _cyan)),
            ),
          ]),
        ),
        _card(
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _title("Reduce social media"),
                Text("The plan limits your social media time", style: TextStyle(color: _text2, fontSize: 12)),
              ]),
            ),
            Switch(
              value: _lessSocial,
              activeColor: _cyan,
              onChanged: (v) {
                setState(() => _lessSocial = v);
                _saveSetup();
              },
            ),
          ]),
        ),
        _mainButton("Generate my routine", Icons.auto_awesome_rounded, _busy || _left == 0 ? null : _generate),
        if (_slots.isNotEmpty && !_busy)
          TextButton(
            onPressed: () => setState(() {
              _editing = false;
              _error = "";
            }),
            child: Text("Back to today's routine", style: TextStyle(color: _cyan)),
          ),
        ..._footer(),
      ];

  Color _typeColor(String type) => switch (type) {
        'study' || 'focus' => Colors.purpleAccent,
        'exercise' => Colors.greenAccent,
        'break' || 'personal' => Colors.orangeAccent,
        'sleep' => Colors.indigoAccent,
        _ => _cyan,
      };

  List<Widget> _plan() {
    final done = _slots.where((s) => s.status == _Status.done).length;
    return [
      _card(
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _title("Today's routine"),
              Text("$done of ${_slots.length} done. Tap a block for done or missed, the pencil to edit it.",
                  style: TextStyle(color: _text2, fontSize: 12)),
            ]),
          ),
          IconButton(
            tooltip: "Edit tasks",
            onPressed: () => setState(() {
              _editing = true;
              _error = "";
            }),
            icon: Icon(Icons.edit_outlined, color: _cyan),
          ),
        ]),
      ),
      if (_notice.isNotEmpty)
        _card(
          border: _cyan,
          child: Text(_notice, style: TextStyle(color: _text2, fontSize: 12, height: 1.5)),
        ),
      for (final s in _slots)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            SizedBox(width: 62, child: Text(_fmt(s.start), style: TextStyle(color: _text2, fontSize: 11))),
            Expanded(
              child: GestureDetector(
                onTap: _busy
                    ? null
                    : () {
                        setState(() {
                          s.status = _Status.values[(s.status.index + 1) % 3];
                          _error = "";
                        });
                        _saveSlots();
                      },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: s.status == _Status.missed ? Colors.redAccent.withOpacity(0.12) : _bg,
                      border: Border(left: BorderSide(color: _typeColor(s.type), width: 3)),
                    ),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(s.title,
                              style: TextStyle(
                                color: s.status == _Status.done ? _text2 : _text,
                                fontSize: 13,
                                decoration: s.status == _Status.done ? TextDecoration.lineThrough : null,
                              )),
                          Text("until ${_fmt(s.end)}", style: TextStyle(color: _text2, fontSize: 10)),
                        ]),
                      ),
                      InkWell(
                        onTap: () => _editSlot(s),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: Icon(Icons.edit_outlined, size: 18, color: _text2),
                        ),
                      ),
                      Icon(
                        switch (s.status) {
                          _Status.done => Icons.check_circle_rounded,
                          _Status.missed => Icons.cancel_rounded,
                          _Status.pending => Icons.radio_button_unchecked_rounded,
                        },
                        size: 20,
                        color: switch (s.status) {
                          _Status.done => Colors.greenAccent,
                          _Status.missed => Colors.redAccent,
                          _Status.pending => _text2,
                        },
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ]),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _editSlot(),
          icon: Icon(Icons.add_rounded, color: _cyan),
          label: Text("Add a block", style: TextStyle(color: _cyan)),
        ),
      ),
      const SizedBox(height: 4),
      _mainButton("Adjust routine", Icons.refresh_rounded, _busy || _left == 0 ? null : _adjust),
      ..._footer(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return Center(child: CircularProgressIndicator(color: _cyan));
    return ListView(
      padding: const EdgeInsets.all(16),
      children: (_editing || _slots.isEmpty) ? _setup() : _plan(),
    );
  }
}
