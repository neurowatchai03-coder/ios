import 'safe_channel.dart';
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
import 'content_analysis_tab.dart' hide ProfileScreen;
import 'app_timers_widgets.dart';
import 'profile_screen.dart';
import 'habits_screens.dart';
import 'focus_screen.dart';
import 'ai_assistant_screen.dart';
import 'notification_insights_screen.dart';
import 'permissions_screen.dart';
import 'theme_manager.dart';
import 'package:firebase_auth/firebase_auth.dart';

enum _StatusLevel { good, moderate, bad, neutral }

class _ChipData {
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String label;
  final String statusText;
  final _StatusLevel level;

  _ChipData({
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

  Dashboard({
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

  _StatCard({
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
  // ── Theme-aware colors ──────────────────────────────────────────────────────
  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _bgDarkest => _isDark ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _bgLighter => _isDark ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _accentCyan => _isDark ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _textPrimary => _isDark ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _textSecondary => _isDark ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _cardBackground => _isDark ? AppTheme.darkCardBackground : AppTheme.lightCardBackground;
  Color get _cardBorder => _isDark ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;

  static final MethodChannel _channel =
  SafeChannel('com.example.untitled5/usage');

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  int _currentIndex = 0;

  Uint8List? _profileImage;

  final List<DateTime> _days = List.generate(
    30,
        (i) => DateTime.now().subtract(Duration(days: 29 - i)),
  );
  late DateTime _selectedDay = _days.last;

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
  bool _refreshingBars = false;
  Timer? _autoTimer;

  // ── Notification State ────────────────────────────────────────────────────
  StreamSubscription? _notifSub;
  int _notificationCount = 0;
  bool _showNotificationsView = false;
  List<Map<String, dynamic>> _notificationsList = [];

  @override
  void initState() {
    super.initState();
    _subscribeDay(_selectedDay);
    _listenForNotifications();
    if (_isAndroid) {
      Future.microtask(_loadLocalDaysWithData);
      Future.microtask(_checkFirebaseDaysWithData);
      Future.microtask(() => _refreshWeeklyBars(resubscribe: false));
      Future.microtask(_loadProfileImage);
    } else {
      setState(() {
        _localDaysChecked  = true;
        _localLoaded       = true;
        _permissionGranted = true;
      });
      Future.microtask(_checkFirebaseDaysWithData);
      Future.microtask(() => _refreshWeeklyBars(resubscribe: false));
    }
    // Keep the bars fresh without user action.
    _autoTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && !_refreshingBars) _loadWeeklyTotals();
    });
  }

  @override
  void dispose() {
    _reportSub?.cancel();
    _notifSub?.cancel();
    _autoTimer?.cancel();
    super.dispose();
  }

  // ── Notifications Actions & Listeners ─────────────────────────────────────
  void _listenForNotifications() {
    _notifSub = FirebaseFirestore.instance
        .collection("shares")
        .doc(widget.userEmail)
        .collection("connections")
        .snapshots()
        .listen((snap) {
      int unreadCount = 0;
      List<Map<String, dynamic>> notifs = [];

      for (final doc in snap.docs) {
        final data = doc.data();
        final email = doc.id;

        final incShare = data["incomingShareStatus"] as String?;
        final incReq = data["incomingRequestStatus"] as String?;
        final shareStatus = data["shareStatus"] as String?;
        final reqStatus = data["requestStatus"] as String?;

        if (incShare == "pending" && !(data["incShareDeleted"] ?? false)) {
          final isNew = !(data["incShareRead"] ?? false);
          if (isNew) unreadCount++;
          notifs.add({'email': email, 'msg': 'Wants to share their report with you', 'isNew': isNew, 'type': 'incShare'});
        }

        if (incReq == "pending" && !(data["incReqDeleted"] ?? false)) {
          final isNew = !(data["incReqRead"] ?? false);
          if (isNew) unreadCount++;
          notifs.add({'email': email, 'msg': 'Requested to view your report', 'isNew': isNew, 'type': 'incReq'});
        }

        if (shareStatus == "accepted" && !(data["shareAcceptedDeleted"] ?? false)) {
          final isNew = !(data["shareAcceptedRead"] ?? false);
          if (isNew) unreadCount++;
          notifs.add({'email': email, 'msg': 'Accepted your share request', 'isNew': isNew, 'type': 'shareAccepted'});
        }

        if (reqStatus == "accepted" && !(data["reqAcceptedDeleted"] ?? false)) {
          final isNew = !(data["reqAcceptedRead"] ?? false);
          if (isNew) unreadCount++;
          notifs.add({'email': email, 'msg': 'Accepted your request to view their report', 'isNew': isNew, 'type': 'reqAccepted'});
        }
      }

      if (mounted) {
        setState(() {
          _notificationCount = unreadCount;
          _notificationsList = notifs;
        });
      }
    });
  }

  Future<void> _markAsRead(String email, String type) async {
    try {
      await FirebaseFirestore.instance
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(email)
          .set({"${type}Read": true}, SetOptions(merge: true));
    } catch (e) {
      debugPrint("Error marking as read: $e");
    }
  }

  Future<void> _deleteNotif(String email, String type) async {
    try {
      await FirebaseFirestore.instance
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(email)
          .set({"${type}Deleted": true}, SetOptions(merge: true));
    } catch (e) {
      debugPrint("Error deleting notification: $e");
    }
  }

  Future<void> _markAllAsRead() async {
    final batch = FirebaseFirestore.instance.batch();
    for (final notif in _notificationsList) {
      if (notif['isNew']) {
        final docRef = FirebaseFirestore.instance
            .collection("shares")
            .doc(widget.userEmail)
            .collection("connections")
            .doc(notif['email']);
        batch.set(docRef, {"${notif['type']}Read": true}, SetOptions(merge: true));
      }
    }
    await batch.commit();
  }

  Future<void> _deleteAllNotifs() async {
    final batch = FirebaseFirestore.instance.batch();
    for (final notif in _notificationsList) {
      final docRef = FirebaseFirestore.instance
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(notif['email']);
      batch.set(docRef, {"${notif['type']}Deleted": true}, SetOptions(merge: true));
    }
    await batch.commit();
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
        final t = (json['totalMins'] as num?)?.toInt();
        if (t != null) _weeklyTotals[_dateKey(day)] = t;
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

  Future<void> _loadProfileImage() async {
    try {
      if (widget.userEmail.isEmpty) return;

      final directory = await getApplicationDocumentsDirectory();
      final imageFile = File('${directory.path}/profile_image_${widget.userEmail.hashCode}.png');

      if (await imageFile.exists()) {
        final bytes = await imageFile.readAsBytes();
        if (mounted) {
          setState(() => _profileImage = bytes);
        }
      }
    } catch (e) {
      debugPrint('Error loading profile image: $e');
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

  /// Cheap: reads the 7 visible days from Firestore and merges them in.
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

    // Firestore's "today" doc is only as fresh as the last background upload
    // (every 30s), so a plain merge here can overwrite a more current local
    // total with a stale one. Recompute today live from the device so the
    // weekly bar never regresses behind the header's number.
    if (_isAndroid && _permissionGranted) {
      final todayKey = _dateKey(DateTime.now());
      try {
        final raw = await _channel.invokeMethod<String>('getTodayUsage');
        if (raw != null) {
          final j = jsonDecode(raw) as Map<String, dynamic>;
          totals[todayKey] = (j['totalMins'] as num?)?.toInt() ?? totals[todayKey] ?? 0;
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _weeklyTotals = {..._weeklyTotals, ...totals};
        _weeklyLoaded = true;
      });
    }
  }

  /// Full reload (used on start, week navigation and the refresh button):
  /// Firestore first, then — on Android — recompute each visible day from the
  /// device so bars are correct even when the cloud copy is missing/stale.
  Future<void> _refreshWeeklyBars({bool resubscribe = true}) async {
    if (_refreshingBars) return;
    if (mounted) setState(() => _refreshingBars = true);
    try {
      await _loadWeeklyTotals();

      if (_isAndroid && _permissionGranted) {
        for (final day in _visibleDays) {
          final key = _dateKey(day);
          try {
            final raw = _isToday(day)
                ? await _channel.invokeMethod<String>('getTodayUsage')
                : await _channel.invokeMethod<String>('getUsageForDate', {'dateKey': key});
            if (raw != null && mounted) {
              final j = jsonDecode(raw) as Map<String, dynamic>;
              final t = (j['totalMins'] as num?)?.toInt() ?? 0;
              setState(() => _weeklyTotals[key] = t);
            }
          } on PlatformException catch (e) {
            if (e.code == 'PERMISSION_DENIED') {
              if (mounted) setState(() => _permissionGranted = false);
              break;
            }
          } catch (_) {}
        }
      }
      if (mounted) setState(() => _weeklyLoaded = true);
      _checkFirebaseDaysWithData();
      if (resubscribe && mounted) _subscribeDay(_selectedDay);
    } finally {
      if (mounted) setState(() => _refreshingBars = false);
    }
  }

  int _minsFor(String key) {
    if (key == _dateKey(_selectedDay) && _reportLoaded && !_isEmptyReport(_rawReport)) {
      final live = _parseTotalMins();
      if (live > 0) return live;
    }
    return _weeklyTotals[key] ?? 0;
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

  _StatusLevel _dayStatusLevel(int mins) {
    if (mins <= 0) return _StatusLevel.neutral;
    if (mins <= 120) return _StatusLevel.good;
    if (mins <= 240) return _StatusLevel.moderate;
    return _StatusLevel.bad;
  }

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
    // duration is always the LAST token of the line (before "|package"): "1h 05m", "12m" or "45s"
    final durationRe = RegExp(r'(\d+h\s+\d+m|\d+h|\d+m|\d+s)\s*$');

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
          final t = (data["totalMins"] as num?)?.toInt();
          if (t != null) _weeklyTotals[_dateKey(day)] = t;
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

  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bgLighter,
        title: Text(
          "Sign Out?",
          style: TextStyle(
            color: _textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Text(
          "Are you sure you want to sign out? You'll need to log in again to access your dashboard.",
          style: TextStyle(
            color: _textSecondary,
            fontSize: 14,
            height: 1.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              "Cancel",
              style: TextStyle(
                color: _accentCyan,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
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
    await FirebaseAuth.instance.signOut();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => LoginScreen()),
    );
  }

  // ── Stat cards ────────────────────────────────────────────────────────────

  List<_StatCard> _buildStatData() {
    final totalMins = _parseTotalMins();
    final appCount  = _appRows.where((r) => r.durationMs > 0).length;
    return [
      _StatCard(
        icon: Icons.smartphone_outlined,
        iconColor: _accentCyan,
        iconBg: _accentCyan.withOpacity(0.15),
        cardBg: _cardBackground,
        label: "Screen Time",
        value: totalMins == 0 ? "—" : _fmtMins(totalMins),
        currentVal: totalMins,
        previousVal: _prevTotalMins,
        deltaIsGoodWhenPositive: false,
      ),
      _StatCard(
        icon: Icons.grid_view_rounded,
        iconColor: Color(0xFF6C5CE7),
        iconBg: Color(0xFF6C5CE7).withOpacity(0.15),
        cardBg: _cardBackground,
        label: "App Usage",
        value: appCount == 0 ? "—" : "$appCount Apps",
        currentVal: appCount,
        previousVal: _prevApps,
        deltaIsGoodWhenPositive: false,
      ),
      _StatCard(
        icon: Icons.track_changes_rounded,
        iconColor: Colors.blue,
        iconBg: Colors.blue.withOpacity(0.15),
        cardBg: _cardBackground,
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
        cardBg: _cardBackground,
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
      case _StatusLevel.good:     return Colors.blue;
      case _StatusLevel.moderate: return Colors.orangeAccent;
      case _StatusLevel.bad:      return Colors.redAccent;
      case _StatusLevel.neutral:  return Colors.grey;
    }
  }

  Color _chipIconBg(_StatusLevel level) {
    switch (level) {
      case _StatusLevel.good:     return Colors.blue.withOpacity(0.15);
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
            padding: EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: _cardBackground,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _cardBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 10,
                  offset: Offset(0, 3),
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
                SizedBox(height: 10),
                Text(entry.value.label,
                    style: TextStyle(
                        color: _textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w500),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                SizedBox(height: 4),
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
      margin: EdgeInsets.only(bottom: 14),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: _accentCyan.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _accentCyan.withOpacity(0.4)),
      ),
      child: Row(children: [
        Icon(Icons.info_outline_rounded, color: _accentCyan, size: 18),
        SizedBox(width: 10),
        Expanded(
          child: Text(
            "Screen time tracking is available on Android only. "
                "Cloud-synced reports from your Android device will appear here.",
            style: TextStyle(
                color: _accentCyan,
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
      padding: EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Color(0xFF1F1A0A),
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
            child: Icon(Icons.lock_clock_rounded,
                color: Colors.orangeAccent, size: 22),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("Usage Access Required",
                      style: TextStyle(
                          color: _textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700)),
                  SizedBox(height: 2),
                  Text("Grant permission to see your app usage",
                      style: TextStyle(color: _textSecondary, fontSize: 12)),
                ]),
          ),
        ]),
        SizedBox(height: 14),
        Text(
          "To show your screen time and app usage report, this app needs "
              "Usage Access permission.\n\nGo to Settings → Apps → Special App "
              "Access → Usage Access and enable it for this app.",
          style: TextStyle(color: _textPrimary, fontSize: 12, height: 1.6),
        ),
        SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: ElevatedButton.icon(
            onPressed: _openUsageSettings,
            icon: Icon(Icons.settings_rounded, size: 18),
            label: Text("Open Usage Access Settings",
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orangeAccent,
              foregroundColor: _bgDarkest,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
          ),
        ),
        SizedBox(height: 10),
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
                _refreshWeeklyBars(resubscribe: false);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text("Permission granted! Loading your data…"),
                    duration: Duration(seconds: 2),
                  ),
                );
              }
            },
            icon: Icon(Icons.refresh_rounded, size: 16),
            label: Text("I've granted it — refresh",
                style: TextStyle(fontSize: 12)),
            style: TextButton.styleFrom(
                foregroundColor: Colors.orangeAccent),
          ),
        ),
      ]),
    );
  }

