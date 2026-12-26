import 'dart:io';

import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/player/super_resolution.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
}
