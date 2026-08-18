import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ai_service.dart';

// ── Local design tokens ─────────────────────────────────────────────────────
const Color _bgDarkest = Color(0xFF040B16);
const Color _bgLighter = Color(0xFF0F203C);
const Color _accentCyan = Color(0xFF00D4FF);
const Color _accentPurple = Color(0xFF9D4EDD);
const Color _textPrimary = Colors.white;
const Color _textSecondary = Color(0xFF8E9EBB);
final Color _cardBg = const Color(0xFF132A4A).withOpacity(0.5);
const Color _cardBorder = Color(0xFF1E3D6B);

// ── UI Constants ────────────────────────────────────────────────────────────
const double _cardPadding = 16;
const double _cardBorderRadius = 18;
const double _iconSize = 32;
const double _spacing = 12;
const double _iconBorderRadius = 6;

const MethodChannel _channel = MethodChannel('com.example.untitled5/usage');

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
  const SleepTimersTab({super.key});

  @override
  State<SleepTimersTab> createState() => _SleepTimersTabState();
}

class _SleepTimersTabState extends State<SleepTimersTab> {
  // ── Midnight usage state ────────────────────────────────────────────────
  bool _midnightLoading = true;
  String _midnightError = '';
  int _midnightTotalMins = 0;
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
    _loadMidnightUsage();
    _loadOverusedApps();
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

  /// Validates response is complete (not cut off mid-sentence)
  bool _isResponseComplete(String response) {
    if (response.isEmpty) return false;

    // Check for common incomplete patterns
    final incompleteSigns = [
      RegExp(r'\s+$'),           // Ends with spaces
      RegExp(r'[,;:]\s*$'),      // Ends with comma/semicolon
      RegExp(r'\.\.\.\s*$'),     // Ends with ellipsis
      RegExp(r'\b(and|or|but)\s*$'), // Ends with conjunction
      RegExp(r'[a-z]\s*$'),      // Ends with lowercase (usually incomplete)
    ];

    for (var pattern in incompleteSigns) {
      if (pattern.hasMatch(response)) {
        return false;
      }
    }

    // Check if ends properly with period, question mark, or exclamation
    final lastChar = response.trim().characters.last;
    return lastChar == '.' || lastChar == '!' || lastChar == '?';
  }

