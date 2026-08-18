import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class PermissionRequestDialog extends StatefulWidget {
  final VoidCallback? onComplete;
  final String userEmail;

  const PermissionRequestDialog({
    Key? key,
    this.onComplete,
    required this.userEmail,
  }) : super(key: key);

  @override
  State<PermissionRequestDialog> createState() => _PermissionRequestDialogState();
}

class _PermissionRequestDialogState extends State<PermissionRequestDialog> {
  static const platform = MethodChannel('com.example.untitled5/permissions');

  bool cameraGranted = false;
  bool overlayGranted = false;
  bool isLoading = false;
  String? errorMessage;
  int retryCount = 0;
  static const maxRetries = 3;

  @override
  void initState() {
    super.initState();
    print("🟦 [PERMISSION DIALOG] initState called");
    _checkPermissions();
  }

  Future<void> _checkPermissions() async {
    try {
      print("🟦 [_checkPermissions] Starting permission check (attempt ${retryCount + 1})...");

      // ✅ Timeout protection for platform channel calls
      final cameraStatus = await platform
          .invokeMethod<bool>('checkCameraPermission')
          .timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          print("🟦 [_checkPermissions] Camera check TIMED OUT");
          return false;
        },
      ) ??
          false;

      print("🟦 [_checkPermissions] Camera status: $cameraStatus");

