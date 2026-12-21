import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';

class AiService {
  static const _proxyUrl  = 'https://my-ai-proxy-v88t.onrender.com'; // ← change this
  static const _appSecret = 'myapp123secret';                       // ← change this

  // ✅ Simple response cache (prevent duplicate API calls)
  static final Map<String, WellnessAnalysisResult> _cache = {};

  /// Call this exactly like you called _callGemini() before.
  /// Returns the generated text string.
  /// Throws a String error message on failure.
  static Future<String> generate(
      String prompt, {
        double temperature = 0.7,
        int maxTokens = 500,
        Duration timeout = const Duration(seconds: 15),
      }) async {
    try {
      final response = await http.post(
        Uri.parse('$_proxyUrl/generate'),
        headers: {
          'Content-Type': 'application/json',
          'X-App-Secret': _appSecret,
        },
        body: jsonEncode({
          'prompt':      prompt,
          'temperature': temperature,
          'maxTokens':   maxTokens,
        }),
      ).timeout(timeout);

      final body = jsonDecode(response.body) as Map<String, dynamic>;

      if (response.statusCode == 200) {
        final text = body['text'] as String?;
        if (text == null || text.isEmpty) throw 'Empty response from AI';
        return text;
      }

      throw body['error'] as String? ?? 'Error ${response.statusCode}';
    } on String {
      rethrow;
    } catch (e) {
      throw 'Network error: $e';
    }
  }

  /// Analyze wellness content for concerning patterns.
  static Future<WellnessAnalysisResult> analyzeWellnessContent(
      String content) async {
    if (content.isEmpty) {
      return WellnessAnalysisResult(
        summary: 'No content to analyze.',
        severity: 'low',
        shouldAlertUser: false,
      );
    }

    // ✅ Check cache first - return instantly if already analyzed
    final cacheKey = content.toLowerCase();
    if (_cache.containsKey(cacheKey)) {
      debugPrint('[AiService] ✅ Cache hit for: "$content"');
      return _cache[cacheKey]!;
    }

    try {
      final prompt = _buildAnalysisPrompt(content);

      debugPrint('[AiService] 🤖 Calling AI for content: "$content" (timeout: 15s)');
      final startTime = DateTime.now();

      final response = await http.post(
        Uri.parse('$_proxyUrl/generate'),
        headers: {
          'Content-Type': 'application/json',
          'X-App-Secret': _appSecret,
        },
        body: jsonEncode({
          'prompt': prompt,
          'temperature': 0.6, // ← Reduced from 0.4 (faster, still coherent)
          'maxTokens': 800,   // ← Reduced from 1500 (40% faster response)
        }),
      ).timeout(const Duration(seconds: 15)); // ← Reduced from 30

      final elapsed = DateTime.now().difference(startTime);
      debugPrint('[AiService] ⏱️  AI response time: ${elapsed.inMilliseconds}ms');

      final body = jsonDecode(response.body) as Map<String, dynamic>;

      if (response.statusCode != 200) {
        throw body['error'] as String? ?? 'Error ${response.statusCode}';
      }

      final text = body['text'] as String?;
      if (text == null || text.isEmpty) throw 'Empty response from AI';

      debugPrint('[AiService] ✅ AI Response received (${text.length} chars)');
      final result = _parseAnalysisResponse(text);

      // ✅ Cache the result for future use
      _cache[cacheKey] = result;

      debugPrint('[AiService] ✅ Parsing complete - Severity: ${result.severity}, Alert: ${result.shouldAlertUser}');
      return result;
    } catch (e) {
      debugPrint('❌ Wellness analysis failed: $e');
      // Fail gracefully — ALWAYS show alert for concerning content
      final fallback = WellnessAnalysisResult(
        summary:
        'We noticed you might be going through something difficult. Your wellbeing matters. Consider reaching out to a mental health professional or a trusted friend.',
        severity: 'unknown',
        shouldAlertUser: true,
      );

      // ✅ Cache fallback too
      _cache[content.toLowerCase()] = fallback;

      return fallback;
    }
  }

  static String _buildAnalysisPrompt(String content) {
    return '''You are a compassionate wellness instructor.

User searched: "$content"

Respond with ONLY valid JSON (no markdown):

{
  "searchedText": "exact search text",
  "summary": "2-3 sentences of warm, supportive guidance. Acknowledge what they searched, show empathy, give one concrete action they can take.",
  "severity": "low|medium|high|critical",
  "shouldAlert": true,
  "suggestions": ["action 1", "action 2"]
}

Severity: critical=suicide/self-harm, high=severe depression/eating disorders, medium=anxiety/stress, low=other.

For ANY distress-related search: set shouldAlert to true.

ONLY JSON, no text before/after.''';
  }

  static WellnessAnalysisResult _parseAnalysisResponse(String response) {
    try {
      debugPrint('[AiService] 🔍 Parsing response...');

      String cleaned = response.trim();
      if (cleaned.startsWith('```json')) cleaned = cleaned.substring(7);
      if (cleaned.startsWith('```')) cleaned = cleaned.substring(3);
      if (cleaned.endsWith('```')) cleaned = cleaned.substring(0, cleaned.length - 3);
      cleaned = cleaned.trim();

      final json = jsonDecode(cleaned) as Map<String, dynamic>;

      final searchedText = json['searchedText'] as String? ?? '';
      final summary = json['summary'] as String? ?? '';
      final severityStr = json['severity'] as String? ?? 'unknown';
      final shouldAlert = json['shouldAlert'] as bool? ?? true;
      final suggestions = json['suggestions'] as List<dynamic>? ?? [];

      final fullSummary = searchedText.isNotEmpty
          ? '**You searched for:** "$searchedText"\n\n$summary'
          : summary;

      return WellnessAnalysisResult(
        summary: fullSummary.isNotEmpty
            ? fullSummary
            : 'We noticed something that caught our attention. Remember, you\'re not alone.',
        severity: severityStr,
        shouldAlertUser: shouldAlert,
        suggestions: suggestions.map((s) => s.toString()).toList(),
      );
    } catch (e) {
      return WellnessAnalysisResult(
        summary: 'We noticed you might be going through something difficult. Your wellbeing matters.',
        severity: 'unknown',
        shouldAlertUser: true,
      );
    }
  }

  static Future<bool> checkNetwork() async {
    try {
      await http.get(Uri.parse('$_proxyUrl/health')).timeout(const Duration(seconds: 6));
      return true;
    } catch (_) {
      return false;
    }
  }

  static void clearCache() {
    _cache.clear();
    debugPrint('[AiService] 🗑️  Cache cleared');
  }
}

class WellnessAnalysisResult {
  final String summary;
  final String severity;
  final bool shouldAlertUser;
  final List<String> suggestions;

  WellnessAnalysisResult({
    required this.summary,
    required this.severity,
    required this.shouldAlertUser,
    this.suggestions = const [],
  });
}
