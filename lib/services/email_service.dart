import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

/// Emails are sent by the Render backend (Brevo key lives only in Render env).
class EmailService {
  static Future<bool> sendShareInviteEmail({
    required String toEmail,
    required String sharerName,
    required String sharerEmail,
  }) async {
    try {
      final token = await FirebaseAuth.instance.currentUser?.getIdToken();
      if (token == null) return false;
      final r = await http.post(
        Uri.parse('https://my-ai-proxy-v88t.onrender.com/auth/invite'),
        headers: {
          'Content-Type': 'application/json',
          'X-App-Secret': 'myapp123secret',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'toEmail': toEmail, 'sharerName': sharerName}),
      ).timeout(const Duration(seconds: 45));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}
