import 'safe_channel.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'login_screen.dart';
import 'ai_service.dart';
import 'theme_manager.dart';
import 'permission_onboarding_screen.dart';

// Only import workmanager on Android
import 'package:workmanager/workmanager.dart' as wm
if (dart.library.html) 'stub_workmanager.dart';

////////////////////////////////////////////////////////////
/// Lifecycle channel — Android only
////////////////////////////////////////////////////////////

const _lifecycleChannel = SafeChannel('com.example.untitled5/lifecycle');

Future<void> notifyUserLoggedIn() async {
if (defaultTargetPlatform != TargetPlatform.android) return;
try {
await _lifecycleChannel.invokeMethod('onUserLoggedIn');
} catch (_) {}
}

////////////////////////////////////////////////////////////
/// WORKMANAGER — Android only
////////////////////////////////////////////////////////////

@pragma('vm:entry-point')
void callbackDispatcher() {
wm.Workmanager().executeTask((task, inputData) async {
try {
await Firebase.initializeApp();
} catch (e) {
debugPrint("BG TASK ERROR: $e");
}
return Future.value(true);
});
}

Future<void> ensureBackgroundTask() async {
if (defaultTargetPlatform != TargetPlatform.android) return;
try {
await wm.Workmanager().initialize(
callbackDispatcher,
isInDebugMode: false,
);
await wm.Workmanager().registerPeriodicTask(
"usage_report_task",
"autoReport",
frequency: const Duration(minutes: 15),
constraints: wm.Constraints(
networkType: wm.NetworkType.connected,
),
);
} catch (e) {
debugPrint("WorkManager error: $e");
}
}

////////////////////////////////////////////////////////////
/// THEME NOTIFIER - Global theme state
////////////////////////////////////////////////////////////

class ThemeNotifier {
static final ThemeNotifier _instance = ThemeNotifier._internal();

factory ThemeNotifier() {
return _instance;
}

ThemeNotifier._internal();

final ValueNotifier<bool> isDarkTheme = ValueNotifier(true);

Future<void> loadTheme() async {
final prefs = await SharedPreferences.getInstance();
isDarkTheme.value = prefs.getBool("isDarkTheme") ?? true;
}

Future<void> setTheme(bool isDark) async {
isDarkTheme.value = isDark;
final prefs = await SharedPreferences.getInstance();
await prefs.setBool("isDarkTheme", isDark);
}
}

////////////////////////////////////////////////////////////
/// MAIN
////////////////////////////////////////////////////////////

Future<void> main() async {
WidgetsFlutterBinding.ensureInitialized();

// Keep Android navigation buttons visible
await SystemChrome.setEnabledSystemUIMode(
SystemUiMode.edgeToEdge,
);

await Firebase.initializeApp();

// Load theme preference
await ThemeNotifier().loadTheme();

if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
try {
await ensureBackgroundTask();
} catch (e) {
debugPrint("Background task init error: $e");
}
}

runApp(const MyApp());
}

////////////////////////////////////////////////////////////
/// APP
////////////////////////////////////////////////////////////

class MyApp extends StatelessWidget {
const MyApp({super.key});

@override
Widget build(BuildContext context) {
return ValueListenableBuilder<bool>(
valueListenable: ThemeNotifier().isDarkTheme,
builder: (context, isDark, _) {
return MaterialApp(
debugShowCheckedModeBanner: false,
theme: isDark ? AppTheme.getDarkTheme() : AppTheme.getLightTheme(),
home: const SplashScreen(),
);
},
);
}
}

////////////////////////////////////////////////////////////
/// SPLASH SCREEN
////////////////////////////////////////////////////////////

class SplashScreen extends StatefulWidget {
const SplashScreen({super.key});

@override
State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
bool _started = false;

@override
void didChangeDependencies() {
super.didChangeDependencies();
if (_started) return;
_started = true;
precacheImage(const AssetImage('assets/splash_logo.png'), context)
.whenComplete(_initAndNavigate);
}

Future<void> _initAndNavigate() async {
try {
final minDelay = Future.delayed(const Duration(milliseconds: 2000));
final prefs = await SharedPreferences.getInstance();
// Session comes from Firebase Authentication, not a local flag.
final authUser = FirebaseAuth.instance.currentUser;
final loggedIn = authUser != null;
final userEmail = (authUser?.email ?? "").toLowerCase();
final userName = prefs.getString("userName") ?? authUser?.displayName ?? "";
if (loggedIn && userEmail.isNotEmpty && prefs.getString("userEmail") != userEmail) {
await prefs.setString("userEmail", userEmail);
await prefs.setString("flutter.userEmail", userEmail);
await prefs.setString("flutter.flutter.userEmail", userEmail);
await prefs.setBool("loggedIn", true);
}

await minDelay;
if (loggedIn && userEmail.isNotEmpty) {
if (!mounted) return;

if (defaultTargetPlatform == TargetPlatform.android) {
await ensureBackgroundTask();
await notifyUserLoggedIn();
}

Navigator.of(context).pushReplacement(
MaterialPageRoute(
builder: (_) => PermissionOnboardingScreen(
userEmail: userEmail,
userName: userName,
),
),
);
} else {
if (!mounted) return;
Navigator.of(context).pushReplacement(
MaterialPageRoute(builder: (_) => const LoginScreen()),
);
}
} catch (e) {
debugPrint("Splash init error: $e");
if (!mounted) return;
Navigator.of(context).pushReplacement(
MaterialPageRoute(builder: (_) => const LoginScreen()),
);
}
}

@override
Widget build(BuildContext context) {
return Scaffold(
backgroundColor: Colors.black,
body: SizedBox.expand(
child: Image.asset(
'assets/splash_logo.png',
fit: BoxFit.cover,
gaplessPlayback: true,
),
),
);
}
}