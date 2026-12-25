import 'dart:async' show Timer, StreamSubscription;

import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/services/shutdown_timer_service.dart'
    show shutdownTimerService;
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/widgets.dart' show AnimationController, TickerProvider;
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:synchronized/synchronized.dart';

mixin BaseAudioController<T>
    on
        GetxController,
        TickerProvider,
        BlockConfigMixin,
        BlockMixin,
        AudioNormalizationMixin {
  @override
  Player? player;

  int? index;
  List<T>? playlist;
  final audioItem = Rxn<T>();

  late bool isDragging = false;
  final Rx<Duration> position = Rx(Duration.zero);
  final Rx<Duration> duration = Rx(Duration.zero);

  late final AnimationController animController;

  late double speed = 1.0;

  late final Rx<PlayRepeat> playMode = Pref.audioPlayMode.obs;

  double? _lastVolume;
  late final RxDouble desktopVolume = RxDouble(Pref.desktopVolume);

  void toggleVolume() {
    if (_lastVolume == null) {
      _lastVolume = desktopVolume.value;
      setVolume(0, clearLastVolme: false);
    } else {
      setVolume(_lastVolume!);
    }
  }

  void setVolume(double volume, {bool clearLastVolme = true}) {
    if (clearLastVolme) {
      _lastVolume = null;
    }
    desktopVolume.value = volume;
    setVolumeCapped(player, volume);
  }

  void syncVolume([_]) {
    final volume = desktopVolume.value;
    PlPlayerController.instance
      ?..volume.value = volume
      ..setVolumeCapped(
        PlPlayerController.instance?.videoPlayerController,
        volume,
      );
    GStorage.setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
  }

  bool isPlaying();
  Future<void>? onPause();
  void playOrPause();
  void setSpeed(double value);
  bool playPrev();
  bool playNext();
  void playIndex(int index);
}

