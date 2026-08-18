import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';

import 'login_screen.dart';
import 'loved_ones_tab.dart';
import 'content_analysis_tab.dart'; // Contains SleepTimersTab
import 'app_timers_widgets.dart';
import 'profile_screen.dart';
import 'package:firebase_auth/firebase_auth.dart';

// ── Theme Constants from Reference Image ────────────────────────────────────
const Color bgDarkest = Color(0xFF040B16);
const Color bgLighter = Color(0xFF0F203C);
const Color accentCyan = Color(0xFF00D4FF);
const Color textPrimary = Colors.white;
const Color textSecondary = Color(0xFF8E9EBB);
final Color cardBackground = const Color(0xFF132A4A).withOpacity(0.5);
const Color cardBorder = Color(0xFF1E3D6B);

enum _StatusLevel { good, moderate, bad, neutral }

class _ChipData {
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String label;
  final String statusText;
  final _StatusLevel level;

  const _ChipData({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.label,
    required this.statusText,
    required this.level,
  });
}

class Dashboard extends StatefulWidget {
  final String userEmail;
  final String userName;

  const Dashboard({
    super.key,
    required this.userEmail,
    required this.userName,
  });

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _StatCard {
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final Color cardBg;
  final String label;
  final String value;
  final int? currentVal;
  final int? previousVal;
  final bool deltaIsGoodWhenPositive;

  const _StatCard({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.cardBg,
    required this.label,
    required this.value,
    this.currentVal,
    this.previousVal,
    this.deltaIsGoodWhenPositive = true,
  });
}

class _DashboardState extends State<Dashboard> {
  static const _channel = MethodChannel('com.example.untitled5/usage');

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  int _currentIndex = 0;

  Uint8List? _profileImage;

  final List<DateTime> _days = List.generate(
    30,
        (i) => DateTime.now().subtract(Duration(days: 29 - i)),
  );
  late DateTime _selectedDay = _days.last;

  // Index into `_days` marking the start of the currently visible 7-day window.
  late int _weekStartIndex = _days.length - 7;

  final Set<String> _firebaseDaysWithData = {};
  final Set<String> _localDaysWithData    = {};
  bool _localDaysChecked = false;

  StreamSubscription? _reportSub;
  String _rawReport     = "";
  String _myLastUpdated = "";
  bool _reportLoaded    = false;

  bool _localLoaded      = false;
  bool _usingLocalData   = false;
  bool _permissionGranted = true;

  List<AppRow> _appRows        = [];
  Map<String, dynamic> _iconsMap = {};

  int? _focusMinutes;
  int? _pickups;
  int? _prevTotalMins;
  int? _prevApps;
  int? _prevFocusMins;
  int? _prevPickups;

  String? _screenTimeStatus;
  String? _focusTimeStatus;
  String? _sleepImpactStatus;

  Map<String, int> _continuousUsage = {};

  bool _othersExpanded = false;

  // ── Weekly chart state ────────────────────────────────────────────────────
  Map<String, int> _weeklyTotals = {};
  bool _weeklyLoaded = false;

  @override
  void initState() {
    super.initState();
    _subscribeDay(_selectedDay);
    if (_isAndroid) {
      Future.microtask(_loadLocalDaysWithData);
      Future.microtask(_checkFirebaseDaysWithData);
      Future.microtask(_loadWeeklyTotals);
      Future.microtask(_loadProfileImage);
    } else {
      setState(() {
        _localDaysChecked  = true;
        _localLoaded       = true;
        _permissionGranted = true;
      });
      Future.microtask(_checkFirebaseDaysWithData);
      Future.microtask(_loadWeeklyTotals);
    }
  }

  @override
  void dispose() {
    _reportSub?.cancel();
    super.dispose();
  }

  // ── Android-only: local usage channel calls ───────────────────────────────

  Future<void> _loadLocalDaysWithData() async {
    if (!_isAndroid) {
      setState(() { _localDaysChecked = true; });
      return;
    }
    try {
      final raw = await _channel.invokeMethod<String>('getLocalDaysWithData');
      if (raw == null || !mounted) return;
      final list = (jsonDecode(raw) as List).cast<String>();
      setState(() {
        _localDaysWithData.addAll(list);
        _localDaysChecked  = true;
        _permissionGranted = true;
      });
    } on PlatformException catch (e) {
      if (e.code == 'PERMISSION_DENIED') {
        if (mounted) setState(() { _permissionGranted = false; _localDaysChecked = true; });
      } else {
        if (mounted) setState(() => _localDaysChecked = true);
      }
    } catch (_) {
      if (mounted) setState(() => _localDaysChecked = true);
    }
  }

  Future<void> _fetchLocalUsageForDay(DateTime day) async {
    if (!_isAndroid) {
      setState(() { _localLoaded = true; });
      return;
    }
    final key = _dateKey(day);
    try {
      String? result;
      if (_isToday(day)) {
        result = await _channel.invokeMethod<String>('getTodayUsage');
      } else {
        result = await _channel.invokeMethod<String>(
          'getUsageForDate', {'dateKey': key},
        );
      }
      if (!mounted) return;
      if (result == null) {
        setState(() { _permissionGranted = false; _localLoaded = true; });
        return;
      }
      final json = jsonDecode(result) as Map<String, dynamic>;
      _applyLocalData(json, day);
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _permissionGranted = e.code != 'PERMISSION_DENIED';
          _localLoaded       = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _localLoaded = true);
    }
  }

  void _applyLocalData(Map<String, dynamic> json, DateTime day) {
    if (!mounted) return;
    if (_rawReport.isNotEmpty && !_usingLocalData) {
      setState(() => _localLoaded = true);
      return;
    }
    if (_dateKey(day) != _dateKey(_selectedDay)) {
      setState(() => _localLoaded = true);
      return;
    }

    final icons      = Map<String, dynamic>.from(json['icons'] ?? {});
    final rawReport  = json['report'] as String? ?? '';
    final rawCont    = Map<String, dynamic>.from(json['continuousUsage'] ?? {});
    final parsedCont = <String, int>{};
    rawCont.forEach((k, v) {
      final mins = (v as num?)?.toInt();
      if (mins != null && mins >= 40) parsedCont[k] = mins;
    });

    setState(() {
      _localLoaded       = true;
      _permissionGranted = true;
      _usingLocalData    = rawReport.isNotEmpty &&
          !rawReport.contains('No app usage recorded');
      if (_usingLocalData) {
        _rawReport         = rawReport;
        _iconsMap          = icons;
        _appRows           = _parseReport(rawReport, icons);
        _reportLoaded      = true;
        _myLastUpdated     = json['updatedAt'] as String? ?? '';
        _focusMinutes      = (json['focusMinutes'] as num?)?.toInt();
        _pickups           = (json['pickups'] as num?)?.toInt();
        _screenTimeStatus  = json['screenTimeStatus'] as String?;
        _focusTimeStatus   = json['focusTimeStatus'] as String?;
        _sleepImpactStatus = json['sleepImpactStatus'] as String?;
        _continuousUsage   = parsedCont;
      } else {
        _reportLoaded = true;
      }
    });
  }

