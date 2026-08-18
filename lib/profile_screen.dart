import 'dart:typed_data';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'login_screen.dart';

// ── Theme Constants (Same as Dashboard) ────────────────────────────────────
const Color bgDarkest = Color(0xFF040B16);
const Color bgLighter = Color(0xFF0F203C);
const Color accentCyan = Color(0xFF00D4FF);
const Color textPrimary = Colors.white;
const Color textSecondary = Color(0xFF8E9EBB);
final Color cardBackground = const Color(0xFF132A4A).withOpacity(0.5);
const Color cardBorder = Color(0xFF1E3D6B);

class ProfileScreen extends StatefulWidget {
  final String userEmail;
  final String userName;

  const ProfileScreen({
    super.key,
    required this.userEmail,
    required this.userName,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late String _userName = widget.userName;
  late String _userEmail = widget.userEmail;
  Uint8List? _profileImage;
  bool _isDarkTheme = true;
  bool _isLoading = false;
  final ImagePicker _imagePicker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _loadProfileData();
  }

  Future<void> _loadProfileData() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _userName = prefs.getString("userName") ?? widget.userName;
      _userEmail = prefs.getString("userEmail") ?? widget.userEmail;
      _isDarkTheme = prefs.getBool("isDarkTheme") ?? true;
    });

    // ✅ Load profile image from local storage
    await _loadProfileImageFromStorage();
  }

  // ✅ FIXED: Add user-specific isolation
  Future<void> _loadProfileImageFromStorage() async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;

      final directory = await getApplicationDocumentsDirectory();
      final imageFile = File('${directory.path}/profile_image_$uid.png');  // ← Add UID

      if (await imageFile.exists()) {
        final bytes = await imageFile.readAsBytes();
        if (mounted) {
          setState(() => _profileImage = bytes);
        }
      }
    } catch (e) {
      print('Error loading profile image: $e');
    }
  }

  Future<void> _saveProfileData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString("userName", _userName);
    await prefs.setString("userEmail", _userEmail);
    await prefs.setBool("isDarkTheme", _isDarkTheme);
  }

  String _getInitials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty) return "";
    if (parts.length == 1) {
      return parts[0].length > 0 ? parts[0][0].toUpperCase() : "";
    }
    return (parts[0][0] + parts[parts.length - 1][0]).toUpperCase();
  }

  // ✅ IMPROVED: Save image to local storage AND Firebase
  // ✅ FIXED version using Firebase Auth UID
  Future<void> _changeProfileImage() async {
    try {
      final XFile? image = await _imagePicker.pickImage(source: ImageSource.gallery);
      if (image != null) {
        final bytes = await image.readAsBytes();

        final uid = FirebaseAuth.instance.currentUser?.uid;
        if (uid == null) throw Exception("User not authenticated");

        // ✅ Save to user-specific local file
        final directory = await getApplicationDocumentsDirectory();
        final imageFile = File('${directory.path}/profile_image_$uid.png');  // ← Add UID
        await imageFile.writeAsBytes(bytes);

        setState(() => _isLoading = true);
        try {
          // ✅ USE FIREBASE UID, NOT EMAIL
          final uid = FirebaseAuth.instance.currentUser?.uid;
          if (uid == null) throw Exception("User not authenticated");

          final storageRef = FirebaseStorage.instance
              .ref()
              .child('profile_images/$uid/avatar.png');  // ← Use UID instead of email

          await storageRef.putData(bytes);

          setState(() => _profileImage = bytes);

          // Save metadata to Firestore
          await FirebaseFirestore.instance
              .collection('users')
              .doc(_userEmail)
              .update({'profileImageUpdated': DateTime.now()});

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text("Profile image updated successfully")),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text("Upload failed: $e")),
            );
          }
        } finally {
          if (mounted) setState(() => _isLoading = false);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Error: $e")),
        );
      }
    }
  }

  void _showPersonalInfoDialog() {
    final nameController = TextEditingController(text: _userName);
    final emailController = TextEditingController(text: _userEmail);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "Personal Information",
          style: TextStyle(
            color: textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                style: const TextStyle(color: textPrimary),
                decoration: InputDecoration(
                  labelText: "Full Name",
                  labelStyle: const TextStyle(color: textSecondary),
                  filled: true,
                  fillColor: bgDarkest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: cardBorder),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: cardBorder),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: accentCyan),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: emailController,
                style: const TextStyle(color: textPrimary),
                readOnly: true,
                decoration: InputDecoration(
                  labelText: "Email Address",
                  labelStyle: const TextStyle(color: textSecondary),
                  filled: true,
                  fillColor: bgDarkest.withOpacity(0.5),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: cardBorder),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: cardBorder),
                  ),
                  hintText: "Email cannot be changed",
                  hintStyle:
                  const TextStyle(color: textSecondary, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              "Cancel",
              style: TextStyle(color: accentCyan, fontWeight: FontWeight.w600),
            ),
          ),
          ElevatedButton(
            onPressed: () async {
              final newName = nameController.text.trim();
              if (newName.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text("Name cannot be empty")),
                );
                return;
              }

              // ✅ Update Firestore
              try {
                await FirebaseFirestore.instance
                    .collection('users')
                    .doc(_userEmail)
                    .update({'displayName': newName});

                // Update Firebase Auth
                await FirebaseAuth.instance.currentUser
                    ?.updateDisplayName(newName);

                setState(() => _userName = newName);
                await _saveProfileData();

                if (mounted) {
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text("Personal information updated"),
                      duration: Duration(seconds: 2),
                    ),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text("Error: $e")),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: accentCyan,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Text(
              "Save",
              style: TextStyle(
                color: bgDarkest,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showAboutDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "About NeuroTrack",
          style: TextStyle(
            color: textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cardBackground,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: cardBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "NeuroTrack AI",
                      style: TextStyle(
                        color: textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      "Version: 1.0.0",
                      style: TextStyle(
                        color: textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      "A comprehensive digital wellness tracker designed to help you monitor and manage your screen time, focus hours, and overall digital health.",
                      style: TextStyle(
                        color: textSecondary,
                        fontSize: 13,
                        height: 1.6,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      "© 2024 NeuroTrack. All rights reserved.",
                      style: TextStyle(
                        color: textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                "Features",
                style: TextStyle(
                  color: textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              _buildFeatureItem(Icons.smartphone_rounded, "Screen Time Tracking",
                  "Monitor your daily app usage"),
              _buildFeatureItem(
                  Icons.track_changes_rounded, "Focus Mode", "Stay focused with distraction control"),
              _buildFeatureItem(Icons.bedtime_outlined, "Sleep Analytics",
                  "Track your device usage impact on sleep"),
              _buildFeatureItem(Icons.people_outline_rounded, "Family Controls",
                  "Monitor your loved ones' digital wellness"),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              "Close",
              style: TextStyle(color: accentCyan, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFeatureItem(IconData icon, String title, String description) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, color: accentCyan, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  description,
                  style: const TextStyle(
                    color: textSecondary,
                    fontSize: 11,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showHelpDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "Help & Support",
          style: TextStyle(
            color: textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildFAQItem(
                "How do I enable Usage Access?",
                "Go to Settings → Apps → Special App Access → Usage Access, then enable it for NeuroTrack.",
              ),
              _buildFAQItem(
                "Why isn't my data syncing?",
                "Ensure you're logged in and have an active internet connection. Check Firebase connectivity in settings.",
              ),
              _buildFAQItem(
                "How is Focus Time calculated?",
                "Focus Time is the duration when you're using productivity apps and not on social media or games.",
              ),
              _buildFAQItem(
                "Can I sync data across devices?",
                "Yes, your data is automatically synced to the cloud when you're logged in.",
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: accentCyan.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accentCyan.withOpacity(0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.mail_outline_rounded,
                        color: accentCyan, size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            "Contact Support",
                            style: TextStyle(
                              color: textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Text(
                            "support@neurotrack.com",
                            style: TextStyle(
                              color: accentCyan,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              "Done",
              style: TextStyle(color: accentCyan, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFAQItem(String question, String answer) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: const TextStyle(
              color: accentCyan,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            answer,
            style: const TextStyle(
              color: textSecondary,
              fontSize: 11,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  // ✅ IMPROVED: Change password with Firebase Authentication
  void _showChangePasswordDialog() {
    final currentPasswordController = TextEditingController();
    final newPasswordController = TextEditingController();
    final confirmPasswordController = TextEditingController();
    bool _obscureCurrentPassword = true;
    bool _obscureNewPassword = true;
    bool _obscureConfirmPassword = true;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: bgLighter,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text(
            "Change Password",
            style: TextStyle(
              color: textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: currentPasswordController,
                  obscureText: _obscureCurrentPassword,
                  style: const TextStyle(color: textPrimary),
                  decoration: InputDecoration(
                    labelText: "Current Password",
                    labelStyle: const TextStyle(color: textSecondary),
                    filled: true,
                    fillColor: bgDarkest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: accentCyan),
                    ),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureCurrentPassword
                            ? Icons.visibility_off_rounded
                            : Icons.visibility_rounded,
                        color: textSecondary,
                      ),
                      onPressed: () => setDialogState(() =>
                      _obscureCurrentPassword = !_obscureCurrentPassword),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newPasswordController,
                  obscureText: _obscureNewPassword,
                  style: const TextStyle(color: textPrimary),
                  decoration: InputDecoration(
                    labelText: "New Password",
                    labelStyle: const TextStyle(color: textSecondary),
                    filled: true,
                    fillColor: bgDarkest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: accentCyan),
                    ),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureNewPassword
                            ? Icons.visibility_off_rounded
                            : Icons.visibility_rounded,
                        color: textSecondary,
                      ),
                      onPressed: () => setDialogState(
                              () => _obscureNewPassword = !_obscureNewPassword),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmPasswordController,
                  obscureText: _obscureConfirmPassword,
                  style: const TextStyle(color: textPrimary),
                  decoration: InputDecoration(
                    labelText: "Confirm Password",
                    labelStyle: const TextStyle(color: textSecondary),
                    filled: true,
                    fillColor: bgDarkest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: accentCyan),
                    ),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureConfirmPassword
                            ? Icons.visibility_off_rounded
                            : Icons.visibility_rounded,
                        color: textSecondary,
                      ),
                      onPressed: () => setDialogState(() =>
                      _obscureConfirmPassword = !_obscureConfirmPassword),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text(
                "Cancel",
                style: TextStyle(
                  color: accentCyan,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () async {
                // Validation
                if (newPasswordController.text !=
                    confirmPasswordController.text) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text("Passwords do not match"),
                      duration: Duration(seconds: 2),
                    ),
                  );
                  return;
                }
                if (newPasswordController.text.length < 6) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text("Password must be at least 6 characters"),
                      duration: Duration(seconds: 2),
                    ),
                  );
                  return;
                }

                // ✅ Update password with Firebase
                try {
                  final user = FirebaseAuth.instance.currentUser;
                  if (user == null) throw Exception("User not logged in");

                  // Re-authenticate user with current password
                  final credential = EmailAuthProvider.credential(
                    email: _userEmail,
                    password: currentPasswordController.text,
                  );
                  await user.reauthenticateWithCredential(credential);

                  // Update password
                  await user.updatePassword(newPasswordController.text);

                  if (mounted) {
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text("Password changed successfully"),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  }
                } on FirebaseAuthException catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text("Error: ${e.message}"),
                        duration: const Duration(seconds: 3),
                      ),
                    );
                  }
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: accentCyan,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text(
                "Update",
                style: TextStyle(
                  color: bgDarkest,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showPrivacyPolicyDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "Privacy Policy",
          style: TextStyle(
            color: textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildPrivacySection("Data Collection",
                  "We collect usage data to provide you with personalized insights. This includes app names, duration, and timestamps."),
              _buildPrivacySection("Data Storage",
                  "Your data is securely stored on Firebase servers and is encrypted at rest."),
              _buildPrivacySection("Data Sharing",
                  "We do not share your personal data with third parties without your consent."),
              _buildPrivacySection("Data Retention",
                  "You can delete your data at any time from your account settings."),
              _buildPrivacySection("Security",
                  "We implement industry-standard security measures to protect your information."),
              _buildPrivacySection("User Rights",
                  "You have the right to access, modify, or delete your personal data."),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: accentCyan.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accentCyan.withOpacity(0.3)),
                ),
                child: const Text(
                  "Last updated: January 2024",
                  style: TextStyle(
                    color: textSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              "Accept",
              style: TextStyle(color: accentCyan, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacySection(String title, String content) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            content,
            style: const TextStyle(
              color: textSecondary,
              fontSize: 12,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  // ✅ IMPROVED: Delete account with Firebase cleanup
  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bgLighter,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "Delete Account",
          style: TextStyle(
            color: Colors.redAccent,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "This action is permanent and cannot be undone.",
              style: TextStyle(
                color: textPrimary,
                fontSize: 14,
                height: 1.6,
              ),
            ),
            SizedBox(height: 12),
            Text(
              "Deleting your account will:",
              style: TextStyle(
                color: textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 8),
            Text(
              "• Remove all your usage data\n• Cancel any active subscriptions\n• Close your account permanently",
              style: TextStyle(
                color: textSecondary,
                fontSize: 12,
                height: 1.8,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              "Cancel",
              style: TextStyle(
                color: accentCyan,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Text(
              "Delete Account",
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ) ?? false;

    if (!confirmed) return;

    setState(() => _isLoading = true);

    try {
      final user = FirebaseAuth.instance.currentUser;
      final db = FirebaseFirestore.instance;
      final storage = FirebaseStorage.instance;

      // Delete Firestore user document
      await db.collection('users').doc(_userEmail).delete();

      // Delete all reports
      final reportsRef = db.collection('reports').doc(_userEmail);
      final daysCollection = await reportsRef.collection('days').get();
      for (var doc in daysCollection.docs) {
        await doc.reference.delete();
      }
      await reportsRef.delete();

      // Delete profile image from Storage
      try {
        await storage.ref('profile_images/$_userEmail/avatar.png').delete();
      } catch (_) {}

      // Delete Firebase Auth account
      await user?.delete();

      // Clear local storage
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();

      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
              (route) => false,
        );

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Account deleted successfully"),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Auth Error: ${e.message}")),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Error deleting account: $e")),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: bgDarkest,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, color: textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text(
          "Profile Settings",
          style: TextStyle(
            color: textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
        centerTitle: true,
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [bgDarkest, bgLighter, bgDarkest],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // ── Profile Header ────────────────────────────────────────
                const SizedBox(height: 20),
                GestureDetector(
                  onTap: _isLoading ? null : _changeProfileImage,
                  child: Stack(
                    alignment: Alignment.bottomRight,
                    children: [
                      Container(
                        width: 100,
                        height: 100,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: const LinearGradient(
                            colors: [accentCyan, Color(0xFF00A8CC)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: accentCyan.withOpacity(0.3),
                              blurRadius: 20,
                              offset: const Offset(0, 5),
                            )
                          ],
                        ),
                        child: _profileImage != null
                            ? ClipRRect(
                          borderRadius: BorderRadius.circular(50),
                          child: Image.memory(
                            _profileImage!,
                            fit: BoxFit.cover,
                          ),
                        )
                            : Center(
                          child: Text(
                            _getInitials(_userName),
                            style: const TextStyle(
                              color: bgDarkest,
                              fontSize: 40,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      if (_isLoading)
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: accentCyan,
                            boxShadow: [
                              BoxShadow(
                                color: accentCyan.withOpacity(0.4),
                                blurRadius: 10,
                              )
                            ],
                          ),
                          child: const Center(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                color: bgDarkest,
                                strokeWidth: 2,
                              ),
                            ),
                          ),
                        )
                      else
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: accentCyan,
                            boxShadow: [
                              BoxShadow(
                                color: accentCyan.withOpacity(0.4),
                                blurRadius: 10,
                              )
                            ],
                          ),
                          child: const Icon(
                            Icons.camera_alt_rounded,
                            color: bgDarkest,
                            size: 16,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  _userName,
                  style: const TextStyle(
                    color: textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _userEmail,
                  style: const TextStyle(
                    color: textSecondary,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 32),

                // ── Settings Options ──────────────────────────────────────
                _buildSettingsSection("Account", [
                  _buildSettingsItem(
                    icon: Icons.person_outline_rounded,
                    title: "Personal Information",
                    subtitle: "Update your profile details",
                    onTap: () => _showPersonalInfoDialog(),
                  ),
                  _buildSettingsItem(
                    icon: Icons.lock_outline_rounded,
                    title: "Change Password",
                    subtitle: "Update your account password",
                    onTap: () => _showChangePasswordDialog(),
                  ),
                ]),
                const SizedBox(height: 20),

                _buildSettingsSection("About & Help", [
                  _buildSettingsItem(
                    icon: Icons.info_outline_rounded,
                    title: "About NeuroTrack",
                    subtitle: "Learn about this app",
                    onTap: () => _showAboutDialog(),
                  ),
                  _buildSettingsItem(
                    icon: Icons.help_outline_rounded,
                    title: "Help & Support",
                    subtitle: "Get help and answers",
                    onTap: () => _showHelpDialog(),
                  ),
                  _buildSettingsItem(
                    icon: Icons.privacy_tip_outlined,
                    title: "Privacy Policy",
                    subtitle: "Read our privacy terms",
                    onTap: () => _showPrivacyPolicyDialog(),
                  ),
                ]),
                const SizedBox(height: 20),

                _buildSettingsSection("Preferences", [
                  _buildSettingsToggle(
                    icon: Icons.dark_mode_outlined,
                    title: "Dark Theme",
                    subtitle: "Use dark theme by default",
                    value: _isDarkTheme,
                    onChanged: (value) {
                      setState(() => _isDarkTheme = value);
                      _saveProfileData();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(value ? "Dark theme enabled" : "Light theme enabled"),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                ]),
                const SizedBox(height: 20),

                // ── Danger Zone ───────────────────────────────────────────
                _buildSettingsSection("Danger Zone", [
                  _buildSettingsItem(
                    icon: Icons.delete_outline_rounded,
                    title: "Delete Account",
                    subtitle: "Permanently remove your account",
                    textColor: Colors.redAccent,
                    onTap: _isLoading ? () {} : _deleteAccount,
                  ),
                ]),

                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsSection(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          decoration: BoxDecoration(
            color: cardBackground,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: cardBorder),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.2),
                blurRadius: 10,
                offset: const Offset(0, 3),
              )
            ],
          ),
          child: Column(children: children),
        ),
      ],
    );
  }

  Widget _buildSettingsItem({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color textColor = textPrimary,
  }) {
    return GestureDetector(
      onTap: _isLoading ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: cardBorder,
              width: 0.5,
            ),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: accentCyan.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: accentCyan, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              color: textSecondary,
              size: 16,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsToggle({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accentCyan.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: accentCyan, size: 20),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Transform.scale(
            scale: 0.8,
            child: Switch(
              value: value,
              onChanged: onChanged,
              activeColor: accentCyan,
              activeTrackColor: accentCyan.withOpacity(0.2),
              inactiveThumbColor: textSecondary,
              inactiveTrackColor: cardBorder.withOpacity(0.5),
            ),
          ),
        ],
      ),
    );
  }
}