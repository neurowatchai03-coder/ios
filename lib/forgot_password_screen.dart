import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:math';

import 'login_screen.dart';
import 'services/email_service.dart';  // ← ADD THIS IMPORT

////////////////////////////////////////////////////////////
/// FORGOT PASSWORD SCREEN - IMPROVED 3-STEP FLOW
/// - Step 1: Email auto-filled + send 6-digit code
/// - Step 2: Enter 6-digit verification code
/// - Step 3: Reset password with validation
/// - Success message and redirect to login
////////////////////////////////////////////////////////////

class ForgotPasswordScreen extends StatefulWidget {
  final String? initialEmail;

  const ForgotPasswordScreen({super.key, this.initialEmail});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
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

  @override
  void initState() {
    super.initState();
    // Auto-fill email if passed from login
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

  // Generate 6-digit code
  String _generateCode() {
    return Random().nextInt(900000).toString().padLeft(6, '0');
  }

  // ── Validation with field tracking ────────────────────────────────────────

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

  // ── Step 1: Verify email and send code ─────────────────────────────────────

  Future<void> _verifyEmailAndSendCode() async {
    final email = _emailCtrl.text.trim().toLowerCase();

    if (email.isEmpty || !_isValidEmail(email)) {
      setState(() { _error = "Enter a valid email address"; });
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
          _error = "No account found with this email";
          _loading = false;
        });
        return;
      }

      final data = doc.data()!;
      if ((data["verified"] as bool? ?? false) == false) {
        setState(() {
          _error = "Please verify your email first";
          _loading = false;
        });
        return;
      }

      // Generate code
      final code = _generateCode();

      // Store code in Firestore
      await FirebaseFirestore.instance
          .collection("users")
          .doc(email)
          .update({
        "resetCode": code,
        "resetCodeTimestamp": FieldValue.serverTimestamp(),
      });

      // ── SEND EMAIL WITH RESET CODE ──────────────────────────────────
      final emailSent = await EmailService.sendResetCodeEmail(
        email: email,
        code: code,
      );

      setState(() {
        _loading = false;
      });

      if (!mounted) return;

      if (!emailSent) {
        setState(() {
          _error = "Failed to send reset code. Please try again.";
        });
        return;
      }

