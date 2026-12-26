import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import 'shader_precompile.dart';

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

/// 持久化 GPU 着色器字节码缓存目录（用户可写，跨 Player 实例与重启复用）。
Future<String> prepareShaderCacheDirectory() async {
  if (!superResolutionSupported) return '';
  final Directory support = await getApplicationSupportDirectory();
  final Directory dir = Directory(
    '${support.path}${Platform.pathSeparator}SR_shaders'
    '${Platform.pathSeparator}cache',
  );
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return dir.path.replaceAll('\\', '/');
}

/// 按模式/档位隔离的着色器缓存目录；不同模式/档位互不共享缓存文件。
String shaderCacheDirectoryFor(
  String baseDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
) {
  String normalized = baseDir.trim().replaceAll('\\', '/');
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  if (normalized.isEmpty) return '';
  return '$normalized/${mode.storageValue}/${tier.storageValue}';
}

/// 判断持久化 GPU 着色器字节码缓存是否已有当前模式/档位/着色器内容的有效产物。
typedef ShaderCacheWarmChecker = Future<bool> Function(
  String cacheDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  List<String> names,
  String shaderDirectory, {
  int? width,
  int? height,
  String? hwdec,
});

/// 编译成功后记录当前模式/档位/着色器内容对应的缓存文件清单。
typedef ShaderCacheWarmMarker = Future<void> Function(
  String cacheDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  List<String> names,
  String shaderDirectory, {
  int? width,
  int? height,
  String? hwdec,
  Set<String>? previousCacheFiles,
});

/// 应用失败/运行期回退时删除对应缓存标记，避免下次误判 warm。
typedef ShaderCacheWarmMarkerRemover = Future<void> Function(
  String cacheDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  List<String> names,
  String shaderDirectory, {
  int? width,
  int? height,
  String? hwdec,
});

const String _mpvShaderCacheHeader = 'mpv shader cache v1\n';

Future<String?> _shaderSetFingerprint(
  List<String> names,
  String shaderDirectory,
) async {
  try {
    final BytesBuilder bytes = BytesBuilder(copy: false);
    bytes.add(utf8.encode('v2\n'));
    for (final String name in names) {
      if (name.isEmpty || name.contains('/') || name.contains('\\')) {
        return null;
      }
      final File file = File('$shaderDirectory${Platform.pathSeparator}$name');
      if (!await file.exists()) return null;
      bytes.add(utf8.encode('$name\n'));
      bytes.add(await file.readAsBytes());
      bytes.addByte(0);
    }
    return sha256.convert(bytes.takeBytes()).toString();
  } catch (_) {
    return null;
  }
}

const int _shaderCacheReadySchema = 1;
const String _shaderCacheRenderer = 'd3d11';

String _sanitizeMarkerPart(String value) =>
    value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

String _warmMarkerSizeKey(int? width, int? height) =>
    '${width ?? 0}x${height ?? 0}';

String _warmMarkerHwdecKey(String? hwdec) => hwdec ?? '';

bool _isSafeCacheFileName(String name) =>
    name.isNotEmpty &&
    !name.contains('/') &&
    !name.contains('\\') &&
    !name.contains('..');

String _warmMarkerFileName(
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  String fingerprint, {
  int? width,
  int? height,
  String? hwdec,
}) {
  final String size = _warmMarkerSizeKey(width, height);
  final String hw = _sanitizeMarkerPart(_warmMarkerHwdecKey(hwdec));
  return 'ready_${mode.storageValue}_${tier.storageValue}_${size}_${hw}_$fingerprint.json';
}

File _warmMarkerFile({
  required String cacheDir,
  required SuperResolutionMode mode,
  required SuperResolutionTier tier,
  required String fingerprint,
  int? width,
  int? height,
  String? hwdec,
}) {
  final Directory dir = Directory(
    cacheDir.replaceAll('/', Platform.pathSeparator),
  );
  return File(
    '${dir.path}${Platform.pathSeparator}'
    '${_warmMarkerFileName(mode, tier, fingerprint, width: width, height: height, hwdec: hwdec)}',
  );
}

Future<bool> _hasMpvShaderCacheHeader(File file) async {
  try {
    if (await file.length() < _mpvShaderCacheHeader.length) return false;
    final RandomAccessFile raf = await file.open();
    try {
      final List<int> bytes = await raf.read(_mpvShaderCacheHeader.length);
      return utf8.decode(bytes, allowMalformed: true) == _mpvShaderCacheHeader;
    } finally {
      await raf.close();
    }
  } catch (_) {
    return false;
  }
}

Future<List<String>> _listMpvCacheFiles(Directory cache) async {
  final List<String> cacheFiles = <String>[];
  if (!await cache.exists()) return cacheFiles;
  await for (final FileSystemEntity entity in cache.list()) {
    if (entity is! File) continue;
    final String name = entity.path.split(Platform.pathSeparator).last;
    if (!_isSafeCacheFileName(name)) continue;
    if (!await _hasMpvShaderCacheHeader(entity)) continue;
    cacheFiles.add(name);
  }
  cacheFiles.sort();
  return cacheFiles;
}