      final overlayStatus = await platform
          .invokeMethod<bool>('checkCanDrawOverlays')
          .timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          print("🟦 [_checkPermissions] Overlay check TIMED OUT");
          return false;
        },
      ) ??
          false;

      print("🟦 [_checkPermissions] Overlay status: $overlayStatus");

      if (!mounted) {
        print("🟦 [_checkPermissions] Widget not mounted, returning");
        return;
      }

      setState(() {
        cameraGranted = cameraStatus;
        overlayGranted = overlayStatus;
        errorMessage = null;
        retryCount = 0;
      });

      print("🟦 [_checkPermissions] State updated - Camera: $cameraGranted, Overlay: $overlayGranted");
      print("🟦 [_checkPermissions] allPermissionsGranted = ${cameraGranted && overlayGranted}");

      // ✅ Auto-proceed if both permissions are already granted
      if (cameraStatus && overlayStatus) {
        print("🟦 [_checkPermissions] ✅ Both permissions granted! Auto-proceeding...");

        Future.delayed(const Duration(milliseconds: 500), () {
          if (mounted) {
            print("🟦 [_checkPermissions] Calling onComplete callback...");
            widget.onComplete?.call();
          }
        });
      }
    } catch (e) {
      print("🔴 [_checkPermissions] ERROR: $e");

      if (!mounted) return;

      setState(() {
        errorMessage = "Error checking permissions: $e";
        retryCount++;
      });

      // ✅ Auto-retry if permission checks fail
      if (retryCount < maxRetries) {
        print("🟦 [_checkPermissions] Retrying in 2 seconds... (attempt ${retryCount + 1}/$maxRetries)");
        await Future.delayed(const Duration(seconds: 2));
        await _checkPermissions();
      }
    }
  }

  Future<void> _requestCameraPermission() async {
    print("🟦 [_requestCameraPermission] Button tapped");
    setState(() => isLoading = true);
    try {
      print("🟦 [_requestCameraPermission] Invoking Android method...");
      await platform.invokeMethod('requestCameraPermission');
      print("🟦 [_requestCameraPermission] Method invoked, waiting for dialog...");

      // ✅ Wait longer for user to interact with permission dialog
      await Future.delayed(const Duration(milliseconds: 2000));
      print("🟦 [_requestCameraPermission] Checking permissions again...");

      retryCount = 0; // Reset retry count
      await _checkPermissions();
    } catch (e) {
      print("🔴 [_requestCameraPermission] ERROR: $e");

      if (mounted) {
        setState(() {
          errorMessage = "Failed to request camera permission: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() => isLoading = false);
      }
    }
  }

  Future<void> _openOverlaySettings() async {
    print("🟦 [_openOverlaySettings] Button tapped");
    setState(() => isLoading = true);
    try {
      print("🟦 [_openOverlaySettings] Invoking Android method...");
      await platform.invokeMethod('openOverlaySettings');
      print("🟦 [_openOverlaySettings] Settings opened, waiting for return...");

      // ✅ Wait longer for user to change settings
      await Future.delayed(const Duration(seconds: 3));
      print("🟦 [_openOverlaySettings] Checking permissions again...");

      retryCount = 0; // Reset retry count
      await _checkPermissions();
    } catch (e) {
      print("🔴 [_openOverlaySettings] ERROR: $e");

      if (mounted) {
        setState(() {
          errorMessage = "Failed to open settings: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() => isLoading = false);
      }
    }
  }

  /// ✅ NEW: Manual retry button if permission checks are stuck
  Future<void> _retryPermissionCheck() async {
    setState(() {
      errorMessage = null;
      retryCount = 0;
    });
    await _checkPermissions();
  }

  bool get allPermissionsGranted => cameraGranted && overlayGranted;

  @override
  Widget build(BuildContext context) {
    print("🟦 [build] allPermissionsGranted: $allPermissionsGranted, isLoading: $isLoading");

    return WillPopScope(
      onWillPop: () async {
        if (!allPermissionsGranted) {
          print("🟦 [WillPopScope] Back button pressed but permissions not granted");
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Please grant all permissions to continue'),
              duration: Duration(seconds: 2),
            ),
          );
          return false;
        }
        return true;
      },
      child: Scaffold(
        backgroundColor: Colors.black87,
        body: Center(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(20.0),
              child: AlertDialog(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                backgroundColor: Colors.grey[900],
                title: const Text(
                  'Enable Face Distance Detection',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18),
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.camera_alt,
                      size: 60,
                      color: Colors.blue,
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'NeuroTrack needs two permissions to detect when you hold your phone too close to your face:',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 20),

                    _PermissionCard(
                      icon: Icons.camera,
                      title: 'Camera Access',
                      description: 'To detect your face and measure distance',
                      isGranted: cameraGranted,
                      isLoading: isLoading,
                      onTap: cameraGranted ? null : _requestCameraPermission,
                    ),

                    const SizedBox(height: 12),

                    _PermissionCard(
                      icon: Icons.notifications_active,
                      title: 'Display Over Other Apps',
                      description: 'To show distance warnings on screen',
                      isGranted: overlayGranted,
                      isLoading: isLoading,
                      onTap: overlayGranted ? null : _openOverlaySettings,
                    ),

                    const SizedBox(height: 16),

                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: allPermissionsGranted ? Colors.green[900] : Colors.grey[800],
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: allPermissionsGranted ? Colors.green : Colors.grey[600]!,
                          width: 1,
                        ),
                      ),
                      child: Text(
                        allPermissionsGranted
                            ? '✅ All permissions granted! Ready to start.'
                            : '📋 Complete both permissions to enable eye protection.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: allPermissionsGranted ? Colors.green[100] : Colors.grey[300],
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),

                    // ✅ NEW: Show error message if permission checks failed
                    if (errorMessage != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red[900],
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red, width: 1),
                        ),
                        child: Column(
                          children: [
                            Text(
                              errorMessage!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.red[100],
                              ),
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: _retryPermissionCheck,
                                icon: const Icon(Icons.refresh, size: 16),
                                label: const Text('Retry'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.red[700],
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                actions: [
                  if (!allPermissionsGranted)
                    TextButton(
                      onPressed: null,
                      child: Text(
                        'Skip for Now',
                        style: TextStyle(color: Colors.grey[600]),
                      ),
                    ),

                  // ✅ FIXED: Button enabled when permissions granted OR loading
                  ElevatedButton(
                    onPressed: (allPermissionsGranted || isLoading)
                        ? () {
                      if (allPermissionsGranted && !isLoading) {
                        print("🟨 [CONTINUE BUTTON] All permissions granted, calling onComplete...");
                        setState(() => isLoading = true);

                        // ✅ Add slight delay to ensure UI updates
                        Future.delayed(const Duration(milliseconds: 300), () {
                          if (mounted) {
                            widget.onComplete?.call();
                          }
                        });
                      }
                    }
                        : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: allPermissionsGranted ? Colors.blue : Colors.grey[700],
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.grey[700],
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 12,
                      ),
                    ),
                    child: isLoading
                        ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          allPermissionsGranted ? Colors.blue[100]! : Colors.grey[400]!,
                        ),
                      ),
                    )
                        : Text(
                      allPermissionsGranted ? 'Continue to App' : 'Grant Permissions',
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final bool isGranted;
  final bool isLoading;
  final VoidCallback? onTap;

  const _PermissionCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.isGranted,
    required this.isLoading,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: isLoading ? null : onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isGranted ? Colors.green[900] : Colors.orange[900],
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isGranted ? Colors.green : Colors.orange,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 32,
              color: isGranted ? Colors.green[300] : Colors.orange[300],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey[400],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (isGranted)
              Icon(
                Icons.check_circle,
                color: Colors.green[300],
                size: 24,
              )
            else if (isLoading)
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    Colors.orange[300]!,
                  ),
                ),
              )
            else
              Icon(
                Icons.arrow_forward,
                color: Colors.orange[300],
                size: 24,
              ),
          ],
        ),
      ),
    );
  }
}