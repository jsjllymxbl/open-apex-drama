import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/player/shader_precompile.dart';
import 'package:apexduanju/player/super_resolution.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

class _FakeMpvBridge implements SuperResolutionMpvBridge {
  final List<List<String>> commands = <List<String>>[];
  final Map<String, String> props = <String, String>{
    'vf': '',
    'glsl-shaders': '',
    'dwidth': '1280',
    'dheight': '720',
  };
  final List<String> propertySets = <String>[];
  Future<void> Function()? onWaitReady;
  Future<void> Function(List<String> args)? onCommand;
  bool failOnVfAppend = false;
  bool failOnShaderSet = false;

  @override
  Future<void> waitReady() async => onWaitReady?.call();

  @override
  Future<void> command(List<String> args) async {
    await onCommand?.call(args);
    commands.add(List<String>.of(args));
    expect(args.first, 'no-osd', reason: 'mpv 命令不应触发自带 OSD');
    if (args[1] == 'vf') {
      if (args[2] == 'remove') {
        if ((props['vf'] ?? '').isEmpty) {
          throw StateError('filter not found');
        }
        props['vf'] = '';
      } else if (args[2] == 'append') {
        if (failOnVfAppend) throw StateError('vf append rejected');
        props['vf'] = args[3];
      }
    } else if (args[1] == 'change-list' && args[2] == 'glsl-shaders') {
      if (args[3] == 'clr') {
        props['glsl-shaders'] = '';
      } else if (args[3] == 'set') {
        if (failOnShaderSet) throw StateError('shader set rejected');
        props['glsl-shaders'] = args[4];
      }
    }
  }

  @override
  Future<String> getProperty(String property) async => props[property] ?? '';

  @override
  Future<void> setProperty(String property, String value) async {
    propertySets.add(property);
    props[property] = value;
  }
}

class _FakePrecompileBackend implements ShaderPrecompileBackend {
  final List<ShaderPrecompileRequest> requests = <ShaderPrecompileRequest>[];
  final List<Completer<ShaderPrecompileResult>> _completers =
      <Completer<ShaderPrecompileResult>>[];
  bool autoComplete = false;
  ShaderPrecompileResult successResult = const ShaderPrecompileResult(
    success: true,
    cacheWarmed: true,
    elapsed: Duration.zero,
  );
  Future<void> Function(ShaderPrecompileRequest request)? onCompile;

  @override
  Future<ShaderPrecompileResult> compile(
    ShaderPrecompileRequest request,
  ) async {
    requests.add(request);
    await onCompile?.call(request);
    if (autoComplete) return successResult;
    final Completer<ShaderPrecompileResult> completer =
        Completer<ShaderPrecompileResult>();
    _completers.add(completer);
    return completer.future;
  }

  void complete(int index, [ShaderPrecompileResult? result]) {
    final Completer<ShaderPrecompileResult> completer = _completers[index];
    if (!completer.isCompleted) {
      completer.complete(result ?? successResult);
    }
  }

  void fail(int index, [String error = 'compile failed']) {
    final Completer<ShaderPrecompileResult> completer = _completers[index];
    if (!completer.isCompleted) {
      completer.complete(ShaderPrecompileResult.failure(error));
    }
  }
}

class _LogFakePlatformPlayer extends FakePlatformPlayer {
  void emitLog(String level, String text) {
    logController.add(PlayerLog(prefix: 'test', level: level, text: text));
  }
}

