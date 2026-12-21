import 'safe_channel.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme_manager.dart';
import 'main.dart';

Color get bgDarkest => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkBgDarkest
    : AppTheme.lightBgDarkest;
Color get bgLighter => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkBgLighter
    : AppTheme.lightBgLighter;
Color get accentCyan => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkAccentCyan
    : AppTheme.lightAccentCyan;
Color get textPrimary => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkTextPrimary
    : AppTheme.lightTextPrimary;
Color get textSecondary => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkTextSecondary
    : AppTheme.lightTextSecondary;
Color get cardBackground => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkCardBackground
    : AppTheme.lightCardBackground;
Color get cardBorder => ThemeNotifier().isDarkTheme.value
    ? AppTheme.darkCardBorder
    : AppTheme.lightCardBorder;

Color _purple = Color(0xFF6C5CE7);

final MethodChannel _channel = SafeChannel('com.example.untitled5/usage');

// ─────────────────────────────────────────────────────────────────────────────
// MODEL
// ─────────────────────────────────────────────────────────────────────────────

class TimerApp {
  final String packageName;
  final String displayName;
  final int usedMins;
  final int timerMins;
  final Uint8List? iconBytes;

  TimerApp({
    required this.packageName,
    required this.displayName,
    required this.usedMins,
    required this.timerMins,
    this.iconBytes,
  });

  TimerApp copyWith({int? timerMins, int? usedMins}) => TimerApp(
    packageName: packageName,
    displayName: displayName,
    usedMins: usedMins ?? this.usedMins,
    timerMins: timerMins ?? this.timerMins,
    iconBytes: iconBytes,
  );

  int get minsLeft => (timerMins - usedMins).clamp(0, timerMins);
  bool get isOverLimit => usedMins >= timerMins && timerMins > 0;
  bool get isNearLimit => usedMins >= (timerMins * 0.85) && timerMins > 0;

  factory TimerApp.fromJson(Map<String, dynamic> j) {
    Uint8List? icon;
    final b64 = j['icon'] as String? ?? '';
    if (b64.isNotEmpty) {
      try {
        icon = base64Decode(b64);
      } catch (_) {}
    }
    return TimerApp(
      packageName: j['packageName'] as String? ?? '',
      displayName: j['displayName'] as String? ?? '',
      usedMins: (j['usedMins'] as num?)?.toInt() ?? 0,
      timerMins: (j['timerMins'] as num?)?.toInt() ?? 0,
      iconBytes: icon,
    );
  }
}

String fmtDuration(int mins) {
  if (mins < 60) return "${mins}m";
  final h = mins ~/ 60;
  final m = mins % 60;
  return m == 0 ? "${h}h" : "${h}h ${m}m";
}

// ─────────────────────────────────────────────────────────────────────────────
// DASHBOARD CARD (Updated with real-time polling)
// ─────────────────────────────────────────────────────────────────────────────

class AppTimersCard extends StatefulWidget {
  AppTimersCard({super.key});

  @override
  State<AppTimersCard> createState() => _AppTimersCardState();
}

class _AppTimersCardState extends State<AppTimersCard> {
  bool _loading = true;
  String? _error;
  List<TimerApp> _apps = [];
  Timer? _pollTimer;
  bool _isPolling = false;

