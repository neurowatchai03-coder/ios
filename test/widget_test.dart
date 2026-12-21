import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usage_tracker/safe_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SafeChannel returns null instead of throwing on iOS', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    const channel = SafeChannel('com.example.untitled5/usage');
    expect(await channel.invokeMethod<String>('getInstalledAppsForTimer'), isNull);
    expect(await channel.invokeListMethod<String>('anything'), isNull);
  });
}
