import 'dart:convert';
import 'package:http/http.dart' as http;

class AuthApiResult {
  final bool ok;
  final String? error;
  final String? code;
  final int? retryAfter;
  final Map<String, dynamic> data;
  const AuthApiResult(this.ok, {this.error, this.code, this.retryAfter, this.data = const {}});
}

/// Talks to the auth routes on the Render backend. No API keys live here;
/// OTP generation/sending/verification all happen server-side.
class AuthApi {
  static const _base = 'https://my-ai-proxy-v88t.onrender.com/auth';
  static const _appSecret = 'myapp123secret'; // same app secret as AiService

  static Future<AuthApiResult> _post(String path, Map<String, dynamic> body) async {
    try {
      final r = await http
          .post(Uri.parse('$_base/$path'),
              headers: {'Content-Type': 'application/json', 'X-App-Secret': _appSecret},
              body: jsonEncode(body))
          .timeout(const Duration(seconds: 45)); // Render free tier cold start
      Map<String, dynamic> j = {};
      try { j = jsonDecode(r.body) as Map<String, dynamic>; } catch (_) {}
      if (r.statusCode == 200) return AuthApiResult(true, data: j);
      return AuthApiResult(false,
          error: j['error'] as String? ?? 'Server error (${r.statusCode})',
          code: j['code'] as String?,
          retryAfter: (j['retryAfter'] as num?)?.toInt());
    } catch (_) {
      return const AuthApiResult(false, error: 'Network error. Check your connection.');
    }
  }

  /// purpose: 'register' | 'migrate' | 'reset'
  static Future<AuthApiResult> start(String purpose, String email,
          {String? name, String? password}) =>
      _post('$purpose/start', {
        'email': email,
        if (name != null) 'name': name,
        if (password != null) 'password': password,
      });

  static Future<AuthApiResult> verify(String purpose, String email, String otp, String password,
          {String? name}) =>
      _post('$purpose/verify', {
        'email': email,
        'otp': otp,
        'password': password,
        if (name != null) 'name': name,
      });

  static Future<AuthApiResult> status(String email) => _post('status', {'email': email});
}
