import 'dart:async';

import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 自动连播的「无感」回归：
///
/// - 片尾播放器只发 playing(false)、之后才发 completed(true)，不能把这次
///   暂停当成用户暂停去唤出控制层，否则每次切集都会弹标题栏 + 进度条；
/// - 过渡期间不出现加载圈；
/// - 用户自己按暂停时控制层仍要常显；
/// - 桌面端开播后就预解析下一集（P1），切集不再现场取址。
void main() {
  late List<FakePlatformPlayer> created;
  late FakeClock clock;

  setUp(() {
    created = <FakePlatformPlayer>[];
    clock = FakeClock();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PlayerEnvironment environment() => PlayerEnvironment(
    now: clock.now,
    platformPlayerFactory: () {
      final FakePlatformPlayer player = FakePlatformPlayer();
      created.add(player);
      return player;
    },
  );

  /// mock 仓库带人为延迟，开流前还要等一帧再等 350ms：推进足够的时间。
  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  /// 桌面窗口尺寸：不走手机竖屏的上滑动画，链路最短。
  Future<void> pumpPlayer(
    WidgetTester tester, {
    PlaybackRepository? playback,
    Size size = const Size(1280, 720),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            playback ?? MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    await settle(tester);
  }

  /// 控制层实际透明度：控制层隐藏时控件仍在树上，只是 opacity=0。
  double controlsOpacity(WidgetTester tester) {
    return tester
        .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
        .opacity;
  }

  test('安卓片头预取在剩 30 秒且当前集缓冲充足时开始', () {
    bool eligible(int remaining, int ahead) => shouldPrefetchAndroidHead(
      remaining: Duration(seconds: remaining),
      bufferedAhead: Duration(seconds: ahead),
    );
    expect(eligible(31, 10), isFalse);
    expect(eligible(30, 2), isTrue);
    expect(eligible(29, 1), isFalse);
    expect(eligible(7, 2), isTrue);
    expect(eligible(1, 2), isFalse);
  });

  testWidgets('安卓竖屏自动下一集复用已出画的播放器并立即开流', (tester) async {
    await pumpPlayer(tester, size: const Size(390, 844));
    final player = created.single;
    player.emitVideoSize(360, 640);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(created, hasLength(1));
    expect(player.calls.where((call) => call.startsWith('open:')), hasLength(2));
    await settle(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('桌面全屏鼠标随控制层隐藏和唤醒', (tester) async {
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pumpPlayer(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 320));
    addTearDown(mouse.removePointer);
    final device = TestPointer(1, PointerDeviceKind.mouse).device;
    MouseCursor? cursor() => tester.binding.mouseTracker.debugDeviceActiveCursor(device);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await created.single.play();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);
    expect(cursor(), SystemMouseCursors.none);

    await mouse.moveTo(const Offset(610, 320));
    await tester.pumpAndSettle();
    expect(controlsOpacity(tester), 1);
    expect(cursor(), isNot(SystemMouseCursors.none));
    await mouse.moveTo(tester.getCenter(find.byTooltip('退出全屏').first));
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0, reason: '鼠标停在控制栏上不动，超时也应隐藏');
    expect(cursor(), SystemMouseCursors.none);
    // 移动鼠标重新唤出控制栏后，按钮仍可正常点击。
    await mouse.moveTo(tester.getCenter(find.byTooltip('清晰度').first));
    await tester.pump();
    expect(controlsOpacity(tester), 1);
    await tester.tap(find.byTooltip('清晰度').first);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    await mouse.moveTo(const Offset(600, 300));
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 1);
    expect(cursor(), isNot(SystemMouseCursors.none));
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    await mouse.moveTo(const Offset(620, 320));
    await tester.pump(const Duration(seconds: 4));
    expect(cursor(), SystemMouseCursors.none);

    await created.single.pause();
    await tester.pumpAndSettle();
    expect(controlsOpacity(tester), 1);
    expect(cursor(), isNot(SystemMouseCursors.none));
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byTooltip('全屏'), findsWidgets);
    expect(cursor(), isNot(SystemMouseCursors.none));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(cursor(), SystemMouseCursors.none);
  }, variant: TargetPlatformVariant({
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  }));

  testWidgets('触屏点按全屏按钮后控制层超时自动隐藏', (tester) async {
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    // tester.tap 默认使用触屏指针，模拟触屏点按底部全屏按钮。
    await tester.tap(find.byTooltip('全屏').first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('退出全屏'), findsWidgets);

    // 合成鼠标停在控制栏区域不动，不应冻结自动隐藏计时。
    final Offset position = tester.getCenter(find.byTooltip('退出全屏').first);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: position - const Offset(4, 0));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(position);
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);
  }, variant: TargetPlatformVariant({
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  }));

  testWidgets('按住画面超过自动隐藏时间时控制层不隐藏', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    expect(controlsOpacity(tester), 1);

    final TestGesture gesture = await tester.startGesture(
      const Offset(640, 300),
    );
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 1, reason: '按压期间不自动隐藏控制层');
    await gesture.cancel();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0, reason: '松手/取消后恢复自动隐藏');
  });

  testWidgets('桌面播放中退出全屏后控制层仍会超时隐藏', (tester) async {
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controlsOpacity(tester), 1);
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);
  }, variant: TargetPlatformVariant({
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  }));

  testWidgets('片尾自动连播不唤出控制层，也不闪加载圈', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    // 播放 4 秒让桌面控制层自动收起。
    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    // 片尾前会尝试截最后一帧遮挡黑屏；假播放器不支持截图时必须静默跳过。
    player.tickPosition(const Duration(minutes: 1, seconds: 59));
    await tester.pump();
    expect(tester.takeException(), isNull);

    player.emitEpisodeEnd();
    await tester.pump();
    expect(controlsOpacity(tester), 0, reason: '片尾暂停不是用户暂停');
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // 整个过渡期都不该弹出来（含等待解析与固定 350ms 的窗口）。
    await tester.pump(const Duration(milliseconds: 600));
    expect(controlsOpacity(tester), 0);

    // 下一集真正开流后也保持收起。
    await settle(tester);
    expect(
      player.calls.where((String call) => call.startsWith('open:')),
      hasLength(2),
      reason: '应已自动连播到下一集',
    );
    expect(controlsOpacity(tester), 0);
  });

  testWidgets('用户自己暂停仍然常显控制层', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    await player.pause();
    await tester.pump();
    expect(controlsOpacity(tester), greaterThan(0.5));
  });

  testWidgets('桌面端开播后预解析下一集', (WidgetTester tester) async {
    final _RecordingPlaybackRepository repo = _RecordingPlaybackRepository();
    await pumpPlayer(tester, playback: repo);

    expect(
      repo.resolved,
      contains('${mockHero.id}-ep2'),
      reason: 'Windows 也应提前解析下一集，切集不再现场取址',
    );
  });

  testWidgets('连播启动失败超时后恢复控制层', (WidgetTester tester) async {
    final _HangingPlaybackRepository repo = _HangingPlaybackRepository();
    await pumpPlayer(tester, playback: repo);
    final FakePlatformPlayer player = created.single;
    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    player.emitEpisodeEnd();
    await tester.pump();
    expect(controlsOpacity(tester), 0, reason: '过渡期先收起');

    // 下一集取址永远不返回：10 秒兜底应把控制层放出来。
    await tester.pump(const Duration(seconds: 11));
    await tester.pump(const Duration(milliseconds: 250));
    expect(controlsOpacity(tester), greaterThan(0.5));
  });

  test('片尾暂停的压制条件：只有确实会连播才压控制层', () {
    bool suppress({
      bool autoPlay = true,
      bool sleep = false,
      bool last = false,
      bool ended = true,
    }) {
      return shouldSuppressPauseControls(
        autoPlay: autoPlay,
        sleepTimerStopsAtEpisodeEnd: sleep,
        lastEpisode: last,
        episodeEnded: ended,
      );
    }

    expect(suppress(), isTrue);
    expect(suppress(ended: false), isFalse, reason: '普通暂停');
    expect(suppress(autoPlay: false), isFalse, reason: '关自动播放');
    expect(suppress(sleep: true), isFalse, reason: '定时播完本集');
    expect(suppress(last: true), isFalse, reason: '最后一集');
  });

  test('预加载窗口：片尾 8 秒到 1 秒之间才启动', () {
    bool start({
      Duration remaining = const Duration(seconds: 5),
      bool enabled = true,
      bool preloaded = false,
      bool preloading = false,
      bool mini = false,
      bool switching = false,
      bool loading = false,
      bool failed = false,
      bool autoAdvance = true,
    }) {
      return shouldStartPreload(
        enabled: enabled,
        alreadyPreloaded: preloaded,
        preloading: preloading,
        miniPlayer: mini,
        switchingQuality: switching,
        loading: loading,
        failedThisEpisode: failed,
        autoAdvanceExpected: autoAdvance,
        remaining: remaining,
      );
    }

    expect(start(), isTrue);
    expect(start(remaining: const Duration(seconds: 8)), isTrue);
    expect(start(remaining: const Duration(seconds: 1)), isTrue);
    expect(start(remaining: const Duration(seconds: 9)), isFalse);
    expect(start(remaining: const Duration(milliseconds: 500)), isFalse);
    expect(start(enabled: false), isFalse);
    expect(start(preloaded: true), isFalse);
    expect(start(preloading: true), isFalse);
    expect(start(mini: true), isFalse);
    expect(start(switching: true), isFalse);
    expect(start(loading: true), isFalse);
    expect(start(failed: true), isFalse);
    expect(start(autoAdvance: false), isFalse);
  });

  test('提升条件：预加载的必须是下一集', () {
    expect(
      shouldPromotePreload(
        hasPreload: true,
        preloadEpisode: 2,
        currentEpisode: 1,
      ),
      isTrue,
    );
    expect(
      shouldPromotePreload(
        hasPreload: true,
        preloadEpisode: 3,
        currentEpisode: 1,
      ),
      isFalse,
    );
    expect(
      shouldPromotePreload(
        hasPreload: false,
        preloadEpisode: 2,
        currentEpisode: 1,
      ),
      isFalse,
    );
  });
}

/// 下一集取址一直挂起，模拟连播启动时解析卡死。
class _HangingPlaybackRepository extends MockPlaybackRepository {
  @override
  Future<PlaybackBundle> resolve(String episodeId) {
    return episodeId.endsWith('-ep2')
        ? Completer<PlaybackBundle>().future
        : super.resolve(episodeId);
  }
}

/// 记录被解析的分集 id，用来验证预取确实发生在桌面端。
class _RecordingPlaybackRepository extends MockPlaybackRepository {
  final List<String> resolved = <String>[];

  @override
  Future<PlaybackBundle> resolve(String episodeId) {
    resolved.add(episodeId);
    return super.resolve(episodeId);
  }
}

