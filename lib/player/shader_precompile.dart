import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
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
/// 各平台实现自己的后端；当前仅 Windows 提供 [WindowsShaderPrecompileBackend]，
/// 通过 libmpv-2.dll 在独立 isolate 中编译并写入 mpv 着色器缓存。
abstract class ShaderPrecompileBackend {
  Future<ShaderPrecompileResult> compile(ShaderPrecompileRequest request);
}

/// 指定平台的后台着色器预编译后端。
ShaderPrecompileBackend shaderPrecompileBackendForPlatform(
  TargetPlatform platform,
) {
  switch (platform) {
    case TargetPlatform.windows:
      return const WindowsShaderPrecompileBackend();
    default:
      return const UnsupportedShaderPrecompileBackend();
  }
}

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

/// Windows 后台着色器预编译：在独立 isolate 里直接加载 libmpv-2.dll，
/// 用 D3D11 render API 渲染一帧，把编译结果写入 mpv 的着色器缓存。
///
/// 取消语义：调用方丢弃结果即可；底层 `D3DCompile` 无法被 isolate 中断，
/// 后台 isolate 会跑完当前编译后自然退出。
class WindowsShaderPrecompileBackend implements ShaderPrecompileBackend {
  const WindowsShaderPrecompileBackend();

  @override
  Future<ShaderPrecompileResult> compile(
    ShaderPrecompileRequest request,
  ) async {
    if (!Platform.isWindows) {
      return const ShaderPrecompileResult.failure('后台着色器预编译仅支持 Windows');
    }
    final String? validation = request.validate();
    if (validation != null) {
      return ShaderPrecompileResult.failure(validation);
    }
    final Stopwatch stopwatch = Stopwatch()..start();
    try {
      final ShaderPrecompileResult result = await Isolate.run(
        () => compileShaderInIsolate(request),
      );
      return ShaderPrecompileResult(
        success: result.success,
        cacheWarmed: result.cacheWarmed,
        elapsed: stopwatch.elapsed,
        error: result.error,
      );
    } catch (error) {
      return ShaderPrecompileResult.failure(
        '后台编译 isolate 失败: $error',
        elapsed: stopwatch.elapsed,
      );
    }
  }
}

/// 后台 isolate 入口；必须是顶层函数。
ShaderPrecompileResult compileShaderInIsolate(ShaderPrecompileRequest request) {
  final Stopwatch stopwatch = Stopwatch()..start();
  try {
    final String? error = _compileWindows(request);
    if (error != null) {
      return ShaderPrecompileResult.failure(error, elapsed: stopwatch.elapsed);
    }
    return ShaderPrecompileResult(
      success: true,
      cacheWarmed: true,
      elapsed: stopwatch.elapsed,
    );
  } catch (error) {
    return ShaderPrecompileResult.failure(
      '后台编译异常: $error',
      elapsed: stopwatch.elapsed,
    );
  }
}

/// 与主播放器对齐的 mpv 选项；测试可直接校验。
///
/// 着色器缓存键由 mpv 根据着色器源码与渲染后端（`vo` / `gpu-api`）计算，
/// 因此这里必须与主播放器保持同一套 `vo`、`gpu-api`、`hwdec`、
/// `gpu-shader-cache-dir` 与 `glsl-shaders` 路径；其余选项只用于让后台
/// 编译尽快渲染出首帧，不改变缓存键。
Map<String, String> buildWindowsShaderPrecompileOptions(
  ShaderPrecompileRequest request,
) {
  final Map<String, String> options = <String, String>{
    'vo': 'libmpv',
    'gpu-api': 'd3d11',
    'hwdec': request.hwdec,
    'audio': 'no',
    'pause': 'yes',
    'keep-open': 'yes',
    'idle': 'yes',
    'vid': 'auto',
    'audio-display': 'no',
    'scale': 'bilinear',
    'dscale': 'bilinear',
    'dither': 'no',
    'correct-downscaling': 'no',
    'linear-downscaling': 'no',
    'sigmoid-upscaling': 'no',
    'hdr-compute-peak': 'no',
    'osd-level': '0',
    'sub-ass': 'no',
    'sub-visibility': 'no',
    'secondary-sub-visibility': 'no',
    'video-sync': 'audio',
    'video-timing-offset': '0',
    'gpu-shader-cache': 'yes',
    'gpu-shader-cache-dir': request.cacheDir,
    'glsl-shaders': request.shaderPaths.join(';'),
  };
  if (request.headers.isNotEmpty) {
    options['http-header-fields'] = request.headers.entries
        .map((MapEntry<String, String> entry) => '${entry.key}: ${entry.value}')
        .join(',');
  }
  options.addAll(request.extraOptions);
  return options;
}