  @override
  void initState() {
    super.initState();
    _load();
    _startPolling();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) setState(() { _loading = true; _error = null; });
    try {
      final raw = await _channel.invokeMethod<String>('getInstalledAppsForTimer');
      if (raw == null) throw Exception('No data');
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final list = (json['apps'] as List<dynamic>? ?? [])
          .map((e) => TimerApp.fromJson(e as Map<String, dynamic>))
          .toList();
      if (mounted) setState(() { _apps = list; _loading = false; });
    } on PlatformException catch (e) {
      if (mounted) setState(() { _error = e.message ?? 'Permission required'; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _error = 'Could not load apps'; _loading = false; });
    }
  }

  /// ✅ Poll for real-time usage updates (every 3 seconds)
  void _startPolling() {
    _pollTimer = Timer.periodic(Duration(seconds: 3), (_) async {
      if (!_isPolling && _apps.isNotEmpty && mounted) {
        _isPolling = true;
        try {
          final raw = await _channel.invokeMethod<String>('getInstalledAppsForTimer');
          if (raw != null && mounted) {
            final json = jsonDecode(raw) as Map<String, dynamic>;
            final updatedApps = (json['apps'] as List<dynamic>? ?? [])
                .map((e) => TimerApp.fromJson(e as Map<String, dynamic>))
                .toList();
            setState(() => _apps = updatedApps);
          }
        } catch (e) {
          // Silently skip poll errors
        } finally {
          _isPolling = false;
        }
      }
    });
  }

  List<TimerApp> get _activeTimers =>
      _apps.where((a) => a.timerMins > 0).toList()
        ..sort((a, b) {
          // Sort by: Over limit first, then near limit, then by usage
          if (a.isOverLimit && !b.isOverLimit) return -1;
          if (!a.isOverLimit && b.isOverLimit) return 1;
          if (a.isNearLimit && !b.isNearLimit) return -1;
          if (!a.isNearLimit && b.isNearLimit) return 1;
          return b.usedMins.compareTo(a.usedMins);
        });

  Future<void> _openAddFlow() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AddAppTimerFlow(existingApps: _apps),
      ),
    );
    if (changed == true) _load();
  }

  Future<void> _openDetail(TimerApp app) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AppTimerDetailScreen(app: app),
      ),
    );
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBackground,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(
                color: _purple.withOpacity(0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.timer_outlined, color: _purple, size: 22),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("App Timers",
                      style: TextStyle(
                          color: textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700)),
                  Text("Set daily limits for your apps",
                      style: TextStyle(color: textSecondary, fontSize: 12)),
                ],
              ),
            ),
            if (!_loading)
              GestureDetector(
                onTap: _load,
                child: Container(
                  padding: EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.refresh_rounded,
                      color: textSecondary, size: 16),
                ),
              ),
          ]),
          SizedBox(height: 16),
          if (_loading)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: CircularProgressIndicator(color: accentCyan, strokeWidth: 2),
              ),
            )
          else if (_error != null)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Row(children: [
                Icon(Icons.error_outline_rounded,
                    color: Colors.orangeAccent, size: 18),
                SizedBox(width: 8),
                Expanded(
                  child: Text(_error!,
                      style: TextStyle(
                          color: Colors.orangeAccent, fontSize: 12)),
                ),
              ]),
            )
          else if (_activeTimers.isEmpty)
              Column(
                children: [
                  SizedBox(height: 4),
                  Container(
                    width: 84, height: 84,
                    decoration: BoxDecoration(
                      color: _purple.withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.timer_outlined, color: _purple, size: 38),
                  ),
                  SizedBox(height: 16),
                  Text("No app timers set yet.",
                      style: TextStyle(
                          color: textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700)),
                  SizedBox(height: 6),
                  Text(
                    "Set time limits for apps to build healthier digital habits.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: textSecondary, fontSize: 12, height: 1.5),
                  ),
                  SizedBox(height: 18),
                  _addTimerButton(),
                ],
              )
            else
              Column(
                children: [
                  ..._activeTimers.map((a) => Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: _timerRow(a),
                  )),
                  SizedBox(height: 4),
                  _addTimerButton(label: "Add Another Timer"),
                ],
              ),
        ],
      ),
    );
  }

  Widget _addTimerButton({String label = "Add Timer"}) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: _openAddFlow,
        icon: Icon(Icons.add_rounded, color: accentCyan, size: 18),
        label: Text(label,
            style: TextStyle(
                color: accentCyan, fontSize: 13, fontWeight: FontWeight.w700)),
        style: OutlinedButton.styleFrom(
          padding: EdgeInsets.symmetric(vertical: 12),
          side: BorderSide(color: accentCyan.withOpacity(0.5)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  Widget _timerRow(TimerApp app) {
    final progress = app.timerMins == 0
        ? 0.0
        : (app.usedMins / app.timerMins).clamp(0.0, 1.0);

    Color barColor;
    if (app.isOverLimit) {
      barColor = Colors.redAccent;
    } else if (app.isNearLimit) {
      barColor = Colors.orangeAccent;
    } else {
      barColor = accentCyan;
    }

    return GestureDetector(
      onTap: () => _openDetail(app),
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: bgLighter.withOpacity(0.5),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: app.isOverLimit ? Colors.redAccent.withOpacity(0.3) : cardBorder,
            width: app.isOverLimit ? 1.5 : 1,
          ),
          boxShadow: app.isOverLimit
              ? [
            BoxShadow(
              color: Colors.redAccent.withOpacity(0.15),
              blurRadius: 8,
            )
          ]
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              _appIcon(app, size: 38),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(app.displayName,
                        style: TextStyle(
                            color: textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis),
                    Text("Today's usage",
                        style: TextStyle(color: textSecondary, fontSize: 11)),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    "${fmtDuration(app.usedMins)} / ${fmtDuration(app.timerMins)}",
                    style: TextStyle(
                        color: app.isOverLimit ? Colors.redAccent : textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w700),
                  ),
                  if (app.isOverLimit)
                    Text(
                      "⚠️ Over limit",
                      style: TextStyle(
                          color: Colors.redAccent,
                          fontSize: 10,
                          fontWeight: FontWeight.w600),
                    ),
                ],
              ),
            ]),
            SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: Colors.white.withOpacity(0.08),
                valueColor: AlwaysStoppedAnimation<Color>(barColor),
              ),
            ),
            SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  app.isOverLimit
                      ? "Limit reached"
                      : "${fmtDuration(app.minsLeft)} left",
                  style: TextStyle(
                      color: app.isOverLimit ? Colors.redAccent : textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600),
                ),
                if (app.isNearLimit && !app.isOverLimit)
                  Text(
                    "⏰ Approaching limit",
                    style: TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 10,
                        fontWeight: FontWeight.w600),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SHARED: APP ICON
