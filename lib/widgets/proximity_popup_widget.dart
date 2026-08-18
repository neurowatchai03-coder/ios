import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ProximityPopupWarning extends StatefulWidget {
  final Widget child;

  const ProximityPopupWarning({
    required this.child,
    Key? key,
  }) : super(key: key);

  @override
  State<ProximityPopupWarning> createState() => _ProximityPopupWarningState();
}

class _ProximityPopupWarningState extends State<ProximityPopupWarning> {
  static const platform = MethodChannel('com.example.untitled5/permissions');

  @override
  void initState() {
    super.initState();
    // Request overlay permission on first load
    _requestOverlayPermissionIfNeeded();
  }

  /// Request SYSTEM_ALERT_WINDOW permission for proximity popups
  Future<void> _requestOverlayPermissionIfNeeded() async {
    try {
      // Call Android to check if permission is already granted
      final bool hasPermission =
          await platform.invokeMethod<bool>('checkCanDrawOverlays') ?? false;

      if (!hasPermission && mounted) {
        // Permission not granted — show dialog
        _showPermissionDialog();
      }
    } catch (e) {
      debugPrint("Error checking overlay permission: $e");
    }
  }

  /// Show permission request dialog
  void _showPermissionDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
        title: const Text('Enable Distance Warnings'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.visibility_off,
              size: 60,
              color: Colors.orange[700],
            ),
            const SizedBox(height: 20),
            const Text(
              'Allow NeuroTrack to display warnings when you hold your phone too close?',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15),
            ),
            const SizedBox(height: 15),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blue[50],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'This helps protect your eyes from strain and promotes better viewing habits.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.blue[900]),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              debugPrint("User declined overlay permission");
            },
            child: const Text(
              'Not Now',
              style: TextStyle(color: Colors.grey),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _openOverlaySettings();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
            ),
            child: const Text('Allow'),
          ),
        ],
      ),
    );
  }

  /// Open Android Settings for overlay permission
  Future<void> _openOverlaySettings() async {
    try {
      await platform.invokeMethod('openOverlaySettings');
      debugPrint("Opened overlay settings");
    } catch (e) {
      debugPrint("Error opening overlay settings: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}