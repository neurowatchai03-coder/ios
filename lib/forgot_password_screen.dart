import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:async';
import 'dart:math';

import 'login_screen.dart';
import 'services/email_service.dart';
import 'theme_manager.dart';

////////////////////////////////////////////////////////////
/// FORGOT PASSWORD SCREEN - IMPROVED 3-STEP FLOW (Theme-aware)
/// - Step 1: Email auto-filled + send 6-digit code
/// - Step 2: Enter 6-digit verification code (with cooldown timer)
/// - Step 3: Reset password with validation
/// - Success message and redirect to login
/// - UPDATED: Real-time error clearing on input, error field highlighting, consistent spacing
////////////////////////////////////////////////////////////

class ForgotPasswordScreen extends StatefulWidget {
  final String? initialEmail;

  const ForgotPasswordScreen({super.key, this.initialEmail});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  // THEME COLORS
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

  // ── Controllers ───────────────────────────────────────────────────────────
  final _emailCtrl      = TextEditingController();
  final _codeCtrl       = TextEditingController();
  final _passwordCtrl   = TextEditingController();
  final _confirmCtrl    = TextEditingController();

  // ── State ─────────────────────────────────────────────────────────────────
  bool   _loading       = false;
  String _error         = "";

  // Step tracking: 0 = email, 1 = verify code, 2 = reset password
  int    _step          = 0;

  String _userEmail     = "";
  String _generatedCode = "";
  bool   _obscurePass   = true;
  bool   _obscureConfirm = true;

  // ── Field validation tracking ─────────────────────────────────────────────
  bool _passwordValid   = false;
  bool _confirmValid    = false;
  bool _emailHasError   = false;
  bool _codeHasError    = false;

  // ── Cooldown timer for OTP resend ──────────────────────────────────────────
  int _resendCooldown   = 0;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    if (widget.initialEmail != null && widget.initialEmail!.isNotEmpty) {
      _emailCtrl.text = widget.initialEmail!;
    }
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    _cooldownTimer?.cancel();
    super.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────────────────
  bool _isValidEmail(String s) =>
      RegExp(r'^[\w\.\-]+@[\w\.\-]+\.\w{2,}$').hasMatch(s);

  bool _isValidPassword(String s) {
    if (s.length < 8) return false;
    if (!RegExp(r'[a-zA-Z]').hasMatch(s)) return false;
    if (!RegExp(r'[0-9]').hasMatch(s)) return false;
    if (!RegExp(r'''[!@#$%^&*()_+\-=\[\]{};:'",.<>?/\\|`~]''').hasMatch(s)) return false;
    return true;
  }

  String _generateCode() {
    return Random().nextInt(900000).toString().padLeft(6, '0');
  }

