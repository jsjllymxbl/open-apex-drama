import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../player/super_resolution.dart';
import '../services/device_profile.dart';

/// 全局播放偏好：倍速、自动连播、默认清晰度、桌面预加载。
///
/// 这些都是「用户习惯」而不是「单集状态」：在任意一部剧里调过之后，
/// 换剧、切集、重启应用都沿用同一个值。模式与 appearance.dart /
/// profile.dart 一致——全局 ValueNotifier + 启动加载 + 写入即通知。
final ValueNotifier<double> playbackRateNotifier = ValueNotifier<double>(1.0);

/// 自动连播：一集播完是否自动切下一集。
final ValueNotifier<bool> autoPlayNotifier = ValueNotifier<bool>(true);

/// 默认清晰度标签（如 `1080p`）；空串表示「自动」（按可用最高档选）。
final ValueNotifier<String> preferredDefinitionNotifier =
    ValueNotifier<String>('');

/* 竖屏单击行为（issue #161）
 * - alwaysVisible：常显——控制栏不自动隐藏；单击切换播放/暂停，双击同样切换。
 * - toggleWithoutPause：单击出现，不暂停——单击只显/隐控制栏，双击切换播放。
 *   ★默认★ 与横屏同一套手势语义。
 * - pauseWithControls：单击暂停并出现——单击直接暂停并唤出控制栏，双击不切换。
 * 仅本地偏好，不进 WebDAV 同步。
 */
enum PortraitControlsMode {
  alwaysVisible,
  toggleWithoutPause,
  pauseWithControls,
}

extension PortraitControlsModeLabel on PortraitControlsMode {
  String get label => switch (this) {
    PortraitControlsMode.alwaysVisible => '常显',
    PortraitControlsMode.toggleWithoutPause => '单击出现，不暂停',
    PortraitControlsMode.pauseWithControls => '单击暂停并出现',
  };
}

/// 设置页三档的展示顺序与用户列出的顺序一致。
const List<PortraitControlsMode> kPortraitControlsModeOptions =
    <PortraitControlsMode>[
      PortraitControlsMode.alwaysVisible,
      PortraitControlsMode.toggleWithoutPause,
      PortraitControlsMode.pauseWithControls,
    ];

const PortraitControlsMode kDefaultPortraitControlsMode =
    PortraitControlsMode.toggleWithoutPause;

final ValueNotifier<PortraitControlsMode> portraitControlsModeNotifier =
    ValueNotifier<PortraitControlsMode>(kDefaultPortraitControlsMode);

PortraitControlsMode portraitControlsModeFromName(String? name) {
  for (final PortraitControlsMode mode in PortraitControlsMode.values) {
    if (mode.name == name) return mode;
  }
  return kDefaultPortraitControlsMode;
}

/// 视频兼容输出（issue #150）：开启后播放器视频输出走 SurfaceTexture
/// 分支，绕开部分盒子 HEVC 硬解向 ImageReader Surface 分配缓冲失败
/// 而回退软解的问题。默认关；名单设备首次启动自动开启（见
/// [autoEnableSurfaceTextureCompatIfNeeded]），用户手动选过以手动为准。
final ValueNotifier<bool> surfaceTextureCompatNotifier =
    ValueNotifier<bool>(false);

/// 用户是否已经有过明确选择（手动切过开关）：决定探测能否自动开启。
bool _surfaceTextureCompatConfigured = false;

const String _kRateKey = 'playback.rate.v1';
const String _kAutoPlayKey = 'playback.autoPlay.v1';
const String _kDefinitionKey = 'playback.definition.v1';
const String _windowsPreloadKey = 'playback.windowsPreload.v1';
const String _kSurfaceCompatKey = 'playback.surfaceTextureCompat.v1';
const String _kPortraitControlsKey = 'playback.portraitControls.v1';
const String _kSrModeKey = 'playback.superResolutionMode.v1';
const String _kSrTierKey = 'playback.superResolutionTier.v1';
bool windowsPreloadEnabled = true;

/// 超分偏好字符串 key（默认关闭、性能档）；枚举解析在 `player/super_resolution.dart`。
final ValueNotifier<String> superResolutionModeNotifier = ValueNotifier<String>(
  'off',
);
final ValueNotifier<String> superResolutionTierNotifier = ValueNotifier<String>(
  'performance',
);

/// 桌面端下一集预加载：只用 desktop 播放链路，设置页按平台展示。
/// 非 Windows（macOS）不读该值，保持播放页原有行为。
Future<void> saveWindowsPreload(bool enabled) async {
  windowsPreloadEnabled = enabled;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_windowsPreloadKey, enabled);
  } catch (_) {
    // 落盘失败时仍沿用本次选择。
  }
}

/// 本地默认倍速；1.0 表示原速。
const double kDefaultPlaybackRate = 1.0;

/// 可选倍速档位：播放页倍速面板与设置页「默认倍速」共用，避免两处漂移。
const List<double> kPlaybackRateOptions = <double>[
  0.5,
  0.75,
  1.0,
  1.25,
  1.5,
  2.0,
  2.5,
  3.0,
  4.0,
  5.0,
  6.0,
];

/// 可选的默认清晰度档位；空串代表「自动」。
const List<String> kPlaybackDefinitionOptions = <String>[
  '',
  '1080p',
  '720p',
  '540p',
];

/// 档位在设置页上的显示文案。
String playbackDefinitionLabel(String definition) {
  return definition.isEmpty ? '自动' : definition;
}

