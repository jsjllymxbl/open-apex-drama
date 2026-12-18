import 'package:apexduanju/player/video_output.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('texture 在 Darwin/Windows 启用硬件加速，Linux 保持关闭', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(
        videoOutputConfiguration(
          VideoOutputMode.texture,
        ).enableHardwareAcceleration,
        true,
      );
    }
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(
      videoOutputConfiguration(
        VideoOutputMode.texture,
      ).enableHardwareAcceleration,
      false,
    );
  });
}
