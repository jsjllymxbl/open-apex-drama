import 'dart:async';

import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/player/shader_precompile.dart';
import 'package:apexduanju/player/super_resolution.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_colors.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/player_sheet_header.dart';
import 'package:apexduanju/widgets/super_resolution_sheet.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

class _UiFakeMpvBridge implements SuperResolutionMpvBridge {
  final List<List<String>> commands = <List<String>>[];
  final Map<String, String> props = <String, String>{
    'vf': '',
    'glsl-shaders': '',
    'dwidth': '1280',
    'dheight': '720',
  };

  @override
  Future<void> waitReady() async {}

  @override
  Future<void> command(List<String> args) async {
    commands.add(List<String>.of(args));
    if (args[1] == 'vf') {
      if (args[2] == 'remove') {
        props['vf'] = '';
      } else if (args[2] == 'append') {
        props['vf'] = args[3];
      }
    } else if (args[1] == 'change-list' && args[2] == 'glsl-shaders') {
      if (args[3] == 'clr') {
        props['glsl-shaders'] = '';
      } else if (args[3] == 'set') {
        props['glsl-shaders'] = args[4];
      }
    }
  }

  @override
  Future<String> getProperty(String property) async => props[property] ?? '';

  @override
  Future<void> setProperty(String property, String value) async {
    props[property] = value;
  }
}

class _UiFakeBackend implements ShaderPrecompileBackend {
  final List<ShaderPrecompileRequest> requests = <ShaderPrecompileRequest>[];
  final List<Completer<ShaderPrecompileResult>> _completers =
      <Completer<ShaderPrecompileResult>>[];

  @override
  Future<ShaderPrecompileResult> compile(ShaderPrecompileRequest request) {
    requests.add(request);
    final Completer<ShaderPrecompileResult> completer =
        Completer<ShaderPrecompileResult>();
    _completers.add(completer);
    return completer.future;
  }

  void complete(int index) {
    final Completer<ShaderPrecompileResult> completer = _completers[index];
    if (!completer.isCompleted) {
      completer.complete(
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
    }
  }
}

SuperResolutionRuntimeFactory _fakeRuntimeFactory(
  _UiFakeMpvBridge bridge,
  _UiFakeBackend backend,
) =>
    ({
      void Function(String message)? onFallback,
      void Function(String? shaderLabel)? onBackgroundCompileStateChanged,
      void Function(
        String message,
        SuperResolutionMode mode,
        SuperResolutionTier tier,
      )?
      onBackgroundCompileFailed,
    }) => SuperResolutionRuntime(
      bridgeFactory: (_) => bridge,
      shaderPreparer: (_) async => r'C:\shaders',
      shaderCacheDirProvider: () async => 'C:/cache',
      shaderCacheWarmChecker: (
        String cacheDir,
        SuperResolutionMode mode,
        SuperResolutionTier tier,
        List<String> names,
        String dir, {
        int? width,
        int? height,
        String? hwdec,
      }) async => false,
      shaderCacheWarmMarker: (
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
      textureSizeSetter: (_, _, _) async {},
      precompileBackend: backend,
      onFallback: onFallback,
      onBackgroundCompileStateChanged: onBackgroundCompileStateChanged,
      onBackgroundCompileFailed: onBackgroundCompileFailed,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    superResolutionModeNotifier.value = 'off';
    superResolutionTierNotifier.value = 'performance';
  });

  Future<void> runPlatform(
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<List<(SuperResolutionMode, SuperResolutionTier)>> pumpSheet(
    WidgetTester tester, {
    SuperResolutionMode initialMode = SuperResolutionMode.off,
    SuperResolutionTier initialTier = SuperResolutionTier.performance,
    Size size = const Size(1000, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<(SuperResolutionMode, SuperResolutionTier)> events =
        <(SuperResolutionMode, SuperResolutionTier)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: ElevatedButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  backgroundColor: AppTokens.immersiveSurface,
                  isScrollControlled: true,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(18),
                    ),
                  ),
                  builder: (_) => SuperResolutionSheet(
                    initialMode: initialMode,
                    initialTier: initialTier,
                    onChanged: (SuperResolutionMode m, SuperResolutionTier t) =>
                        events.add((m, t)),
                  ),
                ),
                child: const Text('open-sr'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-sr'));
    await tester.pumpAndSettle();
    return events;
  }

  Future<void> pumpPlayerUi(
    WidgetTester tester, {
    PlayerEnvironment? environment,
    SuperResolutionRuntimeFactory? superResolutionRuntimeFactory,
  }) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: PlayerScreen(
            drama: mockHero,
            environment: environment ?? PlayerEnvironment.live,
            superResolutionRuntimeFactory: superResolutionRuntimeFactory,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
    }
  }

