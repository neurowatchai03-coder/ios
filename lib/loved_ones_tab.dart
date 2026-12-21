import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'services/email_service.dart';
import 'theme_manager.dart';

// ─────────────────────────────────────────────────────────────────────────────
// THEME COLORS
// ─────────────────────────────────────────────────────────────────────────────

// ─────────────────────────────────────────────────────────────────────────────
// SHARED MODELS
// ─────────────────────────────────────────────────────────────────────────────

enum StatusLevel { good, moderate, bad, neutral }
enum ShareStatus { pending, accepted, rejected }
enum RelationshipAction {
  share,
  request,
}


class AppRow {
  final String packageName;
  final String appName;
  final String duration;
  final Uint8List? iconBytes;
  final int durationMs;

  AppRow({
    required this.packageName,
    required this.appName,
    required this.duration,
    required this.durationMs,
    this.iconBytes,
  });
}

class ChipData {
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String label;
  final String statusText;
  final StatusLevel level;

  ChipData({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.label,
    required this.statusText,
    required this.level,
  });
}

class SharerInfo {
  final String email;
  final String name;
  final ShareStatus status;
  SharerInfo({required this.email, required this.name, required this.status});
}

class ShareRequestInfo {
  final String email;
  final String name;
  final ShareStatus status;
  final RelationshipAction action;
  final DateTime? sentAt;