      // Email sent successfully, move to code verification step
      setState(() {
        _generatedCode = code;
        _userEmail = email;
        _step = 1;
        _error = "";
        debugPrint("Reset code sent to $email");
      });

    } catch (e) {
      setState(() {
        _error = "Error verifying email. Please try again.";
        _loading = false;
      });
      debugPrint("Email verification error: $e");
    }
  }

  // ── Step 2: Verify the 6-digit code ────────────────────────────────────────

  Future<void> _verifyCode() async {
    final code = _codeCtrl.text.trim();

    if (code.isEmpty || code.length != 6 || !RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() { _error = "Enter a valid 6-digit code"; });
      return;
    }

    setState(() { _loading = true; _error = ""; });

    try {
      final doc = await FirebaseFirestore.instance
          .collection("users")
          .doc(_userEmail)
          .get();

      final data = doc.data()!;
      final storedCode = data["resetCode"] as String? ?? "";

      // Check if code matches
      if (storedCode != code) {
        setState(() {
          _error = "Invalid code. Please try again.";
          _loading = false;
        });
        return;
      }

      // Check if code expired (10 minutes)
      final timestamp = data["resetCodeTimestamp"] as Timestamp?;
      if (timestamp != null) {
        final expiryTime = timestamp.toDate().add(Duration(minutes: 10));
        if (DateTime.now().isAfter(expiryTime)) {
          setState(() {
            _error = "Code has expired. Please request a new one.";
            _loading = false;
          });
          return;
        }
      }

      // Code is valid, move to password reset step
      setState(() {
        _step = 2; // Move to password reset step
        _loading = false;
        _error = "";
      });
    } catch (e) {
      setState(() {
        _error = "Error verifying code. Please try again.";
        _loading = false;
      });
      debugPrint("Code verification error: $e");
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
      // Update password and clear reset code
      await FirebaseFirestore.instance
          .collection("users")
          .doc(_userEmail)
          .update({
        "password": password,
        "resetCode": FieldValue.delete(),
        "resetCodeTimestamp": FieldValue.delete(),
      });

      setState(() { _loading = false; });

      if (!mounted) return;

      // Show success dialog
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: const Text(
            "✓ Password Reset",
            style: TextStyle(
              color: Color(0xFF4CAF50),
              fontWeight: FontWeight.bold,
            ),
          ),
          content: const Text(
            "Your password has been successfully reset. Please log in with your new password.",
            style: TextStyle(fontSize: 14, color: Colors.black),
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
                backgroundColor: const Color(0xFF48249A),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text(
                "Back to Login",
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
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

  InputDecoration _dec(String label, IconData icon, {Widget? suffix}) =>
      InputDecoration(
        labelText:      label,
        labelStyle:     const TextStyle(color: Colors.grey),
        prefixIcon:     Icon(icon, color: Colors.deepPurple, size: 20),
        suffixIcon:     suffix,
        filled:         true,
        fillColor:      const Color(0xFFFFFFFF),
        contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF000000)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF000000), width: 1.5),
        ),
      );

  Widget _eyeButton(bool obscure, VoidCallback onTap) => IconButton(
    icon: Icon(
      obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
      color: Colors.deepPurple,
      size: 20,
    ),
    onPressed: onTap,
  );

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFFFFFF),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.deepPurple),
          onPressed: _step == 0
              ? () => Navigator.of(context).pop()
              : () => setState(() {
            _step = 0;
            _codeCtrl.clear();
            _passwordCtrl.clear();
            _confirmCtrl.clear();
            _error = "";
          }),
        ),
        title: const Text(
          "Reset Password",
          style: TextStyle(
            color: Colors.deepPurple,
            fontWeight: FontWeight.w600,
          ),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 32, 28, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [

                // ── Heading ────────────────────────────────────────────────
                const Text(
                  "Forgot Your Password?",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Colors.deepPurple,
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
                  style: const TextStyle(fontSize: 13, color: Colors.grey),
                ),
                const SizedBox(height: 32),

                // ── STEP 1: Email Verification ────────────────────────────────────
                if (_step == 0) ...[
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    style: const TextStyle(color: Colors.black),
                    decoration: _dec("Email Address", Icons.email_outlined),
                  ),
                  const SizedBox(height: 20),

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

                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _verifyEmailAndSendCode,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF48249A),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor:
                        const Color(0xFF48249A).withOpacity(0.5),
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
                        "Send Verification Code",
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ]

                // ── STEP 2: Code Verification ────────────────────────────────
                else if (_step == 1) ...[
                  // Display email
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0EBFF),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF48249A), width: 1),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.check_circle_rounded, color: Color(0xFF4CAF50), size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _userEmail,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Colors.deepPurple,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),

                  // 6-digit code input
                  TextField(
                    controller: _codeCtrl,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 8,
                    ),
                    decoration: InputDecoration(
                      labelText: "Verification Code",
                      labelStyle: const TextStyle(color: Colors.grey),
                      hintText: "000000",
                      hintStyle: const TextStyle(color: Colors.grey, fontSize: 18),
                      filled: true,
                      fillColor: const Color(0xFFFFFFFF),
                      contentPadding: const EdgeInsets.symmetric(vertical: 16),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF000000)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF000000), width: 1.5),
                      ),
                      counterText: "",
                    ),
                  ),
                  const SizedBox(height: 20),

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

                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _verifyCode,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF48249A),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor:
                        const Color(0xFF48249A).withOpacity(0.5),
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
                        "Verify Code",
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),
                  Center(
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _step = 0;
                        _codeCtrl.clear();
                        _error = "";
                      }),
                      child: const Text(
                        "Didn't receive a code? Try again",
                        style: TextStyle(
                          color: Color(0xFF3A0CA3),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ]

                // ── STEP 3: Reset Password ────────────────────────────────────
                else ...[
                    // Display email
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0EBFF),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFF48249A), width: 1),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.check_circle_rounded, color: Color(0xFF4CAF50), size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _userEmail,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Colors.deepPurple,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),

                    // New Password
                    TextField(
                      controller: _passwordCtrl,
                      obscureText: _obscurePass,
                      style: const TextStyle(color: Colors.black),
                      onChanged: (_) => _validatePassword(),
                      decoration: _dec(
                        "New Password",
                        Icons.lock_outline_rounded,
                        suffix: _eyeButton(
                          _obscurePass,
                              () => setState(() { _obscurePass = !_obscurePass; }),
                        ),
                      ),
                    ),
                    if (!_passwordValid && _passwordCtrl.text.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 4, top: 5, bottom: 10),
                        child: Text(
                          "Min 8 chars · letters, numbers & special chars (!@#\$%^&*)",
                          style: const TextStyle(fontSize: 11, color: Color(0xFFD32F2F)),
                        ),
                      )
                    else
                      const SizedBox(height: 15),

                    // Confirm Password
                    TextField(
                      controller: _confirmCtrl,
                      obscureText: _obscureConfirm,
                      style: const TextStyle(color: Colors.black),
                      onChanged: (_) => _validateConfirm(),
                      onSubmitted: (_) => _resetPassword(),
                      decoration: _dec(
                        "Confirm New Password",
                        Icons.lock_outline_rounded,
                        suffix: _eyeButton(
                          _obscureConfirm,
                              () => setState(() { _obscureConfirm = !_obscureConfirm; }),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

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

                    SizedBox(
                      height: 52,
                      child: ElevatedButton(
                        onPressed: _loading ? null : _resetPassword,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF48249A),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                          const Color(0xFF48249A).withOpacity(0.5),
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
                          "Reset Password",
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),
                    Center(
                      child: GestureDetector(
                        onTap: () => Navigator.of(context).pushReplacement(
                          MaterialPageRoute(
                              builder: (_) => const LoginScreen()),
                        ),
                        child: const Text(
                          "Back to Login",
                          style: TextStyle(
                            color: Color(0xFF3A0CA3),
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