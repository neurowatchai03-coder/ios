import 'safe_channel.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ai_service.dart';
import 'theme_manager.dart';
import 'main.dart';
import 'wellness_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ── Theme-aware design tokens ───────────────────────────────────────────────

// ── UI Constants ────────────────────────────────────────────────────────────
double _cardPadding = 16;
double _cardBorderRadius = 18;
double _iconSize = 32;
double _spacing = 12;
double _iconBorderRadius = 6;

MethodChannel _channel = SafeChannel('com.example.untitled5/usage');

class _MidnightApp {
  final String packageName;
  final String name;
  final int mins;
  final Uint8List? icon;
  _MidnightApp({
    required this.packageName,
    required this.name,
    required this.mins,
    this.icon,
  });
}

class _OverusedApp {
  final String packageName;
  final String name;
  final int totalMins;
  final int limitMins;
  final int overMins;
  final List<String> usageTimes;
  final Uint8List? icon;
  _OverusedApp({
    required this.packageName,
    required this.name,
    required this.totalMins,
    required this.limitMins,
    required this.overMins,
    required this.usageTimes,
    this.icon,
  });
}

class SleepTimersTab extends StatefulWidget {
  /// Daily screen-time totals (minutes) keyed by yyyy-MM-dd, used for the weekly score.
  final Map<String, int> weeklyTotals;

  /// Plain-text summary of today's usage, used as context for the AI daily report.
  final String usageContext;

  SleepTimersTab({super.key, this.weeklyTotals = const {}, this.usageContext = ""});

  @override
  State<SleepTimersTab> createState() => _SleepTimersTabState();
}

class _SleepTimersTabState extends State<SleepTimersTab> {
  bool _isDarkTheme = ThemeNotifier().isDarkTheme.value;

  Color get _bgDarkest =>
      _isDarkTheme ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _bgLighter =>
      _isDarkTheme ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _accentCyan =>
      _isDarkTheme ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _accentPurple =>
      _isDarkTheme ? Color(0xFF9D4EDD) : Color(0xFF7B2CBF);
  Color get _textPrimary =>
      _isDarkTheme ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _textSecondary =>
      _isDarkTheme ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _cardBg =>
      _isDarkTheme ? AppTheme.darkCardBackground : AppTheme.lightCardBackground;
  Color get _cardBorder =>
      _isDarkTheme ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  void _onThemeChanged() {
    if (!mounted) return;
    setState(() {
      _isDarkTheme = ThemeNotifier().isDarkTheme.value;
    });
  }

  // ── Midnight usage state ────────────────────────────────────────────────
  bool _midnightLoading = true;
  String _midnightError = '';
  int _midnightTotalMins = 0;
  WeeklyScore? _weeklyScore;
  bool _scoreLoaded = false;

  String _dailyReport = "";
  String _dailyReportTime = "";
  bool _reportBusy = false;
  String _reportError = "";

  String get _reportKey => 'ai_daily_report_${WellnessStore.dateKey(DateTime.now())}';

  Future<void> _loadSavedReport() async {
    final p = await SharedPreferences.getInstance();
    final text = p.getString(_reportKey) ?? "";
    final time = p.getString('${_reportKey}_time') ?? "";
    if (!mounted) return;
    setState(() {
      _dailyReport = text;
      _dailyReportTime = time;
    });
  }

  Future<void> _generateDailyReport() async {
    if (_reportBusy) return;
    setState(() {
      _reportBusy = true;
      _reportError = "";
    });
    try {
      final today = DateTime.now();
      final sessions = await WellnessStore.sessionsFor(today);
      final goals = await WellnessStore.goalsFor(today);
      final done = goals.where((g) => g.done).length;
      final (riskPts, riskLevel, riskWhy) = _riskInfo();
      final facts = <String>[
        widget.usageContext.isEmpty ? "usage today: not available" : "usage today: ${widget.usageContext}",
        "late-night screen time: ${_fmtMins(_midnightTotalMins)}",
        "risk level: $riskLevel ($riskPts/100)${riskWhy.isEmpty ? '' : ' because ' + riskWhy.join('; ')}",
        "focus sessions completed today: $sessions",
        "goals completed: $done of ${goals.length}",
        if (_weeklyScore != null) "weekly wellness score: ${_weeklyScore!.total}/100",
      ].join("\n");

      final prompt = """
You are a supportive digital wellbeing coach inside the ScreeBit app.
Write a short daily report for the user from these facts:
$facts

Rules:
1. Write 3 to 5 sentences of plain text.
2. Start with how the day went overall, then one thing they did well, then two specific, practical suggestions for tomorrow.
3. Mention real numbers and app names from the facts only. Do not invent data.
4. Do not include markdown, bullet points, asterisks, emojis, quotes, or headings.
5. Do not give medical advice.
""";
      final text = (await AiService.generate(prompt, maxTokens: 350)).trim();
      final now = TimeOfDay.now();
      final time = "${now.hourOfPeriod == 0 ? 12 : now.hourOfPeriod}:${now.minute.toString().padLeft(2, '0')} ${now.period == DayPeriod.am ? 'AM' : 'PM'}";
      final p = await SharedPreferences.getInstance();
      await p.setString(_reportKey, text);
      await p.setString('${_reportKey}_time', time);
      if (!mounted) return;
      setState(() {
        _dailyReport = text;
        _dailyReportTime = time;
        _reportBusy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _reportBusy = false;
        _reportError = "Couldn't create your report. Check your connection and try again.";
      });
    }
  }

