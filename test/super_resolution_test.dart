import 'dart:convert';
import 'dart:io';

import 'package:apexduanju/app_state/playback_prefs.dart';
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

class _LogFakePlatformPlayer extends FakePlatformPlayer {
  void emitLog(String level, String text) {
    logController.add(PlayerLog(prefix: 'test', level: level, text: text));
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
    }) => defaultShaderCacheWarmMarker(
      cachePath(),
      SuperResolutionMode.artCnn,
      SuperResolutionTier.performance,
      <String>['ArtCNN_C4F16.glsl'],
      shaderDir.path,
      width: width,
      height: height,
      hwdec: hwdec,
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

  });

}