Future<void> _pump([int times = 30]) async {
  for (int i = 0; i < times; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  int maxTicks = 300,
  String? reason,
}) async {
  for (int i = 0; i < maxTicks; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail(reason ?? 'condition not met');
}


SuperResolutionRuntime _makeRuntime({
  required _FakeMpvBridge bridge,
  required _FakePrecompileBackend backend,
  bool warm = false,
  ShaderCacheWarmChecker? warmChecker,
  ShaderCacheWarmMarker? warmMarker,
  ShaderCacheWarmMarkerRemover? warmMarkerRemover,
  List<String>? states,
  List<String>? fallbacks,
  List<(String, SuperResolutionMode, SuperResolutionTier)>? compileFailures,
  List<(int?, int?)>? sizes,
  Duration? backgroundCompileTimeout,
  String hwdec = 'auto',
  String libmpvPath = 'libmpv-2.dll',
  ShaderFilePreparer? shaderPreparer,
  ShaderCacheDirProvider? cacheDirProvider,
}) {
  return SuperResolutionRuntime(
    bridgeFactory: (_) => bridge,
    shaderPreparer: shaderPreparer ?? (_) async => r'C:\shaders',
    shaderCacheDirProvider: cacheDirProvider ?? () async => 'C:/cache',
    shaderCacheWarmChecker:
        warmChecker ??
        (
          String cacheDir,
          SuperResolutionMode mode,
          SuperResolutionTier tier,
          List<String> names,
          String dir, {
          int? width,
          int? height,
          String? hwdec,
        }) async => warm,
    shaderCacheWarmMarker:
        warmMarker ??
        (
          String cacheDir,
          SuperResolutionMode mode,
          SuperResolutionTier tier,
          List<String> names,
          String dir, {
          int? width,
          int? height,
          String? hwdec,
          Set<String>? previousCacheFiles,
        }) async {},
    shaderCacheWarmMarkerRemover:
        warmMarkerRemover ??
        (
          String cacheDir,
          SuperResolutionMode mode,
          SuperResolutionTier tier,
          List<String> names,
          String dir, {
          int? width,
          int? height,
          String? hwdec,
        }) async {},
    textureSizeSetter: (_, int? w, int? h) async => sizes?.add((w, h)),
    precompileBackend: backend,
    backgroundCompileTimeout: backgroundCompileTimeout,
    hwdec: hwdec,
    libmpvPath: libmpvPath,
    onFallback: (String message) => fallbacks?.add(message),
    onBackgroundCompileStateChanged: (String? shader) =>
        states?.add(shader ?? 'null'),
    onBackgroundCompileFailed: (
      String message,
      SuperResolutionMode mode,
      SuperResolutionTier tier,
    ) => compileFailures?.add((message, mode, tier)),
  );
}

Player _makePlayer([FakePlatformPlayer? platform]) =>
    Player(platformPlayer: platform ?? FakePlatformPlayer());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    superResolutionModeNotifier.value = 'off';
    superResolutionTierNotifier.value = 'performance';
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('纯函数映射', () {
    test('枚举落盘值往返与脏值兜底', () {
      for (final SuperResolutionMode mode in SuperResolutionMode.values) {
        expect(SuperResolutionMode.fromStorage(mode.storageValue), mode);
      }
      expect(
        SuperResolutionMode.fromStorage('unknown'),
        SuperResolutionMode.off,
      );
      expect(SuperResolutionMode.fromStorage(null), SuperResolutionMode.off);
      for (final SuperResolutionTier tier in SuperResolutionTier.values) {
        expect(SuperResolutionTier.fromStorage(tier.storageValue), tier);
      }
      expect(
        SuperResolutionTier.fromStorage('bad'),
        SuperResolutionTier.performance,
      );
    });

    test('ArtCNN 描述使用后台编译语义，不再承诺自动暂停', () {
      final String description = SuperResolutionMode.artCnn.description;
      expect(description, contains('后台编译'));
      expect(description, contains('继续播放'));
      expect(description, contains('切换'));
      expect(description, contains('保持当前模式'));
      expect(description, isNot(contains('自动暂停')));
      expect(description, isNot(contains('编译完成后自动继续播放')));
      expect(description, isNot(contains('无法启用时会自动回退普通播放')));
    });

    test('D3D11VPP RTX / Intel 参数拆分正确且不含 format', () {
      expect(
        buildD3d11VppFilter(
          SuperResolutionMode.rtxVsr,
          SuperResolutionTier.performance,
        ),
        'd3d11vpp=scale=1.5:scaling-mode=nvidia',
      );
      expect(
        buildD3d11VppFilter(
          SuperResolutionMode.rtxVsr,
          SuperResolutionTier.quality,
        ),
        'd3d11vpp=scale=2:scaling-mode=nvidia',
      );
      expect(
        buildD3d11VppFilter(
          SuperResolutionMode.intelVsr,
          SuperResolutionTier.performance,
        ),
        'd3d11vpp=scale=1.5:scaling-mode=intel',
      );
      expect(
        buildD3d11VppFilter(
          SuperResolutionMode.intelVsr,
          SuperResolutionTier.quality,
        ),
        'd3d11vpp=scale=2:scaling-mode=intel',
      );
      expect(
        buildD3d11VppFilter(
          SuperResolutionMode.artCnn,
          SuperResolutionTier.performance,
        ),
        isNull,
      );
    });

    test('所有 GLSL 列表文件都在 assets 目录内且无 NATIVE/Compute 变体', () {
      final String pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('path: assets/shaders/'));
      expect(pubspec, contains('platforms:'));
      expect(pubspec, contains('- windows'));
      for (final SuperResolutionMode mode in SuperResolutionMode.values) {
        for (final SuperResolutionTier tier in SuperResolutionTier.values) {
          final List<String> names = shaderAssetNamesFor(mode, tier);
          expect(names.toSet().length, names.length, reason: '同一链不能重复加载同名文件');
          for (final String name in names) {
            expect(name.endsWith('.glsl'), isTrue);
            expect(name, isNot(contains('AutoDownscalePre')));
            expect(name, isNot(contains('_Compute')));
            final File file = File('assets/shaders/$name');
            expect(file.existsSync(), isTrue, reason: '缺少 $name');
          }
        }
      }
    });

    test('GLSL 2× FBO 尺寸计算：等比、偶数、封顶与跳过阈值', () {
      expect(superResolutionTextureSize(1280, 720), (
        width: 2560,
        height: 1440,
      ));
      expect(superResolutionTextureSize(1920, 1080), (
        width: 3840,
        height: 2160,
      ));
      expect(superResolutionTextureSize(720, 1280), (
        width: 1440,
        height: 2560,
      ));
      final ({int width, int height})? odd = superResolutionTextureSize(
        853,
        481,
      );
      expect(odd, isNotNull);
      expect(odd!.width % 2, 0);
      expect(odd.height % 2, 0);
      expect(odd.width / 853, greaterThan(1.4));
      expect(odd.height / 481, greaterThan(1.4));
      expect(superResolutionTextureSize(2700, 1500), isNull);
      expect(superResolutionTextureSize(3840, 2160), isNull);
      expect(superResolutionTextureSize(2560, 1440), (
        width: 3840,
        height: 2160,
      ));
      expect(superResolutionTextureSize(null, 720), isNull);
      expect(superResolutionTextureSize(0, 720), isNull);
      expect(superResolutionTextureSize(1920, 1080, rotate: 90), (
        width: 2160,
        height: 3840,
      ));
      expect(superResolutionTextureSize(1920, 1080, rotate: 180), (
        width: 3840,
        height: 2160,
      ));
    });

    test('Windows shader 列表以分号连接反斜杠绝对路径并去尾分隔符', () {
      expect(
        buildWindowsShaderList(r'C:\shaders\\', <String>['a.glsl', 'b.glsl']),
        r'C:\shaders\a.glsl;C:\shaders\b.glsl',
      );
    });
  });

  group('平台能力矩阵', () {
    test('超分能力仅 Windows 启用，其他平台关闭', () {
      expect(
        superResolutionSupportedForPlatform(TargetPlatform.windows),
        isTrue,
      );
      expect(
        superResolutionSupportedForPlatform(TargetPlatform.macOS),
        isFalse,
      );
      expect(
        superResolutionSupportedForPlatform(TargetPlatform.android),
        isFalse,
      );
      expect(
        superResolutionSupportedForPlatform(TargetPlatform.linux),
        isFalse,
      );
      expect(
        superResolutionModesForPlatform(TargetPlatform.windows),
        <SuperResolutionMode>{
          SuperResolutionMode.rtxVsr,
          SuperResolutionMode.intelVsr,
          SuperResolutionMode.artCnn,
          SuperResolutionMode.anime4k,
          SuperResolutionMode.fsrcnn,
        },
      );
      expect(superResolutionModesForPlatform(TargetPlatform.macOS), isEmpty);
    });

    test('关闭模式在所有平台都视为支持', () {
      for (final TargetPlatform platform in TargetPlatform.values) {
        expect(
          superResolutionModeSupportedForPlatform(
            platform,
            SuperResolutionMode.off,
          ),
          isTrue,
          reason: '${platform.name} 应始终支持关闭模式',
        );
      }
      expect(
        superResolutionModeSupportedForPlatform(
          TargetPlatform.macOS,
          SuperResolutionMode.artCnn,
        ),
        isFalse,
      );
      expect(
        superResolutionModeSupportedForPlatform(
          TargetPlatform.windows,
          SuperResolutionMode.artCnn,
        ),
        isTrue,
      );
    });

    test('后台编译白名单仅包含 ArtCNN，且仅 Windows 生效', () {
      expect(
        superResolutionBackgroundCompileModesForPlatform(
          TargetPlatform.windows,
        ),
        <SuperResolutionMode>{SuperResolutionMode.artCnn},
      );
      expect(
        superResolutionBackgroundCompileModesForPlatform(TargetPlatform.macOS),
        isEmpty,
      );
      expect(
        superResolutionBackgroundCompileSupportedForPlatform(
          TargetPlatform.windows,
          SuperResolutionMode.artCnn,
        ),
        isTrue,
      );
      expect(
        superResolutionBackgroundCompileSupportedForPlatform(
          TargetPlatform.windows,
          SuperResolutionMode.anime4k,
        ),
        isFalse,
      );
      expect(
        superResolutionBackgroundCompileSupportedForPlatform(
          TargetPlatform.macOS,
          SuperResolutionMode.artCnn,
        ),
        isFalse,
      );
    });

    test('当前平台 getter 与平台矩阵一致', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(superResolutionSupported, isTrue);
      expect(superResolutionBackgroundCompileAvailable, isTrue);
      expect(
        superResolutionBackgroundCompileSupported(SuperResolutionMode.artCnn),
        isTrue,
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(superResolutionSupported, isFalse);
      expect(superResolutionBackgroundCompileAvailable, isFalse);
      expect(
        superResolutionBackgroundCompileSupported(SuperResolutionMode.artCnn),
        isFalse,
      );
    });

    test('按模式档位生成独立缓存目录并规范化分隔符', () {
      expect(
        shaderCacheDirectoryFor(
          r'C:\cache\\',
          SuperResolutionMode.artCnn,
          SuperResolutionTier.performance,
        ),
        'C:/cache/art_cnn/performance',
      );
      expect(
        shaderCacheDirectoryFor(
          '',
          SuperResolutionMode.artCnn,
          SuperResolutionTier.performance,
        ),
        '',
      );
    });

    test('非 Windows 平台不准备着色器', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(
        await prepareSuperResolutionShaders(<String>['ArtCNN_C4F16.glsl']),
        '',
      );
    });

    test('非 Windows 平台不准备缓存目录', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(await prepareShaderCacheDirectory(), '');
    });

    test(
      '非 Windows 平台 runtime 不 attach/apply/准备 shader/创建 bridge/触发 fallback',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        int preparerCalls = 0;
        int fallbackCalls = 0;
        final _FakePrecompileBackend backend = _FakePrecompileBackend();
        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => _FakeMpvBridge(),
          shaderPreparer: (_) async {
            preparerCalls++;
            return r'C:\shaders';
          },
          precompileBackend: backend,
          onFallback: (_) => fallbackCalls++,
        );
        final Player player = _makePlayer();
        final bool ok = await runtime.apply(
          player: player,
          mode: SuperResolutionMode.artCnn,
          tier: SuperResolutionTier.performance,
        );
        expect(ok, isFalse);
        expect(preparerCalls, 0);
        expect(fallbackCalls, 0);
        expect(backend.requests, isEmpty);
        runtime.dispose();
        await player.dispose();
      },
    );
  });

  group('超分偏好平台门禁', () {
    test('不支持平台不恢复开启偏好', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
        'playback.superResolutionTier.v1': 'quality',
      });
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await loadPlaybackPrefs();
      expect(superResolutionModeNotifier.value, 'off');
      expect(superResolutionTierNotifier.value, 'performance');
    });

    test('不支持平台不保存开启状态', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await saveSuperResolutionMode('art_cnn');
      expect(superResolutionModeNotifier.value, 'off');
      await saveSuperResolutionTier('quality');
      expect(superResolutionTierNotifier.value, 'performance');
    });

    test('Windows 正常恢复并保存超分偏好', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
        'playback.superResolutionTier.v1': 'quality',
      });
      await loadPlaybackPrefs();
      expect(superResolutionModeNotifier.value, 'art_cnn');
      expect(superResolutionTierNotifier.value, 'quality');
      await saveSuperResolutionMode('anime4k');
      await saveSuperResolutionTier('performance');
      expect(superResolutionModeNotifier.value, 'anime4k');
      expect(superResolutionTierNotifier.value, 'performance');
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('playback.superResolutionMode.v1'), 'anime4k');
      expect(prefs.getString('playback.superResolutionTier.v1'), 'performance');
    });
  });

  group('SuperResolutionRuntime', () {
    test('关闭模式清理旧管线并返回成功', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final SuperResolutionRuntime runtime = SuperResolutionRuntime(
        bridgeFactory: (_) => bridge,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      final bool ok = await runtime.apply(
        player: player,
        mode: SuperResolutionMode.off,
        tier: SuperResolutionTier.performance,
      );
      expect(ok, isTrue);
      await _waitFor(() => bridge.commands.isNotEmpty);
      expect(bridge.props['vf'], isEmpty);
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('硬件 VPP 被 mpv 旁路时回退', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = SuperResolutionRuntime(
        bridgeFactory: (_) => bridge,
        onFallback: fallbacks.add,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.rtxVsr,
        tier: SuperResolutionTier.performance,
      );
      await _waitFor(() => (bridge.props['vf'] ?? '').contains('d3d11vpp'));
      platform.emitLog('error', 'disabling filter @apex_sr: not supported');
      await _waitFor(() => fallbacks.length == 1);
      expect(fallbacks.single, contains('硬件超分不可用'));
      expect(bridge.props['vf'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('硬件 VPP 运行时创建/Blt 失败也回退普通播放', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = SuperResolutionRuntime(
        bridgeFactory: (_) => bridge,
        onFallback: fallbacks.add,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.rtxVsr,
        tier: SuperResolutionTier.performance,
      );
      await _waitFor(() => (bridge.props['vf'] ?? '').contains('d3d11vpp'));
      platform.emitLog('error', 'Failed to create D3D11 video processor.');
      await _waitFor(() => fallbacks.length == 1);
      expect(fallbacks.single, contains('硬件超分不可用'));
      expect(bridge.props['vf'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('运行期 shader 错误日志仍触发快着色器回退', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = SuperResolutionRuntime(
        bridgeFactory: (_) => bridge,
        shaderPreparer: (_) async => r'C:\shaders',
        shaderCacheDirProvider: () async => 'C:/cache',
        textureSizeSetter: (_, _, _) async {},
        onFallback: fallbacks.add,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('Anime4K'),
      );
      platform.emitLog('error', 'shaderc output:\nerror: syntax error');
      await _waitFor(() => fallbacks.length == 1);
      expect(fallbacks.single, contains('普通播放'));
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('change-list 返回前到达的 shader 错误日志也会触发回退', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = SuperResolutionRuntime(
        bridgeFactory: (_) => bridge,
        shaderPreparer: (_) async => r'C:\shaders',
        shaderCacheDirProvider: () async => 'C:/cache',
        textureSizeSetter: (_, _, _) async {},
        onFallback: fallbacks.add,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      bridge.onCommand = (List<String> args) async {
        if (args.length < 4 ||
            args[1] != 'change-list' ||
            args[2] != 'glsl-shaders' ||
            args[3] != 'set') {
          return;
        }
        platform.emitLog('error', 'shaderc output: error: compile failed');
        await Future<void>.delayed(Duration.zero);
      };
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
      );
      await _waitFor(() => fallbacks.length == 1);
      expect(fallbacks.single, contains('普通播放'));
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('缓存目录仅分隔符/尾斜杠不同不重复设置属性', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      bridge.props['gpu-shader-cache-dir'] = r'C:\cache\anime4k\performance\';
      bridge.props['gpu-shader-cache'] = 'yes';
      final SuperResolutionRuntime runtime = SuperResolutionRuntime(
        bridgeFactory: (_) => bridge,
        shaderPreparer: (_) async => r'C:\shaders',
        shaderCacheDirProvider: () async => 'C:/cache',
        textureSizeSetter: (_, _, _) async {},
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('Anime4K'),
      );
      expect(bridge.propertySets, isNot(contains('gpu-shader-cache-dir')));
      expect(bridge.propertySets, isNot(contains('gpu-shader-cache')));
      runtime.dispose();
      await player.dispose();
    });
  });

  group('SuperResolutionRuntime 后台编译', () {
    test('缓存命中：直接应用，不调用 backend，不暂停', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> states = <String>[];
      final List<(int?, int?)> sizes = <(int?, int?)>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        warm: true,
        states: states,
        sizes: sizes,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(backend.requests, isEmpty);
      expect(platform.calls, isNot(contains('pause')));
      expect(player.state.playing, isTrue);
      expect(sizes, <(int?, int?)>[(2560, 1440)]);
      expect(states, isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('冷缓存 ArtCNN：自动暂停、启动 backend、显示状态；成功后应用并自动恢复', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> states = <String>[];
      final List<(int?, int?)> sizes = <(int?, int?)>[];
      final List<String> markerCalls = <String>[];
      Set<String>? markerPrevious;
      bool markerSawApplied = false;
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        states: states,
        sizes: sizes,
        warmMarker:
            (
              String cacheDir,
              SuperResolutionMode mode,
              SuperResolutionTier tier,
              List<String> names,
              String dir, {
              int? width,
              int? height,
              String? hwdec,
              Set<String>? previousCacheFiles,
            }) async {
              markerPrevious = previousCacheFiles;
              markerSawApplied =
                  (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16');
              markerCalls.add(
                '$cacheDir|${mode.storageValue}|${tier.storageValue}|$width|$height|$hwdec',
              );
            },
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(
        media: 'https://example.com/v.mp4',
        headers: const <String, String>{'X-Test': '1'},
        extraOptions: const <String, String>{'user-agent': 'ApexTest'},
      );
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(platform.calls, contains('pause'));
      expect(player.state.playing, isFalse);
      expect(states, <String>['ArtCNN']);
      expect(bridge.props['glsl-shaders'], isEmpty);
      final ShaderPrecompileRequest request = backend.requests.single;
      expect(request.shaderPaths, <String>[
        'C:\\shaders${Platform.pathSeparator}ArtCNN_C4F16.glsl',
      ]);
      expect(request.cacheDir, 'C:/cache/art_cnn/performance');
      expect(request.media, 'https://example.com/v.mp4');
      expect(request.width, 2560);
      expect(request.height, 1440);
      expect(request.hwdec, 'auto');
      expect(request.libmpvPath, 'libmpv-2.dll');
      expect(request.timeout, const Duration(seconds: 90));
      expect(request.headers, <String, String>{'X-Test': '1'});
      expect(request.extraOptions, <String, String>{'user-agent': 'ApexTest'});

      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(sizes.last, (2560, 1440));
      expect(player.state.playing, isTrue, reason: '编译成功后自动恢复播放');
      expect(states.last, 'null');
      await _waitFor(() => markerCalls.length == 1);
      expect(markerSawApplied, isTrue, reason: 'marker 只能在 GLSL 管线应用成功后写入');
      expect(markerCalls, <String>[
        'C:/cache/art_cnn/performance|art_cnn|performance|2560|1440|auto',
      ]);
      expect(markerPrevious, isNotNull);
      runtime.dispose();
      await player.dispose();
    });

    test('后台编译成功但应用失败：不写 marker 并删除对应 marker', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge()..failOnShaderSet = true;
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> markerCalls = <String>[];
      final List<String> removerCalls = <String>[];
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        fallbacks: fallbacks,
        warmMarker:
            (
              String cacheDir,
              SuperResolutionMode mode,
              SuperResolutionTier tier,
              List<String> names,
              String dir, {
              int? width,
              int? height,
              String? hwdec,
              Set<String>? previousCacheFiles,
            }) async {
              markerCalls.add('write');
            },
        warmMarkerRemover:
            (
              String cacheDir,
              SuperResolutionMode mode,
              SuperResolutionTier tier,
              List<String> names,
              String dir, {
              int? width,
              int? height,
              String? hwdec,
            }) async {
              removerCalls.add('remove');
            },
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      backend.complete(0);
      await _waitFor(() => fallbacks.length == 1);
      expect(markerCalls, isEmpty, reason: '应用失败不能留下 warm marker');
      expect(removerCalls, isNotEmpty);
      expect(fallbacks.single, contains('普通播放'));
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('运行期 shader 错误回退删除对应 marker', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> removerCalls = <String>[];
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        warm: true,
        fallbacks: fallbacks,
        warmMarkerRemover:
            (
              String cacheDir,
              SuperResolutionMode mode,
              SuperResolutionTier tier,
              List<String> names,
              String dir, {
              int? width,
              int? height,
              String? hwdec,
            }) async {
              removerCalls.add(
                '$cacheDir|${mode.storageValue}|${tier.storageValue}|$width|$height|$hwdec',
              );
            },
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      platform.emitLog('error', '[shader] shaderc compile failed');
      await _waitFor(() => fallbacks.length == 1);
      await _waitFor(() => removerCalls.isNotEmpty);
      expect(
        removerCalls,
        contains('C:/cache/art_cnn/performance|art_cnn|performance|2560|1440|auto'),
      );
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('用户继续播放：立即恢复当前模式，编译成功后应用 ArtCNN 且不再暂停', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(player.state.playing, isFalse);

      await runtime.continuePlaybackDuringBackgroundCompile(player);
      expect(player.state.playing, isTrue);
      expect(runtime.isPausedForBackgroundCompile(player), isFalse);
      final int pauseCountBefore = platform.calls
          .where((String c) => c == 'pause')
          .length;

      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player.state.playing, isTrue);
      expect(
        platform.calls.where((String c) => c == 'pause').length,
        pauseCountBefore,
        reason: '用户继续播放后编译完成不应再次暂停',
      );
      runtime.dispose();
      await player.dispose();
    });

    test('手动暂停：编译完成后只下发 ArtCNN，不自动起播', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
        allowAutoPause: false,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(player.state.playing, isTrue);
      runtime.relinquishBackgroundCompilePause(player);
      await player.pause();
      expect(player.state.playing, isFalse);

      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player.state.playing, isFalse, reason: '手动暂停后不应自动起播');
      runtime.dispose();
      await player.dispose();
    });

    test('失败/超时：保持当前模式并恢复播放，回调失败且不自动重试', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<(String, SuperResolutionMode, SuperResolutionTier)>
      compileFailures = <(String, SuperResolutionMode, SuperResolutionTier)>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        compileFailures: compileFailures,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(player.state.playing, isFalse);

      backend.fail(0);
      await _waitFor(() => compileFailures.length == 1);
      expect(compileFailures.single.$1, contains('ArtCNN'));
      expect(compileFailures.single.$1, contains('失败'));
      expect(compileFailures.single.$2, SuperResolutionMode.off);
      expect(compileFailures.single.$3, SuperResolutionTier.performance);
      expect(player.state.playing, isTrue, reason: '失败后恢复自动暂停');
      expect(bridge.props['glsl-shaders'], isEmpty);
      expect(backend.requests.length, 1, reason: '不自动重试');
      runtime.dispose();
      await player.dispose();
    });

    test('后台编译失败后切流不会重放已回退的 ArtCNN', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<(String, SuperResolutionMode, SuperResolutionTier)>
      compileFailures = <(String, SuperResolutionMode, SuperResolutionTier)>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        compileFailures: compileFailures,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/A.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      backend.fail(0);
      await _waitFor(() => compileFailures.length == 1);
      expect(compileFailures.single.$2, SuperResolutionMode.off);

      runtime.setMediaContext(media: 'https://example.com/B.mp4');
      await runtime.onStreamChanged(
        player,
        expectPlaying: true,
        allowAutoPause: true,
      );
      await _pump();
      expect(backend.requests.length, 1, reason: '回退后切流不应重放 ArtCNN');
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('超时：回调失败并恢复播放，旧结果丢弃', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<(String, SuperResolutionMode, SuperResolutionTier)>
      compileFailures = <(String, SuperResolutionMode, SuperResolutionTier)>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        compileFailures: compileFailures,
        backgroundCompileTimeout: const Duration(milliseconds: 30),
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      await _waitFor(() => compileFailures.length == 1);
      expect(player.state.playing, isTrue);
      expect(bridge.props['glsl-shaders'], isEmpty);
      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], isEmpty);
      expect(compileFailures.length, 1);
      runtime.dispose();
      await player.dispose();
    });

    test('编译中切其他 GLSL：旧结果丢弃，新选择立即生效并恢复播放', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> states = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        states: states,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(player.state.playing, isFalse);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
        expectPlaying: false,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('Anime4K'),
      );
      expect(player.state.playing, isTrue, reason: '切到快着色器后恢复播放');
      expect(states.last, 'null');

      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], contains('Anime4K'));
      expect(bridge.props['glsl-shaders'], isNot(contains('ArtCNN')));
      runtime.dispose();
      await player.dispose();
    });

    test('编译中切关闭/硬件 VPP：旧结果丢弃，新选择立即生效', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.rtxVsr,
        tier: SuperResolutionTier.quality,
        expectPlaying: false,
      );
      await _waitFor(() => (bridge.props['vf'] ?? '').contains('d3d11vpp'));
      expect(player.state.playing, isTrue);
      backend.complete(0);
      await _pump();
      expect(bridge.props['vf'], contains('d3d11vpp'));
      expect(bridge.props['glsl-shaders'], isEmpty);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.off,
        tier: SuperResolutionTier.quality,
        expectPlaying: true,
      );
      await _waitFor(() => (bridge.props['vf'] ?? '').isEmpty);
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('编译中切 ArtCNN 档位：旧结果丢弃，新档位缓存命中直接应用', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        warmChecker: (
          String cacheDir,
          SuperResolutionMode mode,
          SuperResolutionTier tier,
          List<String> names,
          String dir, {
          int? width,
          int? height,
          String? hwdec,
        }) async => tier == SuperResolutionTier.quality,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.quality,
        expectPlaying: false,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F32'),
      );
      expect(player.state.playing, isTrue);
      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], contains('ArtCNN_C4F32'));
      expect(bridge.props['glsl-shaders'], isNot(contains('ArtCNN_C4F16')));
      runtime.dispose();
      await player.dispose();
    });

    test('编译中切 ArtCNN 档位：新档位冷缓存启动新编译，旧结果丢弃', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.quality,
        expectPlaying: false,
      );
      await _waitFor(() => backend.requests.length == 2);
      expect(backend.requests[1].shaderPaths.single, contains('ArtCNN_C4F32'));
      expect(player.state.playing, isFalse, reason: '新档位冷编译保持暂停');

      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], isEmpty, reason: '旧档位结果丢弃');

      backend.complete(1);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F32'),
      );
      expect(player.state.playing, isTrue);
      runtime.dispose();
      await player.dispose();
    });

    test('切流/切集：旧结果丢弃，新流重新判断缓存并启动编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/A.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);

      runtime.setMediaContext(media: 'https://example.com/B.mp4');
      await runtime.onStreamChanged(
        player,
        expectPlaying: true,
        allowAutoPause: true,
      );
      await _waitFor(() => backend.requests.length == 2);
      expect(backend.requests[1].media, 'https://example.com/B.mp4');
      expect(player.state.playing, isFalse);

      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], isEmpty, reason: '旧流结果不能应用到新流');

      backend.complete(1);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player.state.playing, isTrue);
      runtime.dispose();
      await player.dispose();
    });

    test('自动连播/预加载提升：不自动暂停，后台编译完成后应用', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/next.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
        allowAutoPause: false,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(platform.calls, isNot(contains('pause')));
      expect(player.state.playing, isTrue);

      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player.state.playing, isTrue);
      runtime.dispose();
      await player.dispose();
    });

    test('预加载提升：旧播放器编译结果丢弃，新播放器按当前选择重新应用', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform1 = FakePlatformPlayer();
      final Player player1 = _makePlayer(platform1);
      await player1.play();
      platform1.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/old.mp4');
      runtime.attachPlayer(
        player1,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
        allowAutoPause: false,
      );
      await _waitFor(() => backend.requests.length == 1);

      final FakePlatformPlayer platform2 = FakePlatformPlayer();
      final Player player2 = _makePlayer(platform2);
      await player2.play();
      platform2.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/new.mp4');
      runtime.attachPlayer(
        player2,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
        allowAutoPause: false,
      );
      await _waitFor(() => backend.requests.length == 2);
      expect(backend.requests[1].media, 'https://example.com/new.mp4');
      expect(platform2.calls, isNot(contains('pause')));

      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], isEmpty, reason: '旧播放器结果丢弃');

      backend.complete(1);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player2.state.playing, isTrue);
      runtime.dispose();
      await player1.dispose();
      await player2.dispose();
    });

    test('退页/返回主页：不等待编译，结果丢弃且无过期回调', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> states = <String>[];
      final List<String> fallbacks = <String>[];
      final List<(String, SuperResolutionMode, SuperResolutionTier)>
      compileFailures = <(String, SuperResolutionMode, SuperResolutionTier)>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        states: states,
        fallbacks: fallbacks,
        compileFailures: compileFailures,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      final int statesBefore = states.length;
      final int commandsBefore = bridge.commands.length;

      runtime.dispose();
      await player.dispose();
      backend.complete(0);
      await _pump();
      expect(bridge.commands.length, commandsBefore);
      expect(states.length, statesBefore);
      expect(fallbacks, isEmpty);
      expect(compileFailures, isEmpty);
    });

    test('cancelBackgroundCompile 丢弃结果且不等待旧 isolate', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> states = <String>[];
      final List<(String, SuperResolutionMode, SuperResolutionTier)>
      compileFailures = <(String, SuperResolutionMode, SuperResolutionTier)>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        states: states,
        compileFailures: compileFailures,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      final int statesBefore = states.length;
      runtime.cancelBackgroundCompile();
      expect(states.length, statesBefore + 1);
      expect(states.last, 'null');
      expect(runtime.isPausedForBackgroundCompile(player), isFalse);
      expect(player.state.playing, isFalse);
      await runtime.playUnlessBackgroundCompilePaused(player);
      expect(player.state.playing, isTrue);
      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], isEmpty);
      expect(compileFailures, isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('cancelBackgroundCompile 后恢复：重新启动冷缓存编译并恢复回退检测', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        fallbacks: fallbacks,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => backend.requests.length == 1);
      expect(player.state.playing, isFalse);

      runtime.cancelBackgroundCompile();
      backend.complete(0);
      await _pump();
      expect(bridge.props['glsl-shaders'], isEmpty);

      await runtime.resumeAfterBackgroundCompileCancel(player);
      await _waitFor(() => backend.requests.length == 2);
      expect(player.state.playing, isFalse, reason: '恢复时不再自动暂停或起播');
      backend.complete(1);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );

      platform.emitLog('error', '[shader] shaderc compile failed');
      await _waitFor(() => fallbacks.length == 1);
      expect(fallbacks.single, contains('普通播放'));
      expect(bridge.props['glsl-shaders'], isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('cancelBackgroundCompile 无后台编译时恢复只清抑制，不重放', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        fallbacks: fallbacks,
      );
      final _LogFakePlatformPlayer platform = _LogFakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('Anime4K'),
      );
      expect(backend.requests, isEmpty);

      runtime.cancelBackgroundCompile();
      await runtime.resumeAfterBackgroundCompileCancel(player);
      expect(backend.requests, isEmpty, reason: '没有后台编译时不应重放');

      platform.emitLog('error', 'shaderc output: error: compile failed');
      await _waitFor(() => fallbacks.length == 1);
      expect(fallbacks.single, contains('普通播放'));
      runtime.dispose();
      await player.dispose();
    });

    test('暂停等待期间用户继续播放：编译继续且最终保持播放', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Completer<void> pauseGate = Completer<void>();
      platform.onPause = () => pauseGate.future;
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => platform.calls.contains('pause'));
      expect(runtime.isPausedForBackgroundCompile(player), isTrue);

      final Future<void> continueFuture =
          runtime.continuePlaybackDuringBackgroundCompile(player);
      await _pump();
      expect(player.state.playing, isTrue);
      pauseGate.complete();
      await continueFuture;
      await _waitFor(() => backend.requests.length == 1);
      expect(
        player.state.playing,
        isTrue,
        reason: 'pause 完成后仍应保持用户接管后的播放态',
      );
      expect(runtime.isPausedForBackgroundCompile(player), isFalse);
      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player.state.playing, isTrue);
      runtime.dispose();
      await player.dispose();
    });

    test('暂停等待期间取消编译：恢复后仍会重新启动冷缓存编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Completer<void> pauseGate = Completer<void>();
      platform.onPause = () => pauseGate.future;
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => platform.calls.contains('pause'));

      runtime.cancelBackgroundCompile();
      pauseGate.complete();
      await _pump();
      expect(backend.requests, isEmpty);

      await runtime.resumeAfterBackgroundCompileCancel(player);
      await _waitFor(() => backend.requests.length == 1);
      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      runtime.dispose();
      await player.dispose();
    });

    test('onStreamChanged 清理期间切换模式：旧切流不覆盖新选择', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        warm: true,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('Anime4K'),
      );

      final Completer<void> cleanupGate = Completer<void>();
      bool gated = false;
      bridge.onCommand = (List<String> args) async {
        if (!gated &&
            args[1] == 'change-list' &&
            args[2] == 'glsl-shaders' &&
            args[3] == 'clr') {
          gated = true;
          await cleanupGate.future;
        }
      };
      final Future<void> streamChanged = runtime.onStreamChanged(
        player,
        expectPlaying: true,
      );
      await _waitFor(() => gated);
      final Future<bool> nextApply = runtime.apply(
        player: player,
        mode: SuperResolutionMode.fsrcnn,
        tier: SuperResolutionTier.performance,
      );
      cleanupGate.complete();
      await streamChanged;
      await nextApply;
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('FSRCNNX'),
      );
      expect(bridge.props['glsl-shaders'], contains('FSRCNNX'));
      expect(bridge.props['glsl-shaders'], isNot(contains('Anime4K')));
      runtime.dispose();
      await player.dispose();
    });

    test('apply 失败清理期间切换模式：旧失败不触发回退也不重置新选择', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> fallbacks = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        warm: true,
        fallbacks: fallbacks,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');

      bridge.failOnShaderSet = true;
      final Completer<void> cleanupGate = Completer<void>();
      bool gated = false;
      bridge.onCommand = (List<String> args) async {
        if (!gated &&
            args[1] == 'change-list' &&
            args[2] == 'glsl-shaders' &&
            args[3] == 'clr') {
          gated = true;
          await cleanupGate.future;
        }
      };
      final Future<bool> failedApply = runtime.apply(
        player: player,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
      );
      await _waitFor(() => gated);
      bridge.failOnShaderSet = false;
      final Future<bool> nextApply = runtime.apply(
        player: player,
        mode: SuperResolutionMode.fsrcnn,
        tier: SuperResolutionTier.performance,
      );
      cleanupGate.complete();
      expect(await failedApply, isFalse);
      expect(await nextApply, isTrue);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('FSRCNNX'),
      );
      expect(fallbacks, isEmpty);
      expect(bridge.props['glsl-shaders'], contains('FSRCNNX'));
      runtime.dispose();
      await player.dispose();
    });

    test('快着色器与硬件 VPP 直接下发，不走后台编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final List<String> states = <String>[];
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        states: states,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.anime4k,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('Anime4K'),
      );
      expect(backend.requests, isEmpty);
      expect(platform.calls, isNot(contains('pause')));
      expect(states, isEmpty);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.fsrcnn,
        tier: SuperResolutionTier.quality,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('FSRCNNX'),
      );
      expect(backend.requests, isEmpty);

      await runtime.apply(
        player: player,
        mode: SuperResolutionMode.rtxVsr,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(() => (bridge.props['vf'] ?? '').contains('d3d11vpp'));
      expect(backend.requests, isEmpty);
      runtime.dispose();
      await player.dispose();
    });

    test('缓存目录不可用时降级为直接下发，不启动后台编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
        cacheDirProvider: () async => '',
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(backend.requests, isEmpty);
      expect(platform.calls, isNot(contains('pause')));
      runtime.dispose();
      await player.dispose();
    });

    test('尺寸未知时等待首个有效 videoParams 再启动后台编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _pump();
      expect(backend.requests, isEmpty);
      expect(platform.calls, isNot(contains('pause')));

      platform.emitVideoSize(1280, 720);
      await _waitFor(() => backend.requests.length == 1);
      expect(backend.requests.single.width, 2560);
      expect(backend.requests.single.height, 1440);
      expect(platform.calls, contains('pause'));
      runtime.dispose();
      await player.dispose();
    });

    test('等待尺寸期间用户暂停：尺寸到达后不自动暂停也不自动起播', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      runtime.setMediaContext(media: 'https://example.com/v.mp4');
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _pump();
      expect(backend.requests, isEmpty);

      await player.pause();
      await _pump();
      final int pauseCount = platform.calls
          .where((String call) => call == 'pause')
          .length;
      platform.emitVideoSize(1280, 720);
      await _waitFor(() => backend.requests.length == 1);
      expect(
        platform.calls.where((String call) => call == 'pause').length,
        pauseCount,
        reason: '用户已暂停，不应再自动暂停',
      );
      backend.complete(0);
      await _waitFor(
        () => (bridge.props['glsl-shaders'] ?? '').contains('ArtCNN_C4F16'),
      );
      expect(player.state.playing, isFalse, reason: '编译完成不应自动起播');
      runtime.dispose();
      await player.dispose();
    });

    test('媒体上下文未就绪时等待 setMediaContext 再启动后台编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _pump();
      expect(backend.requests, isEmpty);

      runtime.setMediaContext(media: 'https://example.com/late.mp4');
      await _waitFor(() => backend.requests.length == 1);
      expect(backend.requests.single.media, 'https://example.com/late.mp4');
      runtime.dispose();
      await player.dispose();
    });

    test('取消旧后台编译后 setMediaContext 不启动旧 pending 编译', () async {
      final _FakeMpvBridge bridge = _FakeMpvBridge();
      final _FakePrecompileBackend backend = _FakePrecompileBackend();
      final SuperResolutionRuntime runtime = _makeRuntime(
        bridge: bridge,
        backend: backend,
      );
      final FakePlatformPlayer platform = FakePlatformPlayer();
      final Player player = _makePlayer(platform);
      await player.play();
      platform.emitVideoSize(1280, 720);
      runtime.attachPlayer(
        player,
        null,
        mode: SuperResolutionMode.artCnn,
        tier: SuperResolutionTier.performance,
        expectPlaying: true,
      );
      await _pump();
      expect(backend.requests, isEmpty);

      runtime.cancelBackgroundCompile();
      runtime.setMediaContext(media: 'https://example.com/new.mp4');
      await _pump();
      expect(backend.requests, isEmpty);
      runtime.dispose();
      await player.dispose();
    });
  });


  group('warm marker 可靠性', () {
    late Directory tempRoot;
    late Directory shaderDir;
    late Directory cacheDir;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('apex_sr_marker_');
      shaderDir = Directory('${tempRoot.path}${Platform.pathSeparator}shaders')
        ..createSync(recursive: true);
      cacheDir = Directory('${tempRoot.path}${Platform.pathSeparator}cache')
        ..createSync(recursive: true);
      File('${shaderDir.path}${Platform.pathSeparator}ArtCNN_C4F16.glsl')
          .writeAsStringSync('//!DESC ArtCNN C4F16\n');
    });

    tearDown(() {
      try {
        if (tempRoot.existsSync()) {
          tempRoot.deleteSync(recursive: true);
        }
      } catch (_) {
        // Windows 上偶发文件句柄尚未释放，忽略清理失败。
      }
    });

    String cachePath() => cacheDir.path.replaceAll('\\', '/');

    Future<void> writeCacheFile(
      String name, {
      String header = 'mpv shader cache v1\n',
    }) async {
      File('${cacheDir.path}${Platform.pathSeparator}$name')
          .writeAsStringSync('${header}payload');
    }

    Future<void> writeMarker({
      required int width,
      required int height,
      required String hwdec,
      Set<String>? previousCacheFiles,
    }) => defaultShaderCacheWarmMarker(
      cachePath(),
      SuperResolutionMode.artCnn,
      SuperResolutionTier.performance,
      <String>['ArtCNN_C4F16.glsl'],
      shaderDir.path,
      width: width,
      height: height,
      hwdec: hwdec,
      previousCacheFiles: previousCacheFiles,
    );

    List<File> readyFiles() => cacheDir
        .listSync()
        .whereType<File>()
        .where((File file) {
          final String name = file.path.split(Platform.pathSeparator).last;
          return name.startsWith('ready_') && name.endsWith('.json');
        })
        .toList();

    Future<bool> checkMarker({
      required int width,
      required int height,
      required String hwdec,
    }) => defaultShaderCacheWarmChecker(
      cachePath(),
      SuperResolutionMode.artCnn,
      SuperResolutionTier.performance,
      <String>['ArtCNN_C4F16.glsl'],
      shaderDir.path,
      width: width,
      height: height,
      hwdec: hwdec,
    );

    test('默认 ready 文件写在缓存目录内并记录指纹、尺寸、hwdec 与缓存文件清单', () async {
      await writeCacheFile('shader.cache');
      await writeMarker(width: 2560, height: 1440, hwdec: 'auto');
      expect(Directory('${cacheDir.path}_warm').existsSync(), isFalse);
      final List<File> ready = readyFiles();
      expect(ready, hasLength(1));
      final Map<String, dynamic> json =
          jsonDecode(ready.single.readAsStringSync()) as Map<String, dynamic>;
      expect(json['schema'], 1);
      expect(json['mode'], 'art_cnn');
      expect(json['tier'], 'performance');
      expect(json['width'], 2560);
      expect(json['height'], 1440);
      expect(json['hwdec'], 'auto');
      expect(json['renderer'], 'd3d11');
      expect(json['cacheHeader'], 'mpv shader cache v1');
      expect(json['files'], contains('shader.cache'));
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isTrue,
      );
    });

    test('分辨率或 hwdec 变化时 ready 失效', () async {
      await writeCacheFile('shader.cache');
      await writeMarker(width: 2560, height: 1440, hwdec: 'auto');
      expect(
        await checkMarker(width: 3840, height: 2160, hwdec: 'auto'),
        isFalse,
      );
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'd3d11va'),
        isFalse,
      );
    });

    test('缓存文件缺失或头部无效时 ready 失效', () async {
      await writeCacheFile('shader.cache');
      await writeMarker(width: 2560, height: 1440, hwdec: 'auto');
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isTrue,
      );

      await writeCacheFile('shader.cache', header: 'not a cache\n');
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isFalse,
      );

      File('${cacheDir.path}${Platform.pathSeparator}shader.cache')
          .deleteSync();
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isFalse,
      );
    });

    test('损坏的 ready JSON 判定为冷缓存', () async {
      await writeCacheFile('shader.cache');
      await writeMarker(width: 2560, height: 1440, hwdec: 'auto');
      final File ready = readyFiles().single;
      ready.writeAsStringSync('{not json');
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isFalse,
      );
    });

    test('previousCacheFiles 过滤旧缓存，只有新文件才写 ready', () async {
      await writeCacheFile('old.cache');
      await writeMarker(
        width: 2560,
        height: 1440,
        hwdec: 'auto',
        previousCacheFiles: <String>{'old.cache'},
      );
      expect(readyFiles(), isEmpty);
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isFalse,
      );

      await writeCacheFile('new.cache');
      await writeMarker(
        width: 2560,
        height: 1440,
        hwdec: 'auto',
        previousCacheFiles: <String>{'old.cache'},
      );
      final List<File> ready = readyFiles();
      expect(ready, hasLength(1));
      final Map<String, dynamic> json =
          jsonDecode(ready.single.readAsStringSync()) as Map<String, dynamic>;
      expect(json['files'], <String>['new.cache']);
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isTrue,
      );
    });

    test('默认 remover 删除对应 ready 后判定为冷缓存', () async {
      await writeCacheFile('shader.cache');
      await writeMarker(width: 2560, height: 1440, hwdec: 'auto');
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isTrue,
      );
      await defaultShaderCacheWarmMarkerRemover(
        cachePath(),
        SuperResolutionMode.artCnn,
        SuperResolutionTier.performance,
        <String>['ArtCNN_C4F16.glsl'],
        shaderDir.path,
        width: 2560,
        height: 1440,
        hwdec: 'auto',
      );
      expect(readyFiles(), isEmpty);
      expect(
        await checkMarker(width: 2560, height: 1440, hwdec: 'auto'),
        isFalse,
      );
    });

  });

}