  Future<void> pumpPlayerHost(
    WidgetTester tester, {
    required PlayerEnvironment environment,
    required SuperResolutionRuntimeFactory superResolutionRuntimeFactory,
  }) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerScreen(
                        drama: mockHero,
                        environment: environment,
                        superResolutionRuntimeFactory:
                            superResolutionRuntimeFactory,
                      ),
                    ),
                  ),
                  child: const Text('play'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openPlayerFromHost(WidgetTester tester) async {
    await tester.tap(find.text('play'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
  }

  Future<void> waitForBackend(
    WidgetTester tester,
    _UiFakeBackend backend,
  ) async {
    for (int i = 0; i < 40 && backend.requests.isEmpty; i++) {
      await tester.pump();
    }
    expect(backend.requests, isNotEmpty, reason: '后台编译应已启动');
  }

  Future<void> waitForHint(WidgetTester tester) async {
    for (
      int i = 0;
      i < 40 &&
          find
              .byKey(const Key('sr-background-compile-hint'))
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.pump();
    }
    expect(find.byKey(const Key('sr-background-compile-hint')), findsOneWidget);
  }

  double bottomSpeedLeft(WidgetTester tester) {
    final List<double> xs = <double>[
      for (final Element e in find.text('倍速').evaluate())
        if (tester.getTopLeft(find.byWidget(e.widget)).dy > 600)
          tester.getTopLeft(find.byWidget(e.widget)).dx,
    ];
    expect(xs, isNotEmpty, reason: '底部非紧凑控制栏应有倍速文字');
    return xs.first;
  }

  group('超分辨率弹窗', () {
    testWidgets('弹窗展示 6 个选项与两档切换：非关闭模式切档位应用并关闭，模式切换应用并关闭', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        final events = await pumpSheet(
          tester,
          initialMode: SuperResolutionMode.artCnn,
        );

        expect(find.text('超分辨率'), findsOneWidget);
        expect(find.text('选择后应用'), findsOneWidget);
        final Text warning = tester.widget<Text>(find.text('图形性能不足时可能卡顿'));
        expect(warning.style?.color, Colors.white.withValues(alpha: 0.58));
        expect(warning.style?.fontSize, 11.5);
        expect(find.textContaining('后台编译'), findsOneWidget);
        for (final SuperResolutionMode mode in SuperResolutionMode.values) {
          expect(
            find.byKey(ValueKey<String>('sr-mode-${mode.storageValue}')),
            findsOneWidget,
          );
        }

        final Rect leftPill = tester.getRect(
          find.byKey(const ValueKey<String>('sr-tier-performance')),
        );
        final Rect rightPill = tester.getRect(
          find.byKey(const ValueKey<String>('sr-tier-quality')),
        );
        final Rect frame = tester.getRect(
          find.byKey(const ValueKey<String>('sr-tier-frame')),
        );
        expect(rightPill.top - frame.top, closeTo(4, 0.01));
        expect(frame.bottom - rightPill.bottom, closeTo(4, 0.01));
        expect(leftPill.left - frame.left, closeTo(4, 0.01));
        expect(frame.right - rightPill.right, closeTo(4, 0.01));

        await tester.tap(find.byKey(const ValueKey<String>('sr-tier-quality')));
        await tester.pumpAndSettle();
        expect(events, <(SuperResolutionMode, SuperResolutionTier)>[
          (SuperResolutionMode.artCnn, SuperResolutionTier.quality),
        ]);
        expect(find.byType(BottomSheet), findsNothing, reason: '切档位后关闭弹窗');

        await tester.tap(find.text('open-sr'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('sr-mode-rtx_vsr')));
        await tester.pumpAndSettle();
        expect(events.last, (
          SuperResolutionMode.rtxVsr,
          SuperResolutionTier.performance,
        ));
        expect(find.byType(BottomSheet), findsNothing, reason: '点模型卡片后关闭弹窗');
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('非 Windows 平台弹窗只保留关闭选项', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.android, () async {
        await pumpSheet(tester);
        expect(find.byKey(const ValueKey<String>('sr-mode-off')), findsOneWidget);
        for (final SuperResolutionMode mode in SuperResolutionMode.values) {
          if (mode == SuperResolutionMode.off) continue;
          expect(
            find.byKey(ValueKey<String>('sr-mode-${mode.storageValue}')),
            findsNothing,
            reason: 'Android 不应展示 ${mode.label}',
          );
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('点击已选中的模型不响应且不关闭', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        final events = await pumpSheet(
          tester,
          initialMode: SuperResolutionMode.rtxVsr,
        );
        await tester.tap(find.byKey(const ValueKey<String>('sr-mode-rtx_vsr')));
        await tester.pumpAndSettle();
        expect(events, isEmpty);
        expect(find.byType(BottomSheet), findsOneWidget);
      });
    });

    testWidgets('关闭模式下切档位不关闭弹窗，切模式关闭', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        final events = await pumpSheet(
          tester,
          initialMode: SuperResolutionMode.off,
        );
        await tester.tap(find.byKey(const ValueKey<String>('sr-tier-quality')));
        await tester.pumpAndSettle();
        expect(events, <(SuperResolutionMode, SuperResolutionTier)>[
          (SuperResolutionMode.off, SuperResolutionTier.quality),
        ]);
        expect(find.byType(BottomSheet), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('sr-tier-quality')));
        await tester.pumpAndSettle();
        expect(events, hasLength(1));
        expect(find.byType(BottomSheet), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('sr-mode-art_cnn')));
        await tester.pumpAndSettle();
        expect(events.last, (
          SuperResolutionMode.artCnn,
          SuperResolutionTier.quality,
        ));
        expect(find.byType(BottomSheet), findsNothing);
      });
    });

    testWidgets('点击已选中档位不响应且不关闭', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        final events = await pumpSheet(
          tester,
          initialMode: SuperResolutionMode.artCnn,
        );
        await tester.tap(find.byKey(const ValueKey<String>('sr-tier-performance')));
        await tester.pumpAndSettle();
        expect(events, isEmpty);
        expect(find.byType(BottomSheet), findsOneWidget);
      });
    });

    testWidgets('窄窗口下档位警示文案省略不溢出', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        await pumpSheet(tester, size: const Size(360, 640));
        expect(find.text('图形性能不足时可能卡顿'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('矮窗口下弹窗无布局溢出', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        await pumpSheet(tester, size: const Size(800, 360));
        expect(tester.takeException(), isNull);
        expect(find.byTooltip('关闭'), findsOneWidget);
        expect(
          tester.getRect(find.byType(BottomSheet)).height,
          lessThanOrEqualTo(360),
        );
      });
    });

    testWidgets('弹窗高度贴合内容：标题贴近顶边、底部无多余空白带', (WidgetTester tester) async {
      await runPlatform(TargetPlatform.windows, () async {
        const mode = SuperResolutionMode.artCnn;
        await pumpSheet(tester, initialMode: mode, size: const Size(1000, 800));
        final Rect sheet = tester.getRect(find.byType(BottomSheet));
        final Rect header = tester.getRect(find.byType(PlayerSheetHeader));
        final Rect desc = tester.getRect(find.text(mode.description));

        expect(header.top - sheet.top, lessThan(30));
        expect(sheet.bottom - desc.bottom, lessThan(30));
        expect(sheet.height, lessThan(430));
        expect(tester.takeException(), isNull);
      });
    });
  });

  group('播放页超分入口与后台编译提示', () {
    testWidgets('Windows 纯 UI 控制栏：超分按钮在倍速左侧，点开弹窗并记住偏好', (
      WidgetTester tester,
    ) async {
      await runPlatform(TargetPlatform.windows, () async {
        await pumpPlayerUi(tester);

        final Finder srButton = find.byTooltip('超分辨率');
        expect(srButton, findsOneWidget);
        final double srLeft = tester.getTopLeft(srButton).dx;
        expect(srLeft, lessThan(bottomSpeedLeft(tester)));

        await tester.tap(srButton);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.text('选择后应用'), findsOneWidget);
        expect(find.text('图形性能不足时可能卡顿'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('sr-mode-anime4k')));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        final Icon icon = tester.widget<Icon>(
          find.descendant(of: srButton, matching: find.byType(Icon)),
        );
        expect(icon.color, AppTokens.immersiveAccent, reason: '开启后按钮图标高亮');
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('playback.superResolutionMode.v1'), 'anime4k');
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('Windows 有 FakePlayer 时底部 _PlaybackProgress 同样在倍速左侧显示超分', (
      WidgetTester tester,
    ) async {
      await runPlatform(TargetPlatform.windows, () async {
        final FakePlatformPlayer fake = FakePlatformPlayer();
        await pumpPlayerUi(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
        );
        final Finder srButton = find.byTooltip('超分辨率');
        expect(srButton, findsOneWidget);
        expect(
          tester.getTopLeft(srButton).dx,
          lessThan(bottomSpeedLeft(tester)),
        );
      });
    });

    testWidgets('非 Windows 平台不显示超分按钮（即便本地存有开启偏好）', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'rtx_vsr',
      });
      await runPlatform(TargetPlatform.android, () async {
        await loadPlaybackPrefs();
        expect(superResolutionModeNotifier.value, 'off');
        await pumpPlayerUi(tester);
        expect(find.byTooltip('超分辨率'), findsNothing);
        expect(bottomSpeedLeft(tester), greaterThan(0));
      });
    });

    testWidgets('冷缓存 ArtCNN：自动暂停并显示新提示，可继续播放，编译完成后应用', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerUi(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        fake.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);
        await tester.pump();

        expect(
          find.text('正在后台编译 ArtCNN 着色器，可继续播放或切换其他选项，完成后自动应用'),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: find.byKey(const Key('sr-background-compile-hint')),
            matching: find.byType(IgnorePointer),
          ),
          findsWidgets,
          reason: '提示必须是非阻塞的',
        );
        expect(fake.state.playing, isFalse, reason: '冷编译先自动暂停');

        final Finder playButton = find.byTooltip('播放');
        expect(playButton, findsOneWidget, reason: '继续播放入口必须可用');
        await tester.tap(playButton);
        await tester.pump();
        expect(fake.state.playing, isTrue, reason: '用户可立即继续播放');
        expect(
          find.byKey(const Key('sr-background-compile-hint')),
          findsOneWidget,
          reason: '继续播放后后台编译仍在进行',
        );
        final int pauseCount = fake.calls
            .where((String c) => c == 'pause')
            .length;

        backend.complete(0);
        for (
          int i = 0;
          i < 40 && (bridge.props['glsl-shaders'] ?? '').isEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(bridge.props['glsl-shaders'], contains('ArtCNN_C4F16'));
        expect(fake.state.playing, isTrue);
        expect(
          fake.calls.where((String c) => c == 'pause').length,
          pauseCount,
          reason: '用户继续播放后编译完成不应再次暂停',
        );
        for (
          int i = 0;
          i < 40 &&
              find
                  .byKey(const Key('sr-background-compile-hint'))
                  .evaluate()
                  .isNotEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(
          find.byKey(const Key('sr-background-compile-hint')),
          findsNothing,
        );
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('编译中切换其他超分选项：立即生效，旧结果丢弃，提示消失', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerUi(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        fake.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);
        expect(fake.state.playing, isFalse);

        await tester.tap(find.byTooltip('超分辨率'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const ValueKey<String>('sr-mode-anime4k')));
        await tester.pump();
        for (
          int i = 0;
          i < 40 && (bridge.props['glsl-shaders'] ?? '').isEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(bridge.props['glsl-shaders'], contains('Anime4K'));
        expect(fake.state.playing, isTrue, reason: '切到快着色器后恢复播放');
        expect(
          find.byKey(const Key('sr-background-compile-hint')),
          findsNothing,
        );

        backend.complete(0);
        for (int i = 0; i < 20; i++) {
          await tester.pump();
        }
        expect(bridge.props['glsl-shaders'], contains('Anime4K'));
        expect(bridge.props['glsl-shaders'], isNot(contains('ArtCNN')));
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('playback.superResolutionMode.v1'), 'anime4k');
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('编译中手动暂停：编译完成后只下发 ArtCNN，不自动起播', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerUi(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        fake.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);

        await tester.tap(find.byTooltip('播放'));
        await tester.pump();
        expect(fake.state.playing, isTrue);
        await tester.tap(find.byTooltip('暂停'));
        await tester.pump();
        expect(fake.state.playing, isFalse);

        backend.complete(0);
        for (
          int i = 0;
          i < 40 && (bridge.props['glsl-shaders'] ?? '').isEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(bridge.props['glsl-shaders'], contains('ArtCNN_C4F16'));
        expect(fake.state.playing, isFalse, reason: '手动暂停后不应自动起播');
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('自动连播：不进入自动暂停，后台编译完成后应用', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerUi(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        fake.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);
        backend.complete(0);
        for (
          int i = 0;
          i < 40 && (bridge.props['glsl-shaders'] ?? '').isEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(fake.state.playing, isTrue);
        for (
          int i = 0;
          i < 40 &&
              find
                  .byKey(const Key('sr-background-compile-hint'))
                  .evaluate()
                  .isNotEmpty;
          i++
        ) {
          await tester.pump();
        }

        final int pauseCount = fake.calls
            .where((String c) => c == 'pause')
            .length;
        fake.emitEpisodeEnd();
        await tester.pump();
        for (int i = 0; i < 60 && backend.requests.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(backend.requests.length, 2, reason: '自动连播新流冷缓存启动后台编译');
        expect(
          fake.calls.where((String c) => c == 'pause').length,
          pauseCount,
          reason: '自动连播不进入自动暂停',
        );
        expect(fake.state.playing, isTrue);
        await waitForHint(tester);
        backend.complete(1);
        for (
          int i = 0;
          i < 40 && (bridge.props['glsl-shaders'] ?? '').isEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(bridge.props['glsl-shaders'], contains('ArtCNN_C4F16'));
        expect(fake.state.playing, isTrue);
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('手动继续播放后片尾自动切集：旧后台编译未完成也立即作废', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerUi(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        fake.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);
        expect(fake.state.playing, isFalse, reason: '冷缓存先自动暂停');

        await tester.tap(find.byTooltip('播放'));
        await tester.pump();
        expect(fake.state.playing, isTrue, reason: '用户手动继续播放');
        expect(backend.requests.length, 1);

        fake.emitEpisodeEnd();
        await tester.pump();
        for (int i = 0; i < 60 && backend.requests.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(backend.requests.length, 2, reason: '新集应启动自己的后台编译');
        expect(fake.state.playing, isTrue);

        backend.complete(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          bridge.props['glsl-shaders'],
          isEmpty,
          reason: '旧集未完成的编译结果不能落到新集',
        );

        backend.complete(1);
        for (
          int i = 0;
          i < 40 && (bridge.props['glsl-shaders'] ?? '').isEmpty;
          i++
        ) {
          await tester.pump();
        }
        expect(bridge.props['glsl-shaders'], contains('ArtCNN_C4F16'));
        expect(fake.state.playing, isTrue);
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('编译中退页再进入同一集：按全新播放器处理，不接管旧现场', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final List<FakePlatformPlayer> fakes = <FakePlatformPlayer>[];
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerHost(
          tester,
          environment: PlayerEnvironment(
            platformPlayerFactory: () {
              final FakePlatformPlayer fake = FakePlatformPlayer();
              fakes.add(fake);
              return fake;
            },
          ),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        await openPlayerFromHost(tester);
        expect(fakes, hasLength(1));
        fakes.first.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);

        await tester.tap(find.byTooltip('返回'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(fakes.first.disposed, isTrue);
        backend.complete(0);
        await tester.pump();

        await tester.tap(find.text('play'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(fakes.length, greaterThanOrEqualTo(2));
        expect(fakes[1].disposed, isFalse);
        fakes[1].emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        expect(backend.requests.length, 2, reason: '新播放器重新启动后台编译');
        backend.complete(1);
        for (int i = 0; i < 20; i++) {
          await tester.pump();
        }
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('编译中退页：不等待编译，直接销毁播放器，结果丢弃', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'playback.superResolutionMode.v1': 'art_cnn',
      });
      await runPlatform(TargetPlatform.windows, () async {
        await loadPlaybackPrefs();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final _UiFakeMpvBridge bridge = _UiFakeMpvBridge();
        final _UiFakeBackend backend = _UiFakeBackend();
        await pumpPlayerHost(
          tester,
          environment: PlayerEnvironment(platformPlayerFactory: () => fake),
          superResolutionRuntimeFactory: _fakeRuntimeFactory(bridge, backend),
        );
        await openPlayerFromHost(tester);
        fake.emitVideoSize(1280, 720);
        await tester.pump();
        await waitForBackend(tester, backend);
        await waitForHint(tester);
        final int commandsBefore = bridge.commands.length;

        await tester.tap(find.byTooltip('返回'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(fake.disposed, isTrue, reason: '退页不等待后台编译');
        expect(find.text('play'), findsOneWidget);

        backend.complete(0);
        for (int i = 0; i < 20; i++) {
          await tester.pump();
        }
        expect(bridge.commands.length, commandsBefore);
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    });
  });
}