Future<bool> defaultShaderCacheWarmChecker(
  String cacheDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  List<String> names,
  String shaderDirectory, {
  int? width,
  int? height,
  String? hwdec,
}) async {
  try {
    if (cacheDir.trim().isEmpty) return false;
    final String? fingerprint = await _shaderSetFingerprint(
      names,
      shaderDirectory,
    );
    if (fingerprint == null) return false;
    final File marker = _warmMarkerFile(
      cacheDir: cacheDir,
      mode: mode,
      tier: tier,
      fingerprint: fingerprint,
      width: width,
      height: height,
      hwdec: hwdec,
    );
    if (!await marker.exists()) return false;
    final Object? decoded = jsonDecode(await marker.readAsString());
    if (decoded is! Map<String, dynamic>) return false;
    if (decoded['schema'] != _shaderCacheReadySchema) return false;
    if (decoded['mode'] != mode.storageValue) return false;
    if (decoded['tier'] != tier.storageValue) return false;
    if (decoded['fingerprint'] != fingerprint) return false;
    if (decoded['width'] != (width ?? 0)) return false;
    if (decoded['height'] != (height ?? 0)) return false;
    if (decoded['hwdec'] != (hwdec ?? '')) return false;
    if (decoded['renderer'] != _shaderCacheRenderer) return false;
    if (decoded['cacheHeader'] != _mpvShaderCacheHeader.trim()) return false;
    final Object? files = decoded['files'];
    if (files is! List || files.isEmpty) return false;
    final Directory cache = Directory(
      cacheDir.replaceAll('/', Platform.pathSeparator),
    );
    for (final Object? item in files) {
      if (item is! String || !_isSafeCacheFileName(item)) return false;
      final File file = File('${cache.path}${Platform.pathSeparator}$item');
      if (!await file.exists() || !await _hasMpvShaderCacheHeader(file)) {
        return false;
      }
    }
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> defaultShaderCacheWarmMarker(
  String cacheDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  List<String> names,
  String shaderDirectory, {
  int? width,
  int? height,
  String? hwdec,
  Set<String>? previousCacheFiles,
}) async {
  try {
    if (cacheDir.trim().isEmpty) return;
    final String? fingerprint = await _shaderSetFingerprint(
      names,
      shaderDirectory,
    );
    if (fingerprint == null) return;
    final Directory cache = Directory(
      cacheDir.replaceAll('/', Platform.pathSeparator),
    );
    if (!await cache.exists()) return;
    final List<String> allCacheFiles = await _listMpvCacheFiles(cache);
    final List<String> cacheFiles = previousCacheFiles == null
        ? allCacheFiles
        : allCacheFiles
              .where((String name) => !previousCacheFiles.contains(name))
              .toList();
    if (cacheFiles.isEmpty) return;
    cacheFiles.sort();
    final File marker = _warmMarkerFile(
      cacheDir: cacheDir,
      mode: mode,
      tier: tier,
      fingerprint: fingerprint,
      width: width,
      height: height,
      hwdec: hwdec,
    );
    final Map<String, Object?> payload = <String, Object?>{
      'schema': _shaderCacheReadySchema,
      'mode': mode.storageValue,
      'tier': tier.storageValue,
      'fingerprint': fingerprint,
      'width': width ?? 0,
      'height': height ?? 0,
      'hwdec': hwdec ?? '',
      'renderer': _shaderCacheRenderer,
      'cacheHeader': _mpvShaderCacheHeader.trim(),
      'files': cacheFiles,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    };
    final File temp = File('${marker.path}.tmp');
    await temp.writeAsString(jsonEncode(payload), flush: true);
    if (await marker.exists()) await marker.delete();
    await temp.rename(marker.path);
  } catch (_) {
    // 标记写入失败只会让下次按冷缓存处理，不影响本次超分。
  }
}

Future<void> defaultShaderCacheWarmMarkerRemover(
  String cacheDir,
  SuperResolutionMode mode,
  SuperResolutionTier tier,
  List<String> names,
  String shaderDirectory, {
  int? width,
  int? height,
  String? hwdec,
}) async {
  try {
    if (cacheDir.trim().isEmpty) return;
    final String? fingerprint = await _shaderSetFingerprint(
      names,
      shaderDirectory,
    );
    if (fingerprint == null) return;
    final File marker = _warmMarkerFile(
      cacheDir: cacheDir,
      mode: mode,
      tier: tier,
      fingerprint: fingerprint,
      width: width,
      height: height,
      hwdec: hwdec,
    );
    if (await marker.exists()) await marker.delete();
  } catch (_) {
    // 删除失败只会让下次多走一次冷缓存，不影响本次回退。
  }
}

abstract class SuperResolutionMpvBridge {
  Future<void> waitReady();
  Future<void> command(List<String> args);
  Future<String> getProperty(String property);
  Future<void> setProperty(String property, String value);
}

class _NativeSuperResolutionBridge implements SuperResolutionMpvBridge {
  _NativeSuperResolutionBridge(this._native);

  final NativePlayer _native;

  @override
  Future<void> waitReady() async {
    await _native.waitForPlayerInitialization;
    await _native.waitForVideoControllerInitializationIfAttached;
  }

  @override
  Future<void> command(List<String> args) => _native.command(args);

  @override
  Future<String> getProperty(String property) => _native.getProperty(property);

  @override
  Future<void> setProperty(String property, String value) =>
      _native.setProperty(property, value);
}

typedef SuperResolutionBridgeFactory = SuperResolutionMpvBridge? Function(
  Player player,
);
typedef ShaderFilePreparer = Future<String> Function(List<String> names);
typedef ShaderCacheDirProvider = Future<String> Function();
typedef TextureSizeSetter = Future<void> Function(
  VideoController? controller,
  int? width,
  int? height,
);

Future<void> _defaultTextureSizeSetter(
  VideoController? controller,
  int? width,
  int? height,
) => controller?.setSize(width: width, height: height) ?? Future<void>.value();

SuperResolutionMpvBridge? _defaultBridgeFactory(Player player) {
  if (!superResolutionSupported) return null;
  final platform = player.platform;
  if (platform is! NativePlayer) return null;
  return _NativeSuperResolutionBridge(platform);
}

/// 绑定当前主播放器的超分运行时。所有 mpv 命令与纹理尺寸变更在同一串行队列内
/// 执行，generation 令牌取消过期任务；`@apex_sr` 标签只管理本功能的滤镜，
/// 不修改 `vo` / `hwdec`。
///
/// 需要后台预编译的着色器（ArtCNN）冷缓存时不在主渲染线程下发着色器，而是由后台 isolate
/// 调用 [ShaderPrecompileBackend] 编译并写入 mpv 着色器缓存；主播放器只加载
/// 缓存，避免 `D3DCompile` 卡住主渲染线程。后台编译不可中断，切换选项/切流/
/// 退页时只作废 generation，旧 isolate 跑完后结果丢弃。
class SuperResolutionRuntime {
  SuperResolutionRuntime({
    SuperResolutionBridgeFactory? bridgeFactory,
    ShaderFilePreparer? shaderPreparer,
    ShaderCacheDirProvider? shaderCacheDirProvider,
    ShaderCacheWarmChecker? shaderCacheWarmChecker,
    ShaderCacheWarmMarker? shaderCacheWarmMarker,
    ShaderCacheWarmMarkerRemover? shaderCacheWarmMarkerRemover,
    TextureSizeSetter? textureSizeSetter,
    ShaderPrecompileBackend? precompileBackend,
    String hwdec = 'auto',
    String libmpvPath = 'libmpv-2.dll',
    Duration? backgroundCompileTimeout,
    this.onFallback,
    this.onBackgroundCompileStateChanged,
    this.onBackgroundCompileFailed,
  }) : _supported = superResolutionSupported,
       _backgroundCompileModes = superResolutionBackgroundCompileModesForPlatform(
         defaultTargetPlatform,
       ),
       _bridgeFactory = bridgeFactory ?? _defaultBridgeFactory,
       _shaderPreparer = shaderPreparer ?? prepareSuperResolutionShaders,
       _shaderCacheDirProvider =
           shaderCacheDirProvider ?? prepareShaderCacheDirectory,
       _shaderCacheWarmChecker =
           shaderCacheWarmChecker ?? defaultShaderCacheWarmChecker,
       _shaderCacheWarmMarker =
           shaderCacheWarmMarker ?? defaultShaderCacheWarmMarker,
       _shaderCacheWarmMarkerRemover =
           shaderCacheWarmMarkerRemover ?? defaultShaderCacheWarmMarkerRemover,
       _textureSizeSetter = textureSizeSetter ?? _defaultTextureSizeSetter,
       _hwdecOption = hwdec,
       _libmpvPathOption = libmpvPath,
       _backgroundCompileTimeoutOverride = backgroundCompileTimeout,
       _precompileController = ShaderPrecompileController(
         backend: precompileBackend ?? defaultShaderPrecompileBackend,
       );

  final bool _supported;
  final Set<SuperResolutionMode> _backgroundCompileModes;
  final SuperResolutionBridgeFactory _bridgeFactory;
  final ShaderFilePreparer _shaderPreparer;
  final ShaderCacheDirProvider _shaderCacheDirProvider;
  final ShaderCacheWarmChecker _shaderCacheWarmChecker;
  final ShaderCacheWarmMarker _shaderCacheWarmMarker;
  final ShaderCacheWarmMarkerRemover _shaderCacheWarmMarkerRemover;
  final TextureSizeSetter _textureSizeSetter;
  final String _hwdecOption;
  final String _libmpvPathOption;
  final Duration? _backgroundCompileTimeoutOverride;
  final ShaderPrecompileController _precompileController;

  /// 自动回退并清理完成后回调（参数为展示给用户的提示文案）。
  final void Function(String message)? onFallback;

  /// 后台编译状态变化回调（参数为正在后台编译的着色器名称，null 表示结束），
  /// 供播放页显示非阻塞提示。
  final void Function(String? shaderLabel)? onBackgroundCompileStateChanged;

  /// 后台编译失败/超时回调：保持当前模式并提示，参数为回退后的模式与档位。
  final void Function(
    String message,
    SuperResolutionMode mode,
    SuperResolutionTier tier,
  )?
  onBackgroundCompileFailed;

  static const String _filterLabel = 'apex_sr';

  static final RegExp _shaderErrorPattern = RegExp(
    r'shaderc|d3dcompile|spirv|glsl|user_shader|shader.*(fail|error|compile)',
    caseSensitive: false,
  );

  Player? _player;
  VideoController? _videoController;
  StreamSubscription<PlayerLog>? _logSub;
  StreamSubscription<VideoParams>? _videoParamsSub;
  StreamSubscription<VideoParams>? _pendingApplySub;
  ({int width, int height})? _lastTextureSize;
  SuperResolutionMode _appliedMode = SuperResolutionMode.off;
  SuperResolutionTier _appliedTier = SuperResolutionTier.performance;
  SuperResolutionMode _requestedMode = SuperResolutionMode.off;
  SuperResolutionTier _requestedTier = SuperResolutionTier.performance;
  bool _textureOverridden = false;
  bool _disposed = false;
  int _generation = 0;
  Future<void> _queue = Future<void>.value();
  bool _pausedForBackgroundCompile = false;
  Player? _backgroundCompilePausedPlayer;
  String? _backgroundCompilingShader;
  bool _logFallbackSuppressed = false;
  bool _backgroundCompileCanceled = false;
  bool _backgroundCompileInFlight = false;
  String _media = '';
  Map<String, String> _headers = const <String, String>{};
  Map<String, String> _extraOptions = const <String, String>{};
  _PendingBackgroundCompile? _pendingBackgroundCompile;
  _GlslMarkerContext? _appliedGlslMarkerContext;

  bool _shouldBackgroundCompile(SuperResolutionMode mode) =>
      _backgroundCompileModes.contains(mode);

  void _setBackgroundCompiling(String? shader) {
    if (_backgroundCompileModes.isEmpty) return;
    if (_backgroundCompilingShader == shader) return;
    _backgroundCompilingShader = shader;
    onBackgroundCompileStateChanged?.call(shader);
  }

  bool _ownsBackgroundCompilePause(Player player) =>
      _pausedForBackgroundCompile &&
      identical(_backgroundCompilePausedPlayer, player);

  /// 指定播放器是否因后台编译被自动暂停（仍持有自动恢复所有权）。
  bool isPausedForBackgroundCompile(Player player) =>
      _ownsBackgroundCompilePause(player);

  void _invalidateBackgroundCompile() {
    _precompileController.invalidate();
    _pendingBackgroundCompile = null;
    _backgroundCompileInFlight = false;
    _setBackgroundCompiling(null);
  }

  /// 取消当前后台编译并丢弃结果（不等待旧 isolate 结束）。
  ///
  /// 用于切流/重建前：同时压住旧管线的迟到错误日志，直到下一次 apply 接管。
  void cancelBackgroundCompile() {
    if (_disposed || !_supported) return;
    final bool hadBackgroundCompile =
        _backgroundCompileInFlight ||
        _backgroundCompilingShader != null ||
        _pendingBackgroundCompile != null;
    _generation++;
    unawaited(_pendingApplySub?.cancel());
    _pendingApplySub = null;
    _invalidateBackgroundCompile();
    _releaseBackgroundCompilePause();
    _backgroundCompileCanceled = hadBackgroundCompile;
    _logFallbackSuppressed = true;
  }

  void _releaseBackgroundCompilePause() {
    _pausedForBackgroundCompile = false;
    _backgroundCompilePausedPlayer = null;
  }

  Future<void> _resumeBackgroundCompilePause() async {
    if (!_pausedForBackgroundCompile) return;
    final Player? player = _backgroundCompilePausedPlayer;
    _releaseBackgroundCompilePause();
    if (player == null || _disposed) return;
    if (player.platform?.disposeRequested.isCompleted == true) return;
    try {
      await player.play();
    } catch (_) {}
  }

  Future<void> _takeBackgroundCompilePause(Player player, int gen) async {
    if (_ownsBackgroundCompilePause(player)) return;
    _pausedForBackgroundCompile = true;
    _backgroundCompilePausedPlayer = player;
    try {
      await player.pause();
    } catch (_) {
      if (identical(_backgroundCompilePausedPlayer, player)) {
        _releaseBackgroundCompilePause();
      }
      return;
    }
    if (_disposed || gen != _generation) {
      if (identical(_backgroundCompilePausedPlayer, player)) {
        _releaseBackgroundCompilePause();
      }
      return;
    }
    if (!_ownsBackgroundCompilePause(player) && !player.state.playing) {
      try {
        await player.play();
      } catch (_) {}
    }
  }

  /// 后台编译自动暂停期间由播放页统一走此入口起播，避免 `_boot` / 预加载提升
  /// 的 `play()` 覆盖 runtime 的暂停所有权。
  Future<void> playUnlessBackgroundCompilePaused(Player player) async {
    if (_disposed) return;
    if (_ownsBackgroundCompilePause(player)) return;
    await player.play();
  }

  /// 用户在后台编译自动暂停期间点击播放/继续播放：立即恢复当前模式播放，
  /// 放弃自动恢复所有权；后台编译继续，完成后只下发 ArtCNN，不再暂停。
  Future<void> continuePlaybackDuringBackgroundCompile(Player player) async {
    if (_disposed) return;
    if (_ownsBackgroundCompilePause(player)) {
      relinquishBackgroundCompilePause(player);
    }
    await resumeAfterBackgroundCompileCancel(player);
    await player.play();
  }

  /// 取消后台编译后恢复播放时调用：解除日志回退抑制；若取消时确有后台编译
  /// 在跑，则按当前请求模式/档位重新接管，避免冷缓存编译被投屏/老板键吞掉。
  Future<void> resumeAfterBackgroundCompileCancel(
    Player player, {
    bool reapply = true,
    bool keepCanceled = false,
  }) async {
    if (_disposed || !identical(_player, player)) return;
    _logFallbackSuppressed = false;
    if (!_backgroundCompileCanceled) return;
    if (!reapply) {
      if (!keepCanceled) _backgroundCompileCanceled = false;
      return;
    }
    _backgroundCompileCanceled = false;
    final SuperResolutionMode mode = _requestedMode;
    final SuperResolutionTier tier = _requestedTier;
    if (mode == SuperResolutionMode.off) return;
    await apply(
      player: player,
      videoController: _videoController,
      mode: mode,
      tier: tier,
      expectPlaying: player.state.playing,
      allowAutoPause: false,
    );
  }

  /// 用户手动暂停时放弃自动恢复，避免编译完成后又自动起播。
  void relinquishBackgroundCompilePause(Player player) {
    if (_ownsBackgroundCompilePause(player)) {
      _releaseBackgroundCompilePause();
    }
  }

  /// 播放页/当前流上下文提供后台编译所需的媒体地址、请求头与 mpv 选项。
  void setMediaContext({
    required String media,
    Map<String, String> headers = const <String, String>{},
    Map<String, String> extraOptions = const <String, String>{},
  }) {
    _media = media;
    _headers = Map<String, String>.unmodifiable(headers);
    _extraOptions = Map<String, String>.unmodifiable(extraOptions);
    final _PendingBackgroundCompile? pending = _pendingBackgroundCompile;
    if (pending == null) return;
    _pendingBackgroundCompile = null;
    if (_disposed || pending.gen != _generation) return;
    unawaited(
      _startBackgroundCompile(
        player: pending.player,
        mode: pending.mode,
        tier: pending.tier,
        names: pending.names,
        directory: pending.directory,
        cacheDir: pending.cacheDir,
        targetSize: pending.targetSize,
        gen: pending.gen,
        expectPlaying: pending.allowAutoPause
            ? pending.player.state.playing
            : pending.expectPlaying,
        allowAutoPause: pending.allowAutoPause,
        previousCacheFiles: pending.previousCacheFiles,
      ),
    );
  }

  /// 绑定当前主播放器。首次挂载发生在 `player.open` 之前，GLSL 需等首个有效
  /// `videoParams` 到达后再下发，否则算不出 2× FBO 尺寸，放大 pass 的 `WHEN`
  /// 条件不会触发；已有尺寸或硬件 VPP 模式立即下发。
  void attachPlayer(
    Player player,
    VideoController? videoController, {
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    bool? expectPlaying,
    bool allowAutoPause = true,
  }) {
    if (_disposed || !_supported) return;
    _generation++;
    _invalidateBackgroundCompile();
    _releaseBackgroundCompilePause();
    _logFallbackSuppressed = false;
    _backgroundCompileCanceled = false;
    final int attachGen = _generation;
    unawaited(_logSub?.cancel());
    unawaited(_videoParamsSub?.cancel());
    unawaited(_pendingApplySub?.cancel());
    _logSub = null;
    _videoParamsSub = null;
    _pendingApplySub = null;
    _lastTextureSize = null;
    _player = player;
    _videoController = videoController;
    _requestedMode = mode;
    _requestedTier = tier;
    _appliedMode = SuperResolutionMode.off;
    _appliedTier = tier;
    _textureOverridden = false;
    _appliedGlslMarkerContext = null;
    final bool expect = expectPlaying ?? player.state.playing;
    if (_bridgeFactory(player) == null) return;

    _logSub = player.stream.log.listen(
      (PlayerLog event) => _onLog(player, event),
      onError: (_) {},
    );
    _videoParamsSub = player.stream.videoParams.listen((VideoParams p) {
      if (_disposed || !identical(_player, player) || !_appliedMode.isGlsl) {
        return;
      }
      _syncTextureSize(p.dw, p.dh, p.rotate ?? 0);
    });

    if (mode == SuperResolutionMode.off) return;
    final bool hasSizeNow =
        (player.state.videoParams.dw ?? 0) > 0 &&
        (player.state.videoParams.dh ?? 0) > 0;
    if (hasSizeNow || mode.isHardware) {
      unawaited(
        apply(
          player: player,
          videoController: videoController,
          mode: mode,
          tier: tier,
          expectPlaying: allowAutoPause ? player.state.playing : expect,
          allowAutoPause: allowAutoPause,
        ),
      );
      return;
    }

    StreamSubscription<VideoParams>? pending;
    pending = player.stream.videoParams.listen((VideoParams p) {
      final int dw = p.dw ?? 0, dh = p.dh ?? 0;
      if (dw <= 0 || dh <= 0) return;
      unawaited(pending?.cancel());
      if (identical(_pendingApplySub, pending)) _pendingApplySub = null;
      if (_disposed || attachGen != _generation) return;
      unawaited(
        apply(
          player: player,
          videoController: videoController,
          mode: mode,
          tier: tier,
          expectPlaying: allowAutoPause ? player.state.playing : expect,
          allowAutoPause: allowAutoPause,
        ),
      );
    });
    _pendingApplySub = pending;
  }

  /// 同一播放器换集/换流/恢复时重新接管超分管线：清理旧着色器与纹理 override，
  /// 按当前模式/档位重新下发；旧流的后台编译结果立即作废，不等待旧 isolate。
  Future<void> onStreamChanged(
    Player player, {
    bool? expectPlaying,
    bool allowAutoPause = true,
  }) async {
    if (_disposed || !_supported || !identical(_player, player)) return;
    final SuperResolutionMpvBridge? bridge = _bridgeFactory(player);
    if (bridge == null) {
      _releaseBackgroundCompilePause();
      return;
    }
    final SuperResolutionTier tier = _requestedTier;
    final bool expect = expectPlaying ?? player.state.playing;
    final int gen = ++_generation;
    unawaited(_pendingApplySub?.cancel());
    _pendingApplySub = null;
    _invalidateBackgroundCompile();
    _releaseBackgroundCompilePause();
    _logFallbackSuppressed = true;
    _backgroundCompileCanceled = false;
    _appliedMode = SuperResolutionMode.off;
    _appliedTier = tier;
    _appliedGlslMarkerContext = null;
    await _enqueueTask(() async {
      if (_disposed) return false;
      await _cleanMpv(bridge, _videoController);
      return true;
    });
    if (_disposed || !identical(_player, player) || gen != _generation) return;
    final SuperResolutionMode currentMode = _requestedMode;
    final SuperResolutionTier currentTier = _requestedTier;
    if (currentMode == SuperResolutionMode.off) {
      _logFallbackSuppressed = false;
      return;
    }
    await apply(
      player: player,
      videoController: _videoController,
      mode: currentMode,
      tier: currentTier,
      expectPlaying: expect,
      allowAutoPause: allowAutoPause,
    );
  }

  /// 下发模式与档位。被更新选择取代、平台/播放器不支持时返回 false 且不触发
  /// [onFallback]；真实下发失败会先清理回普通播放再触发 [onFallback]。
  Future<bool> apply({
    required Player player,
    VideoController? videoController,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    bool? expectPlaying,
    bool allowAutoPause = true,
  }) {
    if (_disposed || !_supported) return Future<bool>.value(false);
    _requestedMode = mode;
    _requestedTier = tier;
    _backgroundCompileCanceled = false;
    final SuperResolutionMpvBridge? bridge = _bridgeFactory(player);
    if (bridge == null) {
      _releaseBackgroundCompilePause();
      return Future<bool>.value(false);
    }
    unawaited(_pendingApplySub?.cancel());
    _pendingApplySub = null;
    _invalidateBackgroundCompile();
    _logFallbackSuppressed = true;
    final int gen = ++_generation;
    final VideoController? targetController =
        videoController ?? _videoController;
    final bool expect = expectPlaying ?? player.state.playing;
    return _enqueueTask(() async {
      if (_disposed || gen != _generation) return false;
      bool ok = false;
      try {
        ok = await _applySerial(
          bridge,
          player,
          targetController,
          mode,
          tier,
          gen,
          expect,
          allowAutoPause,
        );
      } catch (_) {
        ok = false;
      }
      if (!ok &&
          !_disposed &&
          gen == _generation &&
          mode != SuperResolutionMode.off) {
        // 已处于串行队列内，直接清理，避免再次入队造成自等死锁。
        await _cleanMpv(bridge, targetController);
        if (_disposed || gen != _generation) return false;
        _appliedMode = SuperResolutionMode.off;
        _appliedTier = tier;
        _requestedMode = SuperResolutionMode.off;
        _logFallbackSuppressed = false;
        _backgroundCompileCanceled = false;
        await _resumeBackgroundCompilePause();
        if (_disposed || gen != _generation) return false;
        onFallback?.call('超分辨率开启失败，已回退普通播放');
        return false;
      }
      return ok;
    });
  }

  Future<void> _syncTextureSize(int? dw, int? dh, int rotate) async {
    final ({int width, int height})? size = superResolutionTextureSize(
      dw,
      dh,
      rotate: rotate,
    );
    await _enqueueTask(() async {
      if (_disposed || !_appliedMode.isGlsl) return false;
      if (size == null) {
        if (!_textureOverridden && _lastTextureSize == null) return false;
        await _applyTextureSize(_videoController, null);
        return true;
      }
      if (size == _lastTextureSize) return false;
      await _applyTextureSize(_videoController, size);
      return true;
    });
  }

  Future<void> _applyTextureSize(
    VideoController? controller,
    ({int width, int height})? size,
  ) async {
    if (size != null) {
      await _textureSizeSetter(controller, size.width, size.height);
      _textureOverridden = true;
      _lastTextureSize = size;
    } else if (_textureOverridden || _lastTextureSize != null) {
      await _textureSizeSetter(controller, null, null);
      _textureOverridden = false;
      _lastTextureSize = null;
    }
  }

  /// 串行队列原语：返回的 future 以 false 表示异常或被跳过，绝不向外抛错，
  /// 队列本身也永不出错，保证后续任务可继续执行。
  Future<bool> _enqueueTask(Future<bool> Function() body) {
    final Completer<bool> completer = Completer<bool>();
    _queue = _queue
        .then((_) async {
          bool ok = false;
          try {
            ok = await body();
          } catch (_) {
            ok = false;
          }
          if (!completer.isCompleted) completer.complete(ok);
        })
        .catchError((Object _) {
          if (!completer.isCompleted) completer.complete(false);
        });
    return completer.future;
  }

  Future<bool> _applySerial(
    SuperResolutionMpvBridge bridge,
    Player player,
    VideoController? controller,
    SuperResolutionMode mode,
    SuperResolutionTier tier,
    int gen,
    bool expectPlaying,
    bool allowAutoPause,
  ) async {
    await bridge.waitReady();
    if (_disposed || gen != _generation || !_supported) return false;

    if (mode == SuperResolutionMode.off || mode.isHardware) {
      await _cleanMpv(bridge, controller);
      if (_disposed || gen != _generation) return false;
      if (mode == SuperResolutionMode.off) {
        _appliedMode = SuperResolutionMode.off;
        _appliedTier = tier;
        _logFallbackSuppressed = false;
        await _resumeBackgroundCompilePause();
        return true;
      }
      final String? filter = buildD3d11VppFilter(mode, tier);
      if (filter == null) return false;
      // 先标记生效中并放开日志回退，滤镜初始化失败的首条 error 日志才能触发回退。
      _appliedMode = mode;
      _appliedTier = tier;
      _logFallbackSuppressed = false;
      if (_disposed || gen != _generation) return false;
      await bridge.command(<String>[
        'no-osd',
        'vf',
        'append',
        '@$_filterLabel:$filter',
      ]);
      if (_disposed || gen != _generation) return false;
      final String vf = await bridge.getProperty('vf');
      if (!vf.contains('d3d11vpp')) {
        throw StateError('d3d11vpp 未出现在 vf 中');
      }
      await _resumeBackgroundCompilePause();
      return true;
    }

    final List<String> names = shaderAssetNamesFor(mode, tier);
    final String directory = await _shaderPreparer(names);
    if (_disposed || gen != _generation) return false;
    if (directory.trim().isEmpty || names.isEmpty) {
      throw StateError('着色器目录不可用');
    }

    final String cacheDir = await _resolveShaderCacheDir(mode, tier);
    if (_disposed || gen != _generation) return false;

    final ({bool known, ({int width, int height})? size}) resolvedSize =
        await _resolveGlslTextureSize(player, bridge);
    if (_disposed || gen != _generation) return false;
    if (!resolvedSize.known) {
      _deferApplyUntilVideoSize(
        player: player,
        controller: controller,
        mode: mode,
        tier: tier,
        expectPlaying: expectPlaying,
        allowAutoPause: allowAutoPause,
        gen: gen,
      );
      return true;
    }
    final ({int width, int height})? targetSize = resolvedSize.size;

    if (_shouldBackgroundCompile(mode) &&
        targetSize != null &&
        cacheDir.isNotEmpty) {
      final bool warm = await _shaderCacheWarmChecker(
        cacheDir,
        mode,
        tier,
        names,
        directory,
        width: targetSize.width,
        height: targetSize.height,
        hwdec: _hwdecOption,
      );
      if (_disposed || gen != _generation) return false;
      if (!warm) {
        // 冷缓存：保留当前已生效的管线，后台 isolate 编译并写入缓存；
        // 主播放器等缓存命中后再原子替换着色器列表。
        return _startBackgroundCompile(
          player: player,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          cacheDir: cacheDir,
          targetSize: targetSize,
          gen: gen,
          expectPlaying: expectPlaying,
          allowAutoPause: allowAutoPause,
        );
      }
    }

    // 快着色器、缓存命中的后台预编译着色器、或无需放大的片源直接下发。
    await _removeVppFilter(bridge);
    if (_disposed || gen != _generation) return false;
    await _ensureShaderCache(bridge, cacheDir);
    if (_disposed || gen != _generation) return false;
    try {
      final bool applied = await _applyGlslPipeline(
        bridge: bridge,
        controller: controller,
        mode: mode,
        tier: tier,
        names: names,
        directory: directory,
        gen: gen,
        resolveSize: () async => targetSize,
        cacheDir: cacheDir,
        markerSize: targetSize,
      );
      if (!applied && !_disposed && gen == _generation) {
        await _removeWarmMarker(
          cacheDir: cacheDir,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          width: targetSize?.width,
          height: targetSize?.height,
        );
      }
      return applied;
    } catch (_) {
      if (!_disposed && gen == _generation) {
        await _removeWarmMarker(
          cacheDir: cacheDir,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          width: targetSize?.width,
          height: targetSize?.height,
        );
      }
      rethrow;
    }
  }

  Future<bool> _applyGlslPipeline({
    required SuperResolutionMpvBridge bridge,
    required VideoController? controller,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required List<String> names,
    required String directory,
    required int gen,
    required Future<({int width, int height})?> Function() resolveSize,
    String cacheDir = '',
    ({int width, int height})? markerSize,
  }) async {
    // 先标记生效中并放开日志回退，首帧编译失败的首条 error 日志才能触发回退。
    _appliedMode = mode;
    _appliedTier = tier;
    _appliedGlslMarkerContext = cacheDir.isNotEmpty && markerSize != null
        ? _GlslMarkerContext(
            cacheDir: cacheDir,
            mode: mode,
            tier: tier,
            names: List<String>.unmodifiable(names),
            directory: directory,
            width: markerSize.width,
            height: markerSize.height,
            hwdec: _hwdecOption,
          )
        : null;
    _logFallbackSuppressed = false;
    if (_disposed || gen != _generation) return false;
    // 单次原子替换列表，不先 clr 再 set，避免多触发一次渲染器重建与空着色器帧。
    await bridge.command(<String>[
      'no-osd',
      'change-list',
      'glsl-shaders',
      'set',
      buildWindowsShaderList(directory, names),
    ]);
    if (_disposed || gen != _generation) return false;
    final String loaded = await bridge.getProperty('glsl-shaders');
    if (!names.every(loaded.contains)) {
      throw StateError('着色器列表未生效');
    }
    final ({int width, int height})? size = await resolveSize();
    if (_disposed || gen != _generation) return false;
    await _applyTextureSize(controller, size);
    if (_disposed || gen != _generation) return false;
    await _resumeBackgroundCompilePause();
    return true;
  }

  Future<bool> _startBackgroundCompile({
    required Player player,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required List<String> names,
    required String directory,
    required String cacheDir,
    required ({int width, int height}) targetSize,
    required int gen,
    required bool expectPlaying,
    required bool allowAutoPause,
    Set<String>? previousCacheFiles,
  }) async {
    if (_disposed || gen != _generation) return false;
    _backgroundCompileInFlight = true;
    final Set<String> cacheFilesBefore =
        previousCacheFiles ?? await _snapshotMpvCacheFiles(cacheDir);
    if (_disposed || gen != _generation) return false;
    if (_media.trim().isEmpty) {
      _pendingBackgroundCompile = _PendingBackgroundCompile(
        gen: gen,
        player: player,
        mode: mode,
        tier: tier,
        names: names,
        directory: directory,
        cacheDir: cacheDir,
        targetSize: targetSize,
        expectPlaying: expectPlaying,
        allowAutoPause: allowAutoPause,
        previousCacheFiles: cacheFilesBefore,
      );
      return true;
    }
    if (allowAutoPause && expectPlaying) {
      await _takeBackgroundCompilePause(player, gen);
      if (_disposed || gen != _generation) return false;
    }
    final Duration timeout =
        _backgroundCompileTimeoutOverride ?? _artCnnCompileTimeout(tier);
    final ShaderPrecompileRequest request = ShaderPrecompileRequest(
      shaderPaths: names
          .map((String name) => '$directory${Platform.pathSeparator}$name')
          .toList(growable: false),
      cacheDir: cacheDir,
      media: _media,
      width: targetSize.width,
      height: targetSize.height,
      hwdec: _hwdecOption,
      libmpvPath: _libmpvPathOption,
      timeout: timeout,
      headers: _headers,
      extraOptions: _extraOptions,
    );
    _setBackgroundCompiling(mode.label);
    _precompileController.start(
      request,
      timeout: timeout,
      onResult: (ShaderPrecompileResult result) => _onBackgroundCompileResult(
        gen: gen,
        mode: mode,
        tier: tier,
        names: names,
        directory: directory,
        cacheDir: cacheDir,
        targetSize: targetSize,
        previousCacheFiles: cacheFilesBefore,
        result: result,
      ),
    );
    return true;
  }

  void _onBackgroundCompileResult({
    required int gen,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required List<String> names,
    required String directory,
    required String cacheDir,
    required ({int width, int height}) targetSize,
    required Set<String> previousCacheFiles,
    required ShaderPrecompileResult result,
  }) {
    if (_disposed || gen != _generation) return;
    _backgroundCompileInFlight = false;
    _setBackgroundCompiling(null);
    if (!result.success || !result.cacheWarmed) {
      unawaited(
        _removeWarmMarker(
          cacheDir: cacheDir,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          width: targetSize.width,
          height: targetSize.height,
        ),
      );
      _logFallbackSuppressed = false;
      final SuperResolutionMode fallbackMode = _appliedMode;
      final SuperResolutionTier fallbackTier = _appliedTier;
      _requestedMode = fallbackMode;
      _requestedTier = fallbackTier;
      _backgroundCompileCanceled = false;
      unawaited(_resumeBackgroundCompilePause());
      onBackgroundCompileFailed?.call(
        '${mode.label} 着色器后台编译失败，已保持当前模式',
        fallbackMode,
        fallbackTier,
      );
      return;
    }
    unawaited(
      _finishBackgroundCompileSuccess(
        gen: gen,
        mode: mode,
        tier: tier,
        names: names,
        directory: directory,
        cacheDir: cacheDir,
        targetSize: targetSize,
        previousCacheFiles: previousCacheFiles,
      ),
    );
  }

  Future<void> _finishBackgroundCompileSuccess({
    required int gen,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required List<String> names,
    required String directory,
    required String cacheDir,
    required ({int width, int height}) targetSize,
    required Set<String> previousCacheFiles,
  }) async {
    if (_disposed || gen != _generation) return;
    final Player? player = _player;
    if (player == null) {
      _logFallbackSuppressed = false;
      await _resumeBackgroundCompilePause();
      return;
    }
    final SuperResolutionMpvBridge? bridge = _bridgeFactory(player);
    if (bridge == null) {
      _logFallbackSuppressed = false;
      await _resumeBackgroundCompilePause();
      return;
    }
    if (_disposed || gen != _generation) return;
    final bool ok = await _enqueueTask(() async {
      if (_disposed || gen != _generation) return false;
      await bridge.waitReady();
      if (_disposed || gen != _generation) return false;
      await _ensureShaderCache(bridge, cacheDir);
      if (_disposed || gen != _generation) return false;
      await _removeVppFilter(bridge);
      if (_disposed || gen != _generation) return false;
      try {
        final bool applied = await _applyGlslPipeline(
          bridge: bridge,
          controller: _videoController,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          gen: gen,
          resolveSize: () async {
            final ({bool known, ({int width, int height})? size}) currentSize =
                await _resolveGlslTextureSize(player, bridge);
            return currentSize.known ? currentSize.size : targetSize;
          },
          cacheDir: cacheDir,
          markerSize: targetSize,
        );
        if (!applied || _disposed || gen != _generation) {
          if (_disposed || gen == _generation) {
            await _removeWarmMarker(
              cacheDir: cacheDir,
              mode: mode,
              tier: tier,
              names: names,
              directory: directory,
              width: targetSize.width,
              height: targetSize.height,
            );
          }
          return false;
        }
        await _writeWarmMarker(
          cacheDir: cacheDir,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          width: targetSize.width,
          height: targetSize.height,
          previousCacheFiles: previousCacheFiles,
        );
        return true;
      } catch (_) {
        if (_disposed || gen == _generation) {
          await _removeWarmMarker(
            cacheDir: cacheDir,
            mode: mode,
            tier: tier,
            names: names,
            directory: directory,
            width: targetSize.width,
            height: targetSize.height,
          );
        }
        rethrow;
      }
    });
    if (!ok && !_disposed && gen == _generation) {
      await _enqueueTask(() async {
        if (_disposed || gen != _generation) return false;
        await _removeWarmMarker(
          cacheDir: cacheDir,
          mode: mode,
          tier: tier,
          names: names,
          directory: directory,
          width: targetSize.width,
          height: targetSize.height,
        );
        await _cleanMpv(bridge, _videoController);
        if (_disposed || gen != _generation) return false;
        _appliedMode = SuperResolutionMode.off;
        _appliedTier = tier;
        _requestedMode = SuperResolutionMode.off;
        _logFallbackSuppressed = false;
        _backgroundCompileCanceled = false;
        await _resumeBackgroundCompilePause();
        return true;
      });
      if (!_disposed && gen == _generation) {
        onFallback?.call('超分辨率开启失败，已回退普通播放');
      }
    }
  }

  Duration _artCnnCompileTimeout(SuperResolutionTier tier) =>
      tier == SuperResolutionTier.quality
      ? const Duration(minutes: 5)
      : const Duration(seconds: 90);

  Future<({bool known, ({int width, int height})? size})>
  _resolveGlslTextureSize(
    Player player,
    SuperResolutionMpvBridge bridge,
  ) async {
    int? w = player.state.videoParams.dw;
    int? h = player.state.videoParams.dh;
    int rotate = player.state.videoParams.rotate ?? 0;
    if (w == null || h == null || w <= 0 || h <= 0) {
      w = int.tryParse(await bridge.getProperty('dwidth'));
      h = int.tryParse(await bridge.getProperty('dheight'));
      rotate =
          int.tryParse(await bridge.getProperty('video-params/rotate')) ??
          rotate;
    }
    final bool known = w != null && h != null && w > 0 && h > 0;
    if (!known) return (known: false, size: null);
    return (
      known: true,
      size: superResolutionTextureSize(w, h, rotate: rotate),
    );
  }

  void _deferApplyUntilVideoSize({
    required Player player,
    required VideoController? controller,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required bool expectPlaying,
    required bool allowAutoPause,
    required int gen,
  }) {
    unawaited(_pendingApplySub?.cancel());
    _pendingApplySub = null;
    void reapply() {
      if (_disposed || gen != _generation) return;
      unawaited(
        apply(
          player: player,
          videoController: controller,
          mode: mode,
          tier: tier,
          expectPlaying: allowAutoPause
              ? player.state.playing
              : expectPlaying,
          allowAutoPause: allowAutoPause,
        ),
      );
    }

    final VideoParams current = player.state.videoParams;
    if ((current.dw ?? 0) > 0 && (current.dh ?? 0) > 0) {
      reapply();
      return;
    }
    StreamSubscription<VideoParams>? pending;
    pending = player.stream.videoParams.listen((VideoParams p) {
      final int dw = p.dw ?? 0, dh = p.dh ?? 0;
      if (dw <= 0 || dh <= 0) return;
      unawaited(pending?.cancel());
      if (identical(_pendingApplySub, pending)) _pendingApplySub = null;
      reapply();
    });
    _pendingApplySub = pending;
  }

  Future<String> _resolveShaderCacheDir(
    SuperResolutionMode mode,
    SuperResolutionTier tier,
  ) async {
    try {
      final String base = (await _shaderCacheDirProvider()).trim();
      if (base.isEmpty) return '';
      final String dir = shaderCacheDirectoryFor(base, mode, tier);
      if (dir.isEmpty) return '';
      final Directory baseDir = Directory(
        base.replaceAll('/', Platform.pathSeparator),
      );
      if (baseDir.existsSync()) {
        Directory(
          dir.replaceAll('/', Platform.pathSeparator),
        ).createSync(recursive: true);
      }
      return dir;
    } catch (_) {
      return '';
    }
  }

  Future<Set<String>> _snapshotMpvCacheFiles(String cacheDir) async {
    try {
      if (cacheDir.trim().isEmpty) return <String>{};
      final Directory cache = Directory(
        cacheDir.replaceAll('/', Platform.pathSeparator),
      );
      if (!cache.existsSync()) return <String>{};
      final Set<String> names = <String>{};
      for (final FileSystemEntity entity in cache.listSync()) {
        if (entity is! File) continue;
        names.add(entity.path.split(Platform.pathSeparator).last);
      }
      return names;
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> _writeWarmMarker({
    required String cacheDir,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required List<String> names,
    required String directory,
    required int? width,
    required int? height,
    String? hwdec,
    Set<String>? previousCacheFiles,
  }) async {
    if (cacheDir.isEmpty) return;
    try {
      await _shaderCacheWarmMarker(
        cacheDir,
        mode,
        tier,
        names,
        directory,
        width: width,
        height: height,
        hwdec: hwdec ?? _hwdecOption,
        previousCacheFiles: previousCacheFiles,
      );
    } catch (_) {
      // 标记写入失败只会让下次按冷缓存处理，不影响本次超分。
    }
  }

  Future<void> _removeWarmMarker({
    required String cacheDir,
    required SuperResolutionMode mode,
    required SuperResolutionTier tier,
    required List<String> names,
    required String directory,
    required int? width,
    required int? height,
    String? hwdec,
  }) async {
    if (cacheDir.isEmpty) return;
    try {
      await _shaderCacheWarmMarkerRemover(
        cacheDir,
        mode,
        tier,
        names,
        directory,
        width: width,
        height: height,
        hwdec: hwdec ?? _hwdecOption,
      );
    } catch (_) {
      // 删除失败只会让下次多走一次冷缓存，不影响本次回退。
    }
  }

  /// 持久化预编译字节码目录：首次编译后 DXBC 落盘，后续新实例/重启直接命中
  /// 缓存跳过 shaderc + spirv-cross + D3DCompile。属性未变化时不重复下发，
  /// 避免触发 `gl_video` 额外的 `reinit_from_options`。
  String _normalizeShaderCacheDir(String value) {
    String normalized = value.trim().replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  Future<void> _ensureShaderCache(
    SuperResolutionMpvBridge bridge,
    String cacheDir,
  ) async {
    try {
      if (cacheDir.isEmpty) return;
      final String currentDir = await bridge.getProperty(
        'gpu-shader-cache-dir',
      );
      if (_normalizeShaderCacheDir(currentDir) !=
          _normalizeShaderCacheDir(cacheDir)) {
        await bridge.setProperty('gpu-shader-cache-dir', cacheDir);
      }
      final String enabled = await bridge.getProperty('gpu-shader-cache');
      if (enabled != 'yes') {
        await bridge.setProperty('gpu-shader-cache', 'yes');
      }
    } catch (_) {
      // 缓存目录不可用时仅退回无磁盘缓存编译，不影响超分功能本身。
    }
  }

  Future<void> _removeVppFilter(SuperResolutionMpvBridge bridge) async {
    try {
      await bridge.command(const <String>[
        'no-osd',
        'vf',
        'remove',
        '@$_filterLabel',
      ]);
    } catch (_) {
      // 标签不存在时 mpv 报错属预期。
    }
  }

  Future<void> _cleanMpv(
    SuperResolutionMpvBridge bridge,
    VideoController? controller,
  ) async {
    await _removeVppFilter(bridge);
    try {
      await bridge.command(const <String>[
        'no-osd',
        'change-list',
        'glsl-shaders',
        'clr',
        '',
      ]);
    } catch (_) {}
    if (_textureOverridden || _lastTextureSize != null) {
      try {
        await _applyTextureSize(controller, null);
      } catch (_) {
        _textureOverridden = false;
        _lastTextureSize = null;
      }
    }
    _appliedGlslMarkerContext = null;
  }

  void _onLog(Player player, PlayerLog event) {
    if (_disposed ||
        _logFallbackSuppressed ||
        !identical(_player, player) ||
        _appliedMode == SuperResolutionMode.off ||
        !(event.level.contains('error') || event.level == 'fatal')) {
      return;
    }
    final String text = event.text;
    final String lower = text.toLowerCase();
    if (_appliedMode.isGlsl) {
      // 纯缓存读写失败不回退，但编译错误即使提到缓存路径也必须回退。
      final bool cacheOnly =
          lower.contains('cache') &&
          !lower.contains('compile') &&
          !lower.contains('shaderc') &&
          !lower.contains('d3dcompile') &&
          !lower.contains('spirv');
      if (!cacheOnly && _shaderErrorPattern.hasMatch(text)) {
        _scheduleFallback('超分辨率加载失败，已回退普通播放');
      }
    } else if (_appliedMode.isHardware) {
      final bool filterDisabled =
          lower.contains('disabling filter') &&
          (lower.contains(_filterLabel) || lower.contains('d3d11vpp'));
      final bool runtimeFailed =
          lower.contains('failed to create d3d11 video processor') ||
          lower.contains('videoprocessorblt failed') ||
          lower.contains('could not create id3d11videoprocessoroutputview') ||
          lower.contains('failed to create hw pool');
      if (filterDisabled || runtimeFailed) {
        _scheduleFallback('硬件超分不可用，已回退普通播放');
      }
    }
  }

  void _scheduleFallback(String message) {
    if (_disposed || !_supported || _appliedMode == SuperResolutionMode.off) {
      return;
    }
    final Player? player = _player;
    final VideoController? controller = _videoController;
    final SuperResolutionMpvBridge? bridge = player == null
        ? null
        : _bridgeFactory(player);
    final _GlslMarkerContext? markerContext = _appliedGlslMarkerContext;
    // 同步置 off 作为防重入守卫，并作废正在执行的 apply。
    _appliedMode = SuperResolutionMode.off;
    _requestedMode = SuperResolutionMode.off;
    _logFallbackSuppressed = false;
    _backgroundCompileCanceled = false;
    final int fallbackGen = ++_generation;
    unawaited(_pendingApplySub?.cancel());
    _pendingApplySub = null;
    _invalidateBackgroundCompile();
    _enqueueTask(() async {
      if (markerContext != null) {
        await _removeWarmMarker(
          cacheDir: markerContext.cacheDir,
          mode: markerContext.mode,
          tier: markerContext.tier,
          names: markerContext.names,
          directory: markerContext.directory,
          width: markerContext.width,
          height: markerContext.height,
          hwdec: markerContext.hwdec,
        );
      }
      if (_disposed) return false;
      if (bridge != null) await _cleanMpv(bridge, controller);
      await _resumeBackgroundCompilePause();
      if (!_disposed && fallbackGen == _generation) {
        onFallback?.call(message);
      }
      return true;
    });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _appliedMode = SuperResolutionMode.off;
    _appliedTier = SuperResolutionTier.performance;
    _pausedForBackgroundCompile = false;
    _backgroundCompilePausedPlayer = null;
    _backgroundCompilingShader = null;
    _pendingBackgroundCompile = null;
    _backgroundCompileCanceled = false;
    _backgroundCompileInFlight = false;
    _appliedGlslMarkerContext = null;
    _precompileController.dispose();
    unawaited(_logSub?.cancel());
    unawaited(_videoParamsSub?.cancel());
    unawaited(_pendingApplySub?.cancel());
    _logSub = null;
    _videoParamsSub = null;
    _pendingApplySub = null;
    _lastTextureSize = null;
    _player = null;
    _videoController = null;
  }
}

class _PendingBackgroundCompile {
  const _PendingBackgroundCompile({
    required this.gen,
    required this.player,
    required this.mode,
    required this.tier,
    required this.names,
    required this.directory,
    required this.cacheDir,
    required this.targetSize,
    required this.expectPlaying,
    required this.allowAutoPause,
    required this.previousCacheFiles,
  });

  final int gen;
  final Player player;
  final SuperResolutionMode mode;
  final SuperResolutionTier tier;
  final List<String> names;
  final String directory;
  final String cacheDir;
  final ({int width, int height}) targetSize;
  final bool expectPlaying;
  final bool allowAutoPause;
  final Set<String> previousCacheFiles;
}

class _GlslMarkerContext {
  const _GlslMarkerContext({
    required this.cacheDir,
    required this.mode,
    required this.tier,
    required this.names,
    required this.directory,
    required this.width,
    required this.height,
    required this.hwdec,
  });

  final String cacheDir;
  final SuperResolutionMode mode;
  final SuperResolutionTier tier;
  final List<String> names;
  final String directory;
  final int? width;
  final int? height;
  final String hwdec;
}
