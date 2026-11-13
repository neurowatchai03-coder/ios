import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'login_screen.dart';
import 'services/email_service.dart';
import 'theme_manager.dart';

////////////////////////////////////////////////////////////
/// OTP SCREEN (UPDATED — Theme-aware colors)
/// - 10 minute timer for OTP validity
/// - Same OTP on resend within 10 minutes
/// - New OTP generated on resend after 10 minutes
/// - Back button to return to register
/// - Success screen shown before redirect to login
/// - UPDATED: Dynamic theme colors (Light/Dark)
////////////////////////////////////////////////////////////

// ─────────────────────────────────────────────────────────────────────────────
class OtpScreen extends StatefulWidget {
  final String email;
  final String name;

  const OtpScreen({super.key, required this.email, required this.name});

  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> {
  // THEME COLORS
  // Follow the global Profile theme toggle:
  // unchecked -> Light theme
  // checked   -> Dark theme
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
  final _otpCtrl = TextEditingController();

  // ── State ─────────────────────────────────────────────────────────────────
  bool _loading = false;
  bool _resending = false;
  String _error = "";
  int _secondsRemaining = 600; // 10 minutes
  bool _canResend = false;
  bool _verified = false;
  late Timer _timer;

  // ── Timer management ──────────────────────────────────────────────────────
  DateTime? _otpCreatedAt;

  @override
  void initState() {
    super.initState();
    _startTimer();
    _fetchOtpCreatedTime();
  }

  @override
  void dispose() {
    _otpCtrl.dispose();
    _timer.cancel();
    super.dispose();
  }

  // ── Fetch OTP created time from Firestore ────────────────────────────────
  Future<void> _fetchOtpCreatedTime() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection("users")
          .doc(widget.email)
          .get();

      if (doc.exists) {
        final otpCreatedAtStr = doc.data()?["otpCreatedAt"] as String?;
        if (otpCreatedAtStr != null) {
          _otpCreatedAt = DateTime.parse(otpCreatedAtStr);
          _updateTimerFromCreatedTime();
        }
      }
    } catch (e) {
      debugPrint("Error fetching OTP created time: $e");
    }
  }

  // ── Update timer based on OTP creation time ───────────────────────────────
  void _updateTimerFromCreatedTime() {
    if (_otpCreatedAt == null) return;

    final now = DateTime.now();
    final elapsed = now.difference(_otpCreatedAt!).inSeconds;
    final remaining = 600 - elapsed; // 600 = 10 minutes

    if (remaining <= 0) {
      setState(() {
        _secondsRemaining = 0;
        _canResend = true;
      });
      _timer.cancel();
    } else {
      setState(() {
        _secondsRemaining = remaining;
        _canResend = false;
      });
    }
  }

  // ── Start countdown timer ─────────────────────────────────────────────────
  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() {
        if (_secondsRemaining > 0) {
          _secondsRemaining--;
        } else {
          _canResend = true;
          _timer.cancel();
        }
      });
    });
  }

  // ── Format time remaining ─────────────────────────────────────────────────
  String _formatTime(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return "${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}";
  }

  // ── Verify OTP ────────────────────────────────────────────────────────────
  Future<void> _verifyOtp() async {
    final otp = _otpCtrl.text.trim();

    if (otp.isEmpty) {
      setState(() { _error = "Please enter the OTP"; });
      return;
    }

    if (otp.length != 6 || !RegExp(r'^[0-9]+$').hasMatch(otp)) {
      setState(() { _error = "OTP must be 6 digits"; });
      return;
    }

    setState(() { _loading = true; _error = ""; });

    try {
      final doc = await FirebaseFirestore.instance
          .collection("users")
          .doc(widget.email)
          .get();

      if (!doc.exists) {
        setState(() {
          _error = "User not found. Please register again.";
          _loading = false;
        });
        return;
      }

      final data = doc.data()!;
      final storedOtp = data["otp"] as String? ?? "";
      final otpCreatedAtStr = data["otpCreatedAt"] as String?;

      // Check if OTP matches
      if (storedOtp != otp) {
        setState(() {
          _error = "Invalid OTP. Please try again.";
          _loading = false;
        });
        return;
      }

      // Check if OTP has expired (10 minutes)
      if (otpCreatedAtStr != null) {
        final otpCreatedAt = DateTime.parse(otpCreatedAtStr);
        final now = DateTime.now();
        final elapsedSeconds = now.difference(otpCreatedAt).inSeconds;

        if (elapsedSeconds > 600) {
          setState(() {
            _error = "OTP expired. Request a new one.";
            _loading = false;
          });
          return;
        }
      }

      // Mark user as verified
      await FirebaseFirestore.instance
          .collection("users")
          .doc(widget.email)
          .update({"verified": true});

      setState(() { _loading = false; _verified = true; });

      // Show success screen for 2 seconds, then navigate to login
      await Future.delayed(const Duration(seconds: 2));
      if (!mounted) return;

      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
    } catch (e) {
      setState(() {
        _error = "Verification failed. Please try again.";
        _loading = false;
      });
      debugPrint("OTP verification error: $e");
    }
  }

  // ── Resend OTP ────────────────────────────────────────────────────────────
  Future<void> _resendOtp() async {
    setState(() { _resending = true; _error = ""; });

    try {
      final doc = await FirebaseFirestore.instance
          .collection("users")
          .doc(widget.email)
          .get();

      if (!doc.exists) {
        setState(() {
          _error = "User not found. Please register again.";
          _resending = false;
        });
        return;
      }

      final data = doc.data()!;
      final otpCreatedAtStr = data["otpCreatedAt"] as String?;
      String newOtp = data["otp"] as String? ?? "";
      DateTime otpCreatedAt = DateTime.now();

      // Check if 10 minutes have passed
      if (otpCreatedAtStr != null) {
        otpCreatedAt = DateTime.parse(otpCreatedAtStr);
        final now = DateTime.now();
        final elapsedSeconds = now.difference(otpCreatedAt).inSeconds;

        if (elapsedSeconds > 600) {
          // 10 minutes passed: Generate NEW OTP
          newOtp = (100000 + (DateTime.now().millisecondsSinceEpoch % 900000))
              .toString();
          otpCreatedAt = DateTime.now();

          await FirebaseFirestore.instance
              .collection("users")
              .doc(widget.email)
              .update({
            "otp": newOtp,
            "otpCreatedAt": otpCreatedAt.toIso8601String(),
          });

          // Reset timer
          _timer.cancel();
          setState(() {
            _secondsRemaining = 600;
            _canResend = false;
            _otpCreatedAt = otpCreatedAt;
          });
          _startTimer();
        }
      }

      // Send OTP email (same or new)
      final sent = await EmailService.sendOtpEmail(
        email: widget.email,
        otp: newOtp,
      );

      setState(() { _resending = false; });

      if (!mounted) return;

      if (sent) {
        setState(() {
          _error = "OTP sent successfully!";
        });
      } else {
        setState(() {
          _error = "Failed to send OTP. Please try again.";
        });
      }
    } catch (e) {
      setState(() {
        _error = "Resend failed. Please try again.";
        _resending = false;
      });
      debugPrint("Resend OTP error: $e");
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Show success screen if verified
    if (_verified) {
      return Scaffold(
        backgroundColor: _bgDarkest,
        body: SafeArea(
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // ── Success animation ──────────────────────────────────────
                Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    color: Colors.greenAccent,
                    borderRadius: BorderRadius.circular(60),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.greenAccent.withOpacity(0.4),
                        blurRadius: 20,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Icon(
                      Icons.check_rounded,
                      size: 60,
                      color: _bgDarkest,
                    ),
                  ),
                ),
                const SizedBox(height: 28),

                // ── Success message ────────────────────────────────────────
                Text(
                  "Email Verified Successfully!",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: _textPrimary,
                  ),
                ),
                const SizedBox(height: 12),

                Text(
                  "Your account is all set. Redirecting to login...",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: _textSecondary,
                  ),
                ),
                const SizedBox(height: 28),

                // ── Loading indicator ──────────────────────────────────────
                CircularProgressIndicator(
                  color: _accentCyan,
                  strokeWidth: 2.5,
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Regular OTP verification screen
    return Scaffold(
      backgroundColor: _bgDarkest,
      appBar: AppBar(
        backgroundColor: _bgDarkest,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: _accentCyan),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          "Verify Email",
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
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 32, 28, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [

                  // ── Heading ────────────────────────────────────────────────
                  Text(
                    "Enter OTP",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: _textPrimary,
                      letterSpacing: 0.3,
                    ),
                  ),
                  const SizedBox(height: 8),

                  Text(
                    "We sent a code to ${widget.email}",
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: _textSecondary),
                  ),
                  const SizedBox(height: 32),

                  // ── OTP Input ──────────────────────────────────────────────
                  TextField(
                    controller: _otpCtrl,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: _textPrimary,
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 8,
                    ),
                    decoration: InputDecoration(
                      labelText: "OTP",
                      labelStyle: TextStyle(color: _textSecondary),
                      filled: true,
                      fillColor: _bgLighter.withOpacity(0.5),
                      contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: _cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: _cardBorder, width: 1),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: _accentCyan, width: 1.5),
                      ),
                      counterText: "",
                    ),
                  ),
                  const SizedBox(height: 20),

                  // ── Timer display ──────────────────────────────────────────
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _cardBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _cardBorder),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.schedule_rounded,
                          color: _canResend ? Colors.redAccent : _accentCyan,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _canResend ? "OTP Expired" : "Expires in ${_formatTime(_secondsRemaining)}",
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _canResend ? Colors.redAccent : _accentCyan,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // ── Error ──────────────────────────────────────────────────
                  if (_error.isNotEmpty && !_error.contains("successfully"))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Text(
                        _error,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.redAccent, fontSize: 13),
                      ),
                    ),

                  // ── Success message ────────────────────────────────────────
                  if (_error.isNotEmpty && _error.contains("successfully"))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Text(
                        _error,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.greenAccent, fontSize: 13),
                      ),
                    ),

                  // ── Verify button ──────────────────────────────────────────
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _verifyOtp,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentCyan,
                        foregroundColor: _bgDarkest,
                        disabledBackgroundColor: _accentCyan.withOpacity(0.5),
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
                        "Verify OTP",
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ── Resend OTP ─────────────────────────────────────────────
                  TextButton(
                    onPressed: _resending || !_canResend ? null : _resendOtp,
                    child: Text(
                      _resending
                          ? "Sending..."
                          : (_canResend
                          ? "Resend OTP"
                          : "Resend OTP (${_formatTime(_secondsRemaining)})"),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: (_canResend && !_resending)
                            ? _accentCyan
                            : _textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}