/// 启动时恢复上次的播放偏好（在 runApp 前调用）。
///
/// SharedPreferences 不可用（widget 测试 / 插件未注册）时降级为默认值，
/// 接口行为一致。
Future<void> loadPlaybackPrefs() async {
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final double? rate = prefs.getDouble(_kRateKey);
    windowsPreloadEnabled = prefs.getBool(_windowsPreloadKey) ?? true;
    autoPlayNotifier.value = prefs.getBool(_kAutoPlayKey) ?? true;
    preferredDefinitionNotifier.value =
        prefs.getString(_kDefinitionKey) ?? '';
    portraitControlsModeNotifier.value = portraitControlsModeFromName(
      prefs.getString(_kPortraitControlsKey),
    );
    final Object? surfaceCompat = prefs.get(_kSurfaceCompatKey);
    if (surfaceCompat is bool) {
      _surfaceTextureCompatConfigured = true;
      surfaceTextureCompatNotifier.value = surfaceCompat;
    } else {
      // 没存过（或存的是脏值）：不算用户选过，允许名单探测自动开启。
      _surfaceTextureCompatConfigured = false;
      surfaceTextureCompatNotifier.value = false;
    }
    if (rate != null && rate > 0) {
      playbackRateNotifier.value = rate;
    }
    if (superResolutionSupported) {
      final SuperResolutionMode mode = SuperResolutionMode.fromStorage(
        prefs.getString(_kSrModeKey),
      );
      final bool modeAvailable =
          mode == SuperResolutionMode.off ||
          superResolutionModeSupportedForPlatform(defaultTargetPlatform, mode);
      superResolutionModeNotifier.value = modeAvailable
          ? mode.storageValue
          : SuperResolutionMode.off.storageValue;
      superResolutionTierNotifier.value = SuperResolutionTier.fromStorage(
        prefs.getString(_kSrTierKey),
      ).storageValue;
    } else {
      superResolutionModeNotifier.value = 'off';
      superResolutionTierNotifier.value = 'performance';
    }
  } catch (_) {
    playbackRateNotifier.value = kDefaultPlaybackRate;
    autoPlayNotifier.value = true;
    preferredDefinitionNotifier.value = '';
    portraitControlsModeNotifier.value = kDefaultPortraitControlsMode;
    _surfaceTextureCompatConfigured = false;
    surfaceTextureCompatNotifier.value = false;
    superResolutionModeNotifier.value = 'off';
    superResolutionTierNotifier.value = 'performance';
  }
}

/// 记住超分模式选择（仅支持超分的平台消费）。
Future<void> saveSuperResolutionMode(String mode) async {
  final SuperResolutionMode parsed = SuperResolutionMode.fromStorage(mode);
  final bool available =
      superResolutionSupported &&
      (parsed == SuperResolutionMode.off ||
          superResolutionModeSupportedForPlatform(
            defaultTargetPlatform,
            parsed,
          ));
  if (!available) {
    superResolutionModeNotifier.value = 'off';
    return;
  }
  superResolutionModeNotifier.value = parsed.storageValue;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSrModeKey, parsed.storageValue);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 记住超分档位（performance / quality）。
Future<void> saveSuperResolutionTier(String tier) async {
  if (!superResolutionSupported) {
    superResolutionTierNotifier.value = 'performance';
    return;
  }
  final SuperResolutionTier parsed = SuperResolutionTier.fromStorage(tier);
  superResolutionTierNotifier.value = parsed.storageValue;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSrTierKey, parsed.storageValue);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 记住用户新选的倍速：更新全局状态并落盘，失败只影响下次启动的恢复。
Future<void> savePlaybackRate(double rate) async {
  if (rate <= 0) {
    return;
  }
  playbackRateNotifier.value = rate;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kRateKey, rate);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 记住自动连播开关。
Future<void> saveAutoPlay(bool enabled) async {
  autoPlayNotifier.value = enabled;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoPlayKey, enabled);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 记住竖屏单击行为；落盘失败仍沿用本次选择。
Future<void> savePortraitControlsMode(PortraitControlsMode mode) async {
  portraitControlsModeNotifier.value = mode;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPortraitControlsKey, mode.name);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 记住默认清晰度；空串表示自动。
Future<void> savePreferredDefinition(String definition) async {
  preferredDefinitionNotifier.value = definition;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDefinitionKey, definition);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 记住视频兼容输出选择（issue #150）：手动选过即作准，
/// 落盘失败时内存值仍生效，仅下次启动回落默认。
Future<void> saveSurfaceTextureCompat(bool enabled) async {
  surfaceTextureCompatNotifier.value = enabled;
  _surfaceTextureCompatConfigured = true;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kSurfaceCompatKey, enabled);
  } catch (_) {
    // 落盘失败不影响本次播放。
  }
}

/// 名单设备首次自动开启视频兼容输出（issue #150）。
///
/// 用户从未手动选过、且原生探测命中名单机型时才自动开启，
/// 与「电视遥控模式」的自动开启同一先例：手动选择永远优先，
/// 普通设备不写任何偏好。探测函数可注入以便单测。
Future<void> autoEnableSurfaceTextureCompatIfNeeded({
  Future<bool> Function()? knownDeviceDetector,
}) async {
  if (_surfaceTextureCompatConfigured) {
    return;
  }
  final Future<bool> Function() detect =
      knownDeviceDetector ?? detectSurfaceCompatDevice;
  if (await detect()) {
    await saveSurfaceTextureCompat(true);
  }
}
