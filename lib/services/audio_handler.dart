import 'dart:async' show unawaited;
import 'dart:io' show File, Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/grpc/bilibili/app/listener/v1.pb.dart' show DetailItem;
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/models_new/live/live_room_info_h5/data.dart';
import 'package:PiliPlus/models_new/pgc/pgc_info_model/episode.dart';
import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/page.dart';
import 'package:PiliPlus/pages/common/common_intro_controller.dart';
import 'package:PiliPlus/pages/live_room/controller.dart';
import 'package:PiliPlus/pages/video/introduction/local/controller.dart';
import 'package:PiliPlus/pages/video/introduction/pgc/controller.dart';
import 'package:PiliPlus/pages/video/introduction/ugc/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/services/debug_log_service.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/cache_manager.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_service_mpris/audio_service_mpris.dart';
import 'package:collection/collection.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:jni/jni.dart' show JStringExtension;
import 'package:path/path.dart' as path;

Future<VideoPlayerServiceHandler> initAudioService() {
  if (Platform.isLinux) {
    AudioServiceMpris.init(
      dBusName: 'com.taoran.piliplus.audio',
      identity: Constants.appName,
      desktopEntry: 'com.taoran.piliplus',
      canGoNext: true,
      canGoPrevious: true,
      canPlay: true,
      canPause: true,
      canControl: true,
    );
  }
  return AudioService.init(
    builder: VideoPlayerServiceHandler.new,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.taoran.piliplus.audio',
      androidNotificationChannelName: 'Audio Service ${Constants.appName}',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
      fastForwardInterval: Duration(seconds: 10),
      rewindInterval: Duration(seconds: 10),
      androidNotificationChannelDescription: 'Media notification channel',
      androidNotificationIcon: 'drawable/ic_notification_icon',
    ),
  );
}

typedef _StatusConfig = (
  PlayerStatus status,
  bool isBuffering,
  bool isLive,
  double speed,
);

const _skipToPrevious = MediaControl(
  androidIcon: 'drawable/ic_player_skip_previous',
  label: 'Previous',
  action: .skipToPrevious,
);

const _skipToNext = MediaControl(
  androidIcon: 'drawable/ic_player_skip_next',
  label: 'Next',
  action: .skipToNext,
);

class VideoPlayerServiceHandler extends BaseAudioHandler with SeekHandler {
  VideoPlayerServiceHandler() {
    // Android 14 dispatches volume keys from the activity straight to the
    // session without checking canHandleVolumeKey(), so a FIXED remote
    // session swallows them there. Only verified to fall back on Android 16.
    if (Platform.isAndroid && DeviceUtils.sdkInt >= 36) {
      final jStr = AndroidHelper.manufacturer();
      if (jStr != null &&
          jStr.toDartString(releaseOriginal: true).toLowerCase() == 'vivo') {
        androidPlaybackInfo.add(
          RemoteAndroidPlaybackInfo(
            volumeControlType: .fixed,
            maxVolume: 100,
            volume: 50,
          ),
        );
      }
    }
  }

  static final List<MediaItem> _item = [];
  bool enableBackgroundPlay = Pref.enableBackgroundPlay;

  bool Function()? isPlaying;
  Future<void>? Function()? onPlay;
  Future<void>? Function()? onPause;
  Future<void>? Function(Duration position)? onSeek;
  void Function()? onSkipToNext;
  void Function()? onSkipToPrevious;
  bool Function()? hasEpisodes;

  // 是否启用列表控制（上一个/下一个）
  bool _enableListControl = false;

  /// 设置列表控制模式
  /// 注意：控件会在下次播放状态更新时自动刷新，不需要立即刷新
  void setListControlMode({
    bool enabled = false,
    void Function()? onNext,
    void Function()? onPrevious,
  }) {
    if (_enableListControl != enabled ||
        (onSkipToNext != null) != (onNext != null) ||
        (onSkipToPrevious != null) != (onPrevious != null)) {
      _lastConfig = null;
    }
    _enableListControl = enabled;
    onSkipToNext = onNext;
    onSkipToPrevious = onPrevious;
  }

