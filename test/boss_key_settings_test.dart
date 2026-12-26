import 'package:apexduanju/app_state/boss_key_prefs.dart';
import 'package:apexduanju/screens/playback_settings_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/setting_tile.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Finder _switchFor(String title) => find.descendant(
  of: find.widgetWithText(SettingTile, title),
  matching: find.byType(Switch),
);

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

Future<void> _runDesktopSettingsTest(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(theme: AppTheme.light, home: const PlaybackSettingsScreen()),
  );
  await tester.pumpAndSettle();

  await _scrollTo(tester, find.widgetWithText(SettingTile, '老板键'));
  expect(find.text('老板键'), findsWidgets);
  await tester.ensureVisible(_switchFor('老板键'));
  await tester.pumpAndSettle();
  await tester.tap(_switchFor('老板键'));
  await tester.pumpAndSettle();
  expect(bossKeyEnabledNotifier.value, isFalse);

  await tester.ensureVisible(_switchFor('隐藏时自动暂停'));
  await tester.pumpAndSettle();
  await tester.tap(_switchFor('隐藏时自动暂停'));
  await tester.pumpAndSettle();
  expect(bossAutoStopNotifier.value, isFalse);

  final SharedPreferences prefs = await SharedPreferences.getInstance();
  expect(prefs.getBool('bossKey.enabled.v1'), isFalse);
  expect(prefs.getBool('bossKey.autoStop.v1'), isFalse);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    bossKeyEnabledNotifier.value = true;
    bossAutoStopNotifier.value = true;
    bossKeyComboNotifier.value = BossKeyCombo.defaultCombo;
  });

  tearDown(() {
    bossKeyEnabledNotifier.value = true;
    bossAutoStopNotifier.value = true;
    bossKeyComboNotifier.value = BossKeyCombo.defaultCombo;
  });

  testWidgets('桌面下老板键与自动暂停开关可切换并落盘', (WidgetTester tester) async {
    // foundation 不变量检查先于 addTearDown，必须在用例体内复位。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await _runDesktopSettingsTest(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('组合键捕获弹窗选定新组合并落盘', (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const PlaybackSettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // 默认组合展示在组合键行。
      await _scrollTo(tester, find.text('组合键'));
      expect(find.text('Ctrl+Alt+B'), findsOneWidget);

      await tester.ensureVisible(find.text('组合键'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('组合键'));
      await tester.pumpAndSettle();
      expect(find.text('设置老板键组合'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await tester.pump();
      expect(find.text('Ctrl+Alt+K'), findsWidgets);

      await tester.tap(find.text('使用此组合'));
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

      expect(bossKeyComboNotifier.value.label, 'Ctrl+Alt+K');
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(
        BossKeyCombo.tryParse(prefs.getString('bossKey.combo.v1'))?.label,
        'Ctrl+Alt+K',
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('非桌面平台不展示老板键分区', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light, home: const PlaybackSettingsScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('老板键'), findsNothing);
    expect(find.text('隐藏时自动暂停'), findsNothing);
  });
}