  Future<void> _fetchAiAlert() async {
    setState(() => _aiLoading = true);
    try {
      final appList = _midnightApps
          .take(3)
          .map((a) => a.name)
          .join(', ');

      final prompt =
      '''You are a wellness coach. Create ONE complete, actionable sleep alert.

CONTEXT:
- Late-night usage: ${_fmtMins(_midnightTotalMins)}
- Top apps: $appList
- Sleep risk: $_sleepImpact

ALERT STRUCTURE (must follow exactly):
[Impact]. [Why]. [Action].

RULES:
1. [Impact]: State how this affects sleep (1 sentence, specific number)
2. [Why]: Explain mechanism briefly (1 sentence, one cause)
3. [Action]: Give ONE concrete thing to do NOW (1 sentence, specific)
4. Total: Exactly 3 sentences, under 60 words
5. Start with "Your X minutes..." 
6. End with action verb (Close, Put, Do, etc.)
7. NO markdown, NO bullet points, NO lists
8. COMPLETE sentences only

EXAMPLES THAT WORK:
"Your 85 minutes of late-night usage delays sleep by 30 minutes. Blue light from TikTok suppresses melatonin production. Close the app now and do 5 minutes of box breathing."

"Your 120 minutes of evening screen time reduces sleep quality by 40%. Reddit's variable rewards trigger dopamine spikes. Put your phone down immediately and take a 15-minute walk outside."''';

      String text = await AiService.generate(prompt, temperature: 0.4, maxTokens: 100);

      // If response is incomplete, retry with more tokens
      int attempts = 0;
      while (!_isResponseComplete(text) && attempts < 2) {
        text = await AiService.generate(prompt, temperature: 0.4, maxTokens: 120);
        attempts++;
      }

      text = text.trim().replaceAll(RegExp(r'[•\-*\n]'), '').trim();

      if (!mounted) return;
      setState(() {
        _aiAlert = text;
        _aiLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _aiAlert = 'Your late-night usage delays sleep by 25-40 minutes. Blue light suppresses melatonin and disrupts your circadian rhythm. Close your apps now and do 5 minutes of deep breathing exercises.';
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

      for (var item in appsJson) {
        final m = Map<String, dynamic>.from(item as Map);
        final pkg = m['packageName'] as String? ?? '';
        final totalMins = (m['totalMins'] as num?)?.toInt() ?? 0;
        final limitMins = (m['limitMins'] as num?)?.toInt() ?? 0;
        final overMins = (m['overMins'] as num?)?.toInt() ?? 0;
        final usageTimesRaw = (m['usageTimes'] as List? ?? []);
        final usageTimes = usageTimesRaw.cast<String>().toList();

        if (overMins > 0) {
          final iconBytes = await _getIconCached(pkg, icons);
          apps.add(_OverusedApp(
            packageName: pkg,
            name: m['displayName'] as String? ?? pkg,
            totalMins: totalMins,
            limitMins: limitMins,
            overMins: overMins,
            usageTimes: usageTimes,
            icon: iconBytes,
          ));
        }
      }
      apps.sort((a, b) => b.overMins.compareTo(a.overMins));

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
    try {
      final appList = _overusedApps
          .take(2)
          .map((a) => a.name)
          .join(', ');
      final totalOver = _overusedApps.fold<int>(0, (sum, a) => sum + a.overMins);

      final prompt =
      '''You are a supportive wellness coach. Create ONE encouraging action plan.

SITUATION:
- Apps exceeded limits: $appList
- Total overuse: ${_fmtMins(totalOver)}
- User needs encouragement + concrete action

ACTION PLAN STRUCTURE (follow exactly):
[Acknowledge]. [Tomorrow action].

RULES:
1. [Acknowledge]: Recognize their awareness (1 sentence, positive)
2. [Tomorrow action]: Give ONE specific habit (1 sentence, concrete)
3. Total: Exactly 2 sentences, under 45 words
4. Start with something positive
5. End with tomorrow's specific action
6. NO markdown, NO bullet points, NO lists
7. COMPLETE sentences only
8. Examples: "set alarm," "close at X time," "use timer," "take walk"

EXAMPLES THAT WORK:
"Tracking your usage shows real self-awareness. Tomorrow, set a 10-minute warning alarm before each app limit closes, then close the app and take 3 deep breaths."

"You're already catching your patterns—that's the hardest step. Tomorrow, when any app approaches its limit, immediately close it and walk outside for 2 minutes."''';

      String text = await AiService.generate(prompt, temperature: 0.4, maxTokens: 95);

      // If response is incomplete, retry with more tokens
      int attempts = 0;
      while (!_isResponseComplete(text) && attempts < 2) {
        text = await AiService.generate(prompt, temperature: 0.4, maxTokens: 110);
        attempts++;
      }

      text = text.trim().replaceAll(RegExp(r'[•\-*\n]'), '').trim();

      if (!mounted) return;
      setState(() {
        _overusedAiAlert = text;
        _overusedAiLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _overusedAiAlert = 'You\'re tracking your habits—that\'s the hardest part. Tomorrow, set a 10-minute alarm before each app limit hits, then close the app and do 3 deep breaths instead.';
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
        const SizedBox(height: 4),
        Text(
          "${(percentage * 100).toStringAsFixed(0)}% of daily limit",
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
    if (ratio < 0.5) return const SizedBox.shrink();

    return Positioned(
      right: 8,
      top: 8,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: ratio > 1 ? Colors.redAccent : Colors.orangeAccent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          ratio > 1 ? "⚠️ Critical" : "⚡ High",
          style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }

  Widget _buildOverusedAppsCard() {
    final displayApps = _showAllOverusedApps ? _overusedApps : _overusedApps.take(3).toList();

    return Container(
      padding: const EdgeInsets.all(_cardPadding),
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
            child: const Icon(Icons.trending_up_rounded, color: Colors.redAccent, size: 20),
          ),
          const SizedBox(width: _spacing),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Full Day Overused Apps",
                    style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w700)),
                Text(
                  "${_overusedApps.length} app${_overusedApps.length != 1 ? 's' : ''} exceeded limit today",
                  style: const TextStyle(color: _textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
        ]),
        const SizedBox(height: 16),
        if (_overusedLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: CircularProgressIndicator(color: Colors.redAccent, strokeWidth: 2),
            ),
          )
        else if (_overusedError.isNotEmpty)
          Row(children: [
            const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_overusedError, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
            ),
          ])
        else if (_overusedApps.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                "Great! No apps exceeded their daily limits today. Keep up the balance! 🎉",
                style: TextStyle(color: _textSecondary, fontSize: 12, height: 1.5),
              ),
            )
          else ...[
              ...displayApps.map((app) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Stack(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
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
                                  child: const Icon(Icons.android_rounded, color: _textSecondary, size: 16),
                                ),
                              const SizedBox(width: _spacing),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      app.name,
                                      style: const TextStyle(color: _textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      "Over by ${_fmtMins(app.overMins)}",
                                      style: const TextStyle(color: Colors.redAccent, fontSize: 11, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                            ]),
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(8),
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
                                        const Text("Used", style: TextStyle(color: _textSecondary, fontSize: 10)),
                                        Text(_fmtMins(app.totalMins), style: const TextStyle(color: _textPrimary, fontSize: 12, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                  Container(width: 1, height: 24, color: _cardBorder),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        const Text("Limit", style: TextStyle(color: _textSecondary, fontSize: 10)),
                                        Text(_fmtMins(app.limitMins), style: const TextStyle(color: _accentCyan, fontSize: 12, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                  Container(width: 1, height: 24, color: _cardBorder),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        const Text("Over", style: TextStyle(color: _textSecondary, fontSize: 10)),
                                        Text(_fmtMins(app.overMins), style: const TextStyle(color: Colors.redAccent, fontSize: 12, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),
                            _buildUsageProgress(app),
                            if (app.usageTimes.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                "Usage times: ${app.usageTimes.take(3).map(_formatUsageTime).join(', ')}${app.usageTimes.length > 3 ? '...' : ''}",
                                style: const TextStyle(color: _textSecondary, fontSize: 10),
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
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _showAllOverusedApps ? Icons.expand_less : Icons.expand_more,
                          color: _accentCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _showAllOverusedApps
                              ? "Show Less"
                              : "Show ${_overusedApps.length - 3} More App${_overusedApps.length - 3 > 1 ? 's' : ''}",
                          style: const TextStyle(color: _accentCyan, fontWeight: FontWeight.w600, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(14),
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
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: _accentCyan.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.lightbulb_outline_rounded, color: _accentCyan, size: 16),
                      ),
                      const SizedBox(width: _spacing),
                      const Expanded(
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
                    const SizedBox(height: 10),
                    if (_overusedAiLoading)
                      const Padding(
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
                        style: const TextStyle(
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
      padding: const EdgeInsets.all(_cardPadding),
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
            child: const Icon(Icons.bedtime_rounded, color: _accentPurple, size: 20),
          ),
          const SizedBox(width: _spacing),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Since Midnight",
                    style: TextStyle(color: _textPrimary, fontSize: 15, fontWeight: FontWeight.w700)),
                Text(
                  _windowLabel.isEmpty ? "12:00 AM onwards" : _windowLabel,
                  style: const TextStyle(color: _textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
        ]),
        const SizedBox(height: 16),
        if (_midnightLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: CircularProgressIndicator(color: _accentCyan, strokeWidth: 2),
            ),
          )
        else if (_midnightError.isNotEmpty)
          Row(children: [
            const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_midnightError, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
            ),
          ])
        else ...[
            Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("Total time on phone", style: TextStyle(color: _textSecondary, fontSize: 11)),
                    const SizedBox(height: 4),
                    Text(
                      _midnightTotalMins == 0 ? "0m" : _fmtMins(_midnightTotalMins),
                      style: const TextStyle(color: _textPrimary, fontSize: 22, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
            const SizedBox(height: 16),
            if (_midnightApps.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  "No phone usage recorded since midnight. Great job resting!",
                  style: TextStyle(color: _textSecondary, fontSize: 12),
                ),
              )
            else ...[
              const Divider(color: _cardBorder, height: 20),
              ..._midnightApps.map((a) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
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
                      child: const Icon(Icons.android_rounded, color: _textSecondary, size: 16),
                    ),
                  const SizedBox(width: _spacing),
                  Expanded(
                    child: Text(
                      a.name,
                      style: const TextStyle(color: _textPrimary, fontSize: 12.5, fontWeight: FontWeight.w500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    _fmtMins(a.mins),
                    style: const TextStyle(color: _accentPurple, fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ]),
              )),
            ],
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(14),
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
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _accentPurple.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.psychology_rounded, color: _accentPurple, size: 16),
                    ),
                    const SizedBox(width: _spacing),
                    const Expanded(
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
                  const SizedBox(height: 10),
                  if (_aiLoading)
                    const Padding(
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
                      style: const TextStyle(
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

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: _accentCyan,
      backgroundColor: _bgLighter,
      onRefresh: () async {
        await Future.wait([_loadMidnightUsage(), _loadOverusedApps()]);
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _buildMidnightCard(),
          const SizedBox(height: 16),
          _buildOverusedAppsCard(),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }
}