  @override
  Future<void> skipToNext() async {
    unawaited(
      DebugLogService.log(
        'audio.handler',
        'skip to next',
        extra: {
          'enableListControl': _enableListControl,
          'hasCallback': onSkipToNext != null,
        },
      ),
    );
    if (_enableListControl || _hasEpisodes) {
      (onSkipToNext ?? _findIntroController()?.nextPlay)?.call();
    } else {
      // 默认快进10秒
      await fastForward();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    unawaited(
      DebugLogService.log(
        'audio.handler',
        'skip to previous',
        extra: {
          'enableListControl': _enableListControl,
          'hasCallback': onSkipToPrevious != null,
        },
      ),
    );
    if (_enableListControl || _hasEpisodes) {
      (onSkipToPrevious ?? _findIntroController()?.prevPlay)?.call();
    } else {
      // 默认快退10秒
      await rewind();
    }
  }

  @override
  Future<void> play() {
    return onPlay?.call() ??
        PlPlayerController.playIfExists() ??
        Future.syncValue(null);
  }

  @override
  Future<void> pause() {
    return onPause?.call() ??
        PlPlayerController.pauseIfExists() ??
        Future.syncValue(null);
  }

  CommonIntroController? _findIntroController() {
    final playOwner = PlPlayerController.playOwner;
    if (playOwner == null) return null;
    final tag = playOwner.tag;
    T? findActive<T extends CommonIntroController>() {
      if (!Get.isRegistered<T>(tag: tag)) return null;
      final controller = Get.find<T>(tag: tag);
      return controller.isClosed ? null : controller;
    }

    return switch (playOwner.type) {
      const (UgcIntroController) => findActive<UgcIntroController>(),
      const (PgcIntroController) => findActive<PgcIntroController>(),
      const (LocalIntroController) => findActive<LocalIntroController>(),
      _ => null,
    };
  }

  @override
  Future<void> seek(Duration position) {
    return onSeek?.call(position) ??
        PlPlayerController.seekToIfExists(position, isSeek: false) ??
        Future.syncValue(null);
  }

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) {
    try {
      final tag = PlPlayerController.playOwner?.tag;
      if (PlPlayerController.controlledPlayer?.isLive != true ||
          tag == null ||
          !Get.isRegistered<LiveRoomController>(tag: tag)) {
        return Future.syncValue(null);
      }
      final room = Get.find<LiveRoomController>(tag: tag);
      if (!room.isPlaybackPageActive) return Future.syncValue(null);
      switch (name) {
        case 'ACTION_DM':
          room.toggleDanmaku();
        case 'ACTION_REFRESH':
          room.queryLiveUrl();
        default:
      }
    } catch (_) {}
    return Future.syncValue(null);
  }

  void setMediaItem(MediaItem newMediaItem) {
    if (!enableBackgroundPlay) return;
    // if (kDebugMode) {
    //   debugPrint("此时调用栈为：");
    //   debugPrint(newMediaItem);
    //   debugPrint(newMediaItem.title);
    //   debugPrint(StackTrace.current.toString());
    // }
    if (mediaItem.value?.id != newMediaItem.id) {
      _lastPos = null;
      _lastConfig = null;
    }
    if (!mediaItem.isClosed) mediaItem.add(newMediaItem);
  }

  Duration? _lastPos;
  _StatusConfig? _lastConfig;
  void onUpdateState(
    PlayerStatus status,
    bool isBuffering,
    bool isLive, {
    required Duration position,
    required double speed,
    String? debugLabel,
  }) {
    if (!enableBackgroundPlay || _item.isEmpty) {
      return;
    }

    if (onPlay != null && debugLabel == 'onVideoPaused') return;

    final newConfig = (status, isBuffering, isLive, speed);
    if (_lastConfig == newConfig && _lastPos?.inSeconds == position.inSeconds) {
      return;
    }
    _lastConfig = newConfig;
    _lastPos = position;

    final AudioProcessingState processingState;
    final bool playing;
    switch (status) {
      case .completed:
        playing = false;
        processingState = .completed;
      case .playing:
        playing = true;
        processingState = isBuffering ? .buffering : .ready;
      case .paused:
        playing = isBuffering;
        processingState = isBuffering ? .buffering : .ready;
    }
    _updateState(
      processingState,
      playing,
      isLive,
      position: position,
      speed: speed,
    );
  }

  bool get _hasEpisodes {
    if (onPlay != null) return hasEpisodes?.call() ?? false;
    return _findIntroController()?.hasEpisodes ?? false;
  }

