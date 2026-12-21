import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// MethodChannel for Android-only native features (usage stats, timers, focus,
/// notification insights, ...). On other platforms (iOS/web) the native side
/// does not exist, so calls resolve to null instead of throwing.
class SafeChannel extends MethodChannel {
  const SafeChannel(super.name);

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (!_supported) return null;
    return super.invokeMethod<T>(method, arguments);
  }

  @override
  Future<List<T>?> invokeListMethod<T>(String method, [dynamic arguments]) async {
    if (!_supported) return null;
    return super.invokeListMethod<T>(method, arguments);
  }

  @override
  Future<Map<K, V>?> invokeMapMethod<K, V>(String method, [dynamic arguments]) async {
    if (!_supported) return null;
    return super.invokeMapMethod<K, V>(method, arguments);
  }
}
