import 'dart:async';

import 'package:flutter/foundation.dart';

/// 后台预编译一次着色器所需的输入。
class ShaderPrecompileRequest {
  const ShaderPrecompileRequest({
    required this.shaderPaths,
    required this.cacheDir,
    required this.media,
    required this.width,
    required this.height,
    this.hwdec = 'auto',
    this.libmpvPath = 'libmpv-2.dll',
    this.timeout = const Duration(minutes: 5),
    this.headers = const <String, String>{},
    this.extraOptions = const <String, String>{},
  });

  /// 需要编译的 GLSL 文件绝对路径，按 mpv `glsl-shaders` 顺序排列。
  final List<String> shaderPaths;

  /// mpv `gpu-shader-cache-dir`，必须与主播放器一致。
  final String cacheDir;

  /// 用于触发首帧渲染的媒体地址或本地路径。
  final String media;

  /// 目标输出宽度，需与主播放器纹理尺寸一致。
  final int width;

  /// 目标输出高度，需与主播放器纹理尺寸一致。
  final int height;

  /// 与主播放器一致的 `hwdec`。
  final String hwdec;

  /// libmpv 动态库路径；默认使用应用目录下的 `libmpv-2.dll`。
  final String libmpvPath;

  /// 等待首帧渲染完成的超时时间。
  final Duration timeout;

  /// 拉取媒体时附带的 HTTP 请求头；为空时不设置 `http-header-fields`。
  final Map<String, String> headers;

  /// 追加或覆盖的 mpv 选项，用于与主播放器保持完全一致。
  final Map<String, String> extraOptions;

  /// 校验请求参数；合法时返回 null。
  String? validate() {
    if (shaderPaths.isEmpty ||
        shaderPaths.any((String p) => p.trim().isEmpty)) {
      return '着色器路径为空';
    }
    if (cacheDir.trim().isEmpty) {
      return '缓存目录为空';
    }
    if (media.trim().isEmpty) {
      return '媒体地址为空';
    }
    if (width <= 0 || height <= 0) {
      return '输出尺寸无效';
    }
    if (timeout <= Duration.zero) {
      return '超时时间无效';
    }
    if (libmpvPath.trim().isEmpty) {
      return 'libmpv 路径为空';
    }
    return null;
  }
}

/// 后台预编译结果。
class ShaderPrecompileResult {
  const ShaderPrecompileResult({
    required this.success,
    required this.cacheWarmed,
    required this.elapsed,
    this.error,
  });

  const ShaderPrecompileResult.failure(
    this.error, {
    this.elapsed = Duration.zero,
  }) : success = false,
       cacheWarmed = false;

  final bool success;

  /// 是否已把编译结果写入 mpv 着色器缓存。
  final bool cacheWarmed;

  final Duration elapsed;

  final String? error;
}

/// 后台着色器预编译后端接口。
///
/// 各平台实现自己的后端；当前 Windows 后端在后续提交接入，其他平台暂用
/// [UnsupportedShaderPrecompileBackend]。
abstract class ShaderPrecompileBackend {
  Future<ShaderPrecompileResult> compile(ShaderPrecompileRequest request);
}

/// 指定平台的后台着色器预编译后端。
ShaderPrecompileBackend shaderPrecompileBackendForPlatform(
  TargetPlatform platform,
) => const UnsupportedShaderPrecompileBackend();

/// 当前平台的后台着色器预编译后端。
ShaderPrecompileBackend get defaultShaderPrecompileBackend =>
    shaderPrecompileBackendForPlatform(defaultTargetPlatform);

/// 尚未实现后台预编译的平台的占位后端。
class UnsupportedShaderPrecompileBackend implements ShaderPrecompileBackend {
  const UnsupportedShaderPrecompileBackend();

  @override
  Future<ShaderPrecompileResult> compile(
    ShaderPrecompileRequest request,
  ) async => const ShaderPrecompileResult.failure('当前平台暂不支持后台着色器预编译');
}

/// 后台着色器预编译状态机。
///
/// `D3DCompile` 无法被 isolate 中断，因此取消只做 generation 失效：
/// 旧 isolate 继续跑完当前编译，结果回到 Dart 侧后按 generation 丢弃。
/// 同时限制在飞任务数量（默认一个当前任务 + 一个过期任务），避免用户
/// 连续切换超分选项时堆积大量后台 isolate。
class ShaderPrecompileController {
  ShaderPrecompileController({required this.backend, this.maxConcurrent = 2})
    : assert(maxConcurrent >= 1);

  final ShaderPrecompileBackend backend;
  final int maxConcurrent;

  int _generation = 0;
  int _running = 0;
  _QueuedCompile? _queued;
  final Set<Timer> _timers = <Timer>{};
  bool _disposed = false;