  void _updateState(
    AudioProcessingState state,
    bool playing,
    bool isLive, {
    required Duration position,
    required double speed,
  }) {
    playbackState.add(
      playbackState.value.copyWith(
        processingState: state,
        updatePosition: position,
        speed: speed,
        controls: _buildMediaControls(playing, isLive),
        playing: playing,
        systemActions: const {.seek},
      ),
    );
    if (Platform.isAndroid &&
        (AndroidHelper.isPipMode ||
            PlPlayerController.instance?.isAutoEnterPip == true)) {
      AndroidHelper.updatePipActions(
        PlatformDispatcher.instance.engineId!,
        isLive,
        playing,
      );
    }
  }

  /// 构建媒体控制按钮列表
  MediaControl _buildPlayPauseControl(bool playing) {
    if (playing) {
      return const MediaControl(
        androidIcon: 'drawable/ic_player_pause',
        label: 'Pause',
        action: MediaAction.pause,
      );
    }
    return const MediaControl(
      androidIcon: 'drawable/ic_player_play',
      label: 'Play',
      action: MediaAction.play,
    );
  }

  List<MediaControl> _buildMediaControls(bool playing, bool isLive) {
    if (isLive) return [_refresh, _buildPlayPauseControl(playing), _dm];
    final hasEpisodes = _hasEpisodes;
    if (_enableListControl || hasEpisodes) {
      // 列表播放模式：显示上一个/下一个
      return [
        if (onSkipToPrevious != null || hasEpisodes) _skipToPrevious,
        _buildPlayPauseControl(playing),
        if (onSkipToNext != null || hasEpisodes) _skipToNext,
      ];
    } else {
      // 普通模式：显示快退/快进
      return [
        if (!isLive)
          const MediaControl(
            androidIcon: 'drawable/ic_player_rewind_10s',
            label: 'Rewind',
            action: MediaAction.rewind,
          ),
        _buildPlayPauseControl(playing),
        if (!isLive)
          const MediaControl(
            androidIcon: 'drawable/ic_player_fast_forward_10s',
            label: 'Fast Forward',
            action: MediaAction.fastForward,
          ),
      ];
    }
  }

  void onVideoDetailChange(
    dynamic data,
    int cid,
    String herotag, {
    String? artist,
    String? cover,
  }) {
    if (!enableBackgroundPlay) return;
    if (!PlPlayerController.instanceExists() && onPlay == null) return;
    if (data == null) return;

    Uri getUri(String? cover) => Uri.parse(ImageUtils.safeThumbnailUrl(cover));

    late final id = '$cid$herotag';
    final MediaItem mediaItem;
    switch (data) {
      case VideoDetailData(:final pages):
        if (pages != null && pages.length > 1) {
          final current = pages.firstWhereOrNull((e) => e.cid == cid);
          mediaItem = MediaItem(
            id: id,
            title: current?.part ?? '',
            artist: data.owner?.name,
            duration: Duration(seconds: current?.duration ?? 0),
            artUri: getUri(data.pic),
          );
        } else {
          mediaItem = MediaItem(
            id: id,
            title: data.title ?? '',
            artist: data.owner?.name,
            duration: Duration(seconds: data.duration ?? 0),
            artUri: getUri(data.pic),
          );
        }
      case EpisodeItem():
        mediaItem = MediaItem(
          id: id,
          title: data.showTitle ?? data.longTitle ?? data.title ?? '',
          artist: artist,
          duration: data.from == 'pugv'
              ? Duration(seconds: data.duration ?? 0)
              : Duration(milliseconds: data.duration ?? 0),
          artUri: getUri(data.cover),
        );
      case RoomInfoH5Data():
        mediaItem = MediaItem(
          id: id,
          title: data.roomInfo?.title ?? '',
          artist: data.anchorInfo?.baseInfo?.uname,
          artUri: getUri(data.roomInfo?.cover),
          isLive: true,
        );
      case Part():
        mediaItem = MediaItem(
          id: id,
          title: data.part ?? '',
          artist: artist,
          duration: Duration(seconds: data.duration ?? 0),
          artUri: getUri(cover),
        );
      case DetailItem(:final arc):
        mediaItem = MediaItem(
          id: id,
          title: arc.title,
          artist: data.owner.name,
          duration: Duration(seconds: arc.duration.toInt()),
          artUri: getUri(arc.cover),
        );
      case BiliDownloadEntryInfo():
        final coverFile = File(
          path.join(data.entryDirPath, PathUtils.coverName),
        );
        final uri = coverFile.existsSync()
            ? coverFile.absolute.uri
            : getUri(data.cover);
        mediaItem = MediaItem(
          id: id,
          title: data.showTitle,
          artist: data.ownerName,
          duration: Duration(milliseconds: data.totalTimeMilli),
          artUri: uri,
        );
      default:
        return;
    }
    _item.add(mediaItem);
    setMediaItem(mediaItem);
  }