  Future<void> _openUsageSettings() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('openUsageSettings');
    } catch (_) {}
  }

  // ── Profile Image Loading ──────────────────────────────────────────────────

  // ✅ FIXED: Include user UID in filename
  Future<void> _loadProfileImage() async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;

      final directory = await getApplicationDocumentsDirectory();
      final imageFile = File('${directory.path}/profile_image_$uid.png');  // ← Add UID

      if (await imageFile.exists()) {
        final bytes = await imageFile.readAsBytes();
        if (mounted) {
          setState(() => _profileImage = bytes);
        }
      }
    } catch (e) {
      print('Error loading profile image: $e');
    }
  }

  // ── Firebase ──────────────────────────────────────────────────────────────

  Future<void> _checkFirebaseDaysWithData() async {
    final futures = <Future>[];
    for (final day in _days) {
      if (_isToday(day)) {
        futures.add(
          FirebaseFirestore.instance
              .collection("reports")
              .doc(widget.userEmail)
              .get()
              .then((snap) {
            if (snap.exists && mounted) {
              setState(() => _firebaseDaysWithData.add(_dateKey(day)));
            }
          }).catchError((_) {}),
        );
      } else {
        final key = _dateKey(day);
        futures.add(
          FirebaseFirestore.instance
              .collection("reports")
              .doc(widget.userEmail)
              .collection("days")
              .doc(key)
              .get()
              .then((snap) {
            if (snap.exists && mounted) {
              setState(() => _firebaseDaysWithData.add(key));
            }
          }).catchError((_) {}),
        );
      }
    }
    await Future.wait(futures);
  }

  // ── Weekly totals ─────────────────────────────────────────────────────────

  Future<void> _loadWeeklyTotals() async {
    final Map<String, int> totals = {};
    final futures = <Future>[];
    for (final day in _visibleDays) {
      final key = _dateKey(day);
      final docRef = _isToday(day)
          ? FirebaseFirestore.instance.collection("reports").doc(widget.userEmail)
          : FirebaseFirestore.instance
          .collection("reports")
          .doc(widget.userEmail)
          .collection("days")
          .doc(key);
      futures.add(docRef.get().then((snap) {
        if (snap.exists) {
          totals[key] = (snap.data()?['totalMins'] as num?)?.toInt() ?? 0;
        }
      }).catchError((_) {}));
    }
    await Future.wait(futures);
    if (mounted) setState(() { _weeklyTotals = totals; _weeklyLoaded = true; });
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  String _dateKey(DateTime d) =>
      "${d.year.toString().padLeft(4, '0')}-"
          "${d.month.toString().padLeft(2, '0')}-"
          "${d.day.toString().padLeft(2, '0')}";

  bool _isToday(DateTime d) {
    final now = DateTime.now();
    return d.year == now.year && d.month == now.month && d.day == now.day;
  }

  String _dayLabel(DateTime d) {
    if (_isToday(d)) return "Today";
    final diff = DateTime.now().difference(d).inDays;
    if (diff == 1) return "Yesterday";
    const months = [
      "Jan","Feb","Mar","Apr","May","Jun",
      "Jul","Aug","Sep","Oct","Nov","Dec"
    ];
    return "${d.day} ${months[d.month - 1]}";
  }

  String _shortDay(DateTime d) {
    const days = ["Mon","Tue","Wed","Thu","Fri","Sat","Sun"];
    return days[d.weekday - 1];
  }

  String _monthYearLabel(DateTime d) {
    const months = [
      "January","February","March","April","May","June",
      "July","August","September","October","November","December"
    ];
    return "${months[d.month - 1]} ${d.year}";
  }

  String _fmtMins(int mins) {
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return "${m}m";
    return "${h}h ${m.toString().padLeft(2, '0')}m";
  }

  /// Classify a day's total minutes into a Low / Medium / High status level,
  /// used to color the small indicator under each date in the date card.
  _StatusLevel _dayStatusLevel(int mins) {
    if (mins <= 0) return _StatusLevel.neutral;
    if (mins <= 120) return _StatusLevel.good;
    if (mins <= 240) return _StatusLevel.moderate;
    return _StatusLevel.bad;
  }

  /// Format timestamp to display as "HH:MM:SS" ensuring 2-digit seconds
  String _formatTimestamp(String timestamp) {
    if (timestamp.isEmpty) return "";
    if (timestamp.length >= 19) {
      final extracted = timestamp.substring(0, 19);
      final parts = extracted.split(':');
      if (parts.length == 3) {
        final seconds = parts[2].padLeft(2, '0');
        return "${parts[0]}:${parts[1]}:$seconds";
      }
      return extracted;
    }
    return timestamp;
  }

  /// Get initials from name (e.g., "Kathan Shah" -> "KS")
  String _getInitials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty) return "";
    if (parts.length == 1) {
      return parts[0].length > 0 ? parts[0][0].toUpperCase() : "";
    }
    return (parts[0][0] + parts[parts.length - 1][0]).toUpperCase();
  }

  List<AppRow> _parseReport(String report, Map<String, dynamic> iconsMap) {
    final rows = <AppRow>[];
    if (report.isEmpty) return rows;
    final lines = report.split('\n');
    final durationRe = RegExp(r'(\d+h\s+\d+m|\d+m|\d+s)');

    for (final line in lines) {
      if (line.startsWith('─') ||
          line.startsWith('📅') ||
          line.trim().isEmpty) continue;

      String parseLine = line;
      String pkg = '';
      final pipeIdx = line.lastIndexOf('|');
      if (pipeIdx != -1) {
        pkg = line.substring(pipeIdx + 1).trim();
        parseLine = line.substring(0, pipeIdx);
      }

      final dMatch = durationRe.firstMatch(parseLine);
      if (dMatch == null) continue;

      final duration = dMatch.group(0)!.trim();
      final appName = parseLine.substring(0, dMatch.start).trim();
      if (appName == 'TOTAL' || appName.isEmpty) continue;

      final hMatch = RegExp(r'(\d+)h').firstMatch(duration);
      final mMatch = RegExp(r'(\d+)m').firstMatch(duration);
      final sMatch = RegExp(r'(\d+)s').firstMatch(duration);
      final h = int.tryParse(hMatch?.group(1) ?? '0') ?? 0;
      final m = int.tryParse(mMatch?.group(1) ?? '0') ?? 0;
      final s = int.tryParse(sMatch?.group(1) ?? '0') ?? 0;
      final durMs = (h * 3600 + m * 60 + s) * 1000;

      Uint8List? iconBytes;
      if (pkg.isNotEmpty) {
        var b64 = iconsMap[pkg] as String? ?? '';
        if (b64.isEmpty) {
          final sanitizedKey = pkg.replaceAll('.', '_');
          b64 = iconsMap[sanitizedKey] as String? ?? '';
        }
        if (b64.isNotEmpty) {
          try {
            iconBytes = base64Decode(b64);
          } catch (_) {}
        }
      }

      rows.add(AppRow(
        packageName: pkg,
        appName: appName,
        duration: duration,
        durationMs: durMs,
        iconBytes: iconBytes,
      ));
    }
    return rows;
  }

  int _parseTotalMins() {
    for (final line in _rawReport.split('\n')) {
      if (line.trim().startsWith('TOTAL')) {
        final hMatch = RegExp(r'(\d+)h').firstMatch(line);
        final mMatch = RegExp(r'(\d+)m').firstMatch(line);
        return (int.tryParse(hMatch?.group(1) ?? '0') ?? 0) * 60 +
            (int.tryParse(mMatch?.group(1) ?? '0') ?? 0);
      }
    }
    return 0;
  }

  void _subscribeDay(DateTime day) {
    _reportSub?.cancel();
    setState(() {
      _selectedDay       = day;
      _rawReport         = "";
      _appRows           = [];
      _iconsMap          = {};
      _reportLoaded      = false;
      _localLoaded       = !_isAndroid;
      _usingLocalData    = false;
      _focusMinutes      = null;
      _pickups           = null;
      _prevTotalMins     = null;
      _prevApps          = null;
      _prevFocusMins     = null;
      _prevPickups       = null;
      _screenTimeStatus  = null;
      _focusTimeStatus   = null;
      _sleepImpactStatus = null;
      _continuousUsage   = {};
      _othersExpanded    = false;
    });

    if (_isAndroid && _permissionGranted) {
      Future.microtask(() => _fetchLocalUsageForDay(day));
    }

    final docRef = _isToday(day)
        ? FirebaseFirestore.instance
        .collection("reports")
        .doc(widget.userEmail)
        : FirebaseFirestore.instance
        .collection("reports")
        .doc(widget.userEmail)
        .collection("days")
        .doc(_dateKey(day));

    _reportSub = docRef.snapshots().listen((snap) {
      if (!snap.exists) {
        if (mounted) {
          setState(() {
            if (!_usingLocalData) {
              _rawReport         = "";
              _appRows           = [];
              _reportLoaded      = _localLoaded;
              _screenTimeStatus  = null;
              _focusTimeStatus   = null;
              _sleepImpactStatus = null;
              _continuousUsage   = {};
            }
          });
        }
        return;
      }

      final data  = snap.data()!;
      final icons = Map<String, dynamic>.from(data["icons"] ?? {});
      final rawCont    = Map<String, dynamic>.from(data["continuousUsage"] ?? {});
      final parsedCont = <String, int>{};
      rawCont.forEach((k, v) {
        final mins = (v as num?)?.toInt();
        if (mins != null && mins >= 40) parsedCont[k] = mins;
      });

      if (mounted) {
        setState(() {
          _usingLocalData    = false;
          _rawReport         = data["report"] ?? "";
          _myLastUpdated     = data["updatedAt"] ?? "";
          _iconsMap          = icons;
          _appRows           = _parseReport(_rawReport, icons);
          _reportLoaded      = true;
          _localLoaded       = true;
          _focusMinutes      = (data["focusMinutes"] as num?)?.toInt();
          _pickups           = (data["pickups"] as num?)?.toInt();
          _prevTotalMins     = (data["prevTotalMins"] as num?)?.toInt();
          _prevApps          = (data["prevApps"] as num?)?.toInt();
          _prevFocusMins     = (data["prevFocusMins"] as num?)?.toInt();
          _prevPickups       = (data["prevPickups"] as num?)?.toInt();
          _screenTimeStatus  = data["screenTimeStatus"] as String?;
          _focusTimeStatus   = data["focusTimeStatus"] as String?;
          _sleepImpactStatus = data["sleepImpactStatus"] as String?;
          _continuousUsage   = parsedCont;
          _firebaseDaysWithData.add(_dateKey(day));
        });
      }
    }, onError: (e) {
      if (mounted) {
        setState(() {
          if (!_usingLocalData) { _rawReport = ""; _appRows = []; }
          _reportLoaded = true;
          _localLoaded  = true;
        });
      }
    });
  }

  /// Show logout confirmation dialog
  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        title: const Text(
          "Sign Out?",
          style: TextStyle(
            color: textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: const Text(
          "Are you sure you want to sign out? You'll need to log in again to access your dashboard.",
          style: TextStyle(
            color: textSecondary,
            fontSize: 14,
            height: 1.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              "Cancel",
              style: TextStyle(
                color: accentCyan,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              "Sign Out",
              style: TextStyle(
                color: Colors.redAccent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ) ?? false;

    if (!confirmed) return;

    _reportSub?.cancel();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove("userEmail");
    await prefs.remove("userName");
    await prefs.setBool("loggedIn", false);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
  }

  // ── Stat cards ────────────────────────────────────────────────────────────

  List<_StatCard> _buildStatData() {
    final totalMins = _parseTotalMins();
    final appCount  = _appRows.where((r) => r.durationMs >= 60000).length;
    return [
      _StatCard(
        icon: Icons.smartphone_outlined,
        iconColor: accentCyan,
        iconBg: accentCyan.withOpacity(0.15),
        cardBg: cardBackground,
        label: "Screen Time",
        value: totalMins == 0 ? "—" : _fmtMins(totalMins),
        currentVal: totalMins,
        previousVal: _prevTotalMins,
        deltaIsGoodWhenPositive: false,
      ),
      _StatCard(
        icon: Icons.grid_view_rounded,
        iconColor: const Color(0xFF6C5CE7),
        iconBg: const Color(0xFF6C5CE7).withOpacity(0.15),
        cardBg: cardBackground,
        label: "App Usage",
        value: appCount == 0 ? "—" : "$appCount Apps",
        currentVal: appCount,
        previousVal: _prevApps,
        deltaIsGoodWhenPositive: false,
      ),
      _StatCard(
        icon: Icons.track_changes_rounded,
        iconColor: Colors.greenAccent,
        iconBg: Colors.greenAccent.withOpacity(0.15),
        cardBg: cardBackground,
        label: "Focus Time",
        value: _focusMinutes == null ? "—" : _fmtMins(_focusMinutes!),
        currentVal: _focusMinutes,
        previousVal: _prevFocusMins,
        deltaIsGoodWhenPositive: true,
      ),
      _StatCard(
        icon: Icons.bedtime_outlined,
        iconColor: Colors.orangeAccent,
        iconBg: Colors.orangeAccent.withOpacity(0.15),
        cardBg: cardBackground,
        label: "Pickups",
        value: _pickups == null ? "—" : "${_pickups!} Times",
        currentVal: _pickups,
        previousVal: _prevPickups,
        deltaIsGoodWhenPositive: false,
      ),
    ];
  }

  // ── Status chips ──────────────────────────────────────────────────────────

  _StatusLevel _levelFor(
      String? value, Map<String, _StatusLevel> map) =>
      map[value] ?? _StatusLevel.neutral;

  Color _chipIconColor(_StatusLevel level) {
    switch (level) {
      case _StatusLevel.good:     return Colors.greenAccent;
      case _StatusLevel.moderate: return Colors.orangeAccent;
      case _StatusLevel.bad:      return Colors.redAccent;
      case _StatusLevel.neutral:  return Colors.grey;
    }
  }

  Color _chipIconBg(_StatusLevel level) {
    switch (level) {
      case _StatusLevel.good:     return Colors.greenAccent.withOpacity(0.15);
      case _StatusLevel.moderate: return Colors.orangeAccent.withOpacity(0.15);
      case _StatusLevel.bad:      return Colors.redAccent.withOpacity(0.15);
      case _StatusLevel.neutral:  return Colors.grey.withOpacity(0.15);
    }
  }

  Widget _buildStatusChips() {
    final stLevel = _levelFor(_screenTimeStatus, {
      "Within Limit": _StatusLevel.good,
      "Over Limit":   _StatusLevel.moderate,
      "Way Over":     _StatusLevel.bad,
    });
    final ftLevel = _levelFor(_focusTimeStatus, {
      "Excellent": _StatusLevel.good,
      "Good":      _StatusLevel.good,
      "Low":       _StatusLevel.moderate,
      "None":      _StatusLevel.bad,
    });
    final siLevel = _levelFor(_sleepImpactStatus, {
      "Low":      _StatusLevel.good,
      "Moderate": _StatusLevel.moderate,
      "High":     _StatusLevel.bad,
    });

    final chips = [
      _ChipData(
        icon: Icons.shield_outlined,
        iconColor: _chipIconColor(stLevel),
        iconBg: _chipIconBg(stLevel),
        label: "Screen Time",
        statusText: _screenTimeStatus ?? "—",
        level: stLevel,
      ),
      _ChipData(
        icon: Icons.track_changes_rounded,
        iconColor: _chipIconColor(ftLevel),
        iconBg: _chipIconBg(ftLevel),
        label: "Focus Time",
        statusText: _focusTimeStatus ?? "—",
        level: ftLevel,
      ),
      _ChipData(
        icon: Icons.bedtime_outlined,
        iconColor: _chipIconColor(siLevel),
        iconBg: _chipIconBg(siLevel),
        label: "Sleep Impact",
        statusText: _sleepImpactStatus ?? "—",
        level: siLevel,
      ),
    ];

    return Row(
      children: chips.asMap().entries.map((entry) => Expanded(
        child: Padding(
          padding: EdgeInsets.only(
              right: entry.key < chips.length - 1 ? 6.0 : 0),
          child: Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: cardBackground,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: cardBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                )
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36, height: 36,
                  decoration: BoxDecoration(
                    color: entry.value.iconBg,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(entry.value.icon,
                      color: entry.value.iconColor, size: 20),
                ),
                const SizedBox(height: 10),
                Text(entry.value.label,
                    style: const TextStyle(
                        color: textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w500),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text(entry.value.statusText,
                    style: TextStyle(
                      color: _chipIconColor(entry.value.level),
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ),
      )).toList(),
    );
  }

  // ── iOS info banner ───────────────────────────────────────────────────────

  Widget _buildIosBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: accentCyan.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentCyan.withOpacity(0.4)),
      ),
      child: const Row(children: [
        Icon(Icons.info_outline_rounded, color: accentCyan, size: 18),
        SizedBox(width: 10),
        Expanded(
          child: Text(
            "Screen time tracking is available on Android only. "
                "Cloud-synced reports from your Android device will appear here.",
            style: TextStyle(
                color: accentCyan,
                fontSize: 12,
                fontWeight: FontWeight.w500),
          ),
        ),
      ]),
    );
  }

  // ── Permission card (Android only) ────────────────────────────────────────

  Widget _buildPermissionCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1F1A0A),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orangeAccent.withOpacity(0.5)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(
              color: Colors.orangeAccent.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.lock_clock_rounded,
                color: Colors.orangeAccent, size: 22),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("Usage Access Required",
                      style: TextStyle(
                          color: textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700)),
                  SizedBox(height: 2),
                  Text("Grant permission to see your app usage",
                      style: TextStyle(color: textSecondary, fontSize: 12)),
                ]),
          ),
        ]),
        const SizedBox(height: 14),
        const Text(
          "To show your screen time and app usage report, this app needs "
              "Usage Access permission.\n\nGo to Settings → Apps → Special App "
              "Access → Usage Access and enable it for this app.",
          style: TextStyle(color: textPrimary, fontSize: 12, height: 1.6),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: ElevatedButton.icon(
            onPressed: _openUsageSettings,
            icon: const Icon(Icons.settings_rounded, size: 18),
            label: const Text("Open Usage Access Settings",
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orangeAccent,
              foregroundColor: bgDarkest,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 40,
          child: TextButton.icon(
            onPressed: () async {
              setState(() {
                _localLoaded       = false;
                _permissionGranted = true;
                _localDaysChecked  = false;
              });
              await _loadLocalDaysWithData();
              if (_permissionGranted) {
                await _fetchLocalUsageForDay(_selectedDay);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text("Permission granted! Loading your data…"),
                    duration: Duration(seconds: 2),
                  ),
                );
              }
            },
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text("I've granted it — refresh",
                style: TextStyle(fontSize: 12)),
            style: TextButton.styleFrom(
                foregroundColor: Colors.orangeAccent),
          ),
        ),
      ]),
    );
  }

  Widget _buildLocalDataBanner() => Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: accentCyan.withOpacity(0.1),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: accentCyan.withOpacity(0.4)),
    ),
    child: const Row(children: [
      SizedBox(
        width: 14, height: 14,
        child: CircularProgressIndicator(
            color: accentCyan, strokeWidth: 2),
      ),
      SizedBox(width: 10),
      Expanded(
        child: Text(
          "Showing live on-device data — syncing to cloud…",
          style: TextStyle(
              color: accentCyan,
              fontSize: 12,
              fontWeight: FontWeight.w500),
        ),
      ),
    ]),
  );

  Widget _buildLocalPastBanner() => Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: const Color(0xFF6C5CE7).withOpacity(0.1),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFF6C5CE7).withOpacity(0.4)),
    ),
    child: const Row(children: [
      Icon(Icons.phone_android_rounded, color: Color(0xFF6C5CE7), size: 16),
      SizedBox(width: 10),
      Expanded(
        child: Text(
          "Showing on-device history — not yet synced to cloud",
          style: TextStyle(
              color: Color(0xFF6C5CE7),
              fontSize: 12,
              fontWeight: FontWeight.w500),
        ),
      ),
    ]),
  );

  // ── Date card (month nav + day strip + low/med/high legend) ─────────────

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8, height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label,
            style: const TextStyle(
                color: textSecondary,
                fontSize: 11,
                fontWeight: FontWeight.w500)),
      ],
    );
  }

  Widget _buildDateCard() {
    final visible = _visibleDays;
    final canGoBack = _weekStartIndex > 0;
    final canGoForward = _weekStartIndex < _days.length - 7;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBackground,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _monthYearLabel(visible.last),
                style: const TextStyle(
                    color: textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2),
              ),
              Row(
                children: [
                  GestureDetector(
                    onTap: canGoBack
                        ? () {
                      setState(() {
                        _weekStartIndex =
                            (_weekStartIndex - 7).clamp(0, _days.length - 7);
                      });
                      _loadWeeklyTotals();
                    }
                        : null,
                    child: Icon(Icons.chevron_left_rounded,
                        color: canGoBack
                            ? textSecondary
                            : textSecondary.withOpacity(0.25),
                        size: 22),
                  ),
                  const SizedBox(width: 14),
                  GestureDetector(
                    onTap: canGoForward
                        ? () {
                      setState(() {
                        _weekStartIndex =
                            (_weekStartIndex + 7).clamp(0, _days.length - 7);
                      });
                      _loadWeeklyTotals();
                    }
                        : null,
                    child: Icon(Icons.chevron_right_rounded,
                        color: canGoForward
                            ? textSecondary
                            : textSecondary.withOpacity(0.25),
                        size: 22),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: visible.map((day) {
              final selected = _dateKey(day) == _dateKey(_selectedDay);
              final key = _dateKey(day);
              final mins = _weeklyTotals[key];
              final level =
              mins == null ? _StatusLevel.neutral : _dayStatusLevel(mins);
              final indicatorColor = level == _StatusLevel.neutral
                  ? cardBorder
                  : _chipIconColor(level);

              return Expanded(
                child: GestureDetector(
                  onTap: () {
                    if (!selected) _subscribeDay(day);
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Column(
                    children: [
                      Text(_shortDay(day),
                          style: TextStyle(
                              fontSize: 11,
                              color: selected ? accentCyan : textSecondary,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500)),
                      const SizedBox(height: 8),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected ? accentCyan : Colors.transparent,
                          boxShadow: selected
                              ? [
                            BoxShadow(
                              color: accentCyan.withOpacity(0.4),
                              blurRadius: 10,
                              offset: const Offset(0, 2),
                            )
                          ]
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            day.day.toString(),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: selected ? bgDarkest : textPrimary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: 20,
                        height: 3,
                        decoration: BoxDecoration(
                          color: indicatorColor,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _legendDot(Colors.greenAccent, "Low"),
              const SizedBox(width: 16),
              _legendDot(Colors.orangeAccent, "Medium"),
              const SizedBox(width: 16),
              _legendDot(Colors.redAccent, "High"),
            ],
          ),
        ],
      ),
    );
  }

  // ── Weekly chart ──────────────────────────────────────────────────────────

  Widget _buildWeeklyChart() {
    final visible = _visibleDays;
    final selectedKey = _dateKey(_selectedDay);
    final selectedMins = _weeklyTotals[selectedKey] ?? _parseTotalMins();

    final otherVals = _weeklyTotals.entries
        .where((e) => e.key != selectedKey)
        .map((e) => e.value)
        .toList();
    String? deltaText;
    Color deltaColor = textSecondary;
    IconData deltaIcon = Icons.remove_rounded;
    if (otherVals.isNotEmpty && selectedMins > 0) {
      final avg = otherVals.reduce((a, b) => a + b) / otherVals.length;
      if (avg > 0) {
        final diffPct = (((selectedMins - avg) / avg) * 100).round();
        final isLess = diffPct < 0;
        deltaColor = isLess ? Colors.greenAccent : Colors.redAccent;
        deltaIcon = isLess ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded;
        deltaText = "${diffPct.abs()}% ${isLess ? 'less' : 'more'} than yesterday";
      }
    }

    final maxMins = _weeklyTotals.values.isEmpty
        ? 60
        : _weeklyTotals.values.reduce((a, b) => a > b ? a : b);
    final chartMax = maxMins <= 0 ? 60 : maxMins;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBackground,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 12, offset: const Offset(0, 4)),
        ],
      ),
      child: !_weeklyLoaded
          ? const SizedBox(
        height: 180,
        child: Center(child: CircularProgressIndicator(color: accentCyan, strokeWidth: 2)),
      )
          : Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _isToday(_selectedDay)
                ? "Total time on screen today"
                : "Total screen time — ${_dayLabel(_selectedDay)}",
            style: const TextStyle(
                color: textSecondary, fontSize: 12, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 6),
          Text(
            selectedMins == 0 ? "—" : _fmtMins(selectedMins),
            style: const TextStyle(
                color: textPrimary,
                fontSize: 28,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.6),
          ),
          if (deltaText != null) ...[
            const SizedBox(height: 4),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(deltaIcon, color: deltaColor, size: 13),
              const SizedBox(width: 3),
              Text(deltaText,
                  style: TextStyle(
                      color: deltaColor, fontSize: 12, fontWeight: FontWeight.w700)),
            ]),
          ],
          const SizedBox(height: 20),
          SizedBox(
            height: 150,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: visible.map((day) {
                final key = _dateKey(day);
                final mins = _weeklyTotals[key] ?? 0;
                final isSelected = key == selectedKey;
                final heightFrac =
                chartMax == 0 ? 0.0 : (mins / chartMax).clamp(0.0, 1.0);

                return GestureDetector(
                  onTap: () => _subscribeDay(day),
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    width: 38,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(
                          mins > 0 ? _fmtMins(mins) : "",
                          style: TextStyle(
                            color: isSelected ? accentCyan : textSecondary,
                            fontSize: 9,
                            fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 6),
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 300),
                          height: (heightFrac * 96).clamp(4.0, 96.0),
                          width: 22,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: isSelected
                                  ? [accentCyan, accentCyan.withOpacity(0.55)]
                                  : [
                                accentCyan.withOpacity(0.45),
                                accentCyan.withOpacity(0.15),
                              ],
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(_shortDay(day),
                            style: TextStyle(
                                color: isSelected ? accentCyan : textSecondary,
                                fontSize: 10,
                                fontWeight: isSelected
                                    ? FontWeight.w700
                                    : FontWeight.w500)),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  // ── Overview cards ────────────────────────────────────────────────────────

  Widget _buildOverviewCards() {
    final cards = _buildStatData();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        _isToday(_selectedDay)
            ? "Today's Device Usage Overview"
            : "${_dayLabel(_selectedDay)}'s Overview",
        style: const TextStyle(
            color: textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 4),
      Text(
        _isToday(_selectedDay)
            ? "See how you've used your phone today"
            : "Usage summary for ${_dayLabel(_selectedDay)}",
        style: const TextStyle(color: textSecondary, fontSize: 13),
      ),
      const SizedBox(height: 16),

      Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _statCardTile(cards[0])),
                const SizedBox(width: 12),
                Expanded(child: _statCardTile(cards[1])),
              ],
            ),
          ),
          const SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _statCardTile(cards[2])),
                const SizedBox(width: 12),
                Expanded(child: _statCardTile(cards[3])),
              ],
            ),
          ),
        ],
      ),
    ]);
  }

  // ── Stat card tile ────────────────────────────────────────────────────────

  Widget _statCardTile(_StatCard card) {
    Widget? deltaWidget;

    if (card.currentVal != null &&
        card.previousVal != null &&
        card.previousVal! > 0) {
      final diff       = card.currentVal! - card.previousVal!;
      final pct        = ((diff / card.previousVal!) * 100).round().abs();
      final isPositive = diff > 0;
      final isGood     = card.deltaIsGoodWhenPositive ? isPositive : !isPositive;
      final color      = isGood ? Colors.greenAccent : Colors.redAccent;
      final arrow      = isPositive ? "↑" : "↓";

      final deltaLabel = card.label == "App Usage"
          ? "$arrow ${diff.abs()} vs yesterday"
          : "$arrow $pct% vs yesterday";

      deltaWidget = Text(
        deltaLabel,
        style: TextStyle(
            color: color,
            fontSize: 9,
            fontWeight: FontWeight.w600),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    } else if (!_reportLoaded) {
      deltaWidget = Container(
        height: 8,
        width: 30,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.1),
          borderRadius: BorderRadius.circular(4),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: card.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 8,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: card.iconBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: card.iconColor.withOpacity(0.3)),
            ),
            child: Icon(card.icon, color: card.iconColor, size: 16),
          ),

          const SizedBox(width: 10),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  card.label,
                  style: const TextStyle(
                      color: textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      height: 1.1),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),

                const SizedBox(height: 2),

                Text(
                  !_reportLoaded ? "—" : card.value,
                  style: const TextStyle(
                    color: textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),

                if (deltaWidget != null) ...[
                  const SizedBox(height: 4),
                  deltaWidget,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── App row tile ──────────────────────────────────────────────────────────

  Widget _appRowTile(AppRow row) {
    Widget icon;
    if (row.iconBytes != null) {
      icon = ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(row.iconBytes!,
            width: 36, height: 36, fit: BoxFit.cover),
      );
    } else {
      icon = Container(
        width: 36, height: 36,
        decoration: BoxDecoration(
          color: bgLighter,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(Icons.android_rounded,
            color: textSecondary, size: 20),
      );
    }
    return GestureDetector(
      onTap: () => _showAppUsageTimeline(row),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          icon,
          const SizedBox(width: 12),
          Expanded(
            child: Text(row.appName,
                style: const TextStyle(
                    color: textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500),
                overflow: TextOverflow.ellipsis),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: accentCyan.withOpacity(0.1),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: accentCyan.withOpacity(0.3)),
            ),
            child: Text(row.duration,
                style: const TextStyle(
                    color: accentCyan,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ),
        ]),
      ),
    );
  }

  // ── Show app usage timeline modal ──────────────────────────────────────────

  void _showAppUsageTimeline(AppRow row) {
    showModalBottomSheet(
      context: context,
      backgroundColor: bgDarkest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _AppUsageTimelineSheet(
        row: row,
        selectedDay: _selectedDay,
        dayLabel: _dayLabel(_selectedDay),
      ),
    );
  }

  bool _isEmptyReport(String report) =>
      report.trim().isEmpty ||
          report.contains('No app usage recorded');

  // ── Report card ───────────────────────────────────────────────────────────

  Widget _reportCard() {
    final mainRows   = _appRows.where((r) => r.durationMs >= 60000).toList();

    // Split mainRows into first 5 and remaining
    final topFiveRows = mainRows.take(5).toList();
    final remainingRows = mainRows.length > 5
        ? mainRows.sublist(5)
        : <AppRow>[];

    final othersRows = _appRows
        .where((r) => r.durationMs > 0 && r.durationMs < 60000)
        .toList();

    String total = "";
    for (final line in _rawReport.split('\n')) {
      if (line.trim().startsWith('TOTAL')) {
        final parts = line.trim().split(RegExp(r'\s{2,}'));
        if (parts.length >= 2) total = parts.last.trim();
        break;
      }
    }

    final title   = "${widget.userName} — ${_dayLabel(_selectedDay)}'s Usage";
    final isEmpty = _appRows.isEmpty && _isEmptyReport(_rawReport);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBackground,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.bar_chart_rounded,
                  color: accentCyan, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        color: textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis),
              ),
              if (_myLastUpdated.isNotEmpty)
                Text(
                  _formatTimestamp(_myLastUpdated),
                  style: const TextStyle(color: textSecondary, fontSize: 10),
                ),
            ]),
            const Divider(color: cardBorder, height: 20),
            if (isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: Column(children: [
                    Container(
                      width: 56, height: 56,
                      decoration: BoxDecoration(
                          color: accentCyan.withOpacity(0.1),
                          shape: BoxShape.circle),
                      child: const Icon(Icons.smartphone_rounded,
                          color: accentCyan, size: 28),
                    ),
                    const SizedBox(height: 12),
                    const Text("No usage recorded this day",
                        style: TextStyle(
                            color: textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        _isAndroid
                            ? "The device was either not used or the tracker "
                            "was not running on this day."
                            : "No usage data synced from your Android device "
                            "for this day.",
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: textSecondary,
                            fontSize: 12,
                            height: 1.5),
                      ),
                    ),
                  ]),
                ),
              )
            else if (topFiveRows.isEmpty &&
                remainingRows.isEmpty &&
                othersRows.isEmpty &&
                _rawReport.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(_rawReport,
                    style: const TextStyle(
                        color: textPrimary,
                        fontSize: 13,
                        height: 1.6,
                        fontFamily: "monospace")),
              )
            else ...[
                if (topFiveRows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      "No apps used for 1+ minute yet today.",
                      style: TextStyle(color: textSecondary, fontSize: 12),
                    ),
                  )
                else
                  ...topFiveRows.map(_appRowTile),

                // ✅ FIXED: Show remaining apps in same column layout
                // ── Remaining apps + View All button ────────────────────────────────
                if (remainingRows.isNotEmpty) ...[
                  // Show hidden apps ABOVE the button when expanded
                  if (_othersExpanded)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        children: remainingRows.asMap().entries.map((entry) {
                          final isLast = entry.key == remainingRows.length - 1;

                          return Column(
                            children: [
                              _appRowTile(entry.value),

                              if (!isLast)
                                Divider(
                                  color: cardBorder.withOpacity(0.3),
                                  height: 1,
                                  indent: 48,
                                ),
                            ],
                          );
                        }).toList(),
                      ),
                    ),

                  // View All button ALWAYS comes AFTER the apps
                  const SizedBox(height: 10),

                  GestureDetector(
                    onTap: () {
                      setState(() {
                        _othersExpanded = !_othersExpanded;
                      });
                    },
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: bgLighter.withOpacity(0.5),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: accentCyan.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              _othersExpanded
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.apps_rounded,
                              color: accentCyan,
                              size: 16,
                            ),
                          ),

                          const SizedBox(width: 10),

                          Expanded(
                            child: Text(
                              _othersExpanded
                                  ? "Hide Apps"
                                  : "View All (${remainingRows.length} apps)",
                              style: const TextStyle(
                                color: accentCyan,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),

                          Icon(
                            _othersExpanded
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            color: accentCyan,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],

                if (total.isNotEmpty) ...[
                  const Divider(color: cardBorder, height: 20),
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text("Total screen time",
                            style: TextStyle(
                                color: textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600)),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.greenAccent.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(total,
                              style: const TextStyle(
                                  color: Colors.greenAccent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ]),
                ],
                if (othersRows.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTap: () => {},
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: bgLighter.withOpacity(0.5),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(children: [
                        Container(
                          width: 28, height: 28,
                          decoration: BoxDecoration(
                            color: accentCyan.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.apps_rounded,
                              color: accentCyan, size: 16),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            "Others (${othersRows.length} "
                                "app${othersRows.length > 1 ? 's' : ''}"
                                " · < 1 min each)",
                            style: const TextStyle(
                                color: accentCyan,
                                fontSize: 12,
                                fontWeight: FontWeight.w600),
                          ),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Column(
                    children: othersRows.asMap().entries.map((entry) {
                      final isLast = entry.key == othersRows.length - 1;
                      return Column(
                        children: [
                          _appRowTile(entry.value),
                          if (!isLast)
                            Divider(
                              color: cardBorder.withOpacity(0.3),
                              height: 1,
                              indent: 48,
                            ),
                        ],
                      );
                    }).toList(),
                  ),
                ],
              ],
          ]),
    );
  }

  // ── Date range helper ─────────────────────────────────────────────────────

  List<DateTime> get _visibleDays =>
      _days.sublist(_weekStartIndex, _weekStartIndex + 7);

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: bgDarkest,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: Padding(
          padding: const EdgeInsets.all(8.0),
          child: GestureDetector(
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ProfileScreen(
                    userEmail: widget.userEmail,
                    userName: widget.userName,
                  ),
                ),
              ).then((_) {
                _loadProfileImage();
              });
            },
            child: Container(
              decoration: BoxDecoration(
                color: accentCyan.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: accentCyan.withOpacity(0.3)),
              ),
              child: _profileImage != null
                  ? ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  _profileImage!,
                  fit: BoxFit.cover,
                ),
              )
                  : Center(
                child: Text(
                  _getInitials(widget.userName),
                  style: const TextStyle(
                    color: accentCyan,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ),
        title: Text(
          _currentIndex == 0
              ? "${widget.userName}'s Dashboard"
              : _currentIndex == 1
              ? "Wellness"
              : "My People",
          style: const TextStyle(
              color: textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.0),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.notifications_none_rounded, color: textPrimary),
            tooltip: "Notifications",
            onPressed: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text("No new notifications")),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.logout_rounded, color: textPrimary),
            tooltip: "Sign out",
            onPressed: _signOut,
          )
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [bgDarkest, bgLighter, bgDarkest],
          ),
        ),
        child: SafeArea(
          child: _currentIndex == 0
              ? _buildMyReportTab()
              : _currentIndex == 1
              ? const SleepTimersTab()
              : LovedOnesTab(
            userEmail: widget.userEmail,
            userName: widget.userName,
          ),
        ),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: cardBorder, width: 1)),
        ),
        child: BottomNavigationBar(
          backgroundColor: bgDarkest,
          selectedItemColor: accentCyan,
          unselectedItemColor: textSecondary,
          elevation: 0,
          currentIndex: _currentIndex,
          onTap: (i) => setState(() => _currentIndex = i),
          items: const [
            BottomNavigationBarItem(
                icon: Icon(Icons.bar_chart_rounded), label: "My Report"),
            BottomNavigationBarItem(
                icon: Icon(Icons.psychology_rounded), label: "Wellness"),
            BottomNavigationBarItem(
                icon: Icon(Icons.favorite_outlined), label: "My People"),
          ],
        ),
      ),
    );
  }

  Widget _buildMyReportTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [

            const SizedBox(height: 20),
            _buildDateCard(),
            const SizedBox(height: 16),
            _buildWeeklyChart(),
            const SizedBox(height: 24),
            _buildOverviewCards(),
            const SizedBox(height: 24),

            if (!_isAndroid) _buildIosBanner(),

            if (_isAndroid && _localLoaded && !_permissionGranted) ...[
              _buildPermissionCard(),
              const SizedBox(height: 16),
            ],

            if (_isAndroid && _usingLocalData && _isToday(_selectedDay))
              _buildLocalDataBanner()
            else if (_isAndroid &&
                _usingLocalData &&
                !_isToday(_selectedDay))
              _buildLocalPastBanner(),

            if (!_reportLoaded && _permissionGranted)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Column(children: [
                    CircularProgressIndicator(
                        color: accentCyan, strokeWidth: 2),
                    SizedBox(height: 12),
                    Text("Loading your report…",
                        style:
                        TextStyle(color: textSecondary, fontSize: 13)),
                  ]),
                ),
              )
            else if (_reportLoaded)
              _reportCard(),

            const SizedBox(height: 16),
            _buildStatusChips(),
            const SizedBox(height: 24),

            if (_isAndroid) const AppTimersCard(),

            const SizedBox(height: 20),
          ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// APP USAGE TIMELINE SHEET - ✅ FIXED CHART TIMING
