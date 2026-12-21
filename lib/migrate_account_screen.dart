import 'package:flutter/material.dart';
import 'otp_screen.dart';
import 'services/auth_api.dart';
import 'theme_manager.dart';

/// One-time upgrade for accounts created before Firebase Authentication.
/// Verifies email ownership by OTP, then sets a new password. Profile and
/// reports are untouched.
class MigrateAccountScreen extends StatefulWidget {
  final String email;
  const MigrateAccountScreen({super.key, required this.email});

  @override
  State<MigrateAccountScreen> createState() => _MigrateAccountScreenState();
}

class _MigrateAccountScreenState extends State<MigrateAccountScreen> {
  final _pw = TextEditingController();
  final _confirm = TextEditingController();
  bool _loading = false;
  bool _obscure = true;
  String _error = "";

  bool _validPw(String p) =>
      p.length >= 8 && RegExp(r'[A-Za-z]').hasMatch(p) && RegExp(r'\d').hasMatch(p) &&
      RegExp(r'[^A-Za-z0-9]').hasMatch(p);

  Future<void> _go() async {
    final pw = _pw.text.trim();
    if (!_validPw(pw)) {
      setState(() => _error = "Password must be 8+ characters with letters, numbers & special characters");
      return;
    }
    if (pw != _confirm.text.trim()) {
      setState(() => _error = "Passwords do not match");
      return;
    }
    setState(() { _loading = true; _error = ""; });
    final res = await AuthApi.start('migrate', widget.email);
    if (!mounted) return;
    if (!res.ok && res.retryAfter == null) {
      setState(() { _loading = false; _error = res.error ?? "Could not send code."; });
      return;
    }
    setState(() => _loading = false);
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => OtpScreen(email: widget.email, name: "", password: pw, purpose: 'migrate'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? AppTheme.darkBgDarkest : AppTheme.lightBgDarkest;
    final text = dark ? AppTheme.darkTextPrimary : AppTheme.lightTextPrimary;
    final accent = dark ? AppTheme.darkAccentCyan : AppTheme.lightAccentCyan;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(backgroundColor: bg, elevation: 0, iconTheme: IconThemeData(color: text)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("Secure your account",
              style: TextStyle(color: text, fontSize: 24, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text("We've upgraded login security. Verify ${widget.email} with a code we email you, "
              "then choose a new password. Your data and reports are kept.",
              style: TextStyle(color: text.withOpacity(0.7))),
          const SizedBox(height: 24),
          TextField(
            controller: _pw, obscureText: _obscure, style: TextStyle(color: text),
            decoration: InputDecoration(labelText: "New password",
                suffixIcon: IconButton(icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _obscure = !_obscure))),
          ),
          const SizedBox(height: 12),
          TextField(controller: _confirm, obscureText: _obscure, style: TextStyle(color: text),
              decoration: const InputDecoration(labelText: "Confirm new password")),
          if (_error.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 12),
                child: Text(_error, style: const TextStyle(color: Colors.redAccent))),
          const SizedBox(height: 24),
          SizedBox(width: double.infinity, height: 48,
            child: ElevatedButton(
              onPressed: _loading ? null : _go,
              style: ElevatedButton.styleFrom(backgroundColor: accent),
              child: _loading
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text("Send verification code", style: TextStyle(color: bg, fontWeight: FontWeight.w600)),
            )),
        ]),
      ),
    );
  }
}
