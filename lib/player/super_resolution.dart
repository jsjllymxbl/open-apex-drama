import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 指定平台可用的超分模式（含硬件 VPP 与 GLSL 着色器）。
/// 未来按平台限制着色器可用性只改这里。
Set<SuperResolutionMode> superResolutionModesForPlatform(
  TargetPlatform platform,
) => platform == TargetPlatform.windows
    ? const <SuperResolutionMode>{
        SuperResolutionMode.rtxVsr,
        SuperResolutionMode.intelVsr,
        SuperResolutionMode.artCnn,
        SuperResolutionMode.anime4k,
        SuperResolutionMode.fsrcnn,
      }
    : const <SuperResolutionMode>{};

/// 需要后台预编译的着色器模式白名单；未来新增需要后台预编译的着色器只改这里。
const Set<SuperResolutionMode> _backgroundCompileShaderModes =
    <SuperResolutionMode>{SuperResolutionMode.artCnn};

/// 指定平台需要后台预编译的着色器模式白名单（平台可用模式 ∩ 后台预编译白名单）。
Set<SuperResolutionMode> superResolutionBackgroundCompileModesForPlatform(
  TargetPlatform platform,
) {
  final Set<SuperResolutionMode> available = superResolutionModesForPlatform(
    platform,
  );
  return available.intersection(_backgroundCompileShaderModes);
}

/// 指定平台是否启用实时超分辨率。
bool superResolutionSupportedForPlatform(TargetPlatform platform) =>
    superResolutionModesForPlatform(platform).isNotEmpty;

/// 指定平台是否支持某个超分模式。
bool superResolutionModeSupportedForPlatform(
  TargetPlatform platform,
  SuperResolutionMode mode,
) =>
    mode == SuperResolutionMode.off ||
    superResolutionModesForPlatform(platform).contains(mode);

/// 指定平台是否对某个着色器模式启用后台预编译。
bool superResolutionBackgroundCompileSupportedForPlatform(
  TargetPlatform platform,
  SuperResolutionMode mode,
) => superResolutionBackgroundCompileModesForPlatform(platform).contains(mode);

/// 当前平台是否启用实时超分辨率。
bool get superResolutionSupported =>
    superResolutionSupportedForPlatform(defaultTargetPlatform);

/// 当前平台需要后台预编译的着色器模式白名单。
Set<SuperResolutionMode> get superResolutionBackgroundCompileModes =>
    superResolutionBackgroundCompileModesForPlatform(defaultTargetPlatform);

/// 当前平台是否对指定着色器模式启用后台预编译。
bool superResolutionBackgroundCompileSupported(SuperResolutionMode mode) =>
    superResolutionBackgroundCompileModes.contains(mode);

/// 当前平台是否存在需要后台预编译的着色器（平台级门禁）。
bool get superResolutionBackgroundCompileAvailable =>
    superResolutionBackgroundCompileModes.isNotEmpty;

/// Windows 实时超分辨率模式。落盘使用 [storageValue] 稳定字符串，默认 [off]。
enum SuperResolutionMode {
  off('off'),
  rtxVsr('rtx_vsr'),
  intelVsr('intel_vsr'),
  artCnn('art_cnn'),
  anime4k('anime4k'),
  fsrcnn('fsrcnn');

  const SuperResolutionMode(this.storageValue);

  final String storageValue;

  static SuperResolutionMode fromStorage(String? value) {
    for (final SuperResolutionMode mode in values) {
      if (mode.storageValue == value) return mode;
    }
    return SuperResolutionMode.off;
  }

  String get label {
    switch (this) {
      case SuperResolutionMode.off:
        return '关闭';
      case SuperResolutionMode.rtxVsr:
        return 'RTX VSR';
      case SuperResolutionMode.intelVsr:
        return 'Intel VSR';
      case SuperResolutionMode.artCnn:
        return 'ArtCNN';
      case SuperResolutionMode.anime4k:
        return 'Anime4K';
      case SuperResolutionMode.fsrcnn:
        return 'FSRCNN';
    }
  }

  String get cardSubtitle {
    switch (this) {
      case SuperResolutionMode.off:
        return '原始画质';
      case SuperResolutionMode.rtxVsr:
        return '硬件超分 · N卡';
      case SuperResolutionMode.intelVsr:
        return '硬件超分 · Intel';
      case SuperResolutionMode.artCnn:
        return '还原风格 · 3D/真人';
      case SuperResolutionMode.anime4k:
        return '二次元 / 动画';
      case SuperResolutionMode.fsrcnn:
        return '真人 / 降噪';
    }
  }

  String get description {
    switch (this) {
      case SuperResolutionMode.off:
        return '关闭超分辨率，保持原始画质。';
      case SuperResolutionMode.rtxVsr:
        return 'NVIDIA 显卡专用超分辨率，需要 RTX 显卡和较新驱动；显卡或驱动不支持时会回退 D3D11 标准缩放，滤镜无法启用时会自动回退普通播放。';
      case SuperResolutionMode.intelVsr:
        return 'Intel 显卡专用超分辨率，需要支持 VSR 的 Intel 显卡和较新驱动；显卡或驱动不支持时会回退 D3D11 标准缩放，滤镜无法启用时会自动回退普通播放。';
      case SuperResolutionMode.artCnn:
        return '偏还原风格的 AI 超分辨率，适合 3D/真人画面；首次使用加载较慢，会在后台编译，期间可继续播放或切换其他选项，完成后自动应用；后台编译失败时会保持当前模式。';
      case SuperResolutionMode.anime4k:
        return '适合二次元/动画的超分辨率，能减少压缩噪点、让线条更清晰；无法启用时会自动回退普通播放。';
      case SuperResolutionMode.fsrcnn:
        return '适合真人画面的超分辨率，能减少低码率带来的噪点并放大画面；无法启用时会自动回退普通播放。';
    }
  }