String? _compileWindows(ShaderPrecompileRequest request) {
  try {
    Directory(request.cacheDir).createSync(recursive: true);
  } catch (error) {
    return '创建着色器缓存目录失败: $error';
  }

  final _MpvBindings mpv;
  try {
    mpv = _MpvBindings.open(request.libmpvPath);
  } catch (error) {
    return '加载 libmpv 失败: $error';
  }

  Pointer<Void>? deviceCleanup;
  Pointer<Void>? contextCleanup;
  Pointer<Void>? textureCleanup;
  Pointer<Void>? mpvCleanup;
  Pointer<Void>? renderCleanup;
  try {
    final _D3d11Bindings d3d11 = _D3d11Bindings.open();
    final Pointer<Pointer<Void>> devicePtr = calloc<Pointer<Void>>();
    final Pointer<Pointer<Void>> contextPtr = calloc<Pointer<Void>>();
    final Pointer<Void> device;
    final Pointer<Void> context;
    try {
      final int hr = d3d11.createDevice(
        nullptr,
        1,
        nullptr,
        0x20,
        nullptr,
        0,
        7,
        devicePtr,
        nullptr,
        contextPtr,
      );
      if (hr < 0) {
        return 'D3D11CreateDevice 失败: 0x${hr.toRadixString(16)}';
      }
      device = devicePtr.value;
      context = contextPtr.value;
    } finally {
      calloc.free(devicePtr);
      calloc.free(contextPtr);
    }
    if (device == nullptr) {
      return 'D3D11CreateDevice 未返回设备';
    }
    deviceCleanup = device;
    if (context != nullptr) {
      contextCleanup = context;
    }

    final Pointer<D3d11Texture2dDesc> desc = calloc<D3d11Texture2dDesc>()
      ..ref.width = request.width
      ..ref.height = request.height
      ..ref.mipLevels = 1
      ..ref.arraySize = 1
      ..ref.format = 87
      ..ref.sampleCount = 1
      ..ref.usage = 0
      ..ref.bindFlags = 0x20 | 0x8;
    final Pointer<Pointer<Void>> texturePtr = calloc<Pointer<Void>>();
    final Pointer<Void> texture;
    try {
      final int hr = d3d11.createTexture2d(device, desc, nullptr, texturePtr);
      if (hr < 0) {
        return 'CreateTexture2D 失败: 0x${hr.toRadixString(16)}';
      }
      texture = texturePtr.value;
    } finally {
      calloc.free(desc);
      calloc.free(texturePtr);
    }
    if (texture == nullptr) {
      return 'CreateTexture2D 未返回纹理';
    }
    textureCleanup = texture;

    final Pointer<Void> mpvHandle = mpv.create();
    if (mpvHandle == nullptr) {
      return 'mpv_create 失败';
    }
    mpvCleanup = mpvHandle;

    final Map<String, String> options = buildWindowsShaderPrecompileOptions(
      request,
    );
    for (final MapEntry<String, String> entry in options.entries) {
      final String? error = mpv.setOption(mpvHandle, entry.key, entry.value);
      if (error != null) {
        return error;
      }
    }

    final int initResult = mpv.initialize(mpvHandle);
    if (initResult < 0) {
      return 'mpv_initialize 失败: ${mpv.errorString(initResult)}';
    }
    mpv.requestLog(mpvHandle, 'error');

    final Pointer<Utf8> apiType = 'd3d11'.toNativeUtf8();
    final Pointer<MpvD3d11InitParams> initParams = calloc<MpvD3d11InitParams>()
      ..ref.device = device;
    final Pointer<MpvRenderParam> renderParams = calloc<MpvRenderParam>(3);
    final Pointer<Pointer<Void>> renderContextPtr = calloc<Pointer<Void>>();
    final Pointer<Void> renderContext;
    try {
      renderParams[0].type = 1;
      renderParams[0].data = apiType.cast();
      renderParams[1].type = 21;
      renderParams[1].data = initParams.cast();
      renderParams[2].type = 0;
      renderParams[2].data = nullptr;
      final int result = mpv.renderCreate(
        renderContextPtr,
        mpvHandle,
        renderParams,
      );
      if (result < 0) {
        return 'mpv_render_context_create 失败: ${mpv.errorString(result)}';
      }
      renderContext = renderContextPtr.value;
    } finally {
      calloc.free(apiType);
      calloc.free(initParams);
      calloc.free(renderParams);
      calloc.free(renderContextPtr);
    }
    if (renderContext == nullptr) {
      return 'mpv_render_context_create 未返回上下文';
    }
    renderCleanup = renderContext;

    final Pointer<Pointer<Utf8>> loadArgs = calloc<Pointer<Utf8>>(4);
    final Pointer<Utf8> loadCommand = 'loadfile'.toNativeUtf8();
    final Pointer<Utf8> media = request.media.toNativeUtf8();
    final Pointer<Utf8> replace = 'replace'.toNativeUtf8();
    try {
      loadArgs[0] = loadCommand;
      loadArgs[1] = media;
      loadArgs[2] = replace;
      loadArgs[3] = nullptr;
      final int result = mpv.command(mpvHandle, loadArgs);
      if (result < 0) {
        return 'loadfile 失败: ${mpv.errorString(result)}';
      }
    } finally {
      calloc.free(loadCommand);
      calloc.free(media);
      calloc.free(replace);
      calloc.free(loadArgs);
    }

    final List<String> errors = <String>[];
    final DateTime deadline = DateTime.now().add(request.timeout);
    while (DateTime.now().isBefore(deadline)) {
      while (true) {
        final Pointer<MpvEvent> event = mpv.waitEvent(mpvHandle, 0);
        if (event == nullptr || event.ref.eventId == 0) {
          break;
        }
        if (event.ref.eventId == 1) {
          errors.add('mpv 已关闭');
          break;
        }
        if (event.ref.eventId == 2) {
          final Pointer<MpvEventLogMessage> logPtr = event.ref.data
              .cast<MpvEventLogMessage>();
          if (logPtr != nullptr) {
            final MpvEventLogMessage log = logPtr.ref;
            final String prefix = log.prefix == nullptr
                ? ''
                : log.prefix.toDartString();
            final String text = log.text == nullptr
                ? ''
                : log.text.toDartString().trim();
            if (text.isNotEmpty) {
              errors.add(prefix.isEmpty ? text : '$prefix: $text');
            }
          }
        } else if (event.ref.eventId == 7) {
          final Pointer<MpvEventEndFile> endPtr = event.ref.data
              .cast<MpvEventEndFile>();
          if (endPtr != nullptr && endPtr.ref.error < 0) {
            errors.add('end_file: ${mpv.errorString(endPtr.ref.error)}');
          }
        }
      }
      if (errors.isNotEmpty) {
        return errors.join('\n');
      }
      final int flags = mpv.renderUpdate(renderContext);
      if ((flags & 1) != 0) {
        final Pointer<MpvD3d11Fbo> fbo = calloc<MpvD3d11Fbo>()
          ..ref.tex = texture;
        final Pointer<MpvRenderParam> frameParams = calloc<MpvRenderParam>(2);
        try {
          frameParams[0].type = 22;
          frameParams[0].data = fbo.cast();
          frameParams[1].type = 0;
          frameParams[1].data = nullptr;
          final int result = mpv.renderRender(renderContext, frameParams);
          if (result < 0) {
            return 'mpv_render_context_render 失败: ${mpv.errorString(result)}';
          }
          // D3DCompile 在 renderRender 内同步执行；失败日志此时已进入事件队列，
          // 排空一次避免把编译失败误判为缓存预热成功。
          while (true) {
            final Pointer<MpvEvent> event = mpv.waitEvent(mpvHandle, 0);
            if (event == nullptr || event.ref.eventId == 0) {
              break;
            }
            if (event.ref.eventId == 1) {
              errors.add('mpv 已关闭');
              break;
            }
            if (event.ref.eventId == 2) {
              final Pointer<MpvEventLogMessage> logPtr = event.ref.data
                  .cast<MpvEventLogMessage>();
              if (logPtr != nullptr) {
                final MpvEventLogMessage log = logPtr.ref;
                final String prefix = log.prefix == nullptr
                    ? ''
                    : log.prefix.toDartString();
                final String text = log.text == nullptr
                    ? ''
                    : log.text.toDartString().trim();
                if (text.isNotEmpty) {
                  errors.add(prefix.isEmpty ? text : '$prefix: $text');
                }
              }
            } else if (event.ref.eventId == 7) {
              final Pointer<MpvEventEndFile> endPtr = event.ref.data
                  .cast<MpvEventEndFile>();
              if (endPtr != nullptr && endPtr.ref.error < 0) {
                errors.add('end_file: ${mpv.errorString(endPtr.ref.error)}');
              }
            }
          }
          if (errors.isNotEmpty) {
            return errors.join('\n');
          }
          return null;
        } finally {
          calloc.free(fbo);
          calloc.free(frameParams);
        }
      }
      sleep(const Duration(milliseconds: 10));
    }
    return '等待首帧渲染超时';
  } finally {
    if (renderCleanup != null) {
      mpv.renderFree(renderCleanup);
    }
    if (mpvCleanup != null) {
      mpv.terminate(mpvCleanup);
    }
    if (textureCleanup != null) {
      _releaseCom(textureCleanup);
    }
    if (contextCleanup != null) {
      _releaseCom(contextCleanup);
    }
    if (deviceCleanup != null) {
      _releaseCom(deviceCleanup);
    }
  }
}