// ─────────────────────────────────────────────────────────────────────────────

Widget _appIcon(TimerApp app, {double size = 40}) {
  if (app.iconBytes != null) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: Image.memory(app.iconBytes!,
          width: size, height: size, fit: BoxFit.cover),
    );
  }
  return Container(
    width: size, height: size,
    decoration: BoxDecoration(
      color: bgLighter,
      borderRadius: BorderRadius.circular(size * 0.28),
    ),
    child: Icon(Icons.android_rounded, color: textSecondary, size: size * 0.55),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// ADD / EDIT TIMER FLOW  (Pick App → Set Daily Limit → Confirmation)
// ─────────────────────────────────────────────────────────────────────────────

class AddAppTimerFlow extends StatefulWidget {
  final List<TimerApp> existingApps;
  final TimerApp? editApp;

  AddAppTimerFlow({super.key, required this.existingApps, this.editApp});

  @override
  State<AddAppTimerFlow> createState() => _AddAppTimerFlowState();
}

class _AddAppTimerFlowState extends State<AddAppTimerFlow> {
  late int _step = widget.editApp != null ? 1 : 0;
  TimerApp? _selectedApp;
  int _selectedMinutes = 60;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.editApp != null) {
      _selectedApp = widget.editApp;
      _selectedMinutes = widget.editApp!.timerMins > 0 ? widget.editApp!.timerMins : 60;
    }
  }

  void _goToStep2(TimerApp app) {
    setState(() {
      _selectedApp = app;
      _step = 1;
    });
  }

  Future<void> _saveTimer() async {
    if (_selectedApp == null) return;
    setState(() => _saving = true);
    try {
      await _channel.invokeMethod('setAppTimer', {
        'packageName': _selectedApp!.packageName,
        'minutes': _selectedMinutes,
      });
      if (mounted) setState(() { _step = 2; _saving = false; });
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't save timer: $e")),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: bgDarkest,
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: textPrimary),
          onPressed: () {
            if (_step == 1 && widget.editApp == null) {
              setState(() => _step = 0);
            } else if (_step == 2) {
              Navigator.of(context).pop(true);
            } else {
              Navigator.of(context).pop(false);
            }
          },
        ),
        title: Text(
          _step == 0
              ? "Pick an App"
              : _step == 1
              ? "Set Daily Limit"
              : "Timer Added",
          style: TextStyle(
              color: textPrimary, fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [bgDarkest, bgLighter, bgDarkest],
          ),
        ),
        child: SafeArea(
          child: _step == 0
              ? _PickAppStep(
            existingApps: widget.existingApps,
            onPicked: _goToStep2,
          )
              : _step == 1
              ? _SetLimitStep(
            app: _selectedApp!,
            minutes: _selectedMinutes,
            saving: _saving,
            onMinutesChanged: (m) => setState(() => _selectedMinutes = m),
            onSave: _saveTimer,
          )
              : _ConfirmStep(
            app: _selectedApp!,
            minutes: _selectedMinutes,
            onDone: () => Navigator.of(context).pop(true),
          ),
        ),
      ),
    );
  }
}