  ShareRequestInfo({
    this.sentAt,
    required this.email,
    required this.name,
    required this.status,
    required this.action,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// LOVED ONES TAB
// ─────────────────────────────────────────────────────────────────────────────

class LovedOnesTab extends StatefulWidget {
  final String userEmail;
  final String userName;

  LovedOnesTab({
    super.key,
    required this.userEmail,
    required this.userName,
  });

  @override
  State<LovedOnesTab> createState() => _LovedOnesTabState();
}

class _LovedOnesTabState extends State<LovedOnesTab> {
  // Theme-aware colors. These follow the global Profile theme toggle.
  Color get _bgDarkest =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkBgDarkest
          : AppTheme.lightBgDarkest;

  Color get _bgLighter =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkBgLighter
          : AppTheme.lightBgLighter;

  Color get _accentCyan =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkAccentCyan
          : AppTheme.lightAccentCyan;

  Color get _accentPurple =>
      Theme.of(context).brightness == Brightness.dark
          ? Color(0xFF9D4EDD)
          : Color(0xFF7B2CBF);

  Color get _textPrimary =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkTextPrimary
          : AppTheme.lightTextPrimary;

  Color get _textSecondary =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkTextSecondary
          : AppTheme.lightTextSecondary;

  Color get _cardBg =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkCardBackground
          : AppTheme.lightCardBackground;

  Color get _cardBorder =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkCardBorder
          : AppTheme.lightCardBorder;

  final _emailsInput = TextEditingController();

  Future<String> _getUserName(String email) async {
    final cached = _nameCache[email];

    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    try {
      final doc = await FirebaseFirestore.instance
          .collection("users")
          .doc(email)
          .get();

      final name = (doc.data()?["name"] as String?) ?? email;

      _nameCache[email] = name;

      return name;
    } catch (_) {
      return email;
    }
  }

  // ── Request state ──────────────────────────────────────────────────────────
  bool _shareMyReport = true;
  bool _requestTheirReport = false;
  bool _addLoading = false;
  String _addError = "";
  String _addSuccess = "";
  String _resendPrefix = "";
  DateTime? _resendUntil;
  Timer? _resendTimer;
  Timer? _tileTicker;
  final Set<String> _resending = {};
  static const Duration _resendWait = Duration(minutes: 2);

  Duration _tileCooldown(ShareRequestInfo r) {
    final t = r.sentAt;
    if (t == null) return Duration.zero;
    final left = t.add(_resendWait).difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _resendRequest(ShareRequestInfo req) async {
    final key = "${req.email}|${req.action.name}";
    if (_resending.contains(key) || _tileCooldown(req) > Duration.zero) return;
    setState(() => _resending.add(key));
    try {
      final db = FirebaseFirestore.instance;
      final mine = db.collection("shares").doc(widget.userEmail)
          .collection("connections").doc(req.email);
      final theirs = db.collection("shares").doc(req.email)
          .collection("connections").doc(widget.userEmail);
      final isShare = req.action == RelationshipAction.share;
      final batch = db.batch();
      batch.set(mine, {
        isShare ? "shareCreatedAt" : "requestCreatedAt":
            FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      batch.set(theirs, {
        isShare ? "incomingShareCreatedAt" : "incomingRequestCreatedAt":
            FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await batch.commit();
      if (isShare) {
        final u = await db.collection("users").doc(req.email).get();
        final registered = u.exists && (u.data()?["verified"] as bool? ?? false);
        if (!registered) await _sendInviteEmail(req.email);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Request resent to ${req.email}")),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Failed to resend. Please try again.")),
        );
      }
    } finally {
      if (mounted) setState(() => _resending.remove(key));
    }
  }

  Duration get _resendLeft {
    final u = _resendUntil;
    if (u == null) return Duration.zero;
    return u.difference(DateTime.now());
  }

  String _fmtLeft(Duration d) {
    final secs = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
    return "${secs ~/ 60}m ${(secs % 60).toString().padLeft(2, '0')}s";
  }

  void _startResendCountdown(String prefix, DateTime until) {
    _resendTimer?.cancel();
    _resendPrefix = prefix;
    _resendUntil = until;
    _addError = "";
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_resendLeft <= Duration.zero) {
        t.cancel();
        setState(() {
          _resendUntil = null;
          _resendPrefix = "";
        });
      } else {
        setState(() {});
      }
    });
    setState(() {});
  }

  // ── Incoming requests ──────────────────────────────────────────────────────
  StreamSubscription? _incomingSub;
  List<ShareRequestInfo> _incomingRequests = [];
  bool _incomingLoading = true;
  final Map<String, String> _nameCache = {};

  // ── Outgoing requests ──────────────────────────────────────────────────────
  StreamSubscription? _outgoingSub;
  List<ShareRequestInfo> _outgoingRequests = [];
  bool _outgoingLoading = true;
  bool _showAllRequests = false;

  // ── Accepted shares ────────────────────────────────────────────────────────
  List<SharerInfo> _viewingList = [];
  List<SharerInfo> _sharingList = [];

  // ── Currently-viewed person's report ───────────────────────────────────────
  String? _viewingEmail;
  String _receivedPersonName = "";
  String _viewingError = "";
  List<AppRow> _receivedRows = [];
  Map<String, dynamic> _receivedIconsMap = {};
  Map<String, dynamic> _cachedPrimaryIcons = {};
  String _receivedLastUpdated = "";
  StreamSubscription? _reportSub;
  int? _receivedTotalMins;
  int? _receivedPickups;
  int? _receivedFocusMinutes;
  String? _receivedScreenTimeStatus;
  String? _receivedFocusTimeStatus;
  String? _receivedSleepImpactStatus;
  String _receivedRawReport = "";

  DateTime _selectedReportDate = DateTime.now();
  bool _receivedOthersExpanded = false;

  @override
  void initState() {
    super.initState();
    _listenIncomingRequests();
    _listenOutgoingRequests();
    _tileTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_outgoingRequests.any((r) => _tileCooldown(r) > Duration.zero)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _resendTimer?.cancel();
    _tileTicker?.cancel();
    _incomingSub?.cancel();
    _outgoingSub?.cancel();
    _reportSub?.cancel();
    _emailsInput.dispose();
    super.dispose();
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  bool _isToday(DateTime date) {
    final now = DateTime.now();
    return date.year == now.year && date.month == now.month && date.day == now.day;
  }

  String _fmtMins(int mins) {
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h == 0) return "${m}m";
    return "${h}:${m.toString().padLeft(2, '0')}";
  }

  String _formatDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(Duration(days: 1));
    final targetDate = DateTime(date.year, date.month, date.day);

    if (targetDate == today) return "Today";
    if (targetDate == yesterday) return "Yesterday";
    return "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
  }

  static Map<String, int> _monthAbbrev = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  DateTime? _parseNonIsoTimestamp(String raw) {
    final match = RegExp(
      r'^(\d{1,2})\s+([A-Za-z]{3,})\s+(\d{4})\s+(\d{1,2}):(\d{1,2}):(\d{1,2})',
    ).firstMatch(raw.trim());
    if (match == null) return null;

    final day = int.tryParse(match.group(1)!);
    final monthName = match.group(2)!.toLowerCase().substring(0, 3);
    final month = _monthAbbrev[monthName];
    final year = int.tryParse(match.group(3)!);
    final hour = int.tryParse(match.group(4)!);
    final minute = int.tryParse(match.group(5)!);
    final second = int.tryParse(match.group(6)!);

    if (day == null || month == null || year == null ||
        hour == null || minute == null || second == null) {
      return null;
    }
    return DateTime(year, month, day, hour, minute, second);
  }

  DateTime? _parseLastUpdated() {
    if (_receivedLastUpdated.isEmpty) return null;
    final iso = DateTime.tryParse(_receivedLastUpdated);
    if (iso != null) return iso;
    return _parseNonIsoTimestamp(_receivedLastUpdated);
  }

  String _reportDateLabel() {
    if (!_isToday(_selectedReportDate)) {
      return _formatDate(_selectedReportDate);
    }
    final updated = _parseLastUpdated();
    if (updated != null && !_isToday(updated)) {
      return _formatDate(updated);
    }
    return _formatDate(_selectedReportDate);
  }

  bool _isShowingStaleToday() {
    if (!_isToday(_selectedReportDate)) return false;
    final updated = _parseLastUpdated();
    return updated != null && !_isToday(updated);
  }

  List<AppRow> _parseReport(String report, Map<String, dynamic> iconsMap) {
    final rows = <AppRow>[];
    if (report.isEmpty) return rows;
    final lines = report.split('\n');
    final durationRe = RegExp(r'(\d+h\s+\d+m|\d+m|\d+s)');

    for (final line in lines) {
      if (line.startsWith('─') || line.startsWith('📅') || line.trim().isEmpty) continue;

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

      if (pkg.isEmpty) {
        if (iconsMap.containsKey(appName)) {
          pkg = appName;
        } else {
          final searchStr = appName.toLowerCase().replaceAll(' ', '');
          for (final key in iconsMap.keys) {
            if (key.toLowerCase().contains(searchStr) || searchStr.contains(key.toLowerCase())) {
              pkg = key;
              break;
            }
          }
        }
      }

      final hMatch = RegExp(r'(\d+)h').firstMatch(duration);
      final mMatch = RegExp(r'(\d+)m').firstMatch(duration);
      final sMatch = RegExp(r'(\d+)s').firstMatch(duration);
      final h = int.tryParse(hMatch?.group(1) ?? '0') ?? 0;
      final m = int.tryParse(mMatch?.group(1) ?? '0') ?? 0;
      final s = int.tryParse(sMatch?.group(1) ?? '0') ?? 0;
      final durMs = (h * 3600 + m * 60 + s) * 1000;

      Uint8List? iconBytes;
      if (pkg.isNotEmpty) {
        final sanitizedPkg = pkg.replaceAll('.', '_');
        final b64 = (iconsMap[sanitizedPkg] ?? iconsMap[pkg]) as String? ?? '';
        if (b64.isNotEmpty) {
          try {
            iconBytes = base64Decode(b64);
          } catch (_) {
            debugPrint('Failed to decode icon for $pkg');
          }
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

  // ── Firebase: listening for incoming share requests ───────────────────────

  void _listenIncomingRequests() {
    _incomingSub?.cancel();

    _incomingSub = FirebaseFirestore.instance
        .collection("shares")
        .doc(widget.userEmail)
        .collection("connections")
        .snapshots()
        .listen((snap) async {
      final requests = <ShareRequestInfo>[];

      for (final doc in snap.docs) {
        final email = doc.id;
        final data = doc.data();

        final incomingShareStatus =
        data["incomingShareStatus"] as String?;

        final incomingRequestStatus =
        data["incomingRequestStatus"] as String?;

        final name = await _getUserName(email);

        if (incomingShareStatus == "pending") {
          requests.add(
            ShareRequestInfo(
              email: email,
              name: name,
              status: ShareStatus.pending,
              action: RelationshipAction.share,
            ),
          );
        }

        if (incomingRequestStatus == "pending") {
          requests.add(
            ShareRequestInfo(
              email: email,
              name: name,
              status: ShareStatus.pending,
              action: RelationshipAction.request,
            ),
          );
        }
      }

      requests.sort(
            (a, b) => a.name.toLowerCase().compareTo(
          b.name.toLowerCase(),
        ),
      );

      if (!mounted) return;

      setState(() {
        _incomingRequests = requests;
        _incomingLoading = false;
      });

      await _updateAcceptedLists();
    }, onError: (error) {
      debugPrint("Incoming connection listener error: $error");

      if (mounted) {
        setState(() {
          _incomingLoading = false;
        });
      }
    });
  }
  void _stopViewingPerson() {
    _reportSub?.cancel();
    _reportSub = null;

    if (!mounted) return;

    setState(() {
      _viewingEmail = null;
      _receivedPersonName = "";
      _viewingError = "";
      _receivedRows = [];
      _receivedIconsMap = {};
      _cachedPrimaryIcons = {};
      _receivedLastUpdated = "";
      _receivedTotalMins = null;
      _receivedPickups = null;
      _receivedFocusMinutes = null;
      _receivedScreenTimeStatus = null;
      _receivedFocusTimeStatus = null;
      _receivedSleepImpactStatus = null;
      _receivedRawReport = "";
    });
  }

  void _listenOutgoingRequests() {
    _outgoingSub?.cancel();

    _outgoingSub = FirebaseFirestore.instance
        .collection("shares")
        .doc(widget.userEmail)
        .collection("connections")
        .snapshots()
        .listen((snap) async {
      final requests = <ShareRequestInfo>[];

      for (final doc in snap.docs) {
        final email = doc.id;
        final data = doc.data();

        final shareStatus =
        data["shareStatus"] as String?;

        final requestStatus =
        data["requestStatus"] as String?;

        final name = await _getUserName(email);

        // I am sharing my report with them.
        if (shareStatus == "pending") {
          requests.add(
            ShareRequestInfo(
              email: email,
              name: name,
              status: ShareStatus.pending,
              action: RelationshipAction.share,
              sentAt: (data["shareCreatedAt"] as Timestamp?)?.toDate(),
            ),
          );
        }

        // I requested their report.
        if (requestStatus == "pending") {
          requests.add(
            ShareRequestInfo(
              email: email,
              name: name,
              status: ShareStatus.pending,
              action: RelationshipAction.request,
              sentAt: (data["requestCreatedAt"] as Timestamp?)?.toDate(),
            ),
          );
        }
      }

      requests.sort(
            (a, b) => a.name.toLowerCase().compareTo(
          b.name.toLowerCase(),
        ),
      );

      if (!mounted) return;

      setState(() {
        _outgoingRequests = requests;
        _outgoingLoading = false;
      });

      await _updateAcceptedLists();
    }, onError: (error) {
      debugPrint("Outgoing connection listener error: $error");

      if (mounted) {
        setState(() {
          _outgoingLoading = false;
        });
      }
    });
  }

  /// ✅ FIX: Extract status parsing into a helper method
  ShareStatus _parseShareStatus(String statusStr) {
    return ShareStatus.values.firstWhere(
          (s) => s.toString().split('.').last == statusStr,
      orElse: () => ShareStatus.pending,
    );
  }

  /// ✅ FIX: Extract name fetching into a helper method
  Future<String> _fetchUserName(String email) async {
    try {
      final userDoc = await FirebaseFirestore.instance.collection("users").doc(email).get();
      return (userDoc.data()?["name"] as String?) ?? email;
    } catch (e) {
      debugPrint('Error fetching name for $email: $e');
      return email;
    }
  }

  Future<void> _updateAcceptedLists() async {
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .get();

      final viewing = <SharerInfo>[];
      final sharing = <SharerInfo>[];

      for (final doc in snapshot.docs) {
        final email = doc.id;
        final data = doc.data();

        final incomingShareStatus =
        data["incomingShareStatus"] as String?;

        final shareStatus =
        data["shareStatus"] as String?;

        final requestStatus =
        data["requestStatus"] as String?;

        final name = await _getUserName(email);

        // ---------------------------------------------------------
        // I CAN VIEW THEIR REPORT
        // ---------------------------------------------------------
        //
        // They shared their report with me and I accepted,
        // OR I requested their report and they accepted.
        //
        if (incomingShareStatus == "accepted" ||
            requestStatus == "accepted") {
          viewing.add(
            SharerInfo(
              email: email,
              name: name,
              status: ShareStatus.accepted,
            ),
          );
        }

        // ---------------------------------------------------------
        // THEY CAN VIEW MY REPORT
        // ---------------------------------------------------------
        //
        // I shared my report with them and they accepted.
        //
        if (shareStatus == "accepted") {
          sharing.add(
            SharerInfo(
              email: email,
              name: name,
              status: ShareStatus.accepted,
            ),
          );
        }
      }

      viewing.sort(
            (a, b) => a.name.toLowerCase().compareTo(
          b.name.toLowerCase(),
        ),
      );

      sharing.sort(
            (a, b) => a.name.toLowerCase().compareTo(
          b.name.toLowerCase(),
        ),
      );

      if (mounted) {
        setState(() {
          _viewingList = viewing;
          _sharingList = sharing;
        });
      }
    } catch (e) {
      debugPrint("Error updating accepted lists: $e");
    }
  }

  /// ✅ FIX: Improved email validation
  bool _isValidEmail(String email) {
    return RegExp(
      r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$",
    ).hasMatch(email);
  }

  Future<void> _addShareTarget() async {
    final target = _emailsInput.text.trim().toLowerCase();

    _resendTimer?.cancel();
    setState(() {
      _addError = "";
      _addSuccess = "";
      _resendUntil = null;
      _resendPrefix = "";
    });

    if (!_shareMyReport && !_requestTheirReport) {
      setState(() {
        _addError = "Select at least one option.";
      });
      return;
    }

    final emailRegex = RegExp(
      r"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$",
    );

    if (!emailRegex.hasMatch(target)) {
      setState(() {
        _addError = "Enter a valid email address.";
      });
      return;
    }

    if (target == widget.userEmail.toLowerCase()) {
      setState(() {
        _addError = "You cannot share with yourself.";
      });
      return;
    }
    // Check whether a relationship already exists.
    final existingConnection = await FirebaseFirestore.instance
        .collection("shares")
        .doc(widget.userEmail)
        .collection("connections")
        .doc(target)
        .get();

    if (existingConnection.exists) {
      final data = existingConnection.data() ?? {};

      final shareStatus = data["shareStatus"] as String?;
      final requestStatus = data["requestStatus"] as String?;

      // A pending request may be re-sent after 2 minutes.
      const resendWait = Duration(minutes: 2);
      DateTime? waitUntil(Timestamp? ts) {
        if (ts == null) return null; // unknown age: allow resend
        final until = ts.toDate().add(resendWait);
        return until.isAfter(DateTime.now()) ? until : null;
      }

      // Prevent duplicate Share request.
      if (_shareMyReport) {
        if (shareStatus == "accepted") {
          setState(() {
            _addError = "You already have a share request with $target.";
          });
          return;
        }
        if (shareStatus == "pending") {
          final w = waitUntil(data["shareCreatedAt"] as Timestamp?);
          if (w != null) {
            _startResendCountdown("Share request already sent to $target.", w);
            return;
          }
        }
      }

      // Prevent duplicate Report request.
      if (_requestTheirReport) {
        if (requestStatus == "accepted") {
          setState(() {
            _addError = "You already have a report request with $target.";
          });
          return;
        }
        if (requestStatus == "pending") {
          final w = waitUntil(data["requestCreatedAt"] as Timestamp?);
          if (w != null) {
            _startResendCountdown("Report request already sent to $target.", w);
            return;
          }
        }
      }
    }

    setState(() {
      _addLoading = true;
    });

    try {
      final db = FirebaseFirestore.instance;

      final userDoc = await db
          .collection("users")
          .doc(target)
          .get();

      final isRegistered =
          userDoc.exists &&
              (userDoc.data()?["verified"] as bool? ?? false);

      final myConnection = db
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(target);

      final theirConnection = db
          .collection("shares")
          .doc(target)
          .collection("connections")
          .doc(widget.userEmail);

      final batch = db.batch();

      final Map<String, dynamic> myData = {};
      final Map<String, dynamic> theirData = {};

      // ---------------------------------------------------------
      // SHARE MY REPORT
      // ---------------------------------------------------------
      if (_shareMyReport) {
        myData["shareStatus"] = "pending";
        myData["shareCreatedAt"] = FieldValue.serverTimestamp();

        theirData["incomingShareStatus"] = "pending";
        theirData["incomingShareCreatedAt"] =
            FieldValue.serverTimestamp();
      }

      // ---------------------------------------------------------
      // REQUEST THEIR REPORT
      // ---------------------------------------------------------
      if (_requestTheirReport) {
        myData["requestStatus"] = "pending";
        myData["requestCreatedAt"] =
            FieldValue.serverTimestamp();

        theirData["incomingRequestStatus"] = "pending";
        theirData["incomingRequestCreatedAt"] =
            FieldValue.serverTimestamp();
      }

      batch.set(
        myConnection,
        myData,
        SetOptions(merge: true),
      );

      batch.set(
        theirConnection,
        theirData,
        SetOptions(merge: true),
      );

      await batch.commit();

      if (!isRegistered && _shareMyReport) {
        await _sendInviteEmail(target);
      }

      _emailsInput.clear();

      if (mounted) {
        setState(() {
          _addLoading = false;
          _addSuccess = _shareMyReport && _requestTheirReport
              ? "Share and report request sent to $target"
              : _shareMyReport
              ? "Report sharing request sent to $target"
              : "Report request sent to $target";

          _shareMyReport = true;
          _requestTheirReport = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _addLoading = false;
          _addError = "Failed to send request. Please try again.";
        });
      }
    }
  }

  Future<void> _sendInviteEmail(String targetEmail) async {
    try {
      await EmailService.sendShareInviteEmail(
        toEmail: targetEmail,
        sharerName: widget.userName,
        sharerEmail: widget.userEmail,
      );
    } catch (e) {
      debugPrint('Error sending invite email: $e');
    }
  }

  Future<void> _respondToRequest(
      String fromEmail,
      bool accept, {
        required RelationshipAction action,
      }) async {
    try {
      final db = FirebaseFirestore.instance;

      final status = accept ? "accepted" : "rejected";

      final myRef = db
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(fromEmail);

      final otherRef = db
          .collection("shares")
          .doc(fromEmail)
          .collection("connections")
          .doc(widget.userEmail);

      final batch = db.batch();

      if (action == RelationshipAction.share) {
        // They are sharing THEIR report with me.
        batch.set(
          myRef,
          {
            "incomingShareStatus": status,
            "incomingShareRespondedAt":
            FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        batch.set(
          otherRef,
          {
            "shareStatus": status,
            "shareRespondedAt":
            FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      } else {
        // They are requesting MY report.
        batch.set(
          myRef,
          {
            "incomingRequestStatus": status,
            "incomingRequestRespondedAt":
            FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        batch.set(
          otherRef,
          {
            "requestStatus": status,
            "requestRespondedAt":
            FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }

      await batch.commit();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              accept ? "Request accepted" : "Request declined",
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Unable to update request."),
          ),
        );
      }
    }
  }

  Future<void> _stopViewingShare(String theirEmail) async {
    try {
      final db = FirebaseFirestore.instance;

      final myRef = db
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(theirEmail);

      final theirRef = db
          .collection("shares")
          .doc(theirEmail)
          .collection("connections")
          .doc(widget.userEmail);

      final batch = db.batch();

      batch.set(
        myRef,
        {
          "incomingShareStatus": "removed",
          "incomingShareRemovedAt":
          FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      batch.set(
        theirRef,
        {
          "shareStatus": "removed",
          "shareRemovedAt":
          FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      await batch.commit();

      if (_viewingEmail == theirEmail) {
        _stopViewingPerson();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Stopped viewing their report."),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Unable to stop viewing report."),
          ),
        );
      }
    }
  }

  Future<void> _stopSharingWith(String theirEmail) async {
    try {
      final db = FirebaseFirestore.instance;

      final myRef = db
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(theirEmail);

      final theirRef = db
          .collection("shares")
          .doc(theirEmail)
          .collection("connections")
          .doc(widget.userEmail);

      final batch = db.batch();

      batch.set(
        myRef,
        {
          "shareStatus": "removed",
          "shareRemovedAt":
          FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      batch.set(
        theirRef,
        {
          "incomingShareStatus": "removed",
          "incomingShareRemovedAt":
          FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      await batch.commit();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Stopped sharing your report."),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Unable to stop sharing."),
          ),
        );
      }
    }
  }

  Future<void> _startViewingPerson(
      String email,
      String name,
      ) async {
    setState(() {
      _viewingEmail = email;
      _receivedPersonName = name;
      _viewingError = "";
      _selectedReportDate = DateTime.now();
      _clearReportData();
    });

    try {
      final connectionDoc = await FirebaseFirestore.instance
          .collection("shares")
          .doc(widget.userEmail)
          .collection("connections")
          .doc(email)
          .get();

      if (!connectionDoc.exists) {
        if (mounted) {
          setState(() {
            _viewingError =
            "You don't have permission to view this report.";
          });
        }
        return;
      }

      final data = connectionDoc.data()!;

      final incomingShareStatus =
      data["incomingShareStatus"] as String?;

      final requestStatus =
      data["requestStatus"] as String?;

      // We can view their report only when:
      //
      // 1. They shared their report with us and accepted.
      //
      // OR
      //
      // 2. We requested their report and they accepted.
      //
      final canView =
          incomingShareStatus == "accepted" ||
              requestStatus == "accepted";

      if (!canView) {
        if (mounted) {
          setState(() {
            _viewingError =
            "Waiting for permission to view this report.";
          });
        }
        return;
      }

      final rootReportDoc = await FirebaseFirestore.instance
          .collection("reports")
          .doc(email)
          .get();

      if (rootReportDoc.exists) {
        _cachedPrimaryIcons =
        Map<String, dynamic>.from(
          rootReportDoc.data()?["icons"] ?? {},
        );
      }

      _setupDateListener(
        email,
        _selectedReportDate,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _viewingError =
          "Unable to verify report access.";
        });
      }
    }
  }

  void _setupDateListener(String theirEmail, DateTime date) {
    _reportSub?.cancel();

    final dateStr = "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";

    final docRef = _isToday(date)
        ? FirebaseFirestore.instance.collection("reports").doc(theirEmail)
        : FirebaseFirestore.instance.collection("reports").doc(theirEmail).collection("days").doc(dateStr);

    _reportSub = docRef.snapshots().listen((snap) {
      if (!snap.exists && !_isToday(date)) {
        _clearReportData();
        if (mounted) setState(() => _receivedRawReport = "No report available for this date");
      } else if (!snap.exists && _isToday(date)) {
        // They haven't opened the app / uploaded today: show their latest saved day.
        FirebaseFirestore.instance
            .collection("reports")
            .doc(theirEmail)
            .collection("days")
            .orderBy(FieldPath.documentId, descending: true)
            .limit(1)
            .get()
            .then((q) {
          if (!mounted || _viewingEmail != theirEmail) return;
          if (q.docs.isNotEmpty) {
            _updateReportFromData(q.docs.first.data());
          } else {
            _clearReportData();
            setState(() => _receivedRawReport = "No report available yet");
          }
        }).catchError((_) {});
      } else {
        _updateReportData(snap);
      }
    }, onError: (e) {
      debugPrint('Error in report stream: $e');
      if (mounted) {
        setState(() {
          _viewingError = "Failed to load report";
        });
      }
    });
  }

  void _clearReportData() {
    _receivedRows = [];
    _receivedIconsMap = {};
    _receivedRawReport = "";
    _receivedTotalMins = null;
    _receivedPickups = null;
    _receivedFocusMinutes = null;
    _receivedScreenTimeStatus = null;
    _receivedFocusTimeStatus = null;
    _receivedSleepImpactStatus = null;
  }

  void _updateReportFromData(Map<String, dynamic> data) {
    Map<String, dynamic> icons = Map<String, dynamic>.from(data["icons"] ?? {});
    if (icons.isEmpty) {
      icons = _cachedPrimaryIcons;
    }

    final rawReport = data["report"] as String? ?? "";
    if (mounted) {
      setState(() {
        _receivedIconsMap = icons;
        _receivedRows = _parseReport(rawReport, icons);
        _receivedRawReport = rawReport;
        _receivedLastUpdated = data["updatedAt"] ?? "";
        _receivedTotalMins = (data["totalMins"] as num?)?.toInt();
        _receivedPickups = (data["pickups"] as num?)?.toInt();
        _receivedFocusMinutes = (data["focusMinutes"] as num?)?.toInt();
        _receivedScreenTimeStatus = data["screenTimeStatus"] as String?;
        _receivedFocusTimeStatus = data["focusTimeStatus"] as String?;
        _receivedSleepImpactStatus = data["sleepImpactStatus"] as String?;
      });
    }
  }

  void _updateReportData(DocumentSnapshot<Map<String, dynamic>> snap) {
    if (!snap.exists) {
      if (mounted) setState(_clearReportData);
      return;
    }
    _updateReportFromData(snap.data()!);
  }

  // ── UI helpers ─────────────────────────────────────────────────────────────

  InputDecoration _dec(String label, IconData icon, {Widget? suffix}) =>
      InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: _textSecondary),
        prefixIcon: Icon(icon, color: _accentCyan, size: 20),
        suffixIcon: suffix,
        filled: true,
        fillColor: _cardBg,
        contentPadding: EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _cardBorder)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _accentCyan, width: 1.5)),
      );

  Widget _appRowTile(AppRow row) {
    Widget icon;
    if (row.iconBytes != null) {
      icon = ClipRRect(borderRadius: BorderRadius.circular(8),
          child: Image.memory(row.iconBytes!, width: 36, height: 36, fit: BoxFit.cover));
    } else {
      icon = Container(width: 36, height: 36,
          decoration: BoxDecoration(color: _cardBorder, borderRadius: BorderRadius.circular(8)),
          child: Icon(Icons.android_rounded, color: _textSecondary, size: 20));
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        icon, SizedBox(width: 12),
        Expanded(child: Text(row.appName, style: TextStyle(color: _textPrimary, fontSize: 13, fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
        Container(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: _accentCyan.withOpacity(0.15), borderRadius: BorderRadius.circular(20)),
          child: Text(row.duration, style: TextStyle(color: _accentCyan, fontSize: 12, fontWeight: FontWeight.w600)),
        ),
      ]),
    );
  }

  bool _isEmptyReport(String report) =>
      report.trim().isEmpty || report.contains('No app usage recorded');

  Widget _reportCard({
    required String title,
    required String lastUpdated,
    required List<AppRow> rows,
    required String rawReport,
    bool othersExpanded = false,
    VoidCallback? onToggleOthers,
  }) {
    final mainRows = rows.where((r) => r.durationMs >= 60000).toList();
    final othersRows = rows.where((r) => r.durationMs > 0 && r.durationMs < 60000).toList();
    String total = "";
    for (final line in rawReport.split('\n')) {
      if (line.trim().startsWith('TOTAL')) {
        final parts = line.trim().split(RegExp(r'\s{2,}'));
        if (parts.length >= 2) total = parts.last.trim();
        break;
      }
    }
    final isEmpty = rows.isEmpty && _isEmptyReport(rawReport);

    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.bar_chart_rounded, color: _accentCyan, size: 18),
          SizedBox(width: 8),
          Expanded(child: Text(title, style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
          if (lastUpdated.isNotEmpty)
            Text(lastUpdated.length > 19 ? lastUpdated.substring(0, 19) : lastUpdated,
                style: TextStyle(color: _textSecondary, fontSize: 10)),
        ]),
        Divider(color: _cardBorder, height: 20),
        if (isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: Column(children: [
              Container(width: 56, height: 56, decoration: BoxDecoration(color: _accentPurple.withOpacity(0.1), shape: BoxShape.circle),
                  child: Icon(Icons.smartphone_rounded, color: _accentPurple, size: 28)),
              SizedBox(height: 12),
              Text("No usage recorded this day", style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
              SizedBox(height: 6),
              Padding(padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text("The device was either not used or the tracker was not running on this day.",
                      textAlign: TextAlign.center, style: TextStyle(color: _textSecondary, fontSize: 12, height: 1.5))),
            ])),
          )
        else if (mainRows.isEmpty && othersRows.isEmpty && rawReport.isNotEmpty)
          Padding(padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(rawReport, style: TextStyle(color: _textPrimary, fontSize: 13, height: 1.6, fontFamily: "monospace")))
        else ...[
            if (mainRows.isEmpty)
              Padding(padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text("No apps used for 1+ minute yet today.", style: TextStyle(color: _textSecondary, fontSize: 12)))
            else
              ...mainRows.map(_appRowTile),
            if (total.isNotEmpty) ...[
              Divider(color: _cardBorder, height: 20),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text("Total screen time", style: TextStyle(color: _textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: _accentCyan.withOpacity(0.15), borderRadius: BorderRadius.circular(20)),
                  child: Text(total, style: TextStyle(color: _accentCyan, fontSize: 13, fontWeight: FontWeight.w700)),
                ),
              ]),
            ],
            if (othersRows.isNotEmpty) ...[
              SizedBox(height: 10),
              GestureDetector(
                onTap: onToggleOthers,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(color: _accentPurple.withOpacity(0.1), borderRadius: BorderRadius.circular(12)),
                  child: Row(children: [
                    Container(width: 28, height: 28,
                        decoration: BoxDecoration(color: _accentPurple.withOpacity(0.2), borderRadius: BorderRadius.circular(8)),
                        child: Icon(Icons.apps_rounded, color: _accentPurple, size: 16)),
                    SizedBox(width: 10),
                    Expanded(child: Text("Others (${othersRows.length} app${othersRows.length > 1 ? 's' : ''} · < 1 min each)",
                        style: TextStyle(color: _accentPurple, fontSize: 12, fontWeight: FontWeight.w600))),
                    Icon(othersExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                        color: _accentPurple, size: 20),
                  ]),
                ),
              ),
              if (othersExpanded) ...[
                SizedBox(height: 6),
                Container(
                  constraints: BoxConstraints(maxHeight: 260),
                  decoration: BoxDecoration(color: _cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: _cardBorder)),
                  child: ClipRRect(borderRadius: BorderRadius.circular(12),
                      child: ListView.separated(
                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        shrinkWrap: true,
                        itemCount: othersRows.length,
                        separatorBuilder: (_, __) => Divider(color: _cardBorder, height: 1),
                        itemBuilder: (_, i) => _appRowTile(othersRows[i]),
                      )),
                ),
              ],
            ],
          ],
      ]),
    );
  }

  StatusLevel _levelFor(String? value, Map<String, StatusLevel> map) =>
      map[value] ?? StatusLevel.neutral;

  Color _chipIconColor(StatusLevel level) {
    switch (level) {
      case StatusLevel.good: return _accentCyan;
      case StatusLevel.moderate: return Colors.orange;
      case StatusLevel.bad: return Colors.red;
      case StatusLevel.neutral: return _textSecondary;
    }
  }

  Color _chipIconBg(StatusLevel level) {
    switch (level) {
      case StatusLevel.good: return _accentCyan.withOpacity(0.15);
      case StatusLevel.moderate: return Colors.orange.withOpacity(0.15);
      case StatusLevel.bad: return Colors.red.withOpacity(0.15);
      case StatusLevel.neutral: return _textSecondary.withOpacity(0.1);
    }
  }

  Widget _buildStatusChips({
    String? screenTimeStatus,
    String? focusTimeStatus,
    String? sleepImpactStatus,
  }) {
    final stLevel = _levelFor(screenTimeStatus, {"Within Limit": StatusLevel.good, "Over Limit": StatusLevel.moderate, "Way Over": StatusLevel.bad});
    final ftLevel = _levelFor(focusTimeStatus, {"Excellent": StatusLevel.good, "Good": StatusLevel.good, "Low": StatusLevel.moderate, "None": StatusLevel.bad});
    final siLevel = _levelFor(sleepImpactStatus, {"Low": StatusLevel.good, "Moderate": StatusLevel.moderate, "High": StatusLevel.bad});

    final chips = [
      ChipData(icon: Icons.shield_outlined, iconColor: _chipIconColor(stLevel), iconBg: _chipIconBg(stLevel), label: "Screen Time", statusText: screenTimeStatus ?? "—", level: stLevel),
      ChipData(icon: Icons.track_changes_rounded, iconColor: _chipIconColor(ftLevel), iconBg: _chipIconBg(ftLevel), label: "Focus Time", statusText: focusTimeStatus ?? "—", level: ftLevel),
      ChipData(icon: Icons.bedtime_outlined, iconColor: _chipIconColor(siLevel), iconBg: _chipIconBg(siLevel), label: "Sleep Impact", statusText: sleepImpactStatus ?? "—", level: siLevel),
    ];

    return Row(
      children: chips.asMap().entries.map((entry) => Expanded(
        child: Padding(
          padding: EdgeInsets.only(right: entry.key < chips.length - 1 ? 6.0 : 0),
          child: Container(
            padding: EdgeInsets.all(13),
            decoration: BoxDecoration(color: _cardBg, borderRadius: BorderRadius.circular(16),
                border: Border.all(color: _cardBorder),
                boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 10, offset: Offset(0, 3))]),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Container(width: 36, height: 36,
                  decoration: BoxDecoration(color: entry.value.iconBg, borderRadius: BorderRadius.circular(10)),
                  child: Icon(entry.value.icon, color: entry.value.iconColor, size: 20)),
              SizedBox(height: 10),
              Text(entry.value.label, style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500), maxLines: 1, overflow: TextOverflow.ellipsis),
              SizedBox(height: 4),
              Text(entry.value.statusText, style: TextStyle(color: _chipIconColor(entry.value.level), fontSize: 14, fontWeight: FontWeight.w800, letterSpacing: -0.3), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ),
      )).toList(),
    );
  }

  Widget _buildReceivedStatsRow() {
    final items = [
      (icon: Icons.smartphone_rounded, color: _accentCyan, bg: _accentCyan.withOpacity(0.15), label: "Screen Time", value: _receivedTotalMins == null ? "—" : _fmtMins(_receivedTotalMins!)),
      (icon: Icons.track_changes_rounded, color: Colors.greenAccent, bg: Colors.greenAccent.withOpacity(0.15), label: "Focus Time", value: _receivedFocusMinutes == null ? "—" : _fmtMins(_receivedFocusMinutes!)),
      (icon: Icons.bedtime_outlined, color: Colors.orangeAccent, bg: Colors.orangeAccent.withOpacity(0.15), label: "Pickups", value: _receivedPickups == null ? "—" : "${_receivedPickups!} Times"),
    ];

    return LayoutBuilder(builder: (context, constraints) {
      final cardWidth = (constraints.maxWidth - 16) / 3;
      return Row(
        children: items.asMap().entries.map((entry) {
          final i = entry.key; final item = entry.value;
          return Padding(
            padding: EdgeInsets.only(right: i < items.length - 1 ? 8.0 : 0),
            child: SizedBox(width: cardWidth,
              child: Container(
                padding: EdgeInsets.all(13),
                decoration: BoxDecoration(color: _cardBg, borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _cardBorder),
                    boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 10, offset: Offset(0, 3))]),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Container(width: 36, height: 36, decoration: BoxDecoration(color: item.bg, borderRadius: BorderRadius.circular(10)),
                      child: Icon(item.icon, color: item.color, size: 20)),
                  SizedBox(height: 10),
                  Text(item.label, style: TextStyle(color: _textSecondary, fontSize: 11, fontWeight: FontWeight.w500), maxLines: 1, overflow: TextOverflow.ellipsis),
                  SizedBox(height: 4),
                  Text(item.value, style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w800, letterSpacing: -0.3), maxLines: 1, overflow: TextOverflow.ellipsis),
                ]),
              ),
            ),
          );
        }).toList(),
      );
    });
  }

  Widget _buildDateSelector() {
    final isToday = _isToday(_selectedReportDate);

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(
        color: _bgLighter,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cardBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            decoration: BoxDecoration(color: _cardBg, borderRadius: BorderRadius.circular(10)),
            child: IconButton(
              icon: Icon(Icons.chevron_left_rounded, color: _accentCyan, size: 24),
              tooltip: "Previous Day",
              onPressed: () {
                final newDate = _selectedReportDate.subtract(Duration(days: 1));
                setState(() => _selectedReportDate = newDate);
                if (_viewingEmail != null) _setupDateListener(_viewingEmail!, newDate);
              },
            ),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _selectedReportDate,
                  firstDate: DateTime.now().subtract(Duration(days: 30)),
                  lastDate: DateTime.now(),
                  builder: (context, child) {
                    return Theme(
                      data: Theme.of(context).copyWith(
                        dialogBackgroundColor: _bgLighter,
                        colorScheme: ColorScheme.dark(
                          primary: _accentCyan,
                          surface: _bgLighter,
                          onPrimary: _bgDarkest,
                          onSurface: _textPrimary,
                        ),
                      ),
                      child: child!,
                    );
                  },
                );
                if (picked != null && picked != _selectedReportDate) {
                  setState(() => _selectedReportDate = picked);
                  if (_viewingEmail != null) _setupDateListener(_viewingEmail!, picked);
                }
              },
              behavior: HitTestBehavior.opaque,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text("REPORT DATE",
                      style: TextStyle(color: _textSecondary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                  SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.calendar_today_rounded, color: _accentCyan, size: 14),
                      SizedBox(width: 8),
                      Text(_formatDate(_selectedReportDate),
                          style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w600)),
                      SizedBox(width: 4),
                      Icon(Icons.arrow_drop_down_rounded, color: _textSecondary, size: 20),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: isToday ? Colors.transparent : _cardBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: IconButton(
              icon: Icon(Icons.chevron_right_rounded,
                  color: isToday ? _textSecondary.withOpacity(0.3) : _accentCyan, size: 24),
              tooltip: "Next Day",
              onPressed: isToday ? null : () {
                final newDate = _selectedReportDate.add(Duration(days: 1));
                setState(() => _selectedReportDate = newDate);
                if (_viewingEmail != null) _setupDateListener(_viewingEmail!, newDate);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      decoration: BoxDecoration(color: _cardBg, borderRadius: BorderRadius.circular(16), border: Border.all(color: _cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.all(16),
          child: Row(children: [
            Container(width: 40, height: 40,
                decoration: BoxDecoration(color: _accentCyan.withOpacity(0.15), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: _accentCyan, size: 20)),
            SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
              SizedBox(height: 2),
              Text(subtitle, style: TextStyle(color: _textSecondary, fontSize: 11)),
            ])),
          ]),
        ),
        Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 16), child: child),
      ]),
    );
  }

  Widget _sharerAvatar(String name) {
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : "?";
    return Container(
      width: 40, height: 40,
      decoration: BoxDecoration(color: _accentPurple.withOpacity(0.18), shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(initial, style: TextStyle(color: _accentPurple, fontSize: 16, fontWeight: FontWeight.w700)),
    );
  }

  Widget _buildAcceptedSharesList(List<SharerInfo> list, String emptyTitle, String emptySubtitle, {bool isViewing = false}) {
    if (list.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(child: Column(children: [
          Container(width: 56, height: 56,
              decoration: BoxDecoration(color: _accentCyan.withOpacity(0.1), shape: BoxShape.circle),
              child: Icon(Icons.mail_outline_rounded, color: _accentCyan, size: 28)),
          SizedBox(height: 12),
          Text(emptyTitle, style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
          SizedBox(height: 6),
          Padding(padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text(emptySubtitle, textAlign: TextAlign.center, style: TextStyle(color: _textSecondary, fontSize: 12, height: 1.5))),
        ])),
      );
    }
    return Column(
      children: list.map((s) => Container(
        margin: EdgeInsets.only(bottom: 8),
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: _bgLighter, borderRadius: BorderRadius.circular(12), border: Border.all(color: _cardBorder)),
        child: Row(children: [
          _sharerAvatar(s.name),
          SizedBox(width: 12),
          Expanded(
            child: GestureDetector(
              onTap: isViewing ? () => _startViewingPerson(s.email, s.name) : null,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s.name, style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                SizedBox(height: 2),
                Text(
                    isViewing ? s.email : "They can view your summary",
                    style: TextStyle(color: _textSecondary, fontSize: 11),
                    overflow: TextOverflow.ellipsis
                ),
              ]),
            ),
          ),
          Builder(builder: (_) {
            final bool beingViewed = isViewing && _viewingEmail == s.email;
            final bool showView = isViewing && !beingViewed;
            final Color c = showView ? _accentCyan : Colors.red;
            return GestureDetector(
              onTap: () {
                if (showView) {
                  _startViewingPerson(s.email, s.name);
                } else if (isViewing) {
                  _stopViewingPerson();
                } else {
                  _stopSharingWith(s.email);
                }
              },
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: c.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.withOpacity(0.3)),
                  ),
                  child: Text(
                    showView ? "View" : "Stop",
                    style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            );
          }),
        ]),
      )).toList(),
    );
  }

  List<ShareRequestInfo> _pendingFor(String email) => [
        ..._incomingRequests.where((r) => r.status == ShareStatus.pending && r.email == email),
        ..._outgoingRequests.where((r) => r.status == ShareStatus.pending && r.email == email),
      ];

  String _incomingSubtitle(ShareRequestInfo r) => r.action == RelationshipAction.share
      ? "${r.name} wants to share their report with you"
      : "${r.name} wants to view your report";

  String _outgoingSubtitle(ShareRequestInfo r) => r.action == RelationshipAction.share
      ? "Sent to ${r.email} · waiting for acceptance"
      : "Requested from ${r.email} · waiting for acceptance";

  void _openRequestDetails(String email, String name) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StreamBuilder<int>(
        stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
        builder: (_, __) {
          final incoming = _incomingRequests
              .where((r) => r.status == ShareStatus.pending && r.email == email)
              .toList();
          final outgoing = _outgoingRequests
              .where((r) => r.status == ShareStatus.pending && r.email == email)
              .toList();
          if (incoming.isEmpty && outgoing.isEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted) Navigator.pop(ctx);
            });
          }
          return Container(
            decoration: BoxDecoration(
              color: _bgLighter,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            padding: EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Center(
                  child: Container(
                    width: 40, height: 4, margin: EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(color: _cardBorder, borderRadius: BorderRadius.circular(2)),
                  ),
                ),
                Row(children: [
                  _sharerAvatar(name),
                  SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, style: TextStyle(color: _textPrimary, fontSize: 16, fontWeight: FontWeight.w700)),
                    SizedBox(height: 2),
                    Text(email, style: TextStyle(color: _textSecondary, fontSize: 12)),
                  ])),
                ]),
                SizedBox(height: 16),
                for (final r in incoming) _buildPendingRequestTile(r, true, _incomingSubtitle(r)),
                for (final r in outgoing) _buildPendingRequestTile(r, false, _outgoingSubtitle(r)),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPendingRequestsList() {
    // One row per person, however many requests exist with them.
    final emails = <String>[];
    final names = <String, String>{};
    for (final r in [..._incomingRequests, ..._outgoingRequests]) {
      if (r.status != ShareStatus.pending) continue;
      if (!names.containsKey(r.email)) emails.add(r.email);
      names[r.email] = r.name;
    }

    if (emails.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Text("No pending requests", style: TextStyle(color: _textSecondary, fontSize: 12)),
      );
    }

    final limit = _showAllRequests ? emails.length : 2;
    final children = <Widget>[];

    for (final email in emails.take(limit)) {
      final name = names[email]!;
      final items = _pendingFor(email);
      children.add(
        GestureDetector(
          onTap: () => _openRequestDetails(email, name),
          child: Container(
            margin: EdgeInsets.only(bottom: 8),
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: _bgLighter, borderRadius: BorderRadius.circular(12), border: Border.all(color: _cardBorder)),
            child: Row(children: [
              _sharerAvatar(name),
              SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                SizedBox(height: 2),
                Text(email, style: TextStyle(color: _textSecondary, fontSize: 11), overflow: TextOverflow.ellipsis),
              ])),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.orange.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.orange.withOpacity(0.3)),
                ),
                child: Text(
                  items.length > 1 ? "${items.length} pending" : "Pending",
                  style: TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ),
              SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, color: _textSecondary),
            ]),
          ),
        ),
      );
    }

    if (emails.length > 2) {
      children.add(
        Align(
          alignment: Alignment.center,
          child: TextButton(
            onPressed: () => setState(() => _showAllRequests = !_showAllRequests),
            child: Text(
              _showAllRequests ? "See less" : "See all people (${emails.length - 2} more)",
              style: TextStyle(color: _accentCyan, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    return Column(children: children);
  }

  Widget _buildPendingRequestTile(ShareRequestInfo req, bool isIncoming, String subtitle) {
    return Container(
      margin: EdgeInsets.only(bottom: 8),
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: _bgLighter, borderRadius: BorderRadius.circular(12), border: Border.all(color: _cardBorder)),
      child: Row(children: [
        _sharerAvatar(req.name),
        SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(req.name, style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
          SizedBox(height: 2),
          Text(subtitle, style: TextStyle(color: _accentCyan, fontSize: 11), overflow: TextOverflow.ellipsis),
        ])),

        if (isIncoming)
          Row(children: [
            GestureDetector(
              onTap: () => _respondToRequest(
                req.email,
                false,
                action: req.action,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(color: Colors.red.withOpacity(0.15), borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.red.withOpacity(0.3))),
                  child: Text("Decline", style: TextStyle(color: Colors.red, fontSize: 11, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
            GestureDetector(
              onTap: () => _respondToRequest(
                req.email,
                true,
                action: req.action,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(color: _accentCyan.withOpacity(0.15), borderRadius: BorderRadius.circular(8), border: Border.all(color: _accentCyan.withOpacity(0.3))),
                  child: Text("Accept", style: TextStyle(color: _accentCyan, fontSize: 11, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ])
        else
          Builder(builder: (_) {
            final left = _tileCooldown(req);
            final busy = _resending.contains("${req.email}|${req.action.name}");
            final ready = left == Duration.zero && !busy;
            final secs = left.inSeconds + (left.inMilliseconds % 1000 > 0 ? 1 : 0);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.orange.withOpacity(0.3)),
                  ),
                  child: Text(
                    req.action == RelationshipAction.share ? "Pending share" : "Pending request",
                    style: TextStyle(color: Colors.orange, fontSize: 10, fontWeight: FontWeight.w600),
                  ),
                ),
                SizedBox(height: 6),
                GestureDetector(
                  onTap: ready ? () => _resendRequest(req) : null,
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: _accentCyan.withOpacity(ready ? 0.15 : 0.05),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _accentCyan.withOpacity(ready ? 0.4 : 0.15)),
                    ),
                    child: busy
                        ? SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: _accentCyan))
                        : Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.refresh_rounded, size: 13, color: ready ? _accentCyan : _textSecondary),
                            SizedBox(width: 4),
                            Text(
                              ready ? "Resend" : "${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}",
                              style: TextStyle(color: ready ? _accentCyan : _textSecondary, fontSize: 11, fontWeight: FontWeight.w600),
                            ),
                          ]),
                  ),
                ),
              ],
            );
          }),
      ]),
    );
  }

  Widget _buildViewingPanel() {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        IconButton(
          onPressed: _stopViewingPerson,
          icon: Icon(Icons.arrow_back_rounded, color: _accentCyan),
          tooltip: "Back to list",
        ),
        Expanded(
          child: Text(_receivedPersonName, style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
        ),
      ]),
      SizedBox(height: 8),
      if (_viewingError.isNotEmpty)
        Padding(padding: EdgeInsets.only(bottom: 10), child: Text(_viewingError, style: TextStyle(color: Colors.redAccent, fontSize: 12))),
      _buildDateSelector(),
      SizedBox(height: 16),
      if (_receivedRows.isEmpty && _receivedRawReport.isEmpty)
        Center(child: Padding(padding: EdgeInsets.symmetric(vertical: 16),
            child: Column(children: [
              CircularProgressIndicator(color: _accentCyan, strokeWidth: 2),
              SizedBox(height: 12),
              Text("Waiting for their next report upload…", style: TextStyle(color: _textSecondary, fontSize: 13)),
            ])))
      else ...[
        Text("$_receivedPersonName's Overview",
            style: TextStyle(color: _textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
        SizedBox(height: 10),
        _buildReceivedStatsRow(),
        SizedBox(height: 16),
        if (_isShowingStaleToday())
          Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.orangeAccent.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.orangeAccent.withOpacity(0.3)),
              ),
              child: Row(children: [
                Icon(Icons.info_outline_rounded, color: Colors.orangeAccent, size: 16),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "No new data since ${_reportDateLabel()} — showing their last report",
                    style: TextStyle(color: Colors.orangeAccent, fontSize: 12, height: 1.4),
                  ),
                ),
              ]),
            ),
          ),
        _reportCard(
          title: "$_receivedPersonName — ${_reportDateLabel()}",
          lastUpdated: _receivedLastUpdated,
          rows: _receivedRows,
          rawReport: _receivedRawReport,
          othersExpanded: _receivedOthersExpanded,
          onToggleOthers: () => setState(() => _receivedOthersExpanded = !_receivedOthersExpanded),
        ),
        SizedBox(height: 14),
        _buildStatusChips(screenTimeStatus: _receivedScreenTimeStatus, focusTimeStatus: _receivedFocusTimeStatus, sleepImpactStatus: _receivedSleepImpactStatus),
        SizedBox(height: 8),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.all(16),
          sliver: SliverList(
            delegate: SliverChildListDelegate([

              _sectionCard(
                icon: Icons.visibility_rounded,
                title: "Viewing summary of ${_viewingList.length}",
                subtitle: "People who shared their report with you",
                child: _buildAcceptedSharesList(
                  _viewingList,
                  "No one shared with you yet",
                  "When someone shares their report and you accept, their name will appear here.",
                  isViewing: true,
                ),
              ),

              SizedBox(height: 16),

              if (_viewingEmail != null)
                _sectionCard(
                  icon: Icons.groups_rounded,
                  title: "View Report",
                  subtitle: "Viewing $_receivedPersonName",
                  child: Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: _buildViewingPanel(),
                  ),
                ),

              if (_viewingEmail != null)
                SizedBox(height: 16),

              _sectionCard(
                icon: Icons.share_rounded,
                title: "Sharing summary with ${_sharingList.length}",
                subtitle: "People viewing your report",
                child: _buildAcceptedSharesList(
                  _sharingList,
                  "Not sharing with anyone yet",
                  "Once someone accepts your share request, you'll share your report with them.",
                  isViewing: false,
                ),
              ),

              SizedBox(height: 16),

              if (_incomingRequests.isNotEmpty || _outgoingRequests.isNotEmpty)
                _sectionCard(
                  icon: Icons.mail_rounded,
                  title: "Share Requests",
                  subtitle: "Incoming and sent requests",
                  child: _buildPendingRequestsList(),
                ),

              if (_incomingRequests.isNotEmpty || _outgoingRequests.isNotEmpty)
                SizedBox(height: 16),

              _sectionCard(
                icon: Icons.person_add_rounded,
                title: "Add people",
                subtitle: "Share your summary or request theirs",
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SizedBox(height: 12),
                  TextField(
                    controller: _emailsInput,
                    onChanged: (v) {
                      if (v.trim().isEmpty &&
                          (_addError.isNotEmpty ||
                              _addSuccess.isNotEmpty ||
                              _resendUntil != null)) {
                        _resendTimer?.cancel();
                        setState(() {
                          _addError = "";
                          _addSuccess = "";
                          _resendUntil = null;
                          _resendPrefix = "";
                        });
                      }
                    },
                    keyboardType: TextInputType.emailAddress,
                    style: TextStyle(color: _textPrimary),
                    decoration: _dec("Email address", Icons.email_outlined),
                  ),
                  SizedBox(height: 12),
                  Row(children: [
                    Checkbox(
                      value: _shareMyReport,
                      onChanged: (v) => setState(() => _shareMyReport = v ?? false),
                      fillColor: WidgetStatePropertyAll(_accentCyan.withOpacity(0.3)),
                      checkColor: _accentCyan,
                      side: BorderSide(color: _accentCyan.withOpacity(0.5)),
                    ),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _shareMyReport = !_shareMyReport),
                        child: Text("Share my summary",
                            style: TextStyle(color: _textPrimary, fontSize: 13)),
                      ),
                    ),
                  ]),
                  Row(children: [
                    Checkbox(
                      value: _requestTheirReport,
                      onChanged: (v) => setState(() => _requestTheirReport = v ?? false),
                      fillColor: WidgetStatePropertyAll(_accentCyan.withOpacity(0.3)),
                      checkColor: _accentCyan,
                      side: BorderSide(color: _accentCyan.withOpacity(0.5)),
                    ),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _requestTheirReport = !_requestTheirReport),
                        child: Text("Request their summary",
                            style: TextStyle(color: _textPrimary, fontSize: 13)),
                      ),
                    ),
                  ]),
                  SizedBox(height: 12),
                  if (_addError.isNotEmpty)
                    Padding(padding: EdgeInsets.only(bottom: 10), child: Text(_addError, style: TextStyle(color: Colors.redAccent, fontSize: 12))),
                  if (_resendUntil != null && _resendLeft > Duration.zero)
                    Padding(padding: EdgeInsets.only(bottom: 10), child: Text("$_resendPrefix You can resend in ${_fmtLeft(_resendLeft)}.", style: TextStyle(color: Colors.redAccent, fontSize: 12))),
                  if (_addSuccess.isNotEmpty)
                    Padding(padding: EdgeInsets.only(bottom: 10), child: Text(_addSuccess, style: TextStyle(color: _accentCyan, fontSize: 12))),
                  SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: _addLoading || (!_shareMyReport && !_requestTheirReport) ? null : _addShareTarget,
                      icon: _addLoading
                          ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                          : Icon(Icons.send_rounded, size: 18),
                      label: Text("Send Request", style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentCyan,
                        foregroundColor: _bgDarkest,
                        disabledBackgroundColor: _accentCyan.withOpacity(0.4),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
                    ),
                  ),
                ]),
              ),

              SizedBox(height: 20),

              SizedBox(height: 20),
            ]),
          ),
        ),
      ],
    );
  }
}