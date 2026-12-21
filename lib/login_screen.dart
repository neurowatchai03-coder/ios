import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'services/auth_api.dart';
import 'migrate_account_screen.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'register_screen.dart';
import 'forgot_password_screen.dart';
import 'main.dart' show notifyUserLoggedIn;
import 'theme_manager.dart';
import 'permission_onboarding_screen.dart';

////////////////////////////////////////////////////////////
/// LOGIN SCREEN
/// - Centered layout matching registration screen
/// - Inline field validation for both Email and Password
/// - Remember Me checkbox to auto-fill email
/// - Forgot Password link to reset password
/// - Saves email to SharedPreferences AND file
////////////////////////////////////////////////////////////

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  // ── Theme Colors ───────────────────────────────────────────────────────────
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

  // ── Controllers ───────────────────────────────────────────────────────────
  final _emailCtrl    = TextEditingController();
  final _passwordCtrl = TextEditingController();

  // ── State ─────────────────────────────────────────────────────────────────
  bool _obscure    = true;
  bool _loading    = false;
  bool _rememberMe = false;

  // Field-level error validation state
  String? _emailError;
  String? _passwordError;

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

  // ── Helpers ───────────────────────────────────────────────────────────────
  bool _isValidEmail(String s) =>
      RegExp(r"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")
          .hasMatch(s);

  // ── Load Remembered Email ──────────────────────────────────────────────────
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

  // ── Save Remembered Email ──────────────────────────────────────────────────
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

  // ── Login Action ──────────────────────────────────────────────────────────
  Future<void> _login() async {
    final email    = _emailCtrl.text.trim().toLowerCase();
    final password = _passwordCtrl.text.trim();

    setState(() {
      _emailError = null;
      _passwordError = null;
    });

    bool hasError = false;

    // Validate email format and empty state
    if (email.isEmpty) {
      _emailError = "Please enter your email";
      hasError = true;
    } else if (!_isValidEmail(email)) {
      _emailError = "Enter a valid email address";
      hasError = true;
    }

    // Validate password empty state
    if (password.isEmpty) {
      _passwordError = "Please enter your password";
      hasError = true;
    }

    if (hasError) {
      setState(() {});
      return;
    }

    setState(() {
      _loading = true;
    });

    try {
      UserCredential cred;
      try {
        cred = await FirebaseAuth.instance
            .signInWithEmailAndPassword(email: email, password: password);
      } on FirebaseAuthException catch (e) {
        // Legacy account that exists only in Firestore? Send it to migration.
        if (e.code == 'user-not-found' || e.code == 'invalid-credential' || e.code == 'wrong-password') {
          final st = await AuthApi.status(email);
          if (st.ok && st.data['needsMigration'] == true) {
            if (!mounted) return;
            setState(() { _loading = false; });
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => MigrateAccountScreen(email: email)));
            return;
          }
          setState(() {
            if (st.ok && st.data['profileExists'] != true && st.data['authExists'] != true) {
              _emailError = "No account found for this email";
            } else {
              _passwordError = "Invalid email or password";
            }
            _loading = false;
          });
          return;
        }
        setState(() {
          if (e.code == 'too-many-requests') {
            _passwordError = "Too many attempts. Try again later or reset your password.";
          } else if (e.code == 'network-request-failed') {
            _emailError = "Login failed. Check your connection.";
          } else {
            _passwordError = "Login failed (${e.code})";
          }
          _loading = false;
        });
        return;
      }

      if (cred.user?.emailVerified != true) {
        await FirebaseAuth.instance.signOut();
        setState(() {
          _emailError = "Email not verified. Please check your inbox.";
          _loading = false;
        });
        return;
      }

      final doc = await FirebaseFirestore.instance.collection("users").doc(email).get();
      final name = (doc.data()?["name"] as String?) ?? cred.user?.displayName ?? email;

      // Save remembered email if selected
      await _saveRememberedEmail(email);

      // Save user session
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString("flutter.userEmail", email);
      await prefs.setString("userEmail", email);
      await prefs.setString("flutter.flutter.userEmail", email);
      await prefs.setString("userName", name);
      await prefs.setBool("loggedIn", true);

      debugPrint('[LoginScreen] ✅ Saved to SharedPreferences: $email');

      // Save email to file for accessibility service across processes
      try {
        final appDir = await getApplicationSupportDirectory();
        final emailFile = File('${appDir.path}/user_email.txt');
        await emailFile.writeAsString(email);
        debugPrint('[LoginScreen] ✅ Saved email to file: ${emailFile.path}');
      } catch (e) {
        debugPrint('[LoginScreen] ⚠️ Error saving email file: $e');
      }

      // Notify native platform
      try {
        await notifyUserLoggedIn();
        debugPrint('[LoginScreen] ✅ notifyUserLoggedIn() called');
      } catch (e) {
        debugPrint('[LoginScreen] ⚠️ notifyUserLoggedIn() error: $e');
      }

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => PermissionOnboardingScreen(userEmail: email, userName: name),
        ),
      );
    } catch (e) {
      debugPrint('[LoginScreen] Login error: $e');
      setState(() {
        _emailError = "Login failed. Check your connection.";
        _loading = false;
      });
    }
  }

  // ── Input Decoration Builder ──────────────────────────────────────────────
  InputDecoration _dec(
      String label,
      IconData icon, {
        Widget? suffix,
        String? errorText,
      }) {
    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(color: _textSecondary),
      errorText: errorText,
      errorStyle: const TextStyle(
        color: Colors.redAccent,
        fontSize: 12,
      ),
      prefixIcon: Icon(icon, color: _accentCyan, size: 20),
      suffixIcon: suffix,
      filled: true,
      fillColor: _cardBg,
      contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: _cardBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: _cardBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: _accentCyan, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Colors.redAccent, width: 1.5),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Colors.redAccent, width: 2.0),
      ),
    );
  }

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
                    Theme.of(context).brightness == Brightness.dark
                        ? 'assets/logo.png'
                        : 'assets/logo_black.png',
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
                Text(
                  "Sign in to continue",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: _textSecondary),
                ),
                const SizedBox(height: 32),

                // ── Email Input ────────────────────────────────────────────
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  style: TextStyle(color: _textPrimary),
                  onChanged: (_) {
                    if (_emailError != null) {
                      setState(() => _emailError = null);
                    }
                  },
                  decoration: _dec(
                    "Email Address",
                    Icons.email_outlined,
                    errorText: _emailError,
                  ),
                ),
                const SizedBox(height: 14),

                // ── Password Input ─────────────────────────────────────────
                TextField(
                  controller: _passwordCtrl,
                  obscureText: _obscure,
                  style: TextStyle(color: _textPrimary),
                  onChanged: (_) {
                    if (_passwordError != null) {
                      setState(() => _passwordError = null);
                    }
                  },
                  onSubmitted: (_) => _login(),
                  decoration: _dec(
                    "Password",
                    Icons.lock_outline_rounded,
                    errorText: _passwordError,
                    suffix: IconButton(
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        color: _accentCyan,
                        size: 20,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // ── Remember Me & Forgot Password ──────────────────────────
                Row(
                  children: [
                    Checkbox(
                      value: _rememberMe,
                      onChanged: (value) {
                        setState(() => _rememberMe = value ?? false);
                      },
                      activeColor: _accentCyan,
                      checkColor: _bgDarkest,
                      side: BorderSide(color: _textSecondary, width: 1.5),
                    ),
                    Text(
                      "Remember me",
                      style: TextStyle(fontSize: 13, color: _textSecondary),
                    ),
                    const Spacer(),
                    GestureDetector(
                      onTap: () {
                        final email = _emailCtrl.text.trim();
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => ForgotPasswordScreen(initialEmail: email),
                          ),
                        );
                      },
                      child: Text(
                        "Forgot Password?",
                        style: TextStyle(
                          fontSize: 13,
                          color: _accentCyan,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // ── Sign In Button ─────────────────────────────────────────
                SizedBox(
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _loading ? null : _login,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _accentCyan,
                      foregroundColor: _bgDarkest,
                      disabledBackgroundColor: _accentCyan.withOpacity(0.4),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                    child: _loading
                        ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    )
                        : const Text(
                      "Sign In",
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Sign Up Link ───────────────────────────────────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      "Don't have an account?  ",
                      style: TextStyle(color: _textSecondary, fontSize: 13),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.of(context).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => const RegisterScreen(),
                        ),
                      ),
                      child: Text(
                        "Sign Up",
                        style: TextStyle(
                          color: _accentCyan,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 90),
              ],
            ),
          ),
        ),
      ),
    );
  }
}