mixin OfflineAudioPlayback<T> on BaseAudioController<T> {
  final _openLock = Lock();
  int _generation = 0;
  bool _opening = false;

  bool _hasEpisodes() => (playlist?.length ?? 0) > 1;

  Duration? get syncPosition => _opening ? null : player?.state.position;

  List<StreamSubscription>? subscriptions;
  Duration? start;
  VideoDetailController? videoDetailController;
  Timer? _statusTimer;
  PlayerStatus playerStatus = .paused;

  @override
  void onInit() {
    super.onInit();
    final args = Get.arguments;
    start = args['start'];
    speed = (args['speed'] as num?)?.toDouble() ?? 1.0;
    if (args['heroTag'] case String heroTag) {
      try {
        videoDetailController = Get.find<VideoDetailController>(tag: heroTag);
      } catch (_) {}
    }

    videoPlayerServiceHandler
      ?..onPlay = onPlay
      ..onPause = onPause
      ..onSeek = onSeek
      ..setListControlMode(onNext: playNext, onPrevious: playPrev)
      ..isPlaying = isPlaying
      ..hasEpisodes = _hasEpisodes;

    animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );

    if (shutdownTimerService.isActive) {
      shutdownTimerService
        ..onPause = onPause
        ..isPlaying = isPlaying;
    }
  }

  @override
  void setSpeed(double value) {
    if (player case final player?) {
      speed = value;
      player.setRate(value);
      updatePlaybackState();
    }
  }

  void startStatusTimer() {
    _statusTimer?.cancel();
    _statusTimer = Timer(
      const Duration(milliseconds: 500),
      updatePlaybackState,
    );
  }

  void stopStatusTimer() {
    _statusTimer?.cancel();
    _statusTimer = null;
  }

  @override
  bool isPlaying() {
    return player?.state.playing ?? false;
  }

  Future<void> onPlay() async {
    if (player == null) return;
    await player!.play();
    await audioSessionHandler?.setActive(true);
  }

  @override
  Future<void> onPause() async {
    if (player == null) return;
    await player!.pause();
    await audioSessionHandler?.setActive(false);
  }

  @override
  Future<void>? playOrPause() {
    if (player == null) return null;
    if (player!.state.playing) {
      return onPause();
    } else {
      return onPlay();
    }
  }

  @override
  Future<void>? seekTo(
    Duration duration, {
    required bool isSeek,
    BlockSkipSource skipSource = BlockSkipSource.manual,
  }) => onSeek(duration);

  Future<void>? onSeek(Duration duration) {
    updatePlaybackState(position: duration);
    return player?.seek(duration);
  }

  void updateCurrItem(T item) {
    audioItem.value = item;
  }

  Future<bool> onOpenMedia(String url) {
    final generation = ++_generation;
    final initialPosition = start;
    start = null;
    _opening = true;
    stopStatusTimer();
    position.value = initialPosition ?? Duration.zero;
    duration.value = Duration.zero;

    // Requests can arrive while the first player or the previous file is opening.
    bool isCurrent() => !isClosed && generation == _generation;
    return _openLock.synchronized(() async {
      if (!isCurrent()) return false;
      try {
        if (player == null) await _initPlayer();
        if (!isCurrent()) return false;
        await player!.open(Media(url, start: initialPosition), play: false);
        if (!isCurrent()) return false;
        await player!.setRate(speed);
        if (!isCurrent()) return false;
        _opening = false;
        duration.value = player!.state.duration;
        await onPlay();
        return isCurrent();
      } finally {
        if (isCurrent()) _opening = false;
      }
    });
  }

  void updatePlaybackState({Duration? position, String? debugLabel}) {
    videoPlayerServiceHandler?.onUpdateState(
      playerStatus,
      false,
      false,
      position: position ?? player?.state.position ?? .zero,
      speed: speed,
      debugLabel: debugLabel,
    );
  }

  Future<void> _initPlayer() async {
    player = await Player.create(
      configuration: PlayerConfiguration(
        options: {
          'volume': PlatformUtils.isDesktop
              ? (desktopVolume.value * 100).toString()
              : Pref.playerVolume.toString(),
          ...Pref.initBuffer(),
        },
      ),
    );
    if (isClosed) {
      player!.dispose();
      player = null;
      return;
    }
    final stream = player!.stream;
    subscriptions = [
      stream.position.listen((position) {
        if (_opening || isDragging) return;
        final seconds = position.inSeconds;
        if (seconds != this.position.value.inSeconds) {
          if (seconds == 0 && playerStatus.isPlaying) {
            updatePlaybackState(position: position);
          }
          this.position.value = position;
          if (videoDetailController?.cid.value == currentCid) {
            videoDetailController?.playedTime = position;
          }
        }
      }),
      stream.duration.listen((duration) {
        this.duration.value = duration;
      }),
      stream.playing.listen((playing) {
        if (playing) {
          animController.forward();
          playerStatus = .playing;
          stopStatusTimer();
          updatePlaybackState();
        } else {
          animController.reverse();
          playerStatus = .paused;
          startStatusTimer();
        }
      }),
      stream.buffering.listen((bool buffering) {
        if (!playerStatus.isCompleted) {
          stopStatusTimer();
          updatePlaybackState();
        }
      }),
      stream.completed.listen((completed) {
        if (completed && !_opening) {
          if (videoDetailController?.cid.value == currentCid) {
            videoDetailController?.playedTime = player!.state.duration;
          }
          playerStatus = .completed;
          startStatusTimer();
          if (shutdownTimerService.isWaiting) {
            shutdownTimerService.handleWaiting();
          } else {
            switch (playMode.value) {
              case .pause:
                break;
              case .listOrder:
                playNext();
                break;
              case .singleCycle:
                onPlay();
                break;
              case .listCycle:
                if (!playNext()) {
                  if (index != null && index != 0 && playlist != null) {
                    playIndex(0);
                  } else {
                    onPlay();
                  }
                }
                break;
              case .autoPlayRelated:
            }
          }
        }
      }),
    ];
  }

  int? get currentCid;

  @override
  BlockConfigMixin get blockConfig => this;

  @override
  int get currPosInMilliseconds => player?.state.position.inMilliseconds ?? 0;

  @override
  int? get timeLength => player?.state.duration.inMilliseconds ?? 0;

  @override
  bool get autoPlay => true;

  @override
  bool get preInitPlayer => true;

  @override
  void onClose() {
    stopStatusTimer();
    if (shutdownTimerService.onPause == onPause) {
      shutdownTimerService
        ..onPause = null
        ..isPlaying = null
        ..reset();
    }
    final handler = videoPlayerServiceHandler;
    if (handler != null) {
      if (handler.onPlay == onPlay) handler.onPlay = null;
      if (handler.onPause == onPause) handler.onPause = null;
      if (handler.onSeek == onSeek) handler.onSeek = null;
      if (handler.onSkipToNext == playNext) handler.onSkipToNext = null;
      if (handler.onSkipToPrevious == playPrev) handler.onSkipToPrevious = null;
      if (handler.isPlaying == isPlaying) handler.isPlaying = null;
      if (handler.hasEpisodes == _hasEpisodes) handler.hasEpisodes = null;
      handler.onVideoDetailDispose(hashCode.toString());
    }
    subscriptions?.forEach((e) => e.cancel());
    subscriptions?.clear();
    subscriptions = null;
    player?.dispose();
    player = null;
    animController.dispose();
    videoDetailController = null;
    super.onClose();
  }
}
