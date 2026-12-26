import 'package:apexduanju/player/super_resolution.dart';
import 'package:apexduanju/theme/app_colors.dart';
import 'package:apexduanju/widgets/player_sheet_header.dart';
import 'package:apexduanju/widgets/super_resolution_sheet.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<List<(SuperResolutionMode, SuperResolutionTier)>> pumpSheet(
    WidgetTester tester, {
    SuperResolutionMode initialMode = SuperResolutionMode.off,
    SuperResolutionTier initialTier = SuperResolutionTier.performance,
    Size size = const Size(1000, 800),
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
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

  group('超分辨率弹窗', () {
    testWidgets('弹窗展示 6 个选项与两档切换：非关闭模式切档位应用并关闭，模式切换应用并关闭', (WidgetTester tester) async {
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

    testWidgets('非 Windows 平台弹窗只保留关闭选项', (WidgetTester tester) async {
      await pumpSheet(tester, platform: TargetPlatform.android);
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

    testWidgets('点击已选中的模型不响应且不关闭', (WidgetTester tester) async {
      final events = await pumpSheet(
        tester,
        initialMode: SuperResolutionMode.rtxVsr,
      );
      await tester.tap(find.byKey(const ValueKey<String>('sr-mode-rtx_vsr')));
      await tester.pumpAndSettle();
      expect(events, isEmpty);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('关闭模式下切档位不关闭弹窗，切模式关闭', (WidgetTester tester) async {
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

    testWidgets('点击已选中档位不响应且不关闭', (WidgetTester tester) async {
      final events = await pumpSheet(
        tester,
        initialMode: SuperResolutionMode.artCnn,
      );
      await tester.tap(find.byKey(const ValueKey<String>('sr-tier-performance')));
      await tester.pumpAndSettle();
      expect(events, isEmpty);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('窄窗口下档位警示文案省略不溢出', (WidgetTester tester) async {
      await pumpSheet(tester, size: const Size(360, 640));
      expect(find.text('图形性能不足时可能卡顿'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('矮窗口下弹窗无布局溢出', (WidgetTester tester) async {
      await pumpSheet(tester, size: const Size(800, 360));
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('关闭'), findsOneWidget);
      expect(
        tester.getRect(find.byType(BottomSheet)).height,
        lessThanOrEqualTo(360),
      );
    });

    testWidgets('弹窗高度贴合内容：标题贴近顶边、底部无多余空白带', (WidgetTester tester) async {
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
}