// ── Step 1: Pick an App ──────────────────────────────────────────────────────

class _PickAppStep extends StatefulWidget {
  final List<TimerApp> existingApps;
  final ValueChanged<TimerApp> onPicked;

  _PickAppStep({required this.existingApps, required this.onPicked});

  @override
  State<_PickAppStep> createState() => _PickAppStepState();
}

class _PickAppStepState extends State<_PickAppStep> {
  String _query = "";

  @override
  Widget build(BuildContext context) {
    final available = widget.existingApps.where((a) => a.timerMins == 0).toList();
    final filtered = _query.isEmpty
        ? available
        : available
        .where((a) => a.displayName.toLowerCase().contains(_query.toLowerCase()))
        .toList();

    final frequentlyUsed = [...available]
      ..sort((a, b) => b.usedMins.compareTo(a.usedMins));
    final topUsed = frequentlyUsed.where((a) => a.usedMins > 0).take(5).toList();

    final allSorted = [...filtered]
      ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));

    return Padding(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Select the app you want to set a timer for",
              style: TextStyle(color: textSecondary, fontSize: 13)),
          SizedBox(height: 16),
          TextField(
            style: TextStyle(color: textPrimary, fontSize: 14),
            onChanged: (v) => setState(() => _query = v),
            decoration: InputDecoration(
              hintText: "Search apps",
              hintStyle: TextStyle(color: textSecondary, fontSize: 13),
              prefixIcon: Icon(Icons.search_rounded, color: textSecondary, size: 20),
              filled: true,
              fillColor: cardBackground,
              contentPadding: EdgeInsets.symmetric(vertical: 0),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: cardBorder),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: cardBorder),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: accentCyan),
              ),
            ),
          ),
          SizedBox(height: 12),
          Expanded(
            child: available.isEmpty
                ? Center(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  "All your apps already have timers, or usage data hasn't loaded yet.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: textSecondary, fontSize: 13, height: 1.5),
                ),
              ),
            )
                : ListView(
              children: [
                if (_query.isEmpty && topUsed.isNotEmpty) ...[
                  _SectionLabel("Frequently Used"),
                  ...topUsed.map((a) => _AppPickRow(app: a, onTap: widget.onPicked)),
                  SizedBox(height: 16),
                  _SectionLabel("All Apps"),
                ],
                ...allSorted.map((a) => _AppPickRow(app: a, onTap: widget.onPicked)),
                SizedBox(height: 20),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: 8, top: 4),
      child: Text(text,
          style: TextStyle(
              color: textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4)),
    );
  }
}