  Widget _buildLocalDataBanner() => Container(
    margin: EdgeInsets.only(bottom: 14),
    padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: _accentCyan.withOpacity(0.1),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: _accentCyan.withOpacity(0.4)),
    ),
    child: Row(children: [
      SizedBox(
        width: 14, height: 14,
        child: CircularProgressIndicator(
            color: _accentCyan, strokeWidth: 2),
      ),
      SizedBox(width: 10),
      Expanded(
        child: Text(
          "Showing live on-device data — syncing to cloud…",
          style: TextStyle(
              color: _accentCyan,
              fontSize: 12,
              fontWeight: FontWeight.w500),
        ),
      ),
    ]),
  );

  Widget _buildLocalPastBanner() => Container(
    margin: EdgeInsets.only(bottom: 14),
    padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: Color(0xFF6C5CE7).withOpacity(0.1),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Color(0xFF6C5CE7).withOpacity(0.4)),
    ),
    child: Row(children: [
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
        SizedBox(width: 6),
        Text(label,
            style: TextStyle(
                color: _textSecondary,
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
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardBackground,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 10,
            offset: Offset(0, 3),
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
                style: TextStyle(
                    color: _textPrimary,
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
                      _refreshWeeklyBars(resubscribe: false);
                    }
                        : null,
                    child: Icon(Icons.chevron_left_rounded,
                        color: canGoBack
                            ? _textSecondary
                            : _textSecondary.withOpacity(0.25),
                        size: 22),
                  ),
                  SizedBox(width: 14),
                  GestureDetector(
                    onTap: canGoForward
                        ? () {
                      setState(() {
                        _weekStartIndex =
                            (_weekStartIndex + 7).clamp(0, _days.length - 7);
                      });
                      _refreshWeeklyBars(resubscribe: false);
                    }
                        : null,
                    child: Icon(Icons.chevron_right_rounded,
                        color: canGoForward
                            ? _textSecondary
                            : _textSecondary.withOpacity(0.25),
                        size: 22),
                  ),
                ],
              ),
            ],
          ),
          SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: visible.map((day) {
              final selected = _dateKey(day) == _dateKey(_selectedDay);
              final key = _dateKey(day);
              final hasVal = selected || _weeklyTotals[key] != null;
              final mins = hasVal ? _minsFor(key) : null;
              final level =
              mins == null ? _StatusLevel.neutral : _dayStatusLevel(mins);
              final indicatorColor = level == _StatusLevel.neutral
                  ? _cardBorder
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
                              color: selected ? _accentCyan : _textSecondary,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500)),
                      SizedBox(height: 8),
                      AnimatedContainer(
                        duration: Duration(milliseconds: 200),
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected ? _accentCyan : Colors.transparent,
                          boxShadow: selected
                              ? [
                            BoxShadow(
                              color: _accentCyan.withOpacity(0.4),
                              blurRadius: 10,
                              offset: Offset(0, 2),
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
                              color: selected ? _bgDarkest : _textPrimary,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: 8),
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
          SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _legendDot(Colors.blue, "Low"),
              SizedBox(width: 16),
              _legendDot(Colors.orangeAccent, "Medium"),
              SizedBox(width: 16),
              _legendDot(Colors.redAccent, "High"),
            ],
          ),
        ],
      ),
    );
  }

  // ── Weekly chart ──────────────────────────────────────────────────────────

  Widget _buildRefreshButton() {
    return GestureDetector(
      onTap: _refreshingBars ? null : () => _refreshWeeklyBars(),
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: _accentCyan.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _accentCyan.withOpacity(0.3)),
        ),
        child: Center(
          child: _refreshingBars
              ? SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(color: _accentCyan, strokeWidth: 2),
          )
              : Icon(Icons.refresh_rounded, color: _accentCyan, size: 20),
        ),
      ),
    );
  }

  Widget _buildWeeklyChart() {
    final visible = _visibleDays;
    final selectedKey = _dateKey(_selectedDay);
    final selectedMins = _minsFor(selectedKey);

    // Compare with the previous calendar day (when we have it).
    final prevKey = _dateKey(_selectedDay.subtract(Duration(days: 1)));
    final prevMins = _weeklyTotals[prevKey];
    String? deltaText;
    Color deltaColor = _textSecondary;
    IconData deltaIcon = Icons.remove_rounded;
    if (prevMins != null && prevMins > 0 && selectedMins > 0) {
      final diffPct = (((selectedMins - prevMins) / prevMins) * 100).round();
      final isLess = diffPct < 0;
      deltaColor = isLess ? Colors.blue : Colors.redAccent;
      deltaIcon = isLess ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded;
      deltaText = "${diffPct.abs()}% ${isLess ? 'less' : 'more'} than yesterday";
    }

    int maxMins = 0;
    for (final d in visible) {
      final v = _minsFor(_dateKey(d));
      if (v > maxMins) maxMins = v;
    }
    final chartMax = maxMins <= 0 ? 60 : maxMins;

    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardBackground,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 12, offset: Offset(0, 4)),
        ],
      ),
      child: Stack(
        children: [
          !_weeklyLoaded
              ? SizedBox(
            height: 180,
            child: Center(child: CircularProgressIndicator(color: _accentCyan, strokeWidth: 2)),
          )
              : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(right: 44),
                child: Text(
                  _isToday(_selectedDay)
                      ? "Total time on screen today"
                      : "Total screen time — ${_dayLabel(_selectedDay)}",
                  style: TextStyle(
                      color: _textSecondary, fontSize: 12, fontWeight: FontWeight.w500),
                ),
              ),
              SizedBox(height: 6),
              Text(
                selectedMins == 0 ? "—" : _fmtMins(selectedMins),
                style: TextStyle(
                    color: _textPrimary,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.6),
              ),
              if (deltaText != null) ...[
                SizedBox(height: 4),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(deltaIcon, color: deltaColor, size: 13),
                  SizedBox(width: 3),
                  Text(deltaText,
                      style: TextStyle(
                          color: deltaColor, fontSize: 12, fontWeight: FontWeight.w700)),
                ]),
              ],
              SizedBox(height: 20),
              SizedBox(
                height: 150,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: visible.map((day) {
                    final key = _dateKey(day);
                    final mins = _minsFor(key);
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
                                color: isSelected ? _accentCyan : _textSecondary,
                                fontSize: 9,
                                fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 6),
                            AnimatedContainer(
                              duration: Duration(milliseconds: 300),
                              height: (heightFrac * 96).clamp(4.0, 96.0),
                              width: 22,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: isSelected
                                      ? [_accentCyan, _accentCyan.withOpacity(0.55)]
                                      : [
                                    _accentCyan.withOpacity(0.45),
                                    _accentCyan.withOpacity(0.15),
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            SizedBox(height: 8),
                            Text(_shortDay(day),
                                style: TextStyle(
                                    color: isSelected ? _accentCyan : _textSecondary,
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
          // Refresh button — top right of the bar-chart card
          Positioned(top: 0, right: 0, child: _buildRefreshButton()),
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
        style: TextStyle(
            color: _textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w700),
      ),
      SizedBox(height: 4),
      Text(
        _isToday(_selectedDay)
            ? "See how you've used your phone today"
            : "Usage summary for ${_dayLabel(_selectedDay)}",
        style: TextStyle(color: _textSecondary, fontSize: 13),
      ),
      SizedBox(height: 16),

      Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _statCardTile(cards[0])),
                SizedBox(width: 12),
                Expanded(child: _statCardTile(cards[1])),
              ],
            ),
          ),
          SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _statCardTile(cards[2])),
                SizedBox(width: 12),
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
      final color      = isGood ? Colors.blue : Colors.redAccent;
      final arrow      = isPositive ? "↑" : "↓";

      // Compared day = the day BEFORE the selected one.
      final prevLabel = _isToday(_selectedDay)
          ? "yesterday"
          : _dayLabel(_selectedDay.subtract(Duration(days: 1)));

      final deltaLabel = card.label == "App Usage"
          ? "$arrow ${diff.abs()} vs $prevLabel"
          : "$arrow $pct% vs $prevLabel";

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
      padding: EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: card.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 8,
            offset: Offset(0, 4),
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

          SizedBox(width: 10),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  card.label,
                  style: TextStyle(
                      color: _textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      height: 1.1),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),

                SizedBox(height: 2),

                Text(
                  !_reportLoaded ? "—" : card.value,
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),

                if (deltaWidget != null) ...[
                  SizedBox(height: 4),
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
          color: _bgLighter,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(Icons.android_rounded,
            color: _textSecondary, size: 20),
      );
    }
    return GestureDetector(
      onTap: () => _showAppUsageTimeline(row),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          icon,
          SizedBox(width: 12),
          Expanded(
            child: Text(row.appName,
                style: TextStyle(
                    color: _textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500),
                overflow: TextOverflow.ellipsis),
          ),
          Container(
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: _accentCyan.withOpacity(0.1),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: _accentCyan.withOpacity(0.3)),
            ),
            child: Text(row.duration,
                style: TextStyle(
                    color: _accentCyan,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ),
          SizedBox(width: 8),
          Icon(Icons.keyboard_arrow_down_rounded, color: _textSecondary, size: 20),
        ]),
      ),
    );
  }

  // ── Show app usage timeline modal ──────────────────────────────────────────

  void _showAppUsageTimeline(AppRow row) {
    showModalBottomSheet(
      context: context,
      backgroundColor: _bgDarkest,
      shape: RoundedRectangleBorder(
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
    // Top 5 always visible. EVERYTHING else (including apps used < 1 min)
    // lives under "View All".
    final allRows       = _appRows.where((r) => r.durationMs > 0).toList();
    final topFiveRows   = allRows.take(5).toList();
    final remainingRows = allRows.length > 5 ? allRows.sublist(5) : <AppRow>[];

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
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardBackground,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.bar_chart_rounded,
                  color: _accentCyan, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text(title,
                    style: TextStyle(
                        color: _textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis),
              ),
              if (_myLastUpdated.isNotEmpty)
                Text(
                  _formatTimestamp(_myLastUpdated),
                  style: TextStyle(color: _textSecondary, fontSize: 10),
                ),
            ]),
            Divider(color: _cardBorder, height: 20),
            if (isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: Column(children: [
                    Container(
                      width: 56, height: 56,
                      decoration: BoxDecoration(
                          color: _accentCyan.withOpacity(0.1),
                          shape: BoxShape.circle),
                      child: Icon(Icons.smartphone_rounded,
                          color: _accentCyan, size: 28),
                    ),
                    SizedBox(height: 12),
                    Text("No usage recorded this day",
                        style: TextStyle(
                            color: _textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600)),
                    SizedBox(height: 6),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        _isAndroid
                            ? "The device was either not used or the tracker "
                            "was not running on this day."
                            : "No usage data synced from your Android device "
                            "for this day.",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: _textSecondary,
                            fontSize: 12,
                            height: 1.5),
                      ),
                    ),
                  ]),
                ),
              )
            else if (topFiveRows.isEmpty &&
                remainingRows.isEmpty &&
                _rawReport.isNotEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(_rawReport,
                    style: TextStyle(
                        color: _textPrimary,
                        fontSize: 13,
                        height: 1.6,
                        fontFamily: "monospace")),
              )
            else ...[
                if (topFiveRows.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      "No apps used yet today.",
                      style: TextStyle(color: _textSecondary, fontSize: 12),
                    ),
                  )
                else
                  ...topFiveRows.map(_appRowTile),

                if (remainingRows.isNotEmpty) ...[
                  if (_othersExpanded)
                    Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Column(
                        children: remainingRows.asMap().entries.map((entry) {
                          final isLast = entry.key == remainingRows.length - 1;
                          return Column(
                            children: [
                              _appRowTile(entry.value),
                              if (!isLast)
                                Divider(
                                  color: _cardBorder.withOpacity(0.3),
                                  height: 1,
                                  indent: 48,
                                ),
                            ],
                          );
                        }).toList(),
                      ),
                    ),

                  SizedBox(height: 10),

                  GestureDetector(
                    onTap: () {
                      setState(() {
                        _othersExpanded = !_othersExpanded;
                      });
                    },
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      width: double.infinity,
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: _bgLighter.withOpacity(0.5),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: _accentCyan.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              _othersExpanded
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.apps_rounded,
                              color: _accentCyan,
                              size: 16,
                            ),
                          ),

                          SizedBox(width: 10),

                          Expanded(
                            child: Text(
                              _othersExpanded
                                  ? "Hide Apps"
                                  : "View All (${remainingRows.length} more apps)",
                              style: TextStyle(
                                color: _accentCyan,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),

                          Icon(
                            _othersExpanded
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            color: _accentCyan,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],

                if (total.isNotEmpty) ...[
                  Divider(color: _cardBorder, height: 20),
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text("Total screen time",
                            style: TextStyle(
                                color: _textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600)),
                        Container(
                          padding: EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.blue.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(total,
                              style: TextStyle(
                                  color: Colors.blue,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ]),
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
      backgroundColor: _bgDarkest,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: Padding(
          padding: EdgeInsets.all(8.0),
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
                color: _accentCyan.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _accentCyan.withOpacity(0.3)),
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
                  style: TextStyle(
                    color: _accentCyan,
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
              ? "Focus"
              : _currentIndex == 2
              ? "Wellness"
              : "My People",
          style: TextStyle(
              color: _textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.0),
        ),
        actions: [
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                icon: Icon(
                    _showNotificationsView ? Icons.close_rounded : Icons.notifications_none_rounded,
                    color: _textPrimary
                ),
                tooltip: "Notifications",
                onPressed: () {
                  setState(() {
                    _showNotificationsView = !_showNotificationsView;
                  });
                },
              ),
              if (_notificationCount > 0 && !_showNotificationsView)
                Positioned(
                  top: 12,
                  right: 12,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: Colors.redAccent,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_bgDarkest, _bgLighter, _bgDarkest],
          ),
        ),
        child: SafeArea(
          child: _showNotificationsView
              ? _buildNotificationsView()
              : IndexedStack(
            index: _currentIndex,
            children: [
              _buildMyReportTab(),
              FocusScreen(usageContext: _usageContextForAi()),
              SleepTimersTab(weeklyTotals: _weeklyTotals, usageContext: _usageContextForAi()),
              LovedOnesTab(
                userEmail: widget.userEmail,
                userName: widget.userName,
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: _cardBorder, width: 1)),
        ),
        child: BottomNavigationBar(
          backgroundColor: _bgDarkest,
          selectedItemColor: _accentCyan,
          unselectedItemColor: _textSecondary,
          elevation: 0,
          currentIndex: _currentIndex,
          type: BottomNavigationBarType.fixed,
          onTap: (i) {
            if (i == 4) {
              _showMoreMenu();
              return;
            }
            setState(() {
              _currentIndex = i;
              _showNotificationsView = false;
            });
          },
          items: [
            BottomNavigationBarItem(
                icon: Icon(Icons.bar_chart_rounded), label: "My Report"),
            BottomNavigationBarItem(
                icon: Icon(Icons.track_changes_rounded), label: "Focus"),
            BottomNavigationBarItem(
                icon: Icon(Icons.psychology_rounded), label: "Wellness"),
            BottomNavigationBarItem(
                icon: Icon(Icons.favorite_outlined), label: "My People"),
            BottomNavigationBarItem(
                icon: Icon(Icons.menu_rounded), label: "More"),
          ],
        ),
      ),
    );
  }

  String _usageContextForAi() {
    final todayKey = _dateKey(DateTime.now());
    final total = _weeklyTotals[todayKey];
    final apps = _appRows.take(5).map((a) => "${a.appName} ${a.duration}").join(", ");
    final parts = <String>[
      if (total != null) "screen time ${total ~/ 60}h ${total % 60}m",
      if (_focusMinutes != null) "focus time ${_focusMinutes}m",
      if (_pickups != null) "$_pickups pickups",
      if (apps.isNotEmpty) "top apps: $apps",
    ];
    return parts.isEmpty ? "not available yet" : parts.join("; ");
  }

  /// One-tap way to switch the accessibility service off (and back on) so payment
  /// apps stop blocking payments. Android only lets the app turn it off itself.
  Future<void> _togglePaymentMode() async {
    const usage = SafeChannel('com.example.untitled5/usage');
    const perms = SafeChannel('com.example.untitled5/permissions');
    bool on = false;
    try {
      on = await usage.invokeMethod<bool>('isAccessibilityServiceEnabled') ?? false;
    } catch (_) {}
    if (!mounted) return;

    if (!on) {
      // Already off: the only way back on is Android's accessibility page.
      await usage.invokeMethod('openAccessibilitySettings');
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bgLighter,
        title: Text("Turn on payment mode?", style: TextStyle(color: _textPrimary, fontSize: 17, fontWeight: FontWeight.w600)),
        content: Text(
          "This switches off ScreeBit's accessibility service so payment apps stop blocking payments. App timers won't close apps until you turn it back on.",
          style: TextStyle(color: _textSecondary, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text("Cancel", style: TextStyle(color: _textSecondary))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text("Turn on", style: TextStyle(color: _accentCyan, fontWeight: FontWeight.w600))),
        ],
      ),
    );
    if (ok != true) return;
    await perms.invokeMethod('disableAccessibility');
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 10),
      content: const Text("Payment mode is on. If payments are still blocked, restart your phone."),
      action: SnackBarAction(
        label: "Turn blocking back on",
        onPressed: () => usage.invokeMethod('openAccessibilitySettings'),
      ),
    ));
  }

  void _showMoreMenu() {
    Widget item(IconData icon, String title, String sub, VoidCallback onTap, {Color? color}) {
      final c = color ?? _accentCyan;
      return ListTile(
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(color: c.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: c, size: 20),
        ),
        title: Text(title, style: TextStyle(color: color ?? _textPrimary, fontWeight: FontWeight.w500)),
        subtitle: sub.isEmpty ? null : Text(sub, style: TextStyle(color: _textSecondary, fontSize: 12)),
        onTap: onTap,
      );
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: _bgLighter,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          Container(width: 40, height: 4, decoration: BoxDecoration(color: _cardBorder, borderRadius: BorderRadius.circular(2))),
          const SizedBox(height: 8),
          item(Icons.auto_awesome_rounded, "AI assistant", "Ask about your habits", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(
              builder: (_) => AiAssistantScreen(userName: widget.userName, usageContext: _usageContextForAi()),
            ));
          }),
          item(Icons.notifications_active_rounded, "Notification insights", "See what distracts you", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const NotificationInsightsScreen()));
          }),
          item(Icons.self_improvement_rounded, "Break reminders", "Breaks and limit warnings", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const BreakReminderScreen()));
          }),
          item(Icons.bedtime_rounded, "Sleep analysis", "Late-night use and bedtime habits", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const SleepAnalysisScreen()));
          }),
          item(Icons.emoji_events_rounded, "Detox challenges", "Goals and badges", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const DetoxScreen()));
          }),
          item(Icons.payments_rounded, "Payment mode", "Pause app blocking so payments work", () {
            Navigator.pop(ctx);
            _togglePaymentMode();
          }),
          item(Icons.shield_rounded, "Permissions", "Turn permissions on or off", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const PermissionsScreen()));
          }),
          item(Icons.person_rounded, "Profile settings", "Account, theme, help and privacy", () {
            Navigator.pop(ctx);
            Navigator.push(context, MaterialPageRoute(
              builder: (_) => ProfileScreen(userEmail: widget.userEmail, userName: widget.userName),
            )).then((_) => _loadProfileImage());
          }),
          item(Icons.logout_rounded, "Sign out", "", () {
            Navigator.pop(ctx);
            _signOut();
          }, color: Colors.redAccent),
          const SizedBox(height: 8),
        ])),
      ),
    );
  }

  Widget _buildNotificationsView() {
    return Padding(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                "Notifications",
                style: TextStyle(
                  color: _textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (_notificationsList.isNotEmpty)
                Row(
                  children: [
                    if (_notificationCount > 0)
                      IconButton(
                        icon: Icon(Icons.done_all_rounded, color: _accentCyan),
                        tooltip: "Mark all as read",
                        onPressed: _markAllAsRead,
                      ),
                    IconButton(
                      icon: Icon(Icons.delete_sweep_rounded, color: Colors.redAccent),
                      tooltip: "Clear all",
                      onPressed: _deleteAllNotifs,
                    ),
                  ],
                ),
            ],
          ),
          SizedBox(height: 20),
          if (_notificationsList.isEmpty)
            Expanded(
              child: Center(
                child: Text(
                  "No notifications yet",
                  style: TextStyle(color: _textSecondary, fontSize: 14),
                ),
              ),
            )
          else
            Expanded(
              child: ListView.separated(
                itemCount: _notificationsList.length,
                separatorBuilder: (ctx, i) => SizedBox(height: 12),
                itemBuilder: (ctx, i) {
                  final notif = _notificationsList[i];
                  return Container(
                    padding: EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _cardBackground,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: _cardBorder),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: notif['isNew'] ? _accentCyan.withOpacity(0.15) : Colors.green.withOpacity(0.15),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                              notif['isNew'] ? Icons.person_add_rounded : Icons.check_circle_rounded,
                              color: notif['isNew'] ? _accentCyan : Colors.green,
                              size: 20
                          ),
                        ),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                notif['email'],
                                style: TextStyle(
                                    color: _textPrimary,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              SizedBox(height: 4),
                              Text(
                                notif['msg'],
                                style: TextStyle(color: _textSecondary, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (notif['isNew'])
                              IconButton(
                                icon: Icon(Icons.mark_email_read_rounded, color: _accentCyan, size: 20),
                                tooltip: "Mark as read",
                                onPressed: () => _markAsRead(notif['email'], notif['type']),
                                constraints: BoxConstraints(),
                                padding: EdgeInsets.all(8),
                              ),
                            IconButton(
                              icon: Icon(Icons.delete_outline_rounded, color: Colors.redAccent, size: 20),
                              tooltip: "Delete",
                              onPressed: () => _deleteNotif(notif['email'], notif['type']),
                              constraints: BoxConstraints(),
                              padding: EdgeInsets.all(8),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMyReportTab() {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [

            SizedBox(height: 20),
            _buildDateCard(),
            SizedBox(height: 16),
            _buildWeeklyChart(),
            SizedBox(height: 24),
            _buildOverviewCards(),
            SizedBox(height: 24),

            if (!_isAndroid) _buildIosBanner(),

            if (_isAndroid && _localLoaded && !_permissionGranted) ...[
              _buildPermissionCard(),
              SizedBox(height: 16),
            ],

            if (_isAndroid && _usingLocalData && _isToday(_selectedDay))
              _buildLocalDataBanner()
            else if (_isAndroid &&
                _usingLocalData &&
                !_isToday(_selectedDay))
              _buildLocalPastBanner(),

            if (!_reportLoaded && _permissionGranted)
              Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Column(children: [
                    CircularProgressIndicator(
                        color: _accentCyan, strokeWidth: 2),
                    SizedBox(height: 12),
                    Text("Loading your report…",
                        style:
                        TextStyle(color: _textSecondary, fontSize: 13)),
                  ]),
                ),
              )
            else if (_reportLoaded)
              _reportCard(),

            SizedBox(height: 16),
            _buildStatusChips(),
            SizedBox(height: 24),

            if (_isAndroid) AppTimersCard(),

            SizedBox(height: 20),
          ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// APP USAGE TIMELINE SHEET
// ─────────────────────────────────────────────────────────────────────────────

class _AppUsageTimelineSheet extends StatefulWidget {
  final AppRow row;
  final DateTime selectedDay;
  final String dayLabel;

  _AppUsageTimelineSheet({
    required this.row,
    required this.selectedDay,
    required this.dayLabel,
  });

  @override
  State<_AppUsageTimelineSheet> createState() => _AppUsageTimelineSheetState();
}

class _AppUsageTimelineSheetState extends State<_AppUsageTimelineSheet> {
  late final MethodChannel channel;

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _bgDarkest => _isDark ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
  Color get _bgLighter => _isDark ? AppTheme.darkBgLighter : AppTheme.lightBgLighter;
  Color get _accentCyan => _isDark ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
  Color get _textPrimary => _isDark ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
  Color get _textSecondary => _isDark ? AppTheme.darkTextSecondary : AppTheme.lightTextSecondary;
  Color get _cardBorder => _isDark ? AppTheme.darkCardBorder : AppTheme.lightCardBorder;
  late Future<List<Map<String, dynamic>>> _sessionsFuture;

  @override
  void initState() {
    super.initState();
    _sessionsFuture = _fetchAppSessions();
  }

  Future<List<Map<String, dynamic>>> _fetchAppSessions() async {
    channel = SafeChannel('com.example.untitled5/usage');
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
      debugPrint('Error fetching sessions: $e');
      return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: _bgDarkest,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: _cardBorder, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.row.appName,
                    style: TextStyle(
                      color: _textPrimary,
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
                      color: _bgLighter,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      color: _textSecondary,
                      size: 20,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(color: _cardBorder, height: 1),
          Flexible(
            child: SingleChildScrollView(
              child: FutureBuilder<List<Map<String, dynamic>>>(
                future: _sessionsFuture,
                builder: (ctx, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 40),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(
                              color: _accentCyan,
                              strokeWidth: 2,
                            ),
                            SizedBox(height: 12),
                            Text(
                              "Loading timeline…",
                              style: TextStyle(
                                color: _textSecondary,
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
                      margin: EdgeInsets.all(16),
                      padding: EdgeInsets.all(16),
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
                        padding: EdgeInsets.symmetric(vertical: 40),
                        child: Text(
                          "No sessions recorded",
                          style: TextStyle(
                            color: _textSecondary.withOpacity(0.7),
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

  Widget _buildTimelineVisualization(List<Map<String, dynamic>> sessions) {
    // keep sessions shorter than 1 minute too
    final validSessions = sessions
        .where((s) => ((s['durationMinutes'] as num?)?.toDouble() ?? 0.0) > 0)
        .toList();

    if (validSessions.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(16),
        child: Center(
          child: Text(
            "No active sessions recorded",
            style: TextStyle(
              color: _textSecondary.withOpacity(0.7),
              fontSize: 13,
            ),
          ),
        ),
      );
    }

    double totalMinutes = 0.0;
    for (final session in validSessions) {
      totalMinutes += (session['durationMinutes'] as num?)?.toDouble() ?? 0.0;
    }

    final hourlyData = <int, double>{};
    for (int i = 0; i < 24; i++) {
      hourlyData[i] = 0.0;
    }

    for (final session in validSessions) {
      final startMinutes = (session['startMinutes'] as num?)?.toDouble() ?? 0.0;
      final durationMinutes = (session['durationMinutes'] as num?)?.toDouble() ?? 0.0;

      if (startMinutes < 0 || startMinutes >= 1440 || durationMinutes <= 0) {
        continue;
      }

      double endMinutes = startMinutes + durationMinutes;
      if (endMinutes > 1440.0) {
        endMinutes = 1440.0;
      }

      double currentMinute = startMinutes;

      while (currentMinute < endMinutes) {
        final currentHour = (currentMinute ~/ 60);
        if (currentHour >= 24) break;

        final hourEnd = (currentHour + 1) * 60.0;
        final minutesInThisHour =
            (endMinutes < hourEnd ? endMinutes : hourEnd) - currentMinute;

        if (minutesInThisHour > 0) {
          hourlyData[currentHour] =
              (hourlyData[currentHour] ?? 0.0) + minutesInThisHour;
        }
        currentMinute += minutesInThisHour;
      }
    }

    final maxMinutes = hourlyData.values.isEmpty
        ? 60.0
        : hourlyData.values.reduce((a, b) => a > b ? a : b);
    final chartMax = maxMinutes <= 0 ? 60.0 : maxMinutes;
    final dailyAverage = (totalMinutes / 7);

    String formatMinutes(int mins) {
      final hours = mins ~/ 60;
      final remaining = mins % 60;
      if (hours == 0) return "${remaining}m";
      if (remaining == 0) return "${hours}h";
      return "${hours}h ${remaining.toString().padLeft(2, '0')}m";
    }

    // Handles values under one minute (shows seconds instead of "0m")
    String fmtPrecise(double mins) {
      if (mins <= 0) return "0";
      if (mins < 1) return "${(mins * 60).round().clamp(1, 59)}s";
      return formatMinutes(mins.round());
    }

    return Padding(
      padding: EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "Screen Time",
                style: TextStyle(
                  color: _textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              SizedBox(height: 8),
              Text(
                fmtPrecise(totalMinutes),
                style: TextStyle(
                  color: _textPrimary,
                  fontSize: 32,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
            ],
          ),
          SizedBox(height: 20),

          SizedBox(
            height: 160,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 40,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              fmtPrecise(chartMax),
                              style: TextStyle(
                                color: _textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              fmtPrecise(chartMax / 2),
                              style: TextStyle(
                                color: _textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              "0",
                              style: TextStyle(
                                color: _textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Container(height: 1, color: _cardBorder.withOpacity(0.5)),
                            Container(height: 1, color: _cardBorder.withOpacity(0.5)),
                            Container(height: 1, color: _cardBorder.withOpacity(0.5)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.only(left: 48),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: List.generate(24, (hour) {
                        final mins = hourlyData[hour] ?? 0.0;
                        final heightPercent = chartMax == 0
                            ? 0.0
                            : (mins / chartMax).clamp(0.0, 1.0);

                        final barColor = mins > 0
                            ? _accentCyan
                            : _accentCyan.withOpacity(0.15);

                        return Expanded(
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 1.5),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                if (mins > 0)
                                  Padding(
                                    padding: EdgeInsets.only(bottom: 2),
                                    child: Text(
                                      mins < 1 ? "<1" : mins.toStringAsFixed(0),
                                      style: TextStyle(
                                        color: _accentCyan,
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
          SizedBox(height: 12),

          Padding(
            padding: EdgeInsets.only(left: 40),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text("12 AM", style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("6 AM", style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("12 PM", style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("6 PM", style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
                Text("11 PM", style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
          SizedBox(height: 20),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Daily Average",
                    style: TextStyle(
                      color: _textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    fmtPrecise(dailyAverage),
                    style: TextStyle(
                      color: _textPrimary,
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
                      color: _textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    validSessions.length.toString(),
                    style: TextStyle(
                      color: _textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
          SizedBox(height: 16),
          Text(
            "Updated today at ${DateTime.now().toString().substring(11, 16)}",
            style: TextStyle(
              color: _textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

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
