import 'dart:typed_data';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'login_screen.dart';
import 'theme_manager.dart';
import 'main.dart';

////////////////////////////////////////////////////////////
/// PROFILE SCREEN - FIXED & ENHANCED
/// - Works with email-based auth (not Firebase Auth)
/// - Uses email as document ID in Firestore
/// - Theme-aware colors (dynamic light/dark)
/// - Password verification for delete account
/// - Current password displayed visibly in change-password dialog
////////////////////////////////////////////////////////////

class ProfileScreen extends StatefulWidget {
  final String userEmail;
  final String userName;

  ProfileScreen({
    super.key,
    required this.userEmail,
    required this.userName,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  // Keeps bottom-sheet content above both the Android/iOS system navigation
  // area and the on-screen keyboard.
  double _safeBottomInset(BuildContext context) {
    final media = MediaQuery.of(context);
    return max(media.viewPadding.bottom, media.viewInsets.bottom);
  }
  late String _userName = widget.userName;
  late String _userEmail = widget.userEmail;
  Uint8List? _profileImage;
  bool _isDarkTheme = false;
  bool _isLoading = false;
  final ImagePicker _imagePicker = ImagePicker();

  // THEME COLORS (Dynamic - updates with Theme.of(context))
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

  Color get _cardBackground =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkCardBackground
          : AppTheme.lightCardBackground;

  Color get _cardBorder =>
      Theme.of(context).brightness == Brightness.dark
          ? AppTheme.darkCardBorder
          : AppTheme.lightCardBorder;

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
      _isDarkTheme = prefs.getBool("isDarkTheme") ?? false;
    });