  Widget _buildDailyReportCard() {
    return Container(
      padding: EdgeInsets.all(_cardPadding),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(_cardBorderRadius),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: _accentCyan.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
            child: Icon(Icons.auto_awesome_rounded, color: _accentCyan, size: 20),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text("AI daily report",
                  style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w600)),
              if (_dailyReportTime.isNotEmpty)
                Text("Updated $_dailyReportTime", style: TextStyle(color: _textSecondary, fontSize: 11)),
            ]),
          ),
          if (_dailyReport.isNotEmpty && !_reportBusy)
            IconButton(
              tooltip: "Refresh report",
              onPressed: _generateDailyReport,
              icon: Icon(Icons.refresh_rounded, color: _accentCyan),
            ),
        ]),
        SizedBox(height: 12),
        if (_reportBusy)
          Row(children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: _accentCyan)),
            SizedBox(width: 10),
            Text("Writing your report...", style: TextStyle(color: _textSecondary, fontSize: 13)),
          ])
        else if (_dailyReport.isNotEmpty)
          Text(_dailyReport, style: TextStyle(color: _textPrimary, fontSize: 13, height: 1.5))
        else
          Text("Get a short summary of your day with tips for tomorrow.",
              style: TextStyle(color: _textSecondary, fontSize: 13, height: 1.5)),
        if (_reportError.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(_reportError, style: TextStyle(color: Colors.redAccent, fontSize: 12)),
          ),
        if (_dailyReport.isEmpty && !_reportBusy) ...[
          SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _generateDailyReport,
              icon: Icon(Icons.auto_awesome_rounded, size: 18),
              label: Text("Generate report", style: TextStyle(fontWeight: FontWeight.w600)),
              style: ElevatedButton.styleFrom(
                backgroundColor: _accentCyan,
                foregroundColor: _bgDarkest,
                elevation: 0,
                padding: EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
        ],
      ]),
    );
  }

  Future<void> _loadWeeklyScore() async {
    final sc = await WellnessStore.weeklyScore(widget.weeklyTotals);
    if (!mounted) return;
    setState(() {
      _weeklyScore = sc;
      _scoreLoaded = true;
    });
  }

  @override
  void didUpdateWidget(covariant SleepTimersTab old) {
    super.didUpdateWidget(old);
    if (old.weeklyTotals.length != widget.weeklyTotals.length) _loadWeeklyScore();
  }

  /// 0 to 100 risk from late-night use, over-used apps and today's total screen time.
  (int, String, List<String>) _riskInfo() {
    var pts = 0;
    final why = <String>[];
    if (_midnightTotalMins >= 60) {
      pts += 40;
      why.add("Late-night use: ${_fmtMins(_midnightTotalMins)}");
    } else if (_midnightTotalMins > 0) {
      pts += 20;
      why.add("Some late-night use: ${_fmtMins(_midnightTotalMins)}");
    }
    if (_overusedApps.isNotEmpty) {
      pts += (_overusedApps.length * 15).clamp(0, 40);
      why.add("${_overusedApps.length} app${_overusedApps.length == 1 ? '' : 's'} used for long stretches");
    }
    final now = DateTime.now();
    final key = WellnessStore.dateKey(now);
    final today = widget.weeklyTotals[key] ?? 0;
    if (today >= 360) {
      pts += 20;
      why.add("Screen time over 6h today");
    } else if (today >= 240) {
      pts += 10;
      why.add("Screen time over 4h today");
    }
    pts = pts.clamp(0, 100);
    final level = pts >= 60 ? "High" : pts >= 30 ? "Moderate" : "Low";
    return (pts, level, why);
  }

  Widget _buildScoreCard() {
    final sc = _weeklyScore;
    final delta = (sc?.previousTotal != null) ? sc!.total - sc.previousTotal! : null;
    Widget bar(String label, int? v) => Padding(
          padding: EdgeInsets.only(top: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(label, style: TextStyle(color: _textSecondary, fontSize: 12))),
              Text(v == null ? "No data" : "$v", style: TextStyle(color: _textSecondary, fontSize: 12)),
            ]),
            SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (v ?? 0) / 100,
                minHeight: 6,
                backgroundColor: _cardBorder,
                valueColor: AlwaysStoppedAnimation(_accentCyan),
              ),
            ),
          ]),
        );

    return Container(
      padding: EdgeInsets.all(_cardPadding),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(_cardBorderRadius),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          SizedBox(
            width: 78,
            height: 78,
            child: Stack(alignment: Alignment.center, children: [
              SizedBox(
                width: 78,
                height: 78,
                child: CircularProgressIndicator(
                  value: (sc?.total ?? 0) / 100,
                  strokeWidth: 8,
                  backgroundColor: _cardBorder,
                  valueColor: AlwaysStoppedAnimation(_accentCyan),
                  strokeCap: StrokeCap.round,
                ),
              ),
              Text(sc == null ? "-" : "${sc.total}",
                  style: TextStyle(color: _textPrimary, fontSize: 22, fontWeight: FontWeight.w700)),
            ]),
          ),
          SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text("Weekly wellness score",
                  style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w600)),
              SizedBox(height: 2),
              Text(
                !_scoreLoaded
                    ? "Calculating..."
                    : sc == null
                        ? "Use the app for a day to see your score"
                        : delta == null
                            ? "Based on the last 7 days"
                            : delta == 0
                                ? "Same as last week"
                                : delta > 0
                                    ? "Up $delta from last week"
                                    : "Down ${-delta} from last week",
                style: TextStyle(color: _textSecondary, fontSize: 12),
              ),
            ]),
          ),
        ]),
        if (sc != null) ...[
          bar("Screen time", sc.screen),
          bar("Focus sessions", sc.focus),
          bar("Goal completion", sc.goals),
        ],
      ]),
    );
  }

  Widget _buildRiskCard() {
    final (pts, level, why) = _riskInfo();
    final color = pts >= 60 ? Colors.redAccent : pts >= 30 ? Colors.orangeAccent : Colors.greenAccent;
    return Container(
      padding: EdgeInsets.all(_cardPadding),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(_cardBorderRadius),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: color.withOpacity(0.15), borderRadius: BorderRadius.circular(10)),
            child: Icon(Icons.warning_amber_rounded, color: color, size: 20),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Text("Screen addiction risk: ${level.toLowerCase()}",
                style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w600)),
          ),
        ]),
        SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: pts / 100,
            minHeight: 6,
            backgroundColor: _cardBorder,
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
        SizedBox(height: 10),
        if (why.isEmpty)
          Text("No risk signals today. Keep it up.", style: TextStyle(color: _textSecondary, fontSize: 12))
        else
          for (final w in why)
            Padding(
              padding: EdgeInsets.only(bottom: 3),
              child: Text("• $w", style: TextStyle(color: _textSecondary, fontSize: 12, height: 1.4)),
            ),
      ]),
    );
  }
  String _sleepImpact = '—';
  String _windowLabel = '';
  List<_MidnightApp> _midnightApps = [];
  bool _aiLoading = false;
  String _aiAlert = '';

  // ── Overused apps state ────────────────────────────────────────────────
  bool _overusedLoading = true;
  String _overusedError = '';
  List<_OverusedApp> _overusedApps = [];
  bool _overusedAiLoading = false;
  String _overusedAiAlert = '';
  bool _showAllOverusedApps = false;

  // ── Icon cache ─────────────────────────────────────────────────────────
  final Map<String, Uint8List?> _iconCache = {};

  @override
  void initState() {
    super.initState();
    ThemeNotifier().isDarkTheme.addListener(_onThemeChanged);
    _loadMidnightUsage();
    _loadOverusedApps();
    _loadWeeklyScore();
    _loadSavedReport();
  }

  @override
  void dispose() {
    ThemeNotifier().isDarkTheme.removeListener(_onThemeChanged);
    super.dispose();
  }

  // ── Data loading ─────────────────────────────────────────────────────────

  Future<void> _loadMidnightUsage() async {
    setState(() {
      _midnightLoading = true;
      _midnightError = '';
    });
    try {
      final raw = await _channel.invokeMethod<String>('getPostMidnightUsage');
      if (raw == null) throw 'No data available';

      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (!_isValidMidnightData(json)) throw 'Invalid data format';

      final appsJson = Map<String, dynamic>.from(json['apps'] ?? {});
      final icons = Map<String, dynamic>.from(json['icons'] ?? {});
      final apps = <_MidnightApp>[];

      for (var entry in appsJson.entries) {
        final pkg = entry.key as String;
        final m = Map<String, dynamic>.from(entry.value as Map);
        final mins = (m['durationMins'] as num?)?.toInt() ?? 0;
        if (mins <= 0) continue;

        final iconBytes = await _getIconCached(pkg, icons);
        apps.add(_MidnightApp(
          packageName: pkg,
          name: m['displayName'] as String? ?? pkg,
          mins: mins,
          icon: iconBytes,
        ));
      }
      apps.sort((a, b) => b.mins.compareTo(a.mins));

      if (!mounted) return;
      setState(() {
        _midnightTotalMins = (json['totalMins'] as num?)?.toInt() ?? 0;
        _sleepImpact = json['sleepImpactStatus'] as String? ?? '—';
        _windowLabel = json['windowLabel'] as String? ?? '';
        _midnightApps = apps;
        _midnightLoading = false;
      });

      if (_midnightTotalMins > 0) _fetchAiAlert();
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _midnightError = _getErrorMessage(e.code);
          _midnightLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _midnightError = 'Could not load sleep window usage.';
          _midnightLoading = false;
        });
      }
    }
  }

  bool _isResponseComplete(String response) {
    if (response.isEmpty) return false;

    final incompleteSigns = [
      RegExp(r'\s+$'),
      RegExp(r'[,;:]\s*$'),
      RegExp(r'\.\.\.\s*$'),
      RegExp(r'\b(and|or|but)\s*$'),
      RegExp(r'[a-z]\s*$'),
    ];

    for (var pattern in incompleteSigns) {
      if (pattern.hasMatch(response)) {
        return false;
      }
    }

    final lastChar = response.trim().characters.last;
    return lastChar == '.' || lastChar == '!' || lastChar == '?';
  }

  Future<void> _fetchAiAlert() async {
    setState(() => _aiLoading = true);
    final appList = _midnightApps
        .take(3)
        .map((a) => '${a.name} (${_fmtMins(a.mins)})')
        .join(', ');

    try {
      final prompt = '''
The user was active on their phone late at night between 12:00 AM and 6:00 AM.
Total late-night screen time: ${_fmtMins(_midnightTotalMins)}
Specific apps used: $appList
Sleep impact level: $_sleepImpact

Generate a supportive but concerning wellness insight about their late-night app usage.

Rules:
1. Mention the specific apps they spent time on late at night ($appList).
2. Express genuine concern about how nighttime screen stimulation on these apps prevents deep, restorative sleep.
3. Offer one concrete, calming habit to help them put these apps away before bedtime.
4. Output EXACTLY 3 complete sentences.
5. Do not include markdown, bullet points, asterisks, emojis, quotes, or headings.
''';

      String text = await AiService.generate(prompt, temperature: 0.3, maxTokens: 160);

      int attempts = 0;
      while (!_isResponseComplete(text) && attempts < 2) {
        text = await AiService.generate(prompt, temperature: 0.3, maxTokens: 190);
        attempts++;
      }

      // Retries exhausted and it's STILL a cut-off sentence — never show half a
      // sentence to the user; fall back to the complete canned insight instead.
      if (!_isResponseComplete(text)) {
        throw 'AI response stayed incomplete after retries';
      }

      text = text.trim().replaceAll(RegExp(r'[•\-*\n"]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

      if (!mounted) return;
      setState(() {
        _aiAlert = text;
        _aiLoading = false;
      });
    } catch (_) {
      if (mounted) {
        final topAppNames = _midnightApps.isNotEmpty
            ? _midnightApps.take(2).map((a) => a.name).join(' and ')
            : 'your phone';
        setState(() {
          _aiAlert =
          'Staying active on $topAppNames after midnight stimulates your nervous system and delays essential melatonin production. Spending ${_fmtMins(_midnightTotalMins)} during restorative sleep hours can cause noticeable daytime fatigue and weakened focus tomorrow. Try disconnecting from these apps at least 45 minutes before going to bed to give your mind time to settle.';
          _aiLoading = false;
        });
      }
    }
  }

  Future<void> _loadOverusedApps() async {
    setState(() {
      _overusedLoading = true;
      _overusedError = '';
    });
    try {
      final raw = await _channel.invokeMethod<String>('getOverusedApps');
      if (raw == null) throw 'No data available';

      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (!_isValidOverusedData(json)) throw 'Invalid data format';

      final appsJson = (json['apps'] as List? ?? []);
      final icons = Map<String, dynamic>.from(json['icons'] ?? {});
      final apps = <_OverusedApp>[];

      const int dailyLimitMins = 180; // 3 hours limit

      for (var item in appsJson) {
        final m = Map<String, dynamic>.from(item as Map);
        final pkg = m['packageName'] as String? ?? '';
        int totalMins = (m['totalMins'] as num?)?.toInt() ??
            (m['durationMins'] as num?)?.toInt() ??
            0;

        if (totalMins == 0 && (m['overMins'] as num?) != null) {
          totalMins = dailyLimitMins + (m['overMins'] as num).toInt();
        }

        final usageTimesRaw = (m['usageTimes'] as List? ?? []);
        final usageTimes = usageTimesRaw.cast<String>().toList();

        // Count as overused if app usage is 3 hours or more (180+ mins)
        if (totalMins >= dailyLimitMins) {
          final overMins = totalMins - dailyLimitMins;
          final iconBytes = await _getIconCached(pkg, icons);
          apps.add(_OverusedApp(
            packageName: pkg,
            name: m['displayName'] as String? ?? pkg,
            totalMins: totalMins,
            limitMins: dailyLimitMins,
            overMins: overMins,
            usageTimes: usageTimes,
            icon: iconBytes,
          ));
        }
      }
      apps.sort((a, b) => b.totalMins.compareTo(a.totalMins));

      if (!mounted) return;
      setState(() {
        _overusedApps = apps;
        _overusedLoading = false;
      });

      if (_overusedApps.isNotEmpty) _fetchOverusedAiAlert();
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _overusedError = _getErrorMessage(e.code);
          _overusedLoading = false;
        });
      }
    } catch (e, stackTrace) {
      debugPrint('========== OVERUSED APPS ERROR ==========');
      debugPrint('Error: $e');
      debugPrint('StackTrace: $stackTrace');

      if (mounted) {
        setState(() {
          _overusedError = 'Could not load overused apps: $e';
          _overusedLoading = false;
        });
      }
    }
  }

  Future<void> _fetchOverusedAiAlert() async {
    setState(() => _overusedAiLoading = true);
    final appDetails = _overusedApps
        .take(3)
        .map((a) => '${a.name} (${_fmtMins(a.totalMins)})')
        .join(', ');
    final totalOver = _overusedApps.fold<int>(0, (sum, a) => sum + a.overMins);

    try {
      final prompt = '''
The user has spent more than 3 hours on specific apps today, crossing their healthy 3-hour daily threshold.
Overused apps (3+ hours each): $appDetails
Total excess screen time: ${_fmtMins(totalOver)}

Generate a helpful and direct digital wellness insight regarding these overused apps.

Rules:
1. Mention the specific apps by name and note that they exceeded the 3-hour daily limit ($appDetails).
2. Express concern about the impact prolonged screen time on these apps has on digital fatigue, eye strain, and daily productivity.
3. Give one concrete strategy to cap or break up time spent on these apps tomorrow.
4. Output EXACTLY 3 complete sentences.
5. Do not include markdown, bullet points, asterisks, emojis, quotes, or headings.
''';

      String text = await AiService.generate(prompt, temperature: 0.3, maxTokens: 160);

      int attempts = 0;
      while (!_isResponseComplete(text) && attempts < 2) {
        text = await AiService.generate(prompt, temperature: 0.3, maxTokens: 190);
        attempts++;
      }

      // Retries exhausted and it's STILL a cut-off sentence — never show half a
      // sentence to the user; fall back to the complete canned insight instead.
      if (!_isResponseComplete(text)) {
        throw 'AI response stayed incomplete after retries';
      }

      text = text.trim().replaceAll(RegExp(r'[•\-*\n"]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

      if (!mounted) return;
      setState(() {
        _overusedAiAlert = text;
        _overusedAiLoading = false;
      });
    } catch (_) {
      if (mounted) {
        final topNames = _overusedApps.isNotEmpty
            ? _overusedApps.take(2).map((a) => a.name).join(' and ')
            : 'selected apps';
        setState(() {
          _overusedAiAlert =
          'You have exceeded the 3-hour limit on $topNames today, spending substantial time immersed in high-stimulation screen activity. Accumulating this much screen time can lead to digital eye strain, posture fatigue, and reduced cognitive focus. Consider setting a strict 30-minute session cap tomorrow and scheduling a short offline break between uses.';
          _overusedAiLoading = false;
        });
      }
    }
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  String _fmtMins(int mins) {
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return "${m}m";
    return "${h}h ${m.toString().padLeft(2, '0')}m";
  }

  String _formatUsageTime(String time) {
    try {
      final parts = time.split(':');
      int hour = int.parse(parts[0]);
      final minute = int.parse(parts[1]);
      final period = hour >= 12 ? 'PM' : 'AM';
      if (hour > 12) hour -= 12;
      if (hour == 0) hour = 12;
      return "$hour:${minute.toString().padLeft(2, '0')} $period";
    } catch (_) {
      return time;
    }
  }

  String _getErrorMessage(String? code) {
    if (code == 'PERMISSION_DENIED') {
      return '📱 Grant Usage Access permission in Settings';
    } else if (code?.contains('timeout') ?? false) {
      return '⏱️ Request timed out, please try again';
    }
    return '❌ Error loading data';
  }

  bool _isValidMidnightData(Map<String, dynamic> json) {
    return json['apps'] != null &&
        json['totalMins'] != null &&
        json['sleepImpactStatus'] != null;
  }

  bool _isValidOverusedData(Map<String, dynamic> json) {
    return json['apps'] != null;
  }

  Future<Uint8List?> _decodeIcon(String b64) async {
    if (b64.isEmpty) return null;
    try {
      return base64Decode(b64);
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _getIconCached(String pkg, Map<String, dynamic> icons) async {
    if (_iconCache.containsKey(pkg)) return _iconCache[pkg];

    var b64 = icons[pkg] as String? ?? '';
    if (b64.isEmpty) b64 = icons[pkg.replaceAll('.', '_')] as String? ?? '';

    final icon = await _decodeIcon(b64);
    _iconCache[pkg] = icon;
    return icon;
  }

  (Color, Color) _impactColors(String status) {
    switch (status) {
      case 'Low':
        return (Colors.greenAccent, Colors.greenAccent.withOpacity(0.15));
      case 'Moderate':
        return (Colors.orangeAccent, Colors.orangeAccent.withOpacity(0.15));
      case 'High':
        return (Colors.redAccent, Colors.redAccent.withOpacity(0.15));
      default:
        return (_textSecondary, _textSecondary.withOpacity(0.1));
    }
  }

  double _getUsagePercentage(_OverusedApp app) {
    return (app.totalMins / app.limitMins).clamp(0.0, 1.5);
  }

  // ── UI pieces ────────────────────────────────────────────────────────────

  Widget _buildUsageProgress(_OverusedApp app) {
    final percentage = _getUsagePercentage(app);
    final color = percentage > 1 ? Colors.redAccent : _accentCyan;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: percentage > 1 ? 1 : percentage,
            backgroundColor: _bgDarkest,
            valueColor: AlwaysStoppedAnimation(color),
            minHeight: 6,
          ),
        ),
        SizedBox(height: 4),
        Text(
          "${(percentage * 100).toStringAsFixed(0)}% of 3-hour limit",
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _buildOveruseBadge(_OverusedApp app) {
    final ratio = app.overMins / app.limitMins;
    if (ratio < 0.25) return SizedBox.shrink();

    return Positioned(
      right: 8,
      top: 8,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: ratio > 0.5 ? Colors.redAccent : Colors.orangeAccent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          ratio > 0.5 ? "⚠️ 4.5h+ Exceeded" : "⚡ Over 3h",
          style: TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }

  Widget _buildOverusedAppsCard() {
    final displayApps = _showAllOverusedApps ? _overusedApps : _overusedApps.take(3).toList();

    return Container(
      padding: EdgeInsets.all(_cardPadding),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(_cardBorderRadius),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: Colors.redAccent.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.trending_up_rounded, color: Colors.redAccent, size: 20),
          ),
          SizedBox(width: _spacing),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Full Day Overused Apps (3h+)",
                    style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w700)),
                Text(
                  "${_overusedApps.length} app${_overusedApps.length != 1 ? 's' : ''} exceeded the 3-hour limit today",
                  style: TextStyle(color: _textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
          _buildRefreshButton(
            isLoading: _overusedLoading,
            onPressed: _loadOverusedApps,
          ),
        ]),
        SizedBox(height: 16),
        if (_overusedLoading)
          Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: CircularProgressIndicator(color: Colors.redAccent, strokeWidth: 2),
            ),
          )
        else if (_overusedError.isNotEmpty)
          Row(children: [
            Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 16),
            SizedBox(width: 8),
            Expanded(
              child: Text(_overusedError, style: TextStyle(color: Colors.redAccent, fontSize: 12)),
            ),
          ])
        else if (_overusedApps.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                "Great! No apps were used for more than 3 hours today. Keep up the balance! 🎉",
                style: TextStyle(color: _textSecondary, fontSize: 12, height: 1.5),
              ),
            )
          else ...[
              ...displayApps.map((app) {
                return Padding(
                  padding: EdgeInsets.only(bottom: 14),
                  child: Stack(
                    children: [
                      Container(
                        padding: EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.redAccent.withOpacity(0.25)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              if (app.icon != null)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(_iconBorderRadius),
                                  child: Image.memory(app.icon!, width: _iconSize, height: _iconSize, fit: BoxFit.cover),
                                )
                              else
                                Container(
                                  width: _iconSize,
                                  height: _iconSize,
                                  decoration: BoxDecoration(color: _bgLighter, borderRadius: BorderRadius.circular(_iconBorderRadius)),
                                  child: Icon(Icons.android_rounded, color: _textSecondary, size: 16),
                                ),
                              SizedBox(width: _spacing),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      app.name,
                                      style: TextStyle(color: _textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      app.overMins > 0
                                          ? "Over 3h by ${_fmtMins(app.overMins)}"
                                          : "Reached 3-hour limit",
                                      style: TextStyle(color: Colors.redAccent, fontSize: 11, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                            ]),
                            SizedBox(height: 10),
                            Container(
                              padding: EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: _bgDarkest,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text("Used", style: TextStyle(color: _textSecondary, fontSize: 10)),
                                        Text(_fmtMins(app.totalMins), style: TextStyle(color: _textPrimary, fontSize: 12, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                  Container(width: 1, height: 24, color: _cardBorder),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        Text("Limit", style: TextStyle(color: _textSecondary, fontSize: 10)),
                                        Text("3h 00m", style: TextStyle(color: _accentCyan, fontSize: 12, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                  Container(width: 1, height: 24, color: _cardBorder),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        Text("Over", style: TextStyle(color: _textSecondary, fontSize: 10)),
                                        Text(_fmtMins(app.overMins), style: TextStyle(color: Colors.redAccent, fontSize: 12, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(height: 10),
                            _buildUsageProgress(app),
                            if (app.usageTimes.isNotEmpty) ...[
                              SizedBox(height: 8),
                              Text(
                                "Usage times: ${app.usageTimes.take(3).map(_formatUsageTime).join(', ')}${app.usageTimes.length > 3 ? '...' : ''}",
                                style: TextStyle(color: _textSecondary, fontSize: 10),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                      _buildOveruseBadge(app),
                    ],
                  ),
                );
              }).toList(),
              if (_overusedApps.length > 3)
                GestureDetector(
                  onTap: () {
                    HapticFeedback.lightImpact();
                    setState(() => _showAllOverusedApps = !_showAllOverusedApps);
                  },
                  child: Container(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _showAllOverusedApps ? Icons.expand_less : Icons.expand_more,
                          color: _accentCyan,
                          size: 20,
                        ),
                        SizedBox(width: 6),
                        Text(
                          _showAllOverusedApps
                              ? "Show Less"
                              : "Show ${_overusedApps.length - 3} More App${_overusedApps.length - 3 > 1 ? 's' : ''}",
                          style: TextStyle(color: _accentCyan, fontWeight: FontWeight.w600, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              SizedBox(height: 6),
              Container(
                padding: EdgeInsets.all(14),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      _accentCyan.withOpacity(0.12),
                      _accentCyan.withOpacity(0.06),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _accentCyan.withOpacity(0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Container(
                        padding: EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: _accentCyan.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.lightbulb_outline_rounded, color: _accentCyan, size: 16),
                      ),
                      SizedBox(width: _spacing),
                      Expanded(
                        child: Text(
                          "Usage Insight",
                          style: TextStyle(
                            color: _textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ),
                    ]),
                    SizedBox(height: 10),
                    if (_overusedAiLoading)
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: SizedBox(
                          height: 16,
                          child: CircularProgressIndicator(
                            color: _accentCyan,
                            strokeWidth: 2,
                          ),
                        ),
                      )
                    else
                      Text(
                        _overusedAiAlert.isEmpty ? "Analyzing your usage patterns…" : _overusedAiAlert,
                        style: TextStyle(
                          color: _textPrimary,
                          fontSize: 12.5,
                          height: 1.6,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ),
            ],
      ]),
    );
  }

  Widget _buildMidnightCard() {
    final colors = _impactColors(_sleepImpact);
    return Container(
      padding: EdgeInsets.all(_cardPadding),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(_cardBorderRadius),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: _accentPurple.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.bedtime_rounded, color: _accentPurple, size: 20),
          ),
          SizedBox(width: _spacing),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Since Midnight",
                    style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w700)),
                Text(
                  _windowLabel.isEmpty ? "12:00 AM onwards" : _windowLabel,
                  style: TextStyle(color: _textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
          _buildRefreshButton(
            isLoading: _midnightLoading,
            onPressed: _loadMidnightUsage,
          ),
        ]),
        SizedBox(height: 16),
        if (_midnightLoading)
          Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: CircularProgressIndicator(color: _accentCyan, strokeWidth: 2),
            ),
          )
        else if (_midnightError.isNotEmpty)
          Row(children: [
            Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 16),
            SizedBox(width: 8),
            Expanded(
              child: Text(_midnightError, style: TextStyle(color: Colors.redAccent, fontSize: 12)),
            ),
          ])
        else ...[
            Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Total time on phone", style: TextStyle(color: _textSecondary, fontSize: 11)),
                    SizedBox(height: 4),
                    Text(
                      _midnightTotalMins == 0 ? "0m" : _fmtMins(_midnightTotalMins),
                      style: TextStyle(color: _textPrimary, fontSize: 22, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: colors.$2,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: colors.$1.withOpacity(0.5)),
                ),
                child: Text(
                  "Sleep Impact: ${_sleepImpact}",
                  style: TextStyle(color: colors.$1, fontSize: 11, fontWeight: FontWeight.w700),
                ),
              ),
            ]),
            SizedBox(height: 16),
            if (_midnightApps.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  "No phone usage recorded since midnight. Great job resting!",
                  style: TextStyle(color: _textSecondary, fontSize: 12),
                ),
              )
            else ...[
              Divider(color: _cardBorder, height: 20),
              ..._midnightApps.map((a) => Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Row(children: [
                  if (a.icon != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(_iconBorderRadius),
                      child: Image.memory(a.icon!, width: 30, height: 30, fit: BoxFit.cover),
                    )
                  else
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(color: _bgLighter, borderRadius: BorderRadius.circular(_iconBorderRadius)),
                      child: Icon(Icons.android_rounded, color: _textSecondary, size: 16),
                    ),
                  SizedBox(width: _spacing),
                  Expanded(
                    child: Text(
                      a.name,
                      style: TextStyle(color: _textPrimary, fontSize: 12.5, fontWeight: FontWeight.w500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    _fmtMins(a.mins),
                    style: TextStyle(color: _accentPurple, fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ]),
              )),
            ],
            SizedBox(height: 18),
            Container(
              padding: EdgeInsets.all(14),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    _accentPurple.withOpacity(0.12),
                    _accentPurple.withOpacity(0.06),
                  ],
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _accentPurple.withOpacity(0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Container(
                      padding: EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _accentPurple.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.psychology_rounded, color: _accentPurple, size: 16),
                    ),
                    SizedBox(width: _spacing),
                    Expanded(
                      child: Text(
                        "Wellness Insight",
                        style: TextStyle(
                          color: _textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                  ]),
                  SizedBox(height: 10),
                  if (_aiLoading)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: SizedBox(
                        height: 16,
                        child: CircularProgressIndicator(
                          color: _accentPurple,
                          strokeWidth: 2,
                        ),
                      ),
                    )
                  else
                    Text(
                      _aiAlert.isEmpty ? "Monitoring your sleep patterns…" : _aiAlert,
                      style: TextStyle(
                        color: _textPrimary,
                        fontSize: 12.5,
                        height: 1.6,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                ],
              ),
            ),
          ],
      ]),
    );
  }

  /// Small per-card refresh button — each card reloads independently, never
  /// on its own just from navigating to this tab (see _SleepTimersTabState).
  Widget _buildRefreshButton({required bool isLoading, required VoidCallback onPressed}) {
    return IconButton(
      tooltip: "Refresh",
      onPressed: isLoading ? null : onPressed,
      icon: isLoading
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: _accentCyan),
            )
          : Icon(Icons.refresh_rounded, size: 20, color: _accentCyan),
    );
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: _accentCyan,
      backgroundColor: _bgLighter,
      onRefresh: () async {
        await Future.wait([_loadMidnightUsage(), _loadOverusedApps(), _loadWeeklyScore()]);
      },
      child: SingleChildScrollView(
        physics: AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _buildScoreCard(),
          SizedBox(height: 16),
          _buildDailyReportCard(),
          SizedBox(height: 16),
          _buildRiskCard(),
          SizedBox(height: 16),
          _buildMidnightCard(),
          SizedBox(height: 16),
          _buildOverusedAppsCard(),
          SizedBox(height: 20),
        ]),
      ),
    );
  }
}