  // ── Cooldown timer logic ───────────────────────────────────────────────────
  void _startResendCooldown() {
    _cooldownTimer?.cancel();
    setState(() { _resendCooldown = 30; });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _resendCooldown--;
        if (_resendCooldown <= 0) {
          timer.cancel();
        }
      });
    });
  }

  // ── Validation with field tracking ────────────────────────────────────────
  void _validatePassword() {
    final isValid = _isValidPassword(_passwordCtrl.text.trim());
    if (_passwordValid != isValid) {
      setState(() { _passwordValid = isValid; });
    }
    // Automatically clear error when typing in password field
    if (_error.isNotEmpty) {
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
    // Automatically clear error when typing in confirm password field
    if (_error.isNotEmpty) {
      setState(() { _error = ""; });
    }
  }

  // ── Step 1: Verify email and send code ─────────────────────────────────────
  Future<void> _verifyEmailAndSendCode() async {
    final email = _emailCtrl.text.trim().toLowerCase();

    if (email.isEmpty || !_isValidEmail(email)) {
      setState(() {
        _error = "Enter a valid email address";
        _emailHasError = true;
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = "";
      _emailHasError = false;
    });

    try {
      final doc = await FirebaseFirestore.instance.collection("users").doc(email).get();

      if (!doc.exists) {
        setState(() {
          _error = "No account found with this email";
          _loading = false;
          _emailHasError = true;
        });
        return;
      }

      final data = doc.data()!;
      if ((data["verified"] as bool? ?? false) == false) {
        setState(() {
          _error = "Please verify your email first";
          _loading = false;
          _emailHasError = true;
        });
        return;
      }

      final code = _generateCode();

      await FirebaseFirestore.instance.collection("users").doc(email).update({
        "resetCode": code,
        "resetCodeTimestamp": FieldValue.serverTimestamp(),
      });

      final emailSent = await EmailService.sendResetCodeEmail(email: email, code: code);

      setState(() { _loading = false; });

      if (!mounted) return;

      if (!emailSent) {
        setState(() {
          _error = "Failed to send reset code. Please try again.";
          _emailHasError = true;
        });
        return;
      }

      setState(() {
        _generatedCode = code;
        _userEmail = email;
        _step = 1;
        _error = "";
        _emailHasError = false;
        debugPrint("Reset code sent to $email");
      });

      _startResendCooldown();

    } catch (e) {
      setState(() {
        _error = "Error verifying email. Please try again.";
        _loading = false;
        _emailHasError = true;
      });
      debugPrint("Email verification error: $e");
    }
  }

  // ── Step 2: Verify the 6-digit code ────────────────────────────────────────
  Future<void> _verifyCode() async {
    final code = _codeCtrl.text.trim();

    if (code.isEmpty || code.length != 6 || !RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() {
        _error = "Enter a valid 6-digit code";
        _codeHasError = true;
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = "";
      _codeHasError = false;
    });

    try {
      final doc = await FirebaseFirestore.instance.collection("users").doc(_userEmail).get();
      final data = doc.data()!;
      final storedCode = data["resetCode"] as String? ?? "";

      if (storedCode != code) {
        setState(() {
          _error = "Invalid code. Please try again.";
          _loading = false;
          _codeHasError = true;
        });
        return;
      }

      final timestamp = data["resetCodeTimestamp"] as Timestamp?;
      if (timestamp != null) {
        final expiryTime = timestamp.toDate().add(const Duration(minutes: 10));
        if (DateTime.now().isAfter(expiryTime)) {
          setState(() {
            _error = "Code has expired. Please request a new one.";
            _loading = false;
            _codeHasError = true;
          });
          return;
        }
      }

      setState(() {
        _step = 2;
        _loading = false;
        _error = "";
        _codeHasError = false;
      });
    } catch (e) {
      setState(() {
        _error = "Error verifying code. Please try again.";
        _loading = false;
        _codeHasError = true;
      });
      debugPrint("Code verification error: $e");
    }
  }

  // ── Resend OTP ─────────────────────────────────────────────────────────────
  Future<void> _resendOTP() async {
    if (_resendCooldown > 0) return;

    setState(() {
      _loading = true;
      _error = "";
      _codeHasError = false;
    });

    try {
      final code = _generateCode();

      await FirebaseFirestore.instance.collection("users").doc(_userEmail).update({
        "resetCode": code,
        "resetCodeTimestamp": FieldValue.serverTimestamp(),
      });

      final emailSent = await EmailService.sendResetCodeEmail(email: _userEmail, code: code);

      setState(() { _loading = false; });

      if (!mounted) return;

      if (!emailSent) {
        setState(() {
          _error = "Failed to resend code. Please try again.";
          _codeHasError = true;
        });
        return;
      }

      setState(() {
        _generatedCode = code;
        _codeCtrl.clear();
        debugPrint("Reset code resent to $_userEmail");
      });

      _startResendCooldown();

    } catch (e) {
      setState(() {
        _error = "Error resending code. Please try again.";
        _loading = false;
        _codeHasError = true;
      });
      debugPrint("OTP resend error: $e");
    }
  }

  // ── Step 3: Reset password ────────────────────────────────────────────────
  Future<void> _resetPassword() async {
    setState(() { _error = ""; });

    final password = _passwordCtrl.text.trim();
    final confirm = _confirmCtrl.text.trim();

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
      await FirebaseFirestore.instance.collection("users").doc(_userEmail).update({
        "password": password,
        "resetCode": FieldValue.delete(),
        "resetCodeTimestamp": FieldValue.delete(),
      });

      setState(() { _loading = false; });

      if (!mounted) return;

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          backgroundColor: _bgLighter,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: const Text(
            "✓ Password Reset",
            style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold),
          ),
          content: Text(
            "Your password has been successfully reset. Please log in with your new password.",
            style: TextStyle(fontSize: 14, color: _textPrimary),
          ),
          actions: [
            ElevatedButton(
              onPressed: () {
                Navigator.of(context).pop();
                Navigator.of(context).pushReplacement(
                  MaterialPageRoute(builder: (_) => const LoginScreen()),
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: _accentCyan,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: Text("Back to Login", style: TextStyle(color: _bgDarkest, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
    } catch (e) {
      setState(() {
        _error = "Failed to reset password. Please try again.";
        _loading = false;
      });
      debugPrint("Password reset error: $e");
    }
  }

  // ── UI helpers ────────────────────────────────────────────────────────────
  InputDecoration _dec(String label, IconData icon, {Widget? suffix, bool hasError = false}) =>
      InputDecoration(
        labelText:      label,
        labelStyle:     TextStyle(color: hasError ? Colors.redAccent : _textSecondary),
        prefixIcon:     Icon(icon, color: hasError ? Colors.redAccent : _accentCyan, size: 20),
        suffixIcon:     suffix,
        filled:         true,
        fillColor:      hasError ? Colors.red.withOpacity(0.08) : _bgLighter.withOpacity(0.5),
        contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: hasError ? Colors.redAccent : _cardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: hasError ? Colors.redAccent : _cardBorder,
            width: hasError ? 1.5 : 1,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: hasError ? Colors.redAccent : _accentCyan,
            width: 1.5,
          ),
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
      appBar: AppBar(
        backgroundColor: _bgDarkest,
        elevation: 0,
        leading: Padding(
          padding: const EdgeInsets.only(left: 16.0),
          child: IconButton(
            icon: Icon(Icons.arrow_back_rounded, color: _accentCyan),
            onPressed: _step == 0
                ? () => Navigator.of(context).pop()
                : () => setState(() {
              _step = 0;
              _codeCtrl.clear();
              _passwordCtrl.clear();
              _confirmCtrl.clear();
              _error = "";
              _emailHasError = false;
              _codeHasError = false;
              _passwordValid = false;
              _confirmValid = false;
              _cooldownTimer?.cancel();
              _resendCooldown = 0;
            }),
          ),
        ),
        title: Text(
          "Reset Password",
          style: TextStyle(
            color: _textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        centerTitle: true,
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_bgDarkest, _bgLighter.withOpacity(0.3), _bgDarkest],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 40, 28, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Heading ────────────────────────────────────────────────
                Text(
                  "Forgot Your Password?",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: _textPrimary,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _step == 0
                      ? "Enter your email to reset your password"
                      : _step == 1
                      ? "Enter the 6-digit code sent to your email"
                      : "Create a new password",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: _textSecondary),
                ),
                const SizedBox(height: 24),

                // ── STEP 1: Email Verification ────────────────────────────────────
                if (_step == 0) ...[
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    style: TextStyle(color: _textPrimary),
                    onChanged: (_) {
                      if (_emailHasError || _error.isNotEmpty) {
                        setState(() {
                          _emailHasError = false;
                          _error = "";
                        });
                      }
                    },
                    decoration: _dec("Email Address", Icons.email_outlined, hasError: _emailHasError),
                  ),

                  if (_error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 8, left: 4),
                      child: Text(
                        _error,
                        style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                      ),
                    )
                  else
                    const SizedBox(height: 20),

                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _verifyEmailAndSendCode,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentCyan,
                        foregroundColor: _bgDarkest,
                        disabledBackgroundColor: _accentCyan.withOpacity(0.5),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
                      child: _loading
                          ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                      )
                          : const Text(
                        "Send Verification Code",
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ]

                // ── STEP 2: Code Verification ────────────────────────────────
                else if (_step == 1) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _cardBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _accentCyan, width: 1),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.check_circle_rounded, color: Colors.greenAccent, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _userEmail,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _accentCyan,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  TextField(
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: _textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 4,
                    ),
                    onChanged: (_) {
                      if (_codeHasError || _error.isNotEmpty) {
                        setState(() {
                          _codeHasError = false;
                          _error = "";
                        });
                      }
                    },
                    decoration: _dec(
                        "Verification Code",
                        Icons.message_outlined,
                        hasError: _codeHasError
                    ).copyWith(
                      hintText: "000000",
                      counterText: "",
                    ),
                  ),

                  if (_error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 8, left: 4),
                      child: Text(
                        _error,
                        style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                      ),
                    )
                  else
                    const SizedBox(height: 20),

                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _verifyCode,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentCyan,
                        foregroundColor: _bgDarkest,
                        disabledBackgroundColor: _accentCyan.withOpacity(0.5),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
                      child: _loading
                          ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                      )
                          : const Text(
                        "Verify Code",
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),
                  Center(
                    child: GestureDetector(
                      onTap: _resendCooldown > 0 ? null : _resendOTP,
                      child: Text(
                        _resendCooldown > 0
                            ? "Resend code in ${_resendCooldown}s"
                            : "Didn't receive a code? Resend Code",
                        style: TextStyle(
                          color: _resendCooldown > 0
                              ? _textSecondary
                              : _accentCyan,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ]

                // ── STEP 3: Reset Password ────────────────────────────────────
                else ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: _cardBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _accentCyan, width: 1),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.check_circle_rounded, color: Colors.greenAccent, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _userEmail,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: _accentCyan,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),

                    // New Password
                    TextField(
                      controller: _passwordCtrl,
                      obscureText: _obscurePass,
                      style: TextStyle(color: _textPrimary),
                      onChanged: (_) => _validatePassword(),
                      decoration: _dec(
                        "New Password",
                        Icons.lock_outline_rounded,
                        suffix: _eyeButton(
                          _obscurePass,
                              () => setState(() { _obscurePass = !_obscurePass; }),
                        ),
                        hasError: _error.contains("Password must"),
                      ),
                    ),

                    if (!_passwordValid && _passwordCtrl.text.isNotEmpty && !_error.contains("Password must"))
                      const Padding(
                        padding: EdgeInsets.only(top: 8, bottom: 8, left: 4),
                        child: Text(
                          "Min 8 chars · letters, numbers & special chars (!@#\$%^&*)",
                          style: TextStyle(fontSize: 11, color: Colors.redAccent),
                        ),
                      )
                    else if (_error.contains("Password must"))
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 8, left: 4),
                        child: Text(
                          _error,
                          style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                        ),
                      )
                    else
                      const SizedBox(height: 20),

                    // Confirm Password
                    TextField(
                      controller: _confirmCtrl,
                      obscureText: _obscureConfirm,
                      style: TextStyle(color: _textPrimary),
                      onChanged: (_) => _validateConfirm(),
                      onSubmitted: (_) => _resetPassword(),
                      decoration: _dec(
                        "Confirm New Password",
                        Icons.lock_outline_rounded,
                        suffix: _eyeButton(
                          _obscureConfirm,
                              () => setState(() { _obscureConfirm = !_obscureConfirm; }),
                        ),
                        hasError: _error.contains("do not match"),
                      ),
                    ),

                    if (_error.contains("do not match") || (_error.isNotEmpty && !_error.contains("Password must")))
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 16, left: 4),
                        child: Text(
                          _error,
                          style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                        ),
                      )
                    else
                      const SizedBox(height: 24),

                    SizedBox(
                      height: 52,
                      child: ElevatedButton(
                        onPressed: _loading ? null : _resetPassword,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentCyan,
                          foregroundColor: _bgDarkest,
                          disabledBackgroundColor: _accentCyan.withOpacity(0.5),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          elevation: 0,
                        ),
                        child: _loading
                            ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                        )
                            : const Text(
                          "Reset Password",
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),
                    Center(
                      child: GestureDetector(
                        onTap: () => Navigator.of(context).pushReplacement(
                          MaterialPageRoute(builder: (_) => const LoginScreen()),
                        ),
                        child: Text(
                          "Back to Login",
                          style: TextStyle(
                            color: _accentCyan,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}