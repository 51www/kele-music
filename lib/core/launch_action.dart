import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 外部启动动作（Android）：桌面长按图标的静态快捷方式、以及将来可能的
/// 深链。动作由 MainActivity 解析 intent 得到，Dart 侧只在启动时消费一次。
///
/// 目前只有一个动作：[playDaily]，含义是「无视自动播放开关，直接播今日
/// 推荐」——快捷方式是用户显式点击的意图，不应受开关约束。
class LaunchAction {
  LaunchAction._();

  static const MethodChannel _channel = MethodChannel('kele_music/launch');

  /// 播放今日推荐（快捷方式）。
  static const String playDaily = 'play_daily';

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 读取冷启动带进来的动作（读到即清空）；无动作 / 非 Android 返回 null。
  static Future<String?> consume() async {
    if (!_isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('consumeLaunchAction');
    } catch (e) {
      debugPrint('[launch] consume failed: $e');
      return null;
    }
  }

  /// App 已在运行时新到的动作（onNewIntent，如从桌面快捷方式再次点击）。
  static void listen(void Function(String action) onAction) {
    if (!_isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onLaunchAction' && call.arguments is String) {
        onAction(call.arguments as String);
      }
      return null;
    });
  }
}