// ─────────────────────────────────────────────────────────────────────────────

class _AppUsageTimelineSheet extends StatefulWidget {
  final AppRow row;
  final DateTime selectedDay;
  final String dayLabel;

  const _AppUsageTimelineSheet({
    required this.row,
    required this.selectedDay,
    required this.dayLabel,
  });

  @override
  State<_AppUsageTimelineSheet> createState() => _AppUsageTimelineSheetState();
}

class _AppUsageTimelineSheetState extends State<_AppUsageTimelineSheet> {
  late Future<List<Map<String, dynamic>>> _sessionsFuture;

  @override
  void initState() {
    super.initState();
    _sessionsFuture = _fetchAppSessions();
  }

  Future<List<Map<String, dynamic>>> _fetchAppSessions() async {
    const channel = MethodChannel('com.example.untitled5/usage');
    try {
      final dateKey = "${widget.selectedDay.year.toString().padLeft(4, '0')}-"
          "${widget.selectedDay.month.toString().padLeft(2, '0')}-"
          "${widget.selectedDay.day.toString().padLeft(2, '0')}";

      final result = await channel.invokeMethod<String>(
        'getAppSessions',
        {
          'packageName': widget.row.packageName,
          'dateKey': dateKey,
        },
      );

      if (result != null) {
        final json = jsonDecode(result) as Map<String, dynamic>;
        final sessionsArray = json['sessions'] as List?;
        if (sessionsArray != null) {
          return List<Map<String, dynamic>>.from(
            sessionsArray.map((s) => Map<String, dynamic>.from(s as Map)),
          );
        }
      }
      return [];
    } catch (e) {
      print('Error fetching sessions: $e');
      return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: bgDarkest,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: cardBorder, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.row.appName,
                    style: const TextStyle(
                      color: textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: bgLighter,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.close_rounded,
                      color: textSecondary,
                      size: 20,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: cardBorder, height: 1),
          // Timeline content
          Flexible(
            child: SingleChildScrollView(
              child: FutureBuilder<List<Map<String, dynamic>>>(
                future: _sessionsFuture,
                builder: (ctx, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            CircularProgressIndicator(
                              color: accentCyan,
                              strokeWidth: 2,
                            ),
                            SizedBox(height: 12),
                            Text(
                              "Loading timeline…",
                              style: TextStyle(
                                color: textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  if (snapshot.hasError) {
                    return Container(
                      margin: const EdgeInsets.all(16),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.redAccent.withOpacity(0.3),
                        ),
                      ),
                      child: Text(
                        "Unable to load session data",
                        style: TextStyle(
                          color: Colors.redAccent.withOpacity(0.8),
                          fontSize: 12,
                        ),
                      ),
                    );
                  }

                  final sessions = snapshot.data ?? [];

                  if (sessions.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: Text(
                          "No sessions recorded",
                          style: TextStyle(
                            color: textSecondary.withOpacity(0.7),
                            fontSize: 13,
                          ),
                        ),
                      ),
                    );
                  }

                  return _buildTimelineVisualization(sessions);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── APP USAGE TIMELINE SHEET - ✅ FIXED CHART TIMING & HOURLY CALCULATION
  // This section contains ONLY the fixed _buildTimelineVisualization method
  Widget _buildTimelineVisualization(List<Map<String, dynamic>> sessions) {
    // Filter out sessions with 0 duration
    final validSessions = sessions
        .where((s) => ((s['durationMinutes'] as num?)?.toInt() ?? 0) > 0)
        .toList();

    if (validSessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            "No active sessions recorded",
            style: TextStyle(
              color: textSecondary.withOpacity(0.7),
              fontSize: 13,
            ),
          ),
        ),
      );
    }

    // Calculate total duration
    double totalMinutes = 0.0;

    for (final session in validSessions) {
      totalMinutes +=
          (session['durationMinutes'] as num?)?.toDouble() ?? 0.0;
    }

    // ✅ FIXED v2: Corrected hourly calculation with validation & debugging
    final hourlyData = <int, double>{};
    for (int i = 0; i < 24; i++) {
      hourlyData[i] = 0.0;
    }

    // DEBUG: Log all sessions
    print('╔════════════════════════════════════════════════════════════╗');
    print('║          SESSION DATA - HOURLY BREAKDOWN DEBUG             ║');
    print('╚════════════════════════════════════════════════════════════╝');
    print('Total Sessions: ${validSessions.length}');
    print('Total Minutes: $totalMinutes');
    print('---');

    for (int i = 0; i < validSessions.length; i++) {
      final session = validSessions[i];
      final startMins = (session['startMinutes'] as num?)?.toInt() ?? 0;
      final durMins = (session['durationMinutes'] as num?)?.toInt() ?? 0;
      final endMins = startMins + durMins;
      final startHour = startMins ~/ 60;
      final startMinuteInHour = startMins % 60;
      final endHour = (endMins > 0) ? ((endMins - 1) ~/ 60) : 0;

      print('Session #$i: ${startHour.toString().padLeft(2, '0')}:${startMinuteInHour.toString().padLeft(2, '0')} (${startMins}m total) → ${durMins}m duration → ends at ${endMins}m');
    }
    print('---');

    // Process each session
    for (final session in validSessions) {
      final startMinutes =
          (session['startMinutes'] as num?)?.toDouble() ?? 0.0;

      final durationMinutes =
          (session['durationMinutes'] as num?)?.toDouble() ?? 0.0;

      // Validate session
      if (startMinutes < 0 ||
          startMinutes >= 1440 ||
          durationMinutes <= 0) {
        print(
          '⚠️ INVALID SESSION: '
              'start=$startMinutes, duration=$durationMinutes',
        );
        continue;
      }

      double endMinutes = startMinutes + durationMinutes;

      // Don't allow a session beyond midnight
      if (endMinutes > 1440.0) {
        endMinutes = 1440.0;
      }

      double currentMinute = startMinutes;

      double allocatedMinutes = 0.0;

      // Distribute the session accurately across hours.
      //
      // Example:
      // 8:50 PM -> 9:20 PM
      //
      // 20:00 hour = 10 minutes
      // 21:00 hour = 20 minutes
      //
      while (currentMinute < endMinutes) {
        final currentHour = (currentMinute ~/ 60);

        if (currentHour >= 24) {
          break;
        }

        final hourEnd = (currentHour + 1) * 60.0;

        final minutesInThisHour =
            (endMinutes < hourEnd ? endMinutes : hourEnd) -
                currentMinute;

        if (minutesInThisHour > 0) {
          hourlyData[currentHour] =
              (hourlyData[currentHour] ?? 0.0) +
                  minutesInThisHour;

          allocatedMinutes += minutesInThisHour;
        }

        currentMinute += minutesInThisHour;
      }

      print(
        'SESSION: '
            '${session['startTime']} → ${session['endTime']} '
            'duration=${durationMinutes.toStringAsFixed(2)} min',
      );

      print(
        'ALLOCATED: '
            '${allocatedMinutes.toStringAsFixed(2)} min',
      );
    }

    print('---');
    print('HOURLY DISTRIBUTION:');
    for (int h = 0; h < 24; h++) {
      final mins = hourlyData[h]!;
      if (mins > 0) {
        final bar = '█' * (mins ~/ 5).clamp(0, 20);
        print('${h.toString().padLeft(2, '0')}:00 → ${h.toString().padLeft(2, '0')}:59 │ ${mins.toStringAsFixed(1)}m $bar');
      }
    }
    print('╚════════════════════════════════════════════════════════════╝');

    // Find max value for scaling (minimum 60 for sensible chart)
    final maxMinutes = hourlyData.values.isEmpty
        ? 60.0
        : hourlyData.values.reduce((a, b) => a > b ? a : b);
    final chartMax = (maxMinutes <= 0 ? 60.0 : maxMinutes).toInt();

    // Calculate daily average (7-day average would be better with historical data)
    final dailyAverage = (totalMinutes / 7).round();

    // Format time helper
    String formatMinutes(int mins) {
      final hours = mins ~/ 60;
      final remaining = mins % 60;
      if (hours == 0) return "${remaining}m";
      if (remaining == 0) return "${hours}h";
      return "${hours}h ${remaining.toString().padLeft(2, '0')}m";
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Screen Time Header
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "Screen Time",
                style: TextStyle(
                  color: textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                formatMinutes(totalMinutes.round()),
                style: const TextStyle(
                  color: textPrimary,
                  fontSize: 32,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // ✅ FIXED: Accurate bar chart visualization
          SizedBox(
            height: 160,
            child: Stack(
              children: [
                // Grid lines and labels
                Positioned.fill(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Y-axis labels
                      SizedBox(
                        width: 40,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              "${(chartMax / 60).toStringAsFixed(0)}h",
                              style: TextStyle(
                                color: textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              "${(chartMax / 120).toStringAsFixed(0)}h",
                              style: TextStyle(
                                color: textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              "0",
                              style: TextStyle(
                                color: textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Chart area with grid
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Container(height: 1, color: cardBorder.withOpacity(0.5)),
                            Container(height: 1, color: cardBorder.withOpacity(0.5)),
                            Container(height: 1, color: cardBorder.withOpacity(0.5)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Bars - CORRECTED: Directly index hours 0-23
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 48),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: List.generate(24, (hour) {
                        final mins = hourlyData[hour] ?? 0.0;
                        final heightPercent = chartMax == 0
                            ? 0.0
                            : (mins / chartMax).clamp(0.0, 1.0);

                        // Color: cyan for data, dim gray for empty
                        final barColor = mins > 0
                            ? accentCyan
                            : accentCyan.withOpacity(0.15);

                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 1.5),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                // Show value label above bar
                                if (mins > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 2),
                                    child: Text(
                                      mins.toStringAsFixed(0),
                                      style: TextStyle(
                                        color: accentCyan,
                                        fontSize: 7,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                Container(
                                  width: double.infinity,
                                  height: (heightPercent * 140).clamp(2.0, 140.0),
                                  decoration: BoxDecoration(
                                    color: barColor,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // X-axis time labels - EXACT ALIGNMENT
          Padding(
            padding: const EdgeInsets.only(left: 40),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: const [
                Text("12 AM", style: TextStyle(color: textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("6 AM", style: TextStyle(color: textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("12 PM", style: TextStyle(color: textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("6 PM", style: TextStyle(color: textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Daily Average & Sessions Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Daily Average",
                    style: TextStyle(
                      color: textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    formatMinutes(dailyAverage),
                    style: const TextStyle(
                      color: textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    "Sessions",
                    style: TextStyle(
                      color: textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    validSessions.length.toString(),
                    style: const TextStyle(
                      color: textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            "Updated today at ${DateTime.now().toString().substring(11, 16)}",
            style: TextStyle(
              color: textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// APP ROW MODEL
// ─────────────────────────────────────────────────────────────────────────────

class AppRow {
  final String packageName;
  final String appName;
  final String duration;
  final int durationMs;
  final Uint8List? iconBytes;

  AppRow({
    required this.packageName,
    required this.appName,
    required this.duration,
    required this.durationMs,
    this.iconBytes,
  });
}