class _AppPickRow extends StatelessWidget {
  final TimerApp app;
  final ValueChanged<TimerApp> onTap;
  _AppPickRow({required this.app, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onTap(app),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          _appIcon(app, size: 38),
          SizedBox(width: 12),
          Expanded(
            child: Text(app.displayName,
                style: TextStyle(
                    color: textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
          ),
          Icon(Icons.chevron_right_rounded, color: textSecondary, size: 20),
        ]),
      ),
    );
  }
}

// ── Step 2: Set Daily Limit ──────────────────────────────────────────────────

class _SetLimitStep extends StatelessWidget {
  final TimerApp app;
  final int minutes;
  final bool saving;
  final ValueChanged<int> onMinutesChanged;
  final VoidCallback onSave;

  _SetLimitStep({
    required this.app,
    required this.minutes,
    required this.saving,
    required this.onMinutesChanged,
    required this.onSave,
  });

  static const List<int> _presets = [15, 30, 45, 60, 120];
  Future<void> _pickCustom(BuildContext context) async {
    final controller = TextEditingController(
      text: minutes > 0 && !_presets.contains(minutes) ? minutes.toString() : "",
    );

    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        scrollable: true,
        title: Text(
          "Custom Time",
          style: TextStyle(color: textPrimary, fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              "Enter minutes (1-1440)",
              style: TextStyle(color: textSecondary, fontSize: 12),
            ),
            SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: TextStyle(color: textPrimary, fontSize: 20),
              textAlign: TextAlign.center,
              decoration: InputDecoration(
                hintText: "0",
                hintStyle: TextStyle(color: textSecondary),
                filled: true,
                fillColor: cardBackground,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: cardBorder)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: cardBorder)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: accentCyan)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text("Cancel", style: TextStyle(color: textSecondary)),
          ),
          ElevatedButton(
            onPressed: () {
              final v = int.tryParse(controller.text);
              if (v != null && v > 0 && v <= 1440) {
                Navigator.pop(ctx, v);
              } else {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text("Enter a valid time between 1 and 1440 mins")),
                );
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: accentCyan, foregroundColor: bgDarkest),
            child: Text("Set"),
          ),
        ],
      ),
    );

    if (result != null) onMinutesChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    final isCustom = !_presets.contains(minutes);

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Column(children: [
                    _appIcon(app, size: 64),
                    SizedBox(height: 12),
                    Text(app.displayName,
                        style: TextStyle(
                            color: textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
                    SizedBox(height: 4),
                    Text("How long can this app be used each day?",
                        style: TextStyle(color: textSecondary, fontSize: 12)),
                  ]),
                ),
                SizedBox(height: 24),
                Container(
                  decoration: BoxDecoration(
                    color: cardBackground,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: cardBorder),
                  ),
                  child: Column(
                    children: [
                      ..._presets.map((m) => _LimitOptionTile(
                        label: fmtDuration(m),
                        selected: minutes == m,
                        onTap: () => onMinutesChanged(m),
                      )),
                      _LimitOptionTile(
                        label: isCustom ? "Custom Time (${fmtDuration(minutes)})" : "Custom Time",
                        selected: isCustom,
                        trailing: Icon(Icons.chevron_right_rounded,
                            color: textSecondary, size: 20),
                        onTap: () => _pickCustom(context),
                        isLast: true,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(20),
          child: SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton(
              onPressed: saving ? null : onSave,
              style: ElevatedButton.styleFrom(
                backgroundColor: accentCyan,
                foregroundColor: bgDarkest,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                elevation: 0,
              ),
              child: saving
                  ? SizedBox(
                width: 20, height: 20,
                child: CircularProgressIndicator(color: bgDarkest, strokeWidth: 2),
              )
                  : Text("Save Timer",
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ],
    );
  }
}

class _LimitOptionTile extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool isLast;

  _LimitOptionTile({
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          border: isLast
              ? null
              : Border(bottom: BorderSide(color: cardBorder, width: 1)),
        ),
        child: Row(children: [
          Expanded(
            child: Text(label,
                style: TextStyle(
                    color: selected ? accentCyan : textPrimary,
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
          ),
          trailing ??
              Icon(
                selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: selected ? accentCyan : textSecondary,
                size: 20,
              ),
        ]),
      ),
    );
  }
}

// ── Step 3: Confirmation ─────────────────────────────────────────────────────

class _ConfirmStep extends StatelessWidget {
  final TimerApp app;
  final int minutes;
  final VoidCallback onDone;

  _ConfirmStep({required this.app, required this.minutes, required this.onDone});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 88, height: 88,
            decoration: BoxDecoration(
              color: Colors.greenAccent.withOpacity(0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.check_rounded, color: Colors.greenAccent, size: 46),
          ),
          SizedBox(height: 20),
          Text("Timer Added",
              style: TextStyle(color: textPrimary, fontSize: 20, fontWeight: FontWeight.w800)),
          SizedBox(height: 8),
          Text(
            "${app.displayName} is limited to ${fmtDuration(minutes)} per day. "
                "You'll see it on your dashboard.",
            textAlign: TextAlign.center,
            style: TextStyle(color: textSecondary, fontSize: 13, height: 1.5),
          ),
          SizedBox(height: 28),

          // ✅ FIX: Replaced SliverFillRemaining with Expanded
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton(
                    onPressed: onDone,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accentCyan,
                      foregroundColor: bgDarkest,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      elevation: 0,
                    ),
                    child: Text("Done",
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
// ─────────────────────────────────────────────────────────────────────────────
// DETAIL / MANAGE SCREEN (with live usage display)
// ─────────────────────────────────────────────────────────────────────────────

class AppTimerDetailScreen extends StatefulWidget {
  final TimerApp app;
  AppTimerDetailScreen({super.key, required this.app});

  @override
  State<AppTimerDetailScreen> createState() => _AppTimerDetailScreenState();
}

class _AppTimerDetailScreenState extends State<AppTimerDetailScreen> {
  late TimerApp _app = widget.app;
  bool _busy = false;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    // Refresh usage every 2 seconds
    _refreshTimer = Timer.periodic(Duration(seconds: 2), (_) async {
      try {
        final raw = await _channel.invokeMethod<String>('getInstalledAppsForTimer');
        if (raw != null && mounted) {
          final json = jsonDecode(raw) as Map<String, dynamic>;
          final apps = (json['apps'] as List<dynamic>? ?? [])
              .map((e) => TimerApp.fromJson(e as Map<String, dynamic>))
              .toList();
          final updated = apps.firstWhere(
                (a) => a.packageName == _app.packageName,
            orElse: () => _app,
          );
          if (mounted) setState(() => _app = updated);
        }
      } catch (e) {
        // Silent fail on refresh
      }
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _editLimit() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AddAppTimerFlow(existingApps: [], editApp: _app),
      ),
    );
    if (changed == true && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _removeTimer() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        title: Text("Remove Timer?",
            style: TextStyle(color: textPrimary, fontSize: 17, fontWeight: FontWeight.w700)),
        content: Text(
          "This will remove the daily limit for ${_app.displayName}.",
          style: TextStyle(color: textSecondary, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text("Cancel", style: TextStyle(color: accentCyan)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text("Remove",
                style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    ) ?? false;

    if (!confirmed) return;
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod('removeAppTimer', {'packageName': _app.packageName});
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't remove timer: $e")),
        );
      }
    }
  }

  void _comingSoon(String feature) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text("$feature is coming soon")),
    );
  }

  @override
  Widget build(BuildContext context) {
    final progress = _app.timerMins == 0
        ? 0.0
        : (_app.usedMins / _app.timerMins).clamp(0.0, 1.0);
    final overLimit = _app.isOverLimit;

    return Scaffold(
      backgroundColor: bgDarkest,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: textPrimary),
          onPressed: () => Navigator.of(context).pop(false),
        ),
        title: Text(_app.displayName,
            style: TextStyle(
                color: textPrimary, fontSize: 17, fontWeight: FontWeight.w700)),
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [bgDarkest, bgLighter, bgDarkest],
          ),
        ),
        child: SafeArea(
          child: _busy
              ? Center(
              child: CircularProgressIndicator(color: accentCyan, strokeWidth: 2))
              : SingleChildScrollView(
            padding: EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Column(children: [
                    _appIcon(_app, size: 72),
                    SizedBox(height: 14),
                    Text("Today's Usage",
                        style: TextStyle(color: textSecondary, fontSize: 12)),
                    SizedBox(height: 4),
                    Text(fmtDuration(_app.usedMins),
                        style: TextStyle(
                            color: overLimit ? Colors.redAccent : textPrimary,
                            fontSize: 30,
                            fontWeight: FontWeight.w800)),
                  ]),
                ),
                SizedBox(height: 24),
                Container(
                  padding: EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: cardBackground,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: overLimit ? Colors.redAccent.withOpacity(0.3) : cardBorder,
                    ),
                    boxShadow: overLimit
                        ? [
                      BoxShadow(
                        color: Colors.redAccent.withOpacity(0.1),
                        blurRadius: 8,
                      )
                    ]
                        : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text("Daily Limit",
                              style: TextStyle(
                                  color: textPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600)),
                          Text(fmtDuration(_app.timerMins),
                              style: TextStyle(
                                  color: textPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700)),
                        ],
                      ),
                      SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 8,
                          backgroundColor: Colors.white.withOpacity(0.08),
                          valueColor: AlwaysStoppedAnimation<Color>(
                              overLimit ? Colors.redAccent : accentCyan),
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        overLimit
                            ? "⚠️ Limit reached — app should be blocked"
                            : "${fmtDuration(_app.minsLeft)} left",
                        style: TextStyle(
                            color: overLimit ? Colors.redAccent : textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 20),
                _actionTile(
                  icon: Icons.edit_outlined,
                  color: accentCyan,
                  title: "Edit Limit",
                  subtitle: "Change daily time limit",
                  onTap: _editLimit,
                ),
                _actionTile(
                  icon: Icons.bar_chart_rounded,
                  color: _purple,
                  title: "View Usage History",
                  subtitle: "See usage trends",
                  onTap: () => _comingSoon("Usage history"),
                ),
                _actionTile(
                  icon: Icons.block_rounded,
                  color: Colors.orangeAccent,
                  title: "Block App Now",
                  subtitle: "Block ${_app.displayName} for today",
                  onTap: () => _comingSoon("Blocking apps"),
                ),
                _actionTile(
                  icon: Icons.delete_outline_rounded,
                  color: Colors.redAccent,
                  title: "Remove Timer",
                  subtitle: "Delete this timer",
                  onTap: _removeTimer,
                  titleColor: Colors.redAccent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionTile({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color? titleColor,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cardBackground,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cardBorder),
          ),
          child: Row(children: [
            Container(
              width: 38, height: 38,
              decoration: BoxDecoration(
                color: color.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 19),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          color: titleColor ?? textPrimary, fontSize: 14, fontWeight: FontWeight.w700)),
                  SizedBox(height: 2),
                  Text(subtitle,
                      style: TextStyle(color: textSecondary, fontSize: 11)),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: textSecondary, size: 20),
          ]),
        ),
      ),
    );
  }
}