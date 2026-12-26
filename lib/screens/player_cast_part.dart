part of 'player_screen.dart';

/// 播放页的投屏会话接入：选设备、按集解析、连播、进度写历史、退出接回本地。
extension _PlayerScreenCast on _PlayerScreenState {
  /// 投屏按钮点击：投屏中唤出控制面板，否则先选设备。
  Future<void> _openCast() async {
    final CastController? active = _cast;
    if (active != null && active.phase != CastPhase.idle) {
      await _showCastControls(active);
      return;
    }
    await _pickAndStartCast();
  }

  Future<void> _pickAndStartCast() async {
    final DlnaDevice? device = await showCastDevicePicker(context);
    if (device == null || !mounted) {
      return;
    }
    await _startCast(device);
  }

  Future<void> _startCast(DlnaDevice device) async {
    final CastController? previous = _cast;
    // 「换一台设备」：整段会话原样搬过去（集号、进度、时长）。本地播放器
    // 停在投屏前那一刻，拿它的集号配设备上的进度会从错误的集开始播。
    final Player? player = _player;
    // 首次投屏从本地正在看的位置接着投；换设备则带着设备上的整段会话。
    final int episode = previous?.episode ?? _episode;
    final Duration startAt =
        previous?.position ?? player?.state.position ?? Duration.zero;
    final Duration duration =
        previous?.duration ?? player?.state.duration ?? Duration.zero;
    if (previous != null) {
      previous.dispose();
      _cast = null;
    } else {
      // 只在首次投屏时记本地状态：换设备不能把「投屏前正在播放」覆盖成暂停。
      // 后台编译自动暂停时 state.playing 已是 false，但用户投屏前实际在播放，
      // 也要按“投屏前在播放”记录，停止投屏后才能恢复。
      final bool pausedForCompile =
          _superResolutionSupported &&
          player != null &&
          _srRuntime.isPausedForBackgroundCompile(player);
      _castLocalWasPlaying =
          (player?.state.playing ?? false) || pausedForCompile;
      // 预加载的下一集在投屏期间用不上，留着还会被切集快路径提升成主画面。
      _disposePreload();
      _clearPrefetch();
    }
    // 先取消后台编译并暂停本地播放，避免手机 / 电脑和电视同时出声，
    // 也避免旧编译完成后在投屏期间自动起播。
    if (_superResolutionSupported) {
      _srRuntime.cancelBackgroundCompile();
    }
    try {
      await player?.pause();
    } catch (_) {}
    final CastController controller = CastController();
    if (!mounted) {
      controller.dispose();
      return;
    }
    _cast = controller;
    _rebuildForCast();
    final CastQueue queue = CastQueue(
      episodeCount: _episodeCount > 0 ? _episodeCount : _episode,
      autoAdvance: _autoPlay,
      load: _loadCastEpisode,
      title: (int number) => '${_activeDrama.title} ${_titleForEpisode(number)}',
      onProgress: _recordCastProgress,
    );
    unawaited(
      controller.start(
        device: device,
        queue: queue,
        episode: episode,
        userAgent: kCdnUserAgent,
        startAt: startAt,
        duration: duration,
      ),
    );
    await _showCastControls(controller);
  }

  Future<void> _showCastControls(CastController controller) async {
    await showCastControlSheet(
      context,
      controller,
      onStop: () => _stopCast(resumeLocal: true),
      onSwitchDevice: _pickAndStartCast,
    );
    if (mounted) {
      _rebuildForCast();
    }
  }

  /// 为投屏解析第 [number] 集的媒体：当前集且已有缓存时直接复用，省一次
  /// 解析额度。[fresh] 为 true（地址已过期后的重试）时作废缓存重新取址。
  Future<CastMedia?> _loadCastEpisode(int number, {bool fresh = false}) async {
    final PlaybackRepository repo = ref.read(playbackRepositoryProvider);
    try {
      List<EpisodeInfo> episodes = _episodes;
      if (episodes.isEmpty) {
        episodes = await repo.episodes(_seriesId);
        _episodes = episodes;
        if (episodes.isNotEmpty) {
          _episodeCount = episodes.length;
        }
      }
      final EpisodeInfo? episode =
          episodes.where((EpisodeInfo item) => item.number == number).firstOrNull;
      if (episode == null) {
        return null;
      }
      final PlaybackBundle? current = _bundle;
      final bool reusable = !fresh && number == _episode && current != null;
      if (fresh) {
        repo.invalidate(episode.id);
      }
      final PlaybackBundle bundle =
          reusable ? current : await repo.resolveForPlayback(episode.id);
      return castMediaFor(bundle, preferred: _preferredDefinition);
    } on ApiException catch (error) {
      // 取分集 / 解析失败的原因（额度、下架、需登录）要原样告诉用户，
      // 不能落成「请检查 Wi-Fi」。
      throw StateError(error.userMessage);
    }
  }

  void _recordCastProgress(CastProgress progress) {
    // 刚起播（不到 1 秒）就退出 / 换集，不拿 0 秒去覆盖已有的观看进度。
    if (progress.position < const Duration(seconds: 1) && !progress.completed) {
      return;
    }
    final Duration total = progress.duration;
    unawaited(
      _history
          .upsertWatchProgress(
            snapshotFromDrama(
              _activeDrama,
              episodeNumber: progress.episode,
              episodeTitle: _titleForEpisode(progress.episode),
              progressSeconds: progress.position.inSeconds,
              durationSeconds: total.inSeconds,
            ),
          )
          .catchError((Object error) {
            debugPrint('[cast] 进度落盘失败: $error');
          }),
    );
  }

  /// 停止投屏；[resumeLocal] 为 true 时把电视最后停的集号与进度接回本地。
  Future<void> _stopCast({required bool resumeLocal}) async {
    final CastController? controller = _cast;
    if (controller == null) {
      return;
    }
    final ({int episode, Duration position}) last = await controller.stop();
    // 设备停完之前 `_cast` 一直留着：这段时间本地进度不许写历史，
    // 本地播放入口也继续转给投屏会话。
    _cast = null;
    // 等设备回话的这几秒里用户可能已经退出了播放页（dispose 里销毁过一次）。
    if (!controller.disposed) {
      controller.dispose();
    }
    _recordCastProgress(CastProgress(
      episode: last.episode,
      position: last.position,
      duration: controller.duration,
      completed: false,
    ));
    if (!mounted) {
      return;
    }
    _rebuildForCast();
    if (!resumeLocal) {
      return;
    }
    if (last.episode != _episode) {
      _episode = last.episode;
      await _boot(
        resumeFrom: last.position,
        playWhenReady: _castLocalWasPlaying,
      );
      return;
    }
    final Player? player = _player;
    if (player == null) {
      return;
    }
    if (last.position > Duration.zero) {
      await player.seek(last.position);
    }
    if (_castLocalWasPlaying) {
      if (_superResolutionSupported) {
        await _srRuntime.resumeAfterBackgroundCompileCancel(player);
        await _srRuntime.playUnlessBackgroundCompilePaused(player);
      } else {
        await player.play();
      }
    }
  }
}
