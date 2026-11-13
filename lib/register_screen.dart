import 'dart:io';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'login_screen.dart';
import 'otp_screen.dart';
import 'services/email_service.dart';
import 'main.dart' show notifyUserLoggedIn;
import 'theme_manager.dart';

////////////////////////////////////////////////////////////
/// REGISTER SCREEN (MERGED & UPDATED)
/// - Theme-aware colors (Light/Dark)
/// - Dynamic logo based on theme
/// - Password requires special characters, letters & numbers
/// - Live validation messages
/// - Navigates to OtpScreen for email verification
////////////////////////////////////////////////////////////

// ─────────────────────────────────────────────────────────────────────────────
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  // ── THEME COLORS ──────────────────────────────────────────────────────────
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
          ? const Color(0xFF9D4EDD)
          : const Color(0xFF7B2CBF);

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

  String get _logoAsset =>
      Theme.of(context).brightness == Brightness.dark
          ? 'assets/logo.png'
          : 'assets/logo_black.png';

  // ── Controllers ───────────────────────────────────────────────────────────
  final _nameCtrl     = TextEditingController();
  final _emailCtrl    = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _confirmCtrl  = TextEditingController();

  // ── State ─────────────────────────────────────────────────────────────────
  bool   _obscurePass    = true;
  bool   _obscureConfirm = true;
  bool   _loading        = false;
  String _error          = "";

  // ── Field validation tracking ─────────────────────────────────────────────
  bool _nameValid       = false;
  bool _emailValid      = false;
  bool _passwordValid   = false;
  bool _confirmValid    = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  bool _isValidEmail(String s) =>
      RegExp(r"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")
          .hasMatch(s);

  bool _isValidPassword(String s) {
    if (s.length < 8) return false;
    // Must have letters, digits, AND special characters
    if (!RegExp(r'[a-zA-Z]').hasMatch(s)) return false;
    if (!RegExp(r'[0-9]').hasMatch(s)) return false;
    // Special character check
    if (!RegExp(r'''[!@#$%^&*()_+\-=\[\]{};:'",.<>?/\\|`~]''').hasMatch(s)) return false;

    return true;
  }

  // ── Validation with field tracking ────────────────────────────────────────

  void _validateName() {
    final isValid = _nameCtrl.text.trim().isNotEmpty;
    if (_nameValid != isValid) {
      setState(() { _nameValid = isValid; });
    }
    if (isValid && _error.contains("full name")) {
      setState(() { _error = ""; });
    }
  }

  void _validateEmail() {
    final isValid = _isValidEmail(_emailCtrl.text.trim());
    if (_emailValid != isValid) {
      setState(() { _emailValid = isValid; });
    }
    if (isValid && _error.contains("email")) {
      setState(() { _error = ""; });
    }
  }

  void _validatePassword() {
    final isValid = _isValidPassword(_passwordCtrl.text.trim());
    if (_passwordValid != isValid) {
      setState(() { _passwordValid = isValid; });
    }
    if (isValid && _error.contains("Password must")) {
      setState(() { _error = ""; });
    }
    if (_confirmCtrl.text.isNotEmpty) {
      _validateConfirm();
    }
  }

  void _validateConfirm() {
    final match = _passwordCtrl.text == _confirmCtrl.text &&
        _confirmCtrl.text.isNotEmpty;
    if (_confirmValid != match) {
      setState(() { _confirmValid = match; });
    }
    if (match && _error.contains("do not match")) {
      setState(() { _error = ""; });
    }
  }

  // ── Register ──────────────────────────────────────────────────────────────

  Future<void> _register() async {
    setState(() { _error = ""; });

    final name     = _nameCtrl.text.trim();
    final email    = _emailCtrl.text.trim().toLowerCase();
    final password = _passwordCtrl.text.trim();
    final confirm  = _confirmCtrl.text.trim();

    // Validate all fields
    if (name.isEmpty) {
      setState(() { _error = "Please enter your full name"; });
      return;
    }
    if (email.isEmpty || !_isValidEmail(email)) {
      setState(() { _error = "Enter a valid email address"; });
      return;
    }
    if (!_isValidPassword(password)) {
      setState(() {
        _error = "Password must be 8+ characters with letters, numbers & special characters (!@#\$%^&*)";
      });
      return;
    }
    if (password != confirm) {
      setState(() { _error = "Passwords do not match"; });
      return;
    }

    setState(() { _loading = true; });

    try {
      // Check if email already registered and verified
      final existing = await FirebaseFirestore.instance
          .collection("users")
          .doc(email)
          .get();

      if (existing.exists && (existing.data()?["verified"] == true)) {
        setState(() {
          _error   = "An account with this email already exists";
          _loading = false;
        });
        return;
      }

      // Generate 6-digit OTP
      final otp = (100000 + (DateTime.now().millisecondsSinceEpoch % 900000)).toString();

      // Save user record (overwrite unverified records)
      await FirebaseFirestore.instance.collection("users").doc(email).set({
        "name":         name,
        "email":        email,
        "password":     password,
        "verified":     false,
        "otp":          otp,
        "otpCreatedAt": DateTime.now().toIso8601String(),
        "registeredAt": DateTime.now().toIso8601String(),
      });

      // Attempt to send OTP email
      final sent = await EmailService.sendOtpEmail(
        email: email,
        otp:   otp,
      );

      setState(() { _loading = false; });

      if (!mounted) return;

      if (!sent) {
        setState(() {
          _error = "Could not send email. Use Resend on the next screen.";
        });
      }

      // Navigate to OTP screen for verification
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => OtpScreen(email: email, name: name),
        ),
      );
    } catch (e) {
      setState(() {
        _error   = "Registration failed. Please try again.";
        _loading = false;
      });
      debugPrint("Register error: $e");
    }
  }

  // ── UI helpers ────────────────────────────────────────────────────────────

  InputDecoration _dec(String label, IconData icon, {Widget? suffix}) =>
      InputDecoration(
        labelText:      label,
        labelStyle:     TextStyle(color: _textSecondary),
        prefixIcon:     Icon(icon, color: _accentCyan, size: 20),
        suffixIcon:     suffix,
        filled:         true,
        fillColor:      _cardBg,
        contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: _cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: _accentCyan, width: 1.5),
        ),
      );

  Widget _eyeButton(bool obscure, VoidCallback onTap) => IconButton(
    icon: Icon(
      obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
      color: _accentCyan,
      size: 20,
    ),
    onPressed: onTap,
  );

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bgDarkest,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [

                // ── Logo ───────────────────────────────────────────────────
                Center(
                  child: Image.asset(
                    _logoAsset,
                    height: 200,
                    width: 500,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Icon(
                      Icons.security_rounded,
                      size: 100,
                      color: _accentCyan,
                    ),
                  ),
                ),

                // ── Heading ────────────────────────────────────────────────
                Text(
                  "Create Account",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: _accentCyan,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "Fill in your details to get started",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: _textSecondary),
                ),
                const SizedBox(height: 28),

                // ── Full Name ──────────────────────────────────────────────
                TextField(
                  controller: _nameCtrl,
                  style: TextStyle(color: _textPrimary),
                  textCapitalization: TextCapitalization.words,
                  onChanged: (_) => _validateName(),
                  decoration: _dec("Full Name", Icons.person_outline_rounded),
                ),
                const SizedBox(height: 14),

                // ── Email ──────────────────────────────────────────────────
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  style: TextStyle(color: _textPrimary),
                  onChanged: (_) => _validateEmail(),
                  decoration: _dec("Email Address", Icons.email_outlined),
                ),
                const SizedBox(height: 14),

                // ── Password ───────────────────────────────────────────────
                TextField(
                  controller: _passwordCtrl,
                  obscureText: _obscurePass,
                  style: TextStyle(color: _textPrimary),
                  onChanged: (_) => _validatePassword(),
                  decoration: _dec(
                    "Password",
                    Icons.lock_outline_rounded,
                    suffix: _eyeButton(
                      _obscurePass,
                          () => setState(() { _obscurePass = !_obscurePass; }),
                    ),
                  ),
                ),
                // ── Password requirements (only show if password is invalid) ─
                if (!_passwordValid && _passwordCtrl.text.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, top: 5, bottom: 10),
                    child: Text(
                      "Min 8 chars · letters, numbers & special chars (!@#\$%^&*)",
                      style: const TextStyle(fontSize: 11, color: Colors.redAccent),
                    ),
                  )
                else
                  const SizedBox(height: 15),

                // ── Confirm Password ───────────────────────────────────────
                TextField(
                  controller: _confirmCtrl,
                  obscureText: _obscureConfirm,
                  style: TextStyle(color: _textPrimary),
                  onChanged: (_) => _validateConfirm(),
                  onSubmitted: (_) => _register(),
                  decoration: _dec(
                    "Confirm Password",
                    Icons.lock_outline_rounded,
                    suffix: _eyeButton(
                      _obscureConfirm,
                          () => setState(() { _obscureConfirm = !_obscureConfirm; }),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Error ──────────────────────────────────────────────────
                if (_error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Text(
                      _error,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                    ),
                  ),

                // ── Register button ────────────────────────────────────────
                SizedBox(
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _loading ? null : _register,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _accentCyan,
                      foregroundColor: _bgDarkest,
                      disabledBackgroundColor: _accentCyan.withOpacity(0.4),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      elevation: 0,
                    ),
                    child: _loading
                        ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2.5),
                    )
                        : const Text(
                      "Create Account",
                      style: TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Already have account ───────────────────────────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      "Already have an account?  ",
                      style: TextStyle(color: _textSecondary, fontSize: 13),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.of(context).pushReplacement(
                        MaterialPageRoute(builder: (_) => const LoginScreen()),
                      ),
                      child: Text(
                        "Sign In",
                        style: TextStyle(
                          color: _accentCyan,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}