  /// 启动一次新的后台编译，并作废之前所有 generation 的结果。
  ///
  /// [onResult] 只会在本次 generation 仍为当前且控制器未销毁时回调一次。
  /// [timeout] 到期后先回调超时失败；底层 isolate 仍会跑完，但结果会被丢弃，
  /// 且并发槽位要等底层 future 真正结束后才释放。
  void start(
    ShaderPrecompileRequest request, {
    required void Function(ShaderPrecompileResult result) onResult,
    Duration? timeout,
  }) {
    if (_disposed) return;
    final int gen = ++_generation;
    _queued = null;
    _cancelTimers();
    _launch(gen, request, onResult, timeout);
  }

  /// 作废当前 generation 与排队任务；在飞 isolate 继续运行但结果丢弃。
  void invalidate() {
    _generation++;
    _queued = null;
    _cancelTimers();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _queued = null;
    _cancelTimers();
  }

  void _cancelTimers() {
    for (final Timer timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  void _launch(
    int gen,
    ShaderPrecompileRequest request,
    void Function(ShaderPrecompileResult result) onResult,
    Duration? timeout, {
    DateTime? startedAt,
  }) {
    if (_running >= maxConcurrent) {
      final DateTime enqueuedAt = DateTime.now();
      final _QueuedCompile queued = _QueuedCompile(
        gen,
        request,
        onResult,
        timeout,
        enqueuedAt,
      );
      _queued = queued;
      if (timeout != null && timeout > Duration.zero) {
        queued.timer = Timer(timeout, () {
          if (_disposed || gen != _generation || !identical(_queued, queued)) {
            return;
          }
          _queued = null;
          if (queued.timer != null) {
            _timers.remove(queued.timer);
            queued.timer = null;
          }
          onResult(
            ShaderPrecompileResult.failure(
              '后台编译超时',
              elapsed: DateTime.now().difference(enqueuedAt),
            ),
          );
        });
        _timers.add(queued.timer!);
      }
      return;
    }
    _running++;
    bool notified = false;
    Timer? timer;
    void notify(ShaderPrecompileResult result) {
      if (notified || _disposed || gen != _generation) return;
      notified = true;
      if (timer != null) {
        timer!.cancel();
        _timers.remove(timer);
        timer = null;
      }
      onResult(result);
    }

    final DateTime compileStartedAt = startedAt ?? DateTime.now();
    final Stopwatch stopwatch = Stopwatch()..start();
    Future<ShaderPrecompileResult> future;
    try {
      future = backend.compile(request);
    } catch (error) {
      future = Future<ShaderPrecompileResult>.value(
        ShaderPrecompileResult.failure('后台编译启动失败: $error'),
      );
    }
    future.then(
      (ShaderPrecompileResult result) {
        _running--;
        notify(result);
        _drainQueue();
      },
      onError: (Object error, StackTrace stackTrace) {
        _running--;
        notify(
          ShaderPrecompileResult.failure(
            '后台编译异常: $error',
            elapsed: stopwatch.elapsed,
          ),
        );
        _drainQueue();
      },
    );
    if (timeout != null && timeout > Duration.zero) {
      timer = Timer(timeout, () {
        if (timer != null) _timers.remove(timer);
        timer = null;
        if (notified || _disposed || gen != _generation) return;
        notify(
          ShaderPrecompileResult.failure(
            '后台编译超时',
            elapsed: DateTime.now().difference(compileStartedAt),
          ),
        );
      });
      _timers.add(timer!);
    }
  }

  void _drainQueue() {
    if (_disposed) return;
    final _QueuedCompile? queued = _queued;
    if (queued == null) return;
    if (queued.gen != _generation) {
      _queued = null;
      if (queued.timer != null) {
        queued.timer!.cancel();
        _timers.remove(queued.timer);
        queued.timer = null;
      }
      return;
    }
    if (_running >= maxConcurrent) return;
    _queued = null;
    if (queued.timer != null) {
      queued.timer!.cancel();
      _timers.remove(queued.timer);
      queued.timer = null;
    }
    final Duration elapsed = DateTime.now().difference(queued.enqueuedAt);
    final Duration? timeout = queued.timeout;
    if (timeout != null && timeout > Duration.zero) {
      final Duration remaining = timeout - elapsed;
      if (remaining <= Duration.zero) {
        queued.onResult(
          ShaderPrecompileResult.failure('后台编译超时', elapsed: elapsed),
        );
        return;
      }
      _launch(
        queued.gen,
        queued.request,
        queued.onResult,
        remaining,
        startedAt: queued.enqueuedAt,
      );
      return;
    }
    _launch(queued.gen, queued.request, queued.onResult, null);
  }
}

class _QueuedCompile {
  _QueuedCompile(
    this.gen,
    this.request,
    this.onResult,
    this.timeout,
    this.enqueuedAt,
  );

  final int gen;
  final ShaderPrecompileRequest request;
  final void Function(ShaderPrecompileResult result) onResult;
  final Duration? timeout;
  final DateTime enqueuedAt;
  Timer? timer;
}