  Future<void> onAudioDetailChangeInBackground(
    DetailItem data,
    int cid,
    String herotag, {
    bool Function()? isCurrent,
  }) async {
    if (!enableBackgroundPlay) return;
    if (isCurrent?.call() == false) return;

    final artUri = await _cachedArtworkUri(data.arc.cover);
    if (isCurrent?.call() == false) {
      unawaited(
        DebugLogService.log(
          'audio.handler',
          'ignore stale background media item update',
          extra: {
            'cid': cid,
            'title': data.arc.title,
          },
        ),
      );
      return;
    }
    final item = MediaItem(
      id: '$cid$herotag',
      title: data.arc.title,
      artist: data.owner.name,
      duration: Duration(seconds: data.arc.duration.toInt()),
      artUri: artUri,
    );
    _item.add(item);
    setMediaItem(item);
    _refreshPlaybackState();
    unawaited(
      DebugLogService.log(
        'audio.handler',
        'background media item update',
        extra: {
          'id': item.id,
          'title': item.title,
          'hasCachedArtwork': artUri != null,
        },
      ),
    );
  }

  Future<Uri?> _cachedArtworkUri(String? cover) async {
    final url = ImageUtils.safeThumbnailUrl(cover);
    if (url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    if (uri.scheme == 'file' || uri.scheme == 'content') return uri;
    try {
      final fileInfo = await CacheManager.manager.getFileFromCache(url);
      return fileInfo?.file.absolute.uri;
    } catch (e) {
      unawaited(
        DebugLogService.log(
          'audio.handler',
          'get cached artwork failed',
          extra: {
            'url': url,
            'error': e.toString(),
          },
        ),
      );
      return null;
    }
  }

  void _refreshPlaybackState() {
    if (!enableBackgroundPlay || playbackState.isClosed) return;
    if (!playbackState.hasValue) return;
    playbackState.add(playbackState.value);
  }

  void onVideoDetailDispose(String herotag) {
    if (!enableBackgroundPlay) return;

    final wasCurrent = mediaItem.value?.id.endsWith(herotag) ?? false;

    if (_item.isNotEmpty) {
      _item.removeWhere((item) => item.id.endsWith(herotag));
    }

    // An old route may finish disposing after the new media is already active.
    if (!wasCurrent) return;
    if (_item.isEmpty) {
      clear(force: true);
      return;
    }

    if (_item.isNotEmpty) {
      setMediaItem(_item.last);
      playbackState.add(
        playbackState.value.copyWith(processingState: .ready, playing: false),
      );
    }
  }

  /// 清理媒体通知，停止前台服务
  /// [force] 强制清理，忽略 enableBackgroundPlay 设置
  void clear({bool force = false}) {
    if (!force && !enableBackgroundPlay) return;
    mediaItem.add(null);
    _item.clear();
    _lastPos = null;
    _lastConfig = null;
    if (playbackState.value.processingState == AudioProcessingState.idle) {
      playbackState.add(
        PlaybackState(
          processingState: AudioProcessingState.completed,
          playing: false,
        ),
      );
    }
    playbackState.add(
      PlaybackState(
        processingState: AudioProcessingState.idle,
        playing: false,
      ),
    );
    _enableListControl = false;
    onSkipToNext = null;
    onSkipToPrevious = null;
  }
}

const _refresh = MediaControl(
  androidIcon: 'drawable/ic_player_refresh',
  label: 'Refresh',
  action: .custom,
  customAction: CustomMediaAction(name: 'ACTION_REFRESH'),
);

const _dm = MediaControl(
  androidIcon: 'drawable/ic_state_danmaku',
  label: 'Danmaku',
  action: .custom,
  customAction: CustomMediaAction(name: 'ACTION_DM'),
);
