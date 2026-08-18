import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'register_screen.dart';
import 'forgot_password_screen.dart';
import 'dashboard.dart';
import 'main.dart' show notifyUserLoggedIn;

////////////////////////////////////////////////////////////
/// LOGIN SCREEN (UPDATED — recolored to match LovedOnesTab theme)
/// - Remember Me checkbox to auto-fill email
/// - Forgot Password link to reset password
/// - Saves email to SharedPreferences AND file
///   so Accessibility Service can read it across processes
////////////////////////////////////////////////////////////

// ─────────────────────────────────────────────────────────────────────────────
// THEME CONSTANTS (matching ContentAnalysisTab / LovedOnesTab)
// ─────────────────────────────────────────────────────────────────────────────
const Color _bgDarkest = Color(0xFF040B16);
const Color _bgLighter = Color(0xFF0F203C);
const Color _accentCyan = Color(0xFF00D4FF);
const Color _accentPurple = Color(0xFF9D4EDD);
const Color _textPrimary = Colors.white;
const Color _textSecondary = Color(0xFF8E9EBB);
final Color _cardBg = const Color(0xFF132A4A).withOpacity(0.5);
const Color _cardBorder = Color(0xFF1E3D6B);

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  // ── Controllers ───────────────────────────────────────────────────────────
  final _emailCtrl    = TextEditingController();
  final _passwordCtrl = TextEditingController();

  // ── State ─────────────────────────────────────────────────────────────────
  bool   _obscure = true;
  bool   _loading = false;
  bool   _rememberMe = false;
  String _error   = "";

  @override
  void initState() {
    super.initState();
    _loadRememberedEmail();
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  // ── Load remembered email from SharedPreferences ───────────────────────────
  Future<void> _loadRememberedEmail() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rememberedEmail = prefs.getString("remembered_email") ?? "";
      final rememberMe = prefs.getBool("remember_me") ?? false;

      if (rememberMe && rememberedEmail.isNotEmpty) {
        setState(() {
          _emailCtrl.text = rememberedEmail;
          _rememberMe = true;
        });
      }
    } catch (e) {
      debugPrint("Error loading remembered email: $e");
    }
  }

  // ── Save remembered email ──────────────────────────────────────────────────
  Future<void> _saveRememberedEmail(String email) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_rememberMe) {
        await prefs.setString("remembered_email", email);
        await prefs.setBool("remember_me", true);
      } else {
        await prefs.remove("remembered_email");
        await prefs.setBool("remember_me", false);
      }
    } catch (e) {
      debugPrint("Error saving remembered email: $e");
    }
  }

  // ── Login ─────────────────────────────────────────────────────────────────

  Future<void> _login() async {
    final email    = _emailCtrl.text.trim().toLowerCase();
    final password = _passwordCtrl.text.trim();

    if (email.isEmpty || password.isEmpty) {
      setState(() { _error = "Please enter email and password"; });
      return;
    }

    setState(() { _loading = true; _error = ""; });

    try {
      final doc = await FirebaseFirestore.instance
          .collection("users")
          .doc(email)
          .get();

      if (!doc.exists) {
        setState(() {
          _error   = "No account found for this email";
          _loading = false;
        });
        return;
      }

      final data = doc.data()!;

      if ((data["verified"] as bool? ?? false) == false) {
        setState(() {
          _error   = "Email not verified. Please check your inbox.";
          _loading = false;
        });
        return;
      }

      if ((data["password"] as String? ?? "") != password) {
        setState(() { _error = "Invalid password"; _loading = false; });
        return;
      }

      final name = data["name"] as String? ?? email;

      // ✅ Save remembered email if checkbox is ticked
      await _saveRememberedEmail(email);

      // ✅ Save to SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString("flutter.userEmail", email);
      await prefs.setString("userEmail", email);
      await prefs.setString("flutter.flutter.userEmail", email);
      await prefs.setString("userName", name);
      await prefs.setBool("loggedIn", true);

      debugPrint('[LoginScreen] ✅ Saved to SharedPreferences: $email');

      // ✅ NEW: Save email to file (CORRECT PATH for Accessibility Service)
      try {
        final appDir = await getApplicationSupportDirectory(); // ← CHANGED
        final emailFile = File('${appDir.path}/user_email.txt');
        await emailFile.writeAsString(email);
        debugPrint('[LoginScreen] ✅ Saved email to file: ${emailFile.path}');
      } catch (e) {
        debugPrint('[LoginScreen] ⚠️ Error saving email file: $e');
      }

      // ✅ Notify native side
      try {
        await notifyUserLoggedIn();
        debugPrint('[LoginScreen] ✅ notifyUserLoggedIn() called');
      } catch (e) {
        debugPrint('[LoginScreen] ⚠️ notifyUserLoggedIn() error: $e');
      }

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => Dashboard(userEmail: email, userName: name),
        ),
      );
    } catch (e) {
      debugPrint('[LoginScreen] Login error: $e');
      setState(() {
        _error   = "Login failed. Check your connection.";
        _loading = false;
      });
    }
  }

  // ── UI helpers ────────────────────────────────────────────────────────────

  InputDecoration _dec(String label, IconData icon, {Widget? suffix}) =>
      InputDecoration(
        labelText:      label,
        labelStyle:     const TextStyle(color: _textSecondary),
        prefixIcon:     Icon(icon, color: _accentCyan, size: 20),
        suffixIcon:     suffix,
        filled:         true,
        fillColor:      _cardBg,
        contentPadding:
        const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: _cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide:
          const BorderSide(color: _accentCyan, width: 1.5),
        ),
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
                    'assets/logo.png',
                    height: 200,
                    width: 500,
                    fit: BoxFit.fill,
                    errorBuilder: (_, __, ___) => const Icon(
                      Icons.security_rounded,
                      size: 100,
                      color: _accentCyan,
                    ),
                  ),
                ),

                // ── Heading ────────────────────────────────────────────────
                const Text(
                  "Welcome Back",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: _accentCyan,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  "Sign in to continue",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: _textSecondary),
                ),
                const SizedBox(height: 32),

                // ── Email ──────────────────────────────────────────────────
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  style: const TextStyle(color: _textPrimary),
                  decoration: _dec("Email Address", Icons.email_outlined),
                ),
                const SizedBox(height: 14),

                // ── Password ───────────────────────────────────────────────
                TextField(
                  controller: _passwordCtrl,
                  obscureText: _obscure,
                  style: const TextStyle(color: _textPrimary),
                  onSubmitted: (_) => _login(),
                  decoration: _dec(
                    "Password",
                    Icons.lock_outline_rounded,
                    suffix: IconButton(
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        color: _accentCyan,
                        size: 20,
                      ),
                      onPressed: () =>
                          setState(() { _obscure = !_obscure; }),
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // ── Remember Me & Forgot Password ──────────────────────────
                Row(
                  children: [
                    // Remember Me checkbox
                    Checkbox(
                      value: _rememberMe,
                      onChanged: (value) {
                        setState(() { _rememberMe = value ?? false; });
                      },
                      activeColor: _accentCyan,
                      checkColor: _bgDarkest,
                      side: const BorderSide(color: _textSecondary, width: 1.5),
                    ),
                    const Text(
                      "Remember me",
                      style: TextStyle(fontSize: 13, color: _textSecondary),
                    ),
                    const Spacer(),
                    // Forgot Password link
                    GestureDetector(
                      onTap: () {
                        final email = _emailCtrl.text.trim(); // Get the email from login field
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => ForgotPasswordScreen(initialEmail: email),
                          ),
                        );
                      },
                      child: const Text(
                        "Forgot Password?",
                        style: TextStyle(
                          fontSize: 13,
                          color: _accentPurple,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),

                // ── Error ──────────────────────────────────────────────────
                if (_error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Text(
                      _error,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.redAccent, fontSize: 13),
                    ),
                  ),

                // ── Sign In button ─────────────────────────────────────────
                SizedBox(
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _loading ? null : _login,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _accentCyan,
                      foregroundColor: _bgDarkest,
                      disabledBackgroundColor:
                      _accentCyan.withOpacity(0.4),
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
                      "Sign In",
                      style: TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Sign up link ───────────────────────────────────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text(
                      "Don't have an account?  ",
                      style: TextStyle(color: _textSecondary, fontSize: 13),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                            builder: (_) => const RegisterScreen()),
                      ),
                      child: const Text(
                        "Sign Up",
                        style: TextStyle(
                          color: _accentPurple,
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