  bool get isHardware =>
      this == SuperResolutionMode.rtxVsr ||
      this == SuperResolutionMode.intelVsr;

  bool get isGlsl =>
      this == SuperResolutionMode.artCnn ||
      this == SuperResolutionMode.anime4k ||
      this == SuperResolutionMode.fsrcnn;
}

enum SuperResolutionTier {
  performance('performance', '性能'),
  quality('quality', '画质');

  const SuperResolutionTier(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static SuperResolutionTier fromStorage(String? value) {
    for (final SuperResolutionTier tier in values) {
      if (tier.storageValue == value) return tier;
    }
    return SuperResolutionTier.performance;
  }
}

/// 不强制 `format` 以保留原始位深；驱动不支持 AI 扩展时 mpv 内部继续按 standard 缩放。
String? buildD3d11VppFilter(
  SuperResolutionMode mode,
  SuperResolutionTier tier,
) {
  final String scale = tier == SuperResolutionTier.performance ? '1.5' : '2';
  switch (mode) {
    case SuperResolutionMode.rtxVsr:
      return 'd3d11vpp=scale=$scale:scaling-mode=nvidia';
    case SuperResolutionMode.intelVsr:
      return 'd3d11vpp=scale=$scale:scaling-mode=intel';
    default:
      return null;
  }
}

/// Anime4K 使用经典 `gl_video` 的 fragment 版本，且不含依赖 `NATIVE` 纹理的
/// `AutoDownscalePre`（FBO 设为 2× 源尺寸后单个 Upscale 即可到达 2×）。
List<String> shaderAssetNamesFor(
  SuperResolutionMode mode,
  SuperResolutionTier tier,
) {
  switch (mode) {
    case SuperResolutionMode.artCnn:
      return <String>[
        tier == SuperResolutionTier.performance
            ? 'ArtCNN_C4F16.glsl'
            : 'ArtCNN_C4F32.glsl',
      ];
    case SuperResolutionMode.anime4k:
      return tier == SuperResolutionTier.performance
          ? const <String>[
              'Anime4K_Clamp_Highlights.glsl',
              'Anime4K_Restore_CNN_M.glsl',
              'Anime4K_Upscale_CNN_x2_S.glsl',
            ]
          : const <String>[
              'Anime4K_Clamp_Highlights.glsl',
              'Anime4K_Restore_CNN_VL.glsl',
              'Anime4K_Upscale_CNN_x2_VL.glsl',
            ];
    case SuperResolutionMode.fsrcnn:
      // 性能档用 igv Release 1.1 的 8 通道 2× 模型；画质档用 16 通道 2× 模型。
      return <String>[
        tier == SuperResolutionTier.performance
            ? 'FSRCNNX_x2_8-0-4-1.glsl'
            : 'FSRCNNX_x2_16-0-4-1_distort.glsl',
      ];
    default:
      return const <String>[];
  }
}

/// GLSL 目标纹理尺寸：等比 2× 源尺寸（长边封顶 [maxDimension]、取偶数），
/// 使 `OUTPUT/LUMA` 达 2.0 满足 2× 模型的 `WHEN` 阈值。源已足够大时返回 null。
({int width, int height})? superResolutionTextureSize(
  int? sourceWidth,
  int? sourceHeight, {
  int maxDimension = 3840,
  int rotate = 0,
}) {
  if (rotate % 180 == 90) {
    final int? swap = sourceWidth;
    sourceWidth = sourceHeight;
    sourceHeight = swap;
  }
  if (sourceWidth == null ||
      sourceHeight == null ||
      sourceWidth <= 0 ||
      sourceHeight <= 0 ||
      maxDimension <= 0) {
    return null;
  }
  final double longest = math.max(sourceWidth, sourceHeight).toDouble();
  final double scale = math.min(2.0, maxDimension / longest);
  if (scale < 1.45) return null;
  final int w = (sourceWidth * scale / 2).floor() * 2;
  final int h = (sourceHeight * scale / 2).floor() * 2;
  if (w < sourceWidth * 1.41 || h < sourceHeight * 1.41) return null;
  return (width: w, height: h);
}

/// mpv `OPT_PATHLIST` 在 Windows 上用分号分隔绝对路径。
String buildWindowsShaderList(String directory, List<String> names) {
  final String cleanDir = directory.replaceAll(RegExp(r'[\\/]+$'), '');
  return names.map((String name) => '$cleanDir\\$name').join(';');
}

/// libmpv 只读磁盘路径：按需把所选 GLSL 落到应用支持目录，内容一致则跳过。
Future<String> prepareSuperResolutionShaders(List<String> assetNames) async {
  if (!superResolutionSupported) return '';
  final Directory support = await getApplicationSupportDirectory();
  final Directory target = Directory(
    '${support.path}${Platform.pathSeparator}SR_shaders',
  );
  if (!await target.exists()) {
    await target.create(recursive: true);
  }
  for (final String name in assetNames) {
    if (name.isEmpty || name.contains('/') || name.contains('\\')) {
      throw StateError('非法的着色器文件名');
    }
    final ByteData data = await rootBundle.load('assets/shaders/$name');
    final Uint8List bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final File file = File('${target.path}${Platform.pathSeparator}$name');
    if (await file.exists() && listEquals(await file.readAsBytes(), bytes)) {
      continue;
    }
    await file.writeAsBytes(bytes, flush: true);
  }
  return target.path;
}
