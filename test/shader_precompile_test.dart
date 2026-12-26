import 'dart:async';
import 'dart:io';

import 'package:apexduanju/player/shader_precompile.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('后台着色器预编译后端', () {
    test('未实现平台选择不支持后端', () async {
      final ShaderPrecompileBackend backend =
          shaderPrecompileBackendForPlatform(TargetPlatform.macOS);
      expect(backend, isA<UnsupportedShaderPrecompileBackend>());
      final ShaderPrecompileResult result = await backend.compile(
        const ShaderPrecompileRequest(
          shaderPaths: <String>['C:/shaders/ArtCNN_C4F16.glsl'],
          cacheDir: 'C:/cache',
          media: 'C:/video.mp4',
          width: 1280,
          height: 720,
        ),
      );
      expect(result.success, isFalse);
      expect(result.error, contains('暂不支持'));
    });

    test('Windows 平台选择 Windows 后端', () {
      expect(
        shaderPrecompileBackendForPlatform(TargetPlatform.windows),
        isA<WindowsShaderPrecompileBackend>(),
      );
    });

    test('其他非 Windows 平台选择不支持后端', () async {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.linux,
        TargetPlatform.android,
        TargetPlatform.iOS,
      ]) {
        final ShaderPrecompileBackend backend =
            shaderPrecompileBackendForPlatform(platform);
        expect(backend, isA<UnsupportedShaderPrecompileBackend>());
        final ShaderPrecompileResult result = await backend.compile(
          const ShaderPrecompileRequest(
            shaderPaths: <String>['C:/shaders/ArtCNN_C4F16.glsl'],
            cacheDir: 'C:/cache',
            media: 'C:/video.mp4',
            width: 1280,
            height: 720,
          ),
        );
        expect(result.success, isFalse);
        expect(result.error, contains('暂不支持'));
      }
    });
  });

  group('ShaderPrecompileRequest', () {
    const ShaderPrecompileRequest valid = ShaderPrecompileRequest(
      shaderPaths: <String>['C:/shaders/ArtCNN_C4F16.glsl'],
      cacheDir: 'C:/cache',
      media: 'C:/video.mp4',
      width: 1280,
      height: 720,
    );

    test('合法请求通过校验', () {
      expect(valid.validate(), isNull);
    });

    test('空着色器路径、缓存目录、媒体、尺寸和超时均被拒绝', () {
      expect(
        const ShaderPrecompileRequest(
          shaderPaths: <String>[],
          cacheDir: 'C:/cache',
          media: 'C:/video.mp4',
          width: 1280,
          height: 720,
        ).validate(),
        isNotNull,
      );
      expect(
        const ShaderPrecompileRequest(
          shaderPaths: <String>['C:/shader.glsl'],
          cacheDir: ' ',
          media: 'C:/video.mp4',
          width: 1280,
          height: 720,
        ).validate(),
        isNotNull,
      );
      expect(
        const ShaderPrecompileRequest(
          shaderPaths: <String>['C:/shader.glsl'],
          cacheDir: 'C:/cache',
          media: '',
          width: 1280,
          height: 720,
        ).validate(),
        isNotNull,
      );
      expect(
        const ShaderPrecompileRequest(
          shaderPaths: <String>['C:/shader.glsl'],
          cacheDir: 'C:/cache',
          media: 'C:/video.mp4',
          width: 0,
          height: 720,
        ).validate(),
        isNotNull,
      );
      expect(
        const ShaderPrecompileRequest(
          shaderPaths: <String>['C:/shader.glsl'],
          cacheDir: 'C:/cache',
          media: 'C:/video.mp4',
          width: 1280,
          height: 720,
          timeout: Duration.zero,
        ).validate(),
        isNotNull,
      );
    });
  });

  group('Windows 选项与结果', () {
    test('选项与主播放器对齐，extraOptions 可覆盖', () {
      const ShaderPrecompileRequest request = ShaderPrecompileRequest(
        shaderPaths: <String>['C:/a.glsl', 'C:/b.glsl'],
        cacheDir: 'C:/cache',
        media: 'C:/video.mp4',
        width: 1280,
        height: 720,
        hwdec: 'auto-safe',
        extraOptions: <String, String>{'dither': 'yes'},
      );
      final Map<String, String> options = buildWindowsShaderPrecompileOptions(
        request,
      );
      expect(options['vo'], 'libmpv');
      expect(options['gpu-api'], 'd3d11');
      expect(options['hwdec'], 'auto-safe');
      expect(options['gpu-shader-cache'], 'yes');
      expect(options['gpu-shader-cache-dir'], 'C:/cache');
      expect(options['glsl-shaders'], 'C:/a.glsl;C:/b.glsl');
      expect(options['dither'], 'yes');
    });

    test('请求头映射为 http-header-fields，空请求头不写该选项', () {
      const ShaderPrecompileRequest withHeaders = ShaderPrecompileRequest(
        shaderPaths: <String>['C:/a.glsl'],
        cacheDir: 'C:/cache',
        media: 'https://example.com/v.mp4',
        width: 1280,
        height: 720,
        headers: <String, String>{'User-Agent': 'ApexTest', 'X-Token': 'abc'},
      );
      final Map<String, String> options = buildWindowsShaderPrecompileOptions(
        withHeaders,
      );
      expect(
        options['http-header-fields'],
        'User-Agent: ApexTest,X-Token: abc',
      );
      const ShaderPrecompileRequest noHeaders = ShaderPrecompileRequest(
        shaderPaths: <String>['C:/a.glsl'],
        cacheDir: 'C:/cache',
        media: 'https://example.com/v.mp4',
        width: 1280,
        height: 720,
      );
      expect(
        buildWindowsShaderPrecompileOptions(noHeaders)
            .containsKey('http-header-fields'),
        isFalse,
      );
    });

    test('失败结果字段一致', () {
      const ShaderPrecompileResult result = ShaderPrecompileResult.failure(
        'boom',
        elapsed: Duration(milliseconds: 12),
      );
      expect(result.success, isFalse);
      expect(result.cacheWarmed, isFalse);
      expect(result.error, 'boom');
      expect(result.elapsed, const Duration(milliseconds: 12));
    });

    test('非法请求不启动 isolate，直接返回失败', () async {
      final ShaderPrecompileResult result =
          await const WindowsShaderPrecompileBackend().compile(
            const ShaderPrecompileRequest(
              shaderPaths: <String>[],
              cacheDir: 'C:/cache',
              media: 'C:/video.mp4',
              width: 1280,
              height: 720,
            ),
          );
      expect(result.success, isFalse);
      expect(result.error, isNotNull);
    });
  });

  group('ShaderPrecompileController', () {
    const ShaderPrecompileRequest request = ShaderPrecompileRequest(
      shaderPaths: <String>['C:/shaders/ArtCNN_C4F16.glsl'],
      cacheDir: 'C:/cache',
      media: 'C:/video.mp4',
      width: 1280,
      height: 720,
    );

    test('generation 失效后旧结果丢弃，新任务结果生效', () async {
      final _ControlledBackend backend = _ControlledBackend();
      final ShaderPrecompileController controller = ShaderPrecompileController(
        backend: backend,
      );
      final List<String> results = <String>[];
      controller.start(
        request,
        onResult: (ShaderPrecompileResult result) =>
            results.add('first:${result.success}'),
      );
      controller.start(
        request,
        onResult: (ShaderPrecompileResult result) =>
            results.add('second:${result.success}'),
      );
      backend.complete(
        0,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(results, isEmpty, reason: '旧 generation 结果必须丢弃');
      backend.complete(
        1,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(results, <String>['second:true']);
      controller.dispose();
    });

    test('超时先回调失败一次，底层结果到达后丢弃且不重复回调', () async {
      final _ControlledBackend backend = _ControlledBackend();
      final ShaderPrecompileController controller = ShaderPrecompileController(
        backend: backend,
      );
      final List<ShaderPrecompileResult> results = <ShaderPrecompileResult>[];
      controller.start(
        request,
        timeout: const Duration(milliseconds: 20),
        onResult: results.add,
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(results, hasLength(1));
      expect(results.single.success, isFalse);
      expect(results.single.error, contains('超时'));
      backend.complete(
        0,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(results, hasLength(1));
      controller.dispose();
    });

    test('最多一个当前任务 + 一个过期任务，连续切换排队不堆积', () async {
      final _ControlledBackend backend = _ControlledBackend();
      final ShaderPrecompileController controller = ShaderPrecompileController(
        backend: backend,
      );
      final List<String> results = <String>[];
      controller.start(
        request,
        onResult: (ShaderPrecompileResult r) => results.add('a:${r.success}'),
      );
      controller.start(
        request,
        onResult: (ShaderPrecompileResult r) => results.add('b:${r.success}'),
      );
      controller.start(
        request,
        onResult: (ShaderPrecompileResult r) => results.add('c:${r.success}'),
      );
      expect(backend.calls, 2, reason: '第三个任务应排队等待槽位');
      backend.complete(
        0,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls, 3, reason: '槽位释放后启动排队的最新任务');
      expect(results, isEmpty, reason: 'a/b 均为过期 generation');
      backend.complete(
        2,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(results, <String>['c:true']);
      controller.dispose();
    });

    test('排队任务从入队开始计时，超时后不再启动', () async {
      final _ControlledBackend backend = _ControlledBackend();
      final ShaderPrecompileController controller = ShaderPrecompileController(
        backend: backend,
      );
      final List<ShaderPrecompileResult> results = <ShaderPrecompileResult>[];
      controller.start(request, onResult: (_) {});
      controller.start(request, onResult: (_) {});
      controller.start(
        request,
        timeout: const Duration(milliseconds: 20),
        onResult: results.add,
      );
      expect(backend.calls, 2, reason: '第三个任务应排队等待槽位');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(results, hasLength(1));
      expect(results.single.success, isFalse);
      expect(results.single.error, contains('超时'));
      backend.complete(
        0,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls, 2, reason: '排队超时后不应再启动');
      controller.dispose();
    });

    test('dispose 后结果丢弃且不再回调', () async {
      final _ControlledBackend backend = _ControlledBackend();
      final ShaderPrecompileController controller = ShaderPrecompileController(
        backend: backend,
      );
      final List<ShaderPrecompileResult> results = <ShaderPrecompileResult>[];
      controller.start(request, onResult: results.add);
      controller.dispose();
      backend.complete(
        0,
        const ShaderPrecompileResult(
          success: true,
          cacheWarmed: true,
          elapsed: Duration.zero,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(results, isEmpty);
    });
  });

  group('Windows 后台 isolate 集成', () {
    final String? libmpv = Platform.environment['APEX_TEST_LIBMPV'];
    final String? media = Platform.environment['APEX_TEST_MEDIA'];
    final String? shader = Platform.environment['APEX_TEST_SHADER'];
    final String? cacheDir = Platform.environment['APEX_TEST_CACHE'];
    final bool canRun =
        Platform.isWindows &&
        libmpv != null &&
        media != null &&
        shader != null &&
        cacheDir != null;

    test(
      '后台 isolate 编译 ArtCNN 并写入 mpv 缓存',
      () async {
        final ShaderPrecompileResult result =
            await const WindowsShaderPrecompileBackend().compile(
              ShaderPrecompileRequest(
                shaderPaths: <String>[shader!],
                cacheDir: cacheDir!,
                media: media!,
                width: 1280,
                height: 720,
                libmpvPath: libmpv!,
                timeout: const Duration(seconds: 120),
              ),
            );
        expect(result.success, isTrue, reason: result.error);
        expect(result.cacheWarmed, isTrue);
        final List<File> cacheFiles = Directory(cacheDir)
            .listSync()
            .whereType<File>()
            .toList();
        expect(cacheFiles, isNotEmpty);
      },
      skip: canRun ? false : '需要 APEX_TEST_LIBMPV/MEDIA/SHADER/CACHE 环境变量',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}

class _ControlledBackend implements ShaderPrecompileBackend {
  final List<Completer<ShaderPrecompileResult>> _completers =
      <Completer<ShaderPrecompileResult>>[];
  int calls = 0;

  @override
  Future<ShaderPrecompileResult> compile(ShaderPrecompileRequest request) {
    calls++;
    final Completer<ShaderPrecompileResult> completer =
        Completer<ShaderPrecompileResult>();
    _completers.add(completer);
    return completer.future;
  }

  void complete(int index, ShaderPrecompileResult result) {
    final Completer<ShaderPrecompileResult> completer = _completers[index];
    if (!completer.isCompleted) {
      completer.complete(result);
    }
  }
}