void _releaseCom(Pointer<Void> object) {
  final Pointer<Pointer<Void>> vtable = object
      .cast<Pointer<Pointer<Void>>>()
      .value;
  final Pointer<NativeFunction<_ReleaseNative>> releasePtr =
      (vtable.cast<Pointer<NativeFunction<_ReleaseNative>>>() + 2).value;
  releasePtr.asFunction<_ReleaseDart>()(object);
}

final class MpvRenderParam extends Struct {
  @Int32()
  external int type;
  external Pointer<Void> data;
}

final class MpvD3d11InitParams extends Struct {
  external Pointer<Void> device;
}

final class MpvD3d11Fbo extends Struct {
  external Pointer<Void> tex;
}

final class MpvEvent extends Struct {
  @Int32()
  external int eventId;
  @Int32()
  external int error;
  @Uint64()
  external int replyUserdata;
  external Pointer<Void> data;
}

final class MpvEventLogMessage extends Struct {
  external Pointer<Utf8> prefix;
  external Pointer<Utf8> level;
  external Pointer<Utf8> text;
  @Int32()
  external int logLevel;
}

final class MpvEventEndFile extends Struct {
  @Int32()
  external int reason;
  @Int32()
  external int error;
}

final class D3d11Texture2dDesc extends Struct {
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint32()
  external int mipLevels;
  @Uint32()
  external int arraySize;
  @Uint32()
  external int format;
  @Uint32()
  external int sampleCount;
  @Uint32()
  external int sampleQuality;
  @Uint32()
  external int usage;
  @Uint32()
  external int bindFlags;
  @Uint32()
  external int cpuAccessFlags;
  @Uint32()
  external int miscFlags;
}