    await _loadProfileImageFromStorage();
  }

  // ✅ FIXED: Load from local storage (primary), fallback to Firebase if needed
  Future<void> _loadProfileImageFromStorage() async {
    try {
      if (_userEmail.isEmpty) return;

      // Step 1: Try local storage first (fastest)
      final directory = await getApplicationDocumentsDirectory();
      final imageFile = File('${directory.path}/profile_image_${_userEmail.hashCode}.png');

      if (await imageFile.exists()) {
        try {
          final bytes = await imageFile.readAsBytes();
          if (mounted && bytes.isNotEmpty) {
            setState(() => _profileImage = bytes);
            debugPrint('✅ Profile image loaded from local storage');
            return; // ← Success, don't try Firebase
          }
        } catch (e) {
          debugPrint('⚠️ Error reading local image file: $e');
          // Continue to Firebase fallback
        }
      }

      // Step 2: Fallback to Firebase Storage (if local doesn't exist or failed)
      try {
        final sanitizedEmail = _userEmail.replaceAll('@', '_').replaceAll('.', '_');
        final storageRef = FirebaseStorage.instance
            .ref()
            .child('profile_images/$sanitizedEmail/avatar.png');

        final bytes = await storageRef.getData(10 * 1024 * 1024); // 10MB max

        if (bytes != null && bytes.isNotEmpty && mounted) {
          // Save to local storage for next time
          await imageFile.writeAsBytes(bytes);
          setState(() => _profileImage = bytes);
          debugPrint('✅ Profile image loaded from Firebase Storage');
        }
      } catch (e) {
        // Firebase file doesn't exist yet - this is normal for new users
        debugPrint('ℹ️ No profile image in Firebase (normal for new users): $e');
      }
    } catch (e) {
      debugPrint('Error loading profile image: $e');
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

  // ✅ FIXED: Profile image upload (Local storage primary, Firebase async backup)
  Future<void> _changeProfileImage() async {
    try {
      final XFile? image = await _imagePicker.pickImage(source: ImageSource.gallery);
      if (image == null) return;

      final bytes = await image.readAsBytes();

      if (_userEmail.isEmpty) {
        _showErrorSnack("User email not found. Please log in again.");
        return;
      }

      setState(() => _isLoading = true);

      try {
        // ✅ Step 1: Save to LOCAL STORAGE (primary - always works)
        final directory = await getApplicationDocumentsDirectory();
        final imageFile = File('${directory.path}/profile_image_${_userEmail.hashCode}.png');
        await imageFile.writeAsBytes(bytes);
        debugPrint('✅ Profile image saved to local storage');

        // Update UI immediately from local storage
        setState(() => _profileImage = bytes);

        // ✅ Step 2: Upload to Firebase Storage ASYNC (backup - don't block UI)
        // Don't await this - let it happen in background
        _uploadProfileImageToFirebase(bytes);

        // ✅ Step 3: Update Firestore metadata
        await FirebaseFirestore.instance
            .collection('users')
            .doc(_userEmail)
            .update({'profileImageUpdated': DateTime.now()});

        if (mounted) {
          _showSuccessSnack("Profile image updated successfully");
        }
      } catch (e) {
        debugPrint('Error during profile image change: $e');
        _showErrorSnack("Error: $e");
        // Still show success if local storage worked
        if (_profileImage != null) {
          _showSuccessSnack("Image saved locally");
        }
      }
    } catch (e) {
      debugPrint('Error picking image: $e');
      _showErrorSnack("Error: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ✅ FIXED: Upload to Firebase Storage async (doesn't block UI or throw errors)
  Future<void> _uploadProfileImageToFirebase(Uint8List bytes) async {
    try {
      if (_userEmail.isEmpty) return;

      final sanitizedEmail = _userEmail.replaceAll('@', '_').replaceAll('.', '_');
      final storageRef = FirebaseStorage.instance
          .ref()
          .child('profile_images/$sanitizedEmail/avatar.png');

      // Upload with metadata
      final settings = SettableMetadata(
        contentType: 'image/png',
        customMetadata: {'uploadedAt': DateTime.now().toIso8601String()},
      );

      await storageRef.putData(bytes, settings);
      debugPrint('✅ Profile image uploaded to Firebase Storage');
    } catch (e) {
      debugPrint('⚠️ Firebase Storage upload failed (non-blocking): $e');
      // Don't show error to user - local storage already worked
    }
  }

  // ✅ FIXED: Personal Info Dialog
  void _showPersonalInfoDialog() {
    final nameController = TextEditingController(text: _userName);
    final emailController = TextEditingController(text: _userEmail);
    String sheetError = "";
    bool sheetBusy = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(builder: (context, setSheet) => Container(
        decoration: BoxDecoration(
          color: _bgLighter,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: EdgeInsets.only(
          bottom: _safeBottomInset(ctx),
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: _cardBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                  margin: EdgeInsets.only(bottom: 16),
                ),
                Text(
                  "Personal Information",
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 20),
                TextField(
                  controller: nameController,
                  style: TextStyle(color: _textPrimary),
                  decoration: InputDecoration(
                    labelText: "Full Name",
                    labelStyle: TextStyle(color: _textSecondary),
                    filled: true,
                    fillColor: _bgDarkest,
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
                      borderSide: BorderSide(color: _accentCyan, width: 2),
                    ),
                  ),
                ),
                SizedBox(height: 16),
                TextField(
                  controller: emailController,
                  style: TextStyle(color: _textSecondary),
                  readOnly: true,
                  decoration: InputDecoration(
                    labelText: "Email Address",
                    labelStyle: TextStyle(color: _textSecondary),
                    filled: true,
                    fillColor: _bgDarkest.withOpacity(0.5),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: _cardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: _cardBorder),
                    ),
                    hintText: "Email cannot be changed",
                    hintStyle: TextStyle(color: _textSecondary, fontSize: 12),
                  ),
                ),
                if (sheetError.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(sheetError,
                          style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                    ),
                  ),
                SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: _accentCyan),
                          padding: EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          "Cancel",
                          style: TextStyle(
                            color: _accentCyan,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: sheetBusy ? null : () async {
                          setSheet(() { sheetBusy = true; sheetError = ""; });
                          final err = await _updatePersonalInfo(nameController.text.trim(), ctx);
                          if (err != null && ctx.mounted) {
                            setSheet(() { sheetBusy = false; sheetError = err; });
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentCyan,
                          padding: EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          "Save",
                          style: TextStyle(
                            color: _bgDarkest,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      )),
    ).whenComplete(() {
      ScaffoldMessenger.of(this.context).clearSnackBars();
    });
  }

  // ✅ FIXED: Update personal info using Firestore (email-based)
  /// Returns an error message to show inside the sheet, or null on success.
  Future<String?> _updatePersonalInfo(String newName, BuildContext ctx) async {
    if (newName.isEmpty) return "Name cannot be empty";

    setState(() => _isLoading = true);

    try {
      if (_userEmail.isEmpty) return "User email not found";

      // Update Firestore using email as doc ID
      await FirebaseFirestore.instance
          .collection('users')
          .doc(_userEmail)
          .update({'name': newName});

      setState(() => _userName = newName);
      await _saveProfileData();

      if (mounted) {
        Navigator.pop(ctx);
        _showSuccessSnack("Personal information updated");
      }
      return null;
    } catch (e) {
      return "Error: $e";
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // Change password with current password displayed visibly
  Future<void> _showChangePasswordDialog() async {
    final currentPasswordController = TextEditingController();
    final newPasswordController = TextEditingController();
    final confirmPasswordController = TextEditingController();
    String sheetError = "";
    bool sheetBusy = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => Container(
          decoration: BoxDecoration(
            color: _bgLighter,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: EdgeInsets.only(
            bottom: _safeBottomInset(ctx),
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _cardBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    margin: EdgeInsets.only(bottom: 16),
                  ),
                  Text(
                    "Change Password",
                    style: TextStyle(
                      color: _textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 20),
                  TextField(
                    controller: currentPasswordController,
                    obscureText: true,
                    keyboardType: TextInputType.visiblePassword,
                    style: TextStyle(color: _textPrimary),
                    decoration: InputDecoration(
                      labelText: "Current Password",
                      labelStyle: TextStyle(color: _textSecondary),
                      filled: true,
                      fillColor: _bgDarkest,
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
                        borderSide: BorderSide(color: _accentCyan, width: 2),
                      ),
                    ),
                  ),
                  SizedBox(height: 14),
                  _buildPasswordField(
                    controller: newPasswordController,
                    label: "New Password",
                    onStateChange: () => setDialogState(() {}),
                  ),
                  SizedBox(height: 14),
                  _buildPasswordField(
                    controller: confirmPasswordController,
                    label: "Confirm Password",
                    onStateChange: () => setDialogState(() {}),
                  ),
                  if (sheetError.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(sheetError,
                            style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                      ),
                    ),
                  SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: _accentCyan),
                            padding: EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Text(
                            "Cancel",
                            style: TextStyle(
                              color: _accentCyan,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: sheetBusy ? null : () async {
                            setDialogState(() { sheetBusy = true; sheetError = ""; });
                            final err = await _updatePassword(
                              currentPasswordController.text,
                              newPasswordController.text,
                              confirmPasswordController.text,
                              ctx,
                            );
                            if (err != null && ctx.mounted) {
                              setDialogState(() { sheetBusy = false; sheetError = err; });
                            }
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _accentCyan,
                            padding: EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Text(
                            "Update",
                            style: TextStyle(
                              color: _bgDarkest,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      ScaffoldMessenger.of(this.context).clearSnackBars();
    });
  }

  Widget _buildPasswordField({
    required TextEditingController controller,
    required String label,
    required VoidCallback onStateChange,
  }) {
    return StatefulBuilder(
      builder: (context, setState) {
        bool obscureText = true;
        return TextField(
          controller: controller,
          obscureText: obscureText,
          style: TextStyle(color: _textPrimary),
          decoration: InputDecoration(
            labelText: label,
            labelStyle: TextStyle(color: _textSecondary),
            filled: true,
            fillColor: _bgDarkest,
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
              borderSide: BorderSide(color: _accentCyan, width: 2),
            ),
            suffixIcon: IconButton(
              icon: Icon(
                obscureText ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                color: _textSecondary,
              ),
              onPressed: () => setState(() => obscureText = !obscureText),
            ),
          ),
        );
      },
    );
  }

  // ✅ FIXED: Update password using Firestore (email-based, no Firebase Auth)
  /// Returns an error message to show inside the sheet, or null on success.
  Future<String?> _updatePassword(
      String currentPassword,
      String newPassword,
      String confirmPassword,
      BuildContext ctx,
      ) async {
    // Validation
    if (currentPassword.isEmpty || newPassword.isEmpty || confirmPassword.isEmpty) {
      return "All fields are required";
    }

    if (newPassword != confirmPassword) {
      return "Passwords do not match";
    }

    if (newPassword.length < 8) {
      return "Password must be at least 8 characters";
    }

    if (newPassword == currentPassword) {
      return "New password must be different from current password";
    }

    setState(() => _isLoading = true);

    try {
      if (_userEmail.isEmpty) {
        return "User email not found";
      }

      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.email == null) {
        return "Please log in again";
      }
      try {
        await user.reauthenticateWithCredential(
            EmailAuthProvider.credential(email: user.email!, password: currentPassword));
        await user.updatePassword(newPassword);
      } on FirebaseAuthException catch (e) {
        if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
          return "Current password is incorrect";
        }
        if (e.code == 'too-many-requests') return "Too many attempts. Try later.";
        return "Could not change password (${e.code})";
      }

      if (mounted) {
        Navigator.pop(ctx);
        _showSuccessSnack("Password changed successfully");
      }
      return null;
    } catch (e) {
      return "Error: $e";
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // 🔐 NEW: Password verification dialog for delete account
  Future<bool> _showDeleteAccountPasswordDialog() async {
    final passwordController = TextEditingController();
    bool obscureText = true;
    bool isVerifying = false;

    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => Container(
          decoration: BoxDecoration(
            color: _bgLighter,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: EdgeInsets.only(
            bottom: _safeBottomInset(ctx),
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _cardBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    margin: EdgeInsets.only(bottom: 16),
                  ),
                  Text(
                    "Confirm Your Password",
                    style: TextStyle(
                      color: Colors.redAccent,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 12),
                  Text(
                    "Enter your password to delete your account",
                    style: TextStyle(
                      color: _textSecondary,
                      fontSize: 13,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  SizedBox(height: 24),
                  StatefulBuilder(
                    builder: (context, setFieldState) => TextField(
                      controller: passwordController,
                      obscureText: obscureText,
                      style: TextStyle(color: _textPrimary),
                      decoration: InputDecoration(
                        labelText: "Password",
                        labelStyle: TextStyle(color: _textSecondary),
                        filled: true,
                        fillColor: _bgDarkest,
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
                          borderSide: BorderSide(color: Colors.redAccent, width: 2),
                        ),
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscureText ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                            color: _textSecondary,
                          ),
                          onPressed: () => setFieldState(() => obscureText = !obscureText),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: _accentCyan),
                            padding: EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Text(
                            "Cancel",
                            style: TextStyle(
                              color: _accentCyan,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: isVerifying
                              ? null
                              : () async {
                            setDialogState(() => isVerifying = true);

                            try {
                              if (_userEmail.isEmpty) {
                                _showErrorSnack("User email not found");
                                setDialogState(() => isVerifying = false);
                                return;
                              }

                              final u = FirebaseAuth.instance.currentUser;
                              if (u == null || u.email == null) {
                                _showErrorSnack("Please log in again");
                                setDialogState(() => isVerifying = false);
                                return;
                              }
                              try {
                                await u.reauthenticateWithCredential(EmailAuthProvider.credential(
                                    email: u.email!, password: passwordController.text));
                                if (mounted) Navigator.pop(ctx, true);
                                _showSuccessSnack("Password verified");
                              } on FirebaseAuthException {
                                _showErrorSnack("Incorrect password");
                                setDialogState(() => isVerifying = false);
                              }
                            } catch (e) {
                              _showErrorSnack("Error verifying password: $e");
                              setDialogState(() => isVerifying = false);
                            }
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.redAccent,
                            padding: EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            disabledBackgroundColor: Colors.redAccent.withOpacity(0.5),
                          ),
                          child: isVerifying
                              ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          )
                              : Text(
                            "Verify",
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ) ?? false;

    return result;
  }

  void _showAboutDialog() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: _bgLighter,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: 20 + _safeBottomInset(ctx),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _cardBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    margin: EdgeInsets.only(bottom: 16),
                  ),
                ),
                Text(
                  "About ScreeBit",
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 16),
                Container(
                  padding: EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: _cardBackground,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _cardBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "ScreeBit AI",
                        style: TextStyle(
                          color: _textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        "Version: 1.0.0",
                        style: TextStyle(color: _textSecondary, fontSize: 12),
                      ),
                      SizedBox(height: 12),
                      Text(
                        "A comprehensive digital wellness tracker designed to help you monitor and manage your screen time, focus hours, and overall digital health.",
                        style: TextStyle(
                          color: _textSecondary,
                          fontSize: 13,
                          height: 1.6,
                        ),
                      ),
                      SizedBox(height: 12),
                      Text(
                        "© 2024 ScreeBit. All rights reserved.",
                        style: TextStyle(color: _textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 20),
                Text(
                  "Features",
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 12),
                _buildFeatureItem(Icons.smartphone_rounded, "Screen Time Tracking",
                    "Monitor your daily app usage"),
                _buildFeatureItem(Icons.track_changes_rounded, "Focus Mode",
                    "Stay focused with distraction control"),
                _buildFeatureItem(Icons.bedtime_outlined, "Sleep Analytics",
                    "Track your device usage impact on sleep"),
                _buildFeatureItem(Icons.people_outline_rounded, "Family Controls",
                    "Monitor your loved ones' digital wellness"),
                SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentCyan,
                    minimumSize: Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    "Close",
                    style: TextStyle(
                      color: _bgDarkest,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFeatureItem(IconData icon, String title, String description) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(icon, color: _accentCyan, size: 20),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  description,
                  style: TextStyle(
                    color: _textSecondary,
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
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: _bgLighter,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: 20 + _safeBottomInset(ctx),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _cardBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    margin: EdgeInsets.only(bottom: 16),
                  ),
                ),
                Text(
                  "Help & Support",
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 16),
                _buildFAQItem(
                  "How do I enable Usage Access?",
                  "Go to Settings → Apps → Special App Access → Usage Access, then enable it for ScreeBit.",
                ),
                _buildFAQItem(
                  "Why isn't my data syncing?",
                  "Ensure you're logged in and have an active internet connection.",
                ),
                _buildFAQItem(
                  "How is Focus Time calculated?",
                  "Focus Time is when you're using productivity apps and not on social media or games.",
                ),
                _buildFAQItem(
                  "Can I sync data across devices?",
                  "Yes, your data is automatically synced when you're logged in.",
                ),
                SizedBox(height: 16),
                Container(
                  padding: EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _accentCyan.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _accentCyan.withOpacity(0.3)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.mail_outline_rounded, color: _accentCyan, size: 20),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "Contact Support",
                              style: TextStyle(
                                color: _textPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              "support@screebit.com",
                              style: TextStyle(color: _accentCyan, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentCyan,
                    minimumSize: Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    "Done",
                    style: TextStyle(color: _bgDarkest, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFAQItem(String question, String answer) {
    return Padding(
      padding: EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: TextStyle(
              color: _accentCyan,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: 6),
          Text(
            answer,
            style: TextStyle(
              color: _textSecondary,
              fontSize: 11,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  void _showPrivacyPolicyDialog() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: _bgLighter,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: 20 + _safeBottomInset(ctx),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _cardBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    margin: EdgeInsets.only(bottom: 16),
                  ),
                ),
                Text(
                  "Privacy Policy",
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 16),
                _buildPrivacySection(
                  "Data Collection",
                  "We collect usage data to provide personalized insights. This includes app names, duration, and timestamps.",
                ),
                _buildPrivacySection(
                  "Data Storage",
                  "Your data is securely stored on Firebase servers and encrypted at rest.",
                ),
                _buildPrivacySection(
                  "Data Sharing",
                  "We do not share your personal data with third parties without your consent.",
                ),
                _buildPrivacySection(
                  "Data Retention",
                  "You can delete your data at any time from your account settings.",
                ),
                _buildPrivacySection(
                  "Security",
                  "We implement industry-standard security measures to protect your information.",
                ),
                _buildPrivacySection(
                  "User Rights",
                  "You have the right to access, modify, or delete your personal data.",
                ),
                SizedBox(height: 16),
                Container(
                  padding: EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _accentCyan.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _accentCyan.withOpacity(0.3)),
                  ),
                  child: Text(
                    "Last updated: January 2024",
                    style: TextStyle(color: _textSecondary, fontSize: 11),
                  ),
                ),
                SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentCyan,
                    minimumSize: Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    "Accept",
                    style: TextStyle(color: _bgDarkest, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPrivacySection(String title, String content) {
    return Padding(
      padding: EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: _textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: 6),
          Text(
            content,
            style: TextStyle(
              color: _textSecondary,
              fontSize: 12,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  // ✨ UPDATED: Delete account with password verification
  Future<void> _deleteAccount() async {
    // ← NEW: Show password dialog first
    final passwordVerified = await _showDeleteAccountPasswordDialog();
    if (!passwordVerified) return; // User cancelled or wrong password

    // ← OLD: Show confirmation (unchanged)
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bgLighter,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          "Delete Account",
          style: TextStyle(
            color: Colors.redAccent,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "This action is permanent and cannot be undone.",
              style: TextStyle(color: _textPrimary, fontSize: 14, height: 1.6),
            ),
            SizedBox(height: 12),
            Text(
              "Deleting your account will:",
              style: TextStyle(
                color: _textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 8),
            Text(
              "• Remove all your usage data\n• Cancel any active subscriptions\n• Close your account permanently",
              style: TextStyle(color: _textSecondary, fontSize: 12, height: 1.8),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              "Cancel",
              style: TextStyle(color: _accentCyan, fontWeight: FontWeight.w600),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: Text(
              "Delete Account",
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    ) ?? false;

    if (!confirmed) return;

    setState(() => _isLoading = true);

    try {
      if (_userEmail.isEmpty) {
        _showErrorSnack("User email not found");
        return;
      }

      final db = FirebaseFirestore.instance;
      final storage = FirebaseStorage.instance;

      // Delete Firestore user document
      await db.collection('users').doc(_userEmail).delete();

      // Delete all reports
      try {
        final reportsRef = db.collection('reports').doc(_userEmail);
        final daysCollection = await reportsRef.collection('days').get();
        for (var doc in daysCollection.docs) {
          await doc.reference.delete();
        }
        await reportsRef.delete();
      } catch (_) {}

      // Delete local profile image (primary)
      try {
        final directory = await getApplicationDocumentsDirectory();
        final imageFile = File('${directory.path}/profile_image_${_userEmail.hashCode}.png');
        if (await imageFile.exists()) {
          await imageFile.delete();
          debugPrint('✅ Local profile image deleted');
        }
      } catch (e) {
        debugPrint('⚠️ Error deleting local profile image: $e');
      }

      // Delete profile image from Firebase Storage (async, don't block)
      try {
        final sanitizedEmail = _userEmail.replaceAll('@', '_').replaceAll('.', '_');
        await storage.ref('profile_images/$sanitizedEmail/avatar.png').delete();
        debugPrint('✅ Firebase profile image deleted');
      } catch (e) {
        debugPrint('ℹ️ Firebase image doesn\'t exist or already deleted: $e');
      }

      // Remove the Firebase Authentication account (just re-authenticated)
      try { await FirebaseAuth.instance.currentUser?.delete(); } catch (e) {
        debugPrint('Auth delete failed: $e');
        await FirebaseAuth.instance.signOut();
      }

      // Clear local storage
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();

      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => LoginScreen()),
              (route) => false,
        );
        _showSuccessSnack("Account deleted successfully");
      }
    } catch (e) {
      _showErrorSnack("Error deleting account: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showErrorSnack(String message) {
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.redAccent,
        duration: Duration(seconds: 3),
      ),
    );
  }

  void _showSuccessSnack(String message) {
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: _accentCyan,
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bgDarkest,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_rounded, color: _textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          "Profile Settings",
          style: TextStyle(
            color: _textPrimary,
            fontSize: 18,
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
            colors: [_bgDarkest, _bgLighter, _bgDarkest],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(height: 20),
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
                          gradient: LinearGradient(
                            colors: [_accentCyan, Color(0xFF00A8CC)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: _accentCyan.withOpacity(0.3),
                              blurRadius: 20,
                              offset: Offset(0, 5),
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
                            style: TextStyle(
                              color: _bgDarkest,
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
                            color: _accentCyan,
                            boxShadow: [
                              BoxShadow(
                                color: _accentCyan.withOpacity(0.4),
                                blurRadius: 10,
                              )
                            ],
                          ),
                          child: Center(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                color: _bgDarkest,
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
                            color: _accentCyan,
                            boxShadow: [
                              BoxShadow(
                                color: _accentCyan.withOpacity(0.4),
                                blurRadius: 10,
                              )
                            ],
                          ),
                          child: Icon(
                            Icons.camera_alt_rounded,
                            color: _bgDarkest,
                            size: 16,
                          ),
                        ),
                    ],
                  ),
                ),
                SizedBox(height: 16),
                Text(
                  _userName,
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  _userEmail,
                  style: TextStyle(
                    color: _textSecondary,
                    fontSize: 13,
                  ),
                ),
                SizedBox(height: 32),
                _buildSettingsSection("Account", [
                  _buildSettingsItem(
                    icon: Icons.person_outline_rounded,
                    title: "Personal Information",
                    subtitle: "Update your profile details",
                    onTap: _showPersonalInfoDialog,
                  ),
                  _buildSettingsItem(
                    icon: Icons.lock_outline_rounded,
                    title: "Change Password",
                    subtitle: "Update your account password",
                    onTap: _showChangePasswordDialog,
                  ),
                ]),
                SizedBox(height: 20),
                _buildSettingsSection("About & Help", [
                  _buildSettingsItem(
                    icon: Icons.info_outline_rounded,
                    title: "About ScreeBit",
                    subtitle: "Learn about this app",
                    onTap: _showAboutDialog,
                  ),
                  _buildSettingsItem(
                    icon: Icons.help_outline_rounded,
                    title: "Help & Support",
                    subtitle: "Get help and answers",
                    onTap: _showHelpDialog,
                  ),
                  _buildSettingsItem(
                    icon: Icons.privacy_tip_outlined,
                    title: "Privacy Policy",
                    subtitle: "Read our privacy terms",
                    onTap: _showPrivacyPolicyDialog,
                  ),
                ]),
                SizedBox(height: 20),
                _buildSettingsSection("Preferences", [
                  _buildSettingsToggle(
                    icon: Icons.dark_mode_outlined,
                    title: Theme.of(context).brightness == Brightness.dark ? "Dark Theme" : "Light Theme",
                    subtitle: Theme.of(context).brightness == Brightness.dark
                        ? "Using dark theme"
                        : "Using light theme",
                    value: Theme.of(context).brightness == Brightness.dark,
                    onChanged: (value) {
                      ThemeNotifier().setTheme(value);
                      _showSuccessSnack(
                        value ? "Dark theme enabled" : "Light theme enabled",
                      );
                    },
                  ),
                ]),
                SizedBox(height: 20),
                _buildSettingsSection("Danger Zone", [
                  _buildSettingsItem(
                    icon: Icons.delete_outline_rounded,
                    title: "Delete Account",
                    subtitle: "Permanently remove your account",
                    textColor: Colors.redAccent,
                    onTap: _isLoading ? () {} : _deleteAccount,
                  ),
                ]),
                SizedBox(height: 40),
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
          style: TextStyle(
            color: _textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
          ),
        ),
        SizedBox(height: 12),
        Container(
          decoration: BoxDecoration(
            color: _cardBackground,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _cardBorder),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.2),
                blurRadius: 10,
                offset: Offset(0, 3),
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
    Color? textColor,
  }) {
    return GestureDetector(
      onTap: _isLoading ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: _cardBorder, width: 0.5),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _accentCyan.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: _accentCyan, size: 20),
            ),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: textColor ?? _textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: _textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              color: _textSecondary,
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
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _accentCyan.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: _accentCyan, size: 20),
          ),
          SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: _textSecondary,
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
              activeColor: _accentCyan,
              activeTrackColor: _accentCyan.withOpacity(0.2),
              inactiveThumbColor: _textSecondary,
              inactiveTrackColor: _cardBorder.withOpacity(0.5),
            ),
          ),
        ],
      ),
    );
  }
}