typedef _MpvCreateNative = Pointer<Void> Function();
typedef _MpvCreateDart = Pointer<Void> Function();
typedef _MpvSetOptionNative = Int32 Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _MpvSetOptionDart = int Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _MpvInitializeNative = Int32 Function(Pointer<Void>);
typedef _MpvInitializeDart = int Function(Pointer<Void>);
typedef _MpvCommandNative = Int32 Function(
  Pointer<Void>,
  Pointer<Pointer<Utf8>>,
);
typedef _MpvCommandDart = int Function(Pointer<Void>, Pointer<Pointer<Utf8>>);
typedef _MpvWaitEventNative = Pointer<MpvEvent> Function(Pointer<Void>, Double);
typedef _MpvWaitEventDart = Pointer<MpvEvent> Function(Pointer<Void>, double);
typedef _MpvRequestLogNative = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _MpvRequestLogDart = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _MpvErrorStringNative = Pointer<Utf8> Function(Int32);
typedef _MpvErrorStringDart = Pointer<Utf8> Function(int);
typedef _MpvTerminateNative = Void Function(Pointer<Void>);
typedef _MpvTerminateDart = void Function(Pointer<Void>);
typedef _MpvRenderCreateNative = Int32 Function(
  Pointer<Pointer<Void>>,
  Pointer<Void>,
  Pointer<MpvRenderParam>,
);
typedef _MpvRenderCreateDart = int Function(
  Pointer<Pointer<Void>>,
  Pointer<Void>,
  Pointer<MpvRenderParam>,
);
typedef _MpvRenderUpdateNative = Uint64 Function(Pointer<Void>);
typedef _MpvRenderUpdateDart = int Function(Pointer<Void>);
typedef _MpvRenderRenderNative = Int32 Function(
  Pointer<Void>,
  Pointer<MpvRenderParam>,
);
typedef _MpvRenderRenderDart = int Function(
  Pointer<Void>,
  Pointer<MpvRenderParam>,
);
typedef _MpvRenderFreeNative = Void Function(Pointer<Void>);
typedef _MpvRenderFreeDart = void Function(Pointer<Void>);
typedef _D3d11CreateDeviceNative = Int32 Function(
  Pointer<Void>,
  Int32,
  Pointer<Void>,
  Uint32,
  Pointer<Int32>,
  Uint32,
  Uint32,
  Pointer<Pointer<Void>>,
  Pointer<Int32>,
  Pointer<Pointer<Void>>,
);
typedef _D3d11CreateDeviceDart = int Function(
  Pointer<Void>,
  int,
  Pointer<Void>,
  int,
  Pointer<Int32>,
  int,
  int,
  Pointer<Pointer<Void>>,
  Pointer<Int32>,
  Pointer<Pointer<Void>>,
);
typedef _CreateTexture2dNative = Int32 Function(
  Pointer<Void>,
  Pointer<D3d11Texture2dDesc>,
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _CreateTexture2dDart = int Function(
  Pointer<Void>,
  Pointer<D3d11Texture2dDesc>,
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _ReleaseNative = Uint32 Function(Pointer<Void>);
typedef _ReleaseDart = int Function(Pointer<Void>);

class _MpvBindings {
  _MpvBindings._(this._lib) {
    _create = _lib.lookupFunction<_MpvCreateNative, _MpvCreateDart>(
      'mpv_create',
    );
    _setOption = _lib.lookupFunction<_MpvSetOptionNative, _MpvSetOptionDart>(
      'mpv_set_option_string',
    );
    _initialize = _lib.lookupFunction<_MpvInitializeNative, _MpvInitializeDart>(
      'mpv_initialize',
    );
    _command = _lib.lookupFunction<_MpvCommandNative, _MpvCommandDart>(
      'mpv_command',
    );
    _waitEvent = _lib.lookupFunction<_MpvWaitEventNative, _MpvWaitEventDart>(
      'mpv_wait_event',
    );
    _requestLog = _lib.lookupFunction<_MpvRequestLogNative, _MpvRequestLogDart>(
      'mpv_request_log_messages',
    );
    _errorString = _lib
        .lookupFunction<_MpvErrorStringNative, _MpvErrorStringDart>(
          'mpv_error_string',
        );
    _terminate = _lib.lookupFunction<_MpvTerminateNative, _MpvTerminateDart>(
      'mpv_terminate_destroy',
    );
    _renderCreate = _lib
        .lookupFunction<_MpvRenderCreateNative, _MpvRenderCreateDart>(
          'mpv_render_context_create',
        );
    _renderUpdate = _lib
        .lookupFunction<_MpvRenderUpdateNative, _MpvRenderUpdateDart>(
          'mpv_render_context_update',
        );
    _renderRender = _lib
        .lookupFunction<_MpvRenderRenderNative, _MpvRenderRenderDart>(
          'mpv_render_context_render',
        );
    _renderFree = _lib.lookupFunction<_MpvRenderFreeNative, _MpvRenderFreeDart>(
      'mpv_render_context_free',
    );
  }

  static _MpvBindings open(String path) {
    try {
      return _MpvBindings._(DynamicLibrary.open(path));
    } catch (_) {
      if (!path.contains('\\') && !path.contains('/')) {
        final String executableDir = File(Platform.resolvedExecutable)
            .parent
            .path;
        return _MpvBindings._(DynamicLibrary.open('$executableDir\\$path'));
      }
      rethrow;
    }
  }

  final DynamicLibrary _lib;
  late final _MpvCreateDart _create;
  late final _MpvSetOptionDart _setOption;
  late final _MpvInitializeDart _initialize;
  late final _MpvCommandDart _command;
  late final _MpvWaitEventDart _waitEvent;
  late final _MpvRequestLogDart _requestLog;
  late final _MpvErrorStringDart _errorString;
  late final _MpvTerminateDart _terminate;
  late final _MpvRenderCreateDart _renderCreate;
  late final _MpvRenderUpdateDart _renderUpdate;
  late final _MpvRenderRenderDart _renderRender;
  late final _MpvRenderFreeDart _renderFree;

  Pointer<Void> create() => _create();

  String? setOption(Pointer<Void> handle, String name, String value) {
    final Pointer<Utf8> namePtr = name.toNativeUtf8();
    final Pointer<Utf8> valuePtr = value.toNativeUtf8();
    try {
      final int result = _setOption(handle, namePtr, valuePtr);
      if (result < 0) {
        return 'mpv_set_option_string $name 失败: ${errorString(result)}';
      }
      return null;
    } finally {
      calloc.free(namePtr);
      calloc.free(valuePtr);
    }
  }

  int initialize(Pointer<Void> handle) => _initialize(handle);

  int command(Pointer<Void> handle, Pointer<Pointer<Utf8>> args) =>
      _command(handle, args);

  Pointer<MpvEvent> waitEvent(Pointer<Void> handle, double timeout) =>
      _waitEvent(handle, timeout);

  void requestLog(Pointer<Void> handle, String level) {
    final Pointer<Utf8> levelPtr = level.toNativeUtf8();
    try {
      _requestLog(handle, levelPtr);
    } finally {
      calloc.free(levelPtr);
    }
  }

  String errorString(int code) => _errorString(code).toDartString();

  void terminate(Pointer<Void> handle) => _terminate(handle);

  int renderCreate(
    Pointer<Pointer<Void>> context,
    Pointer<Void> handle,
    Pointer<MpvRenderParam> params,
  ) => _renderCreate(context, handle, params);

  int renderUpdate(Pointer<Void> context) => _renderUpdate(context);

  int renderRender(Pointer<Void> context, Pointer<MpvRenderParam> params) =>
      _renderRender(context, params);

  void renderFree(Pointer<Void> context) => _renderFree(context);
}

class _D3d11Bindings {
  _D3d11Bindings._(this._lib) {
    createDevice = _lib
        .lookupFunction<_D3d11CreateDeviceNative, _D3d11CreateDeviceDart>(
          'D3D11CreateDevice',
        );
  }

  static _D3d11Bindings open() =>
      _D3d11Bindings._(DynamicLibrary.open('d3d11.dll'));

  final DynamicLibrary _lib;
  late final _D3d11CreateDeviceDart createDevice;

  int createTexture2d(
    Pointer<Void> device,
    Pointer<D3d11Texture2dDesc> desc,
    Pointer<Void> initialData,
    Pointer<Pointer<Void>> texture,
  ) {
    final Pointer<Pointer<Void>> vtable = device
        .cast<Pointer<Pointer<Void>>>()
        .value;
    final Pointer<NativeFunction<_CreateTexture2dNative>> fnPtr =
        (vtable.cast<Pointer<NativeFunction<_CreateTexture2dNative>>>() + 5)
            .value;
    return fnPtr.asFunction<_CreateTexture2dDart>()(
      device,
      desc,
      initialData,
      texture,
    );
  }
}
