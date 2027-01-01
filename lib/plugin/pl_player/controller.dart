import 'dart:async' show Completer, StreamSubscription, Timer, unawaited;
import 'dart:convert' show ascii, utf8;
import 'dart:io' show Platform;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/user/danmaku_rule.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_shot/data.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/double_tap_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/duration.dart';
import 'package:PiliPlus/plugin/pl_player/models/fullscreen_mode.dart';
import 'package:PiliPlus/plugin/pl_player/models/heart_beat_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/services/multi_window/player_window_navigation.dart';
import 'package:PiliPlus/services/playback/completed_gate.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/screenshot_layout.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/android/android_helper.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/asset_utils.dart';
import 'package:PiliPlus/utils/desktop/desktop_window.dart';
import 'package:PiliPlus/utils/desktop/window_controller.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/extension/box_ext.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/extension/size_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/ios/pip_helper.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:archive/archive.dart' show getCrc32;
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/services.dart'
    show DeviceOrientation, HapticFeedback, KeyDownEvent;
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_device_orientation/native_device_orientation.dart';
import 'package:path/path.dart' as path;
import 'package:screen_brightness_platform_interface/screen_brightness_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

typedef PlayCallback = Future<void>? Function();
typedef PlayOwner = ({String tag, Type? type});

class PlPlayerController with BlockConfigMixin, AudioNormalizationMixin {
  Player? _videoPlayerController;
  VideoController? _videoController;

  static PlPlayerController? _instance;
  static PlPlayerController? _mediaControlsPlayer;
  final DesktopWindow? _playbackWindow;
  final GlobalKey<NavigatorState>? _navigatorKey;
  DesktopWindow? get desktopWindow =>
      _playbackWindow ?? WindowController.instance.window;
  bool get isDetached => _playbackWindow != null;
  NavigatorState? get navigator =>
      _navigatorKey == null ? Get.key.currentState : _navigatorKey.currentState;

  void showToast(String message, {Duration? displayTime}) {
    final context = navigator?.context;
    if (context != null) {
      PlayerWindowNavigation.showToast(
        context,
        message,
        displayTime: displayTime,
      );
    }
  }

  Future<void> copyText(String text) =>
      PlayerWindowNavigation.copyText(navigator?.context, text);

  Size get windowSize => _playbackWindow?.bounds.size ?? DeviceUtils.size;
  PlayCallback? _localPlayCallback;
  PlayOwner? _localPlayOwner;
  PlayOwner? get localPlayOwner => _localPlayOwner;
  bool get ownsMediaControls =>
      !PlatformUtils.isDesktop || identical(_mediaControlsPlayer, this);

  final playerStatus = PlPlayerStatus(.paused);
  int _playbackControlRevision = 0;
  int get playbackControlRevision => _playbackControlRevision;

  final Rx<DataStatus> dataStatus = Rx(.none);

  Duration? seekToPos;
  bool hasToasted = false;
  final RxBool isSeeking = false.obs;

  Duration position = Duration.zero;
  final RxInt positionSeconds = 0.obs;
  final Rx<Duration> seekPosition = Rx(Duration.zero);

  int get progress => isSeeking.value && hoverDx == null
      ? seekPosition.value.inSeconds
      : sliderPositionSeconds.value;

  int get positionInMilliseconds => position.inMilliseconds;

  Duration sliderPosition = Duration.zero;
  final RxInt sliderPositionSeconds = 0.obs;

  final Rx<Duration> sliderTempPosition = Rx(Duration.zero);

  /// 视频时长
  final Rx<Duration> duration = Rx(Duration.zero);
  static const Duration _seekDurationWaitTimeout = Duration(milliseconds: 500);

  final Rx<Duration> buffered = Rx(Duration.zero);
  final RxInt bufferedSeconds = 0.obs;

  int durationInMilliseconds = 0;

  void updateDuration(Duration value) {
    duration.value = value;
    durationInMilliseconds = value.inMilliseconds;
  }

  int _playerCount = 0;

  late double lastPlaybackSpeed = 1.0;
  final RxDouble _playbackSpeed = Pref.playSpeedDefault.obs;
  late final RxDouble _longPressSpeed = Pref.longPressSpeedDefault.obs;

  final RxDouble volume = RxDouble(
    PlatformUtils.isDesktop ? Pref.desktopVolume : 1.0,
  );
  final setSystemBrightness = Pref.setSystemBrightness;

  final RxDouble brightness = (-1.0).obs;

  final RxBool showControls = false.obs;

  final RxBool showBrightnessStatus = false.obs;

  final RxBool longPressStatus = false.obs;

  final RxBool controlsLock = false.obs;

  final RxBool isFullScreen = false.obs;
  bool isLive = false;

  bool _isVertical = false;

  final Rx<VideoFitType> videoFit = Rx(.contain);

  late final RxBool continuePlayInBackground =
      Pref.continuePlayInBackground.obs;

  bool _autoPlay = false;

  // 记录历史记录
  int? _aid;
  String? _bvid;
  int? cid;
  int? _epid;
  int? _seasonId;
  int? _pgcType;
  VideoType _videoType = VideoType.ugc;
  int _heartDuration = 0;
  int _mediaSwitchGeneration = 0;
  String? _ownerTag;
  int? _progressGeneration;
  Future<void> _mediaInitQueue = Future<void>.value();
  bool _disposed = false;

  /// Capture before an asynchronous page operation; same-media reopens also
  /// invalidate this guard.
  bool Function() playbackGuard(String ownerTag) {
    final generation = _mediaSwitchGeneration;
    return () =>
        !_disposed &&
        generation == _mediaSwitchGeneration &&
        ownsPlayback(ownerTag);
  }

  void deactivatePlayback(String ownerTag) {
    if (!ownsPlayback(ownerTag)) return;
    // Audio uses a separate Player: the paused video's settled position stops
    // being authoritative even when no video initialization is in flight.
    _progressGeneration = null;
    if (_processing) {
      _mediaSwitchGeneration++;
      _processing = false;
      _scheduleClearMediaSwitch(_mediaSwitchGeneration);
    }
  }

  @visibleForTesting
  PlPlayerController.test(Player player)
    : _videoPlayerController = player,
      _playbackWindow = null,
      _navigatorKey = null {
    // Keep the injected native player across opens, including on Windows.
    _playerCount = 2;
  }

  bool ownsPlayback(String ownerTag) => _ownerTag == ownerTag;

  /// Media fields change before open completes. Only settled progress can be
  /// consumed by the page which opened this media, including same-media routes.
  bool hasPlaybackProgressFor({
    required String ownerTag,
    required int aid,
    required String bvid,
    required int cid,
    required VideoType videoType,
    int? epId,
  }) =>
      ownsPlayback(ownerTag) &&
      _progressGeneration == _mediaSwitchGeneration &&
      !_processing &&
      dataStatus.value == DataStatus.loaded &&
      !isLive &&
      _aid == aid &&
      _bvid == bvid &&
      this.cid == cid &&
      _videoType == videoType &&
      _epid == epId;
  int? width;
  int? height;

  late final tryLook = !Accounts.get(AccountType.video).isLogin && Pref.p1080;

  late DataSource dataSource;

  Timer? _timer;
  Timer? _timerForSeek;
  Timer? _timerForShowingVolume;
  StreamSubscription<Duration>? _subForSeek;
  Completer<void>? _pendingSeekCompleter;
  Timer? _pendingSeekTimer;
  int _seekGeneration = 0;
  // Completed gate delays completed status publication until the final media
  // tail has caught up, so page-level next-play logic cannot run early.
  final CompletedGateScheduler _completedGateScheduler =
      CompletedGateScheduler();
  Timer? _pendingNearTailPauseTimer;
  int _completedGateGeneration = 0;
  bool _pendingCompleted = false;
  bool _manualPausePending = false;

  Box setting = GStorage.setting;

  // final Durations durations;

  String get bvid => _bvid!;

  /// 视频播放速度
  double get playbackSpeed => _playbackSpeed.value;

  // 长按倍速
  double get longPressSpeed => _longPressSpeed.value;

  /// [videoPlayerController] instance of Player
  Player? get videoPlayerController => _videoPlayerController;

  /// [videoController] instance of Player
  VideoController? get videoController => _videoController;

  bool isMuted = false;

  /// 听视频
  late final RxBool onlyPlayAudio = false.obs;

  /// 镜像
  late final RxBool flipX = false.obs;

  late final RxBool flipY = false.obs;

  final RxBool isBuffering = true.obs;

  /// 全屏方向
  // ignore: unnecessary_getters_setters
  bool get isVertical => _isVertical;

  set isVertical(bool value) {
    _isVertical = value;
  }

  /// 更新竖屏状态（用于离线视频在播放后检测实际视频尺寸）
  void updateVerticalState(bool isVertical) {
    this.isVertical = isVertical;
  }

  /// 弹幕开关
  late final RxBool enableShowDanmaku = Pref.enableShowDanmaku.obs;
  late final RxBool enableShowLiveDanmaku = Pref.enableShowLiveDanmaku.obs;
  RxBool get enableShowDanmakuAdaptive =>
      isLive ? enableShowLiveDanmaku : enableShowDanmaku;

  late final bool autoPiP = Pref.autoPiP;
  bool get isPipMode =>
      (Platform.isAndroid && AndroidHelper.isPipMode) ||
      (PlatformUtils.isDesktop && isDesktopPip);
  late bool isDesktopPip = false;
  late Rect _lastWindowBounds;
  Rect? _lastPipBounds;
  Rect? get boundsBeforePip => isDesktopPip ? _lastWindowBounds : null;

  Rect _adjustPipBounds(
    Rect lastRect,
    Size size,
    double aspectRatio,
  ) {
    final lastSize = lastRect.size;
    final lastOrientation = lastSize.orientation;
    final orientation = size.orientation;

    if (lastOrientation != orientation) {
      final double width, height;
      switch (orientation) {
        case .portrait:
          if (lastSize.width > size.height) {
            height = min(lastSize.width, _lastWindowBounds.size.height);
            width = height * aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
        case .landscape:
          if (lastSize.height > size.width) {
            width = lastSize.height;
            height = width / aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
      }

      return _lastPipBounds = Rect.fromLTWH(
        lastRect.left,
        lastRect.top,
        width,
        height,
      );
    }
    return _lastPipBounds = Rect.fromLTWH(
      lastRect.left,
      lastRect.top,
      lastSize.width,
      lastSize.width / aspectRatio,
    );
  }

  bool updatePipBounds(DesktopWindow window) {
    if (isDesktopPip) {
      _lastPipBounds = window.bounds;
      return true;
    }
    return false;
  }

  late final showWindowTitleBar = Pref.showWindowTitleBar;
  late final RxBool isAlwaysOnTop = false.obs;
  void setAlwaysOnTop(bool value, {DesktopWindow? window}) {
    window ??= desktopWindow;
    if (window == null) return;

    isAlwaysOnTop.value = value;
    window.isAlwaysOnTop = value;
  }

  void exitDesktopPip() {
    final window = desktopWindow;
    if (window == null) return;

    isDesktopPip = false;
    isFullScreen.value = false;
    if (showWindowTitleBar || isDetached) window.showTitleBar = true;
    window
      ..minimumSize = isDetached
          ? const Size(480, 320)
          : DeviceUtils.desktopMinSize
      ..bounds = _lastWindowBounds
      ..aspectRatio = 0;
    setAlwaysOnTop(
      isDetached ? Pref.playerWindowAlwaysOnTop : Pref.mainWindowAlwaysOnTop,
      window: window,
    );
  }

  void enterDesktopPip() {
    final window = desktopWindow;
    if (window == null) return;

    final player = videoPlayerController;
    if (isFullScreen.value || player == null) return;

    _lastWindowBounds = window.bounds;
    isDesktopPip = true;
    isFullScreen.value = true;

    window.showTitleBar = false;

    const shortSide = 280.0;
    const minShortSide = 160.0;
    final Size size;
    final Size minimumSize;
    final state = player.state;
    int width = state.width;
    int height = state.height;
    if (width == 0) width = this.width ?? 16;
    if (height == 0) height = this.height ?? 9;
    final aspectRatio = width / height;
    if (height > width) {
      size = Size(shortSide, shortSide / aspectRatio);
      minimumSize = Size(minShortSide, minShortSide / aspectRatio);
    } else {
      size = Size(shortSide * aspectRatio, shortSide);
      minimumSize = Size(minShortSide * aspectRatio, minShortSide);
    }

    window.minimumSize = minimumSize;
    setAlwaysOnTop(true, window: window);
    if (_lastPipBounds != null) {
      window.bounds = _adjustPipBounds(_lastPipBounds!, size, aspectRatio);
    } else {
      window.contentSize = size;
    }
    window.aspectRatio = aspectRatio;
  }

  void toggleDesktopPip() {
    if (isDesktopPip) {
      exitDesktopPip();
    } else {
      enterDesktopPip();
    }
  }

  late bool _isAutoEnterPip = false;
  bool get isAutoEnterPip => _isAutoEnterPip;

  static bool get _isCurrVideoPage {
    final routing = Get.routing;
    if (routing.route is! GetPageRoute) {
      return false;
    }
    return _isVideoPage(routing.current);
  }

  static bool _isVideoPage(String routeName) {
    return routeName == '/videoV' || routeName == '/liveRoom';
  }

  void enterPip({bool autoEnter = false}) {
    if (videoPlayerController case NativePlayer(:final state)) {
      if (Platform.isIOS) {
        if (videoController?.id.value case final textureId?) {
          IOSPipHelper.enter(
            textureId,
            width: state.width == 0 ? width : state.width,
            height: state.height == 0 ? height : state.height,
            autoEnter: autoEnter,
            state: _iosPipState(state),
          );
        }
        return;
      }
      PageUtils.enterPip(
        autoEnter: autoEnter,
        width: state.width == 0 ? width : state.width,
        height: state.height == 0 ? height : state.height,
        isLive: isLive,
        isPlaying: playerStatus.isPlaying,
      );
    }
  }

  void _disableAutoEnterPip() {
    if (_isAutoEnterPip) {
      if (Platform.isIOS) {
        IOSPipHelper.disableAutoEnter();
      } else {
        PiliAndroidHelper.disableAutoEnterPip();
      }
    }
  }

  Map<String, Object> _iosPipState(PlayerState state, [Duration? position]) {
    return {
      'isPlaying': playerStatus.isPlaying,
      'isBuffering': isBuffering.value,
      'isLive': isLive,
      'position': (position ?? state.position).inMilliseconds,
      'duration': durationInMilliseconds,
      'speed': state.rate,
    };
  }

  void _updateIOSPip([Duration? position]) {
    if (Platform.isIOS && IOSPipHelper.needsUpdate) {
      if (_videoPlayerController case final player?) {
        IOSPipHelper.update(_iosPipState(player.state, position));
      }
    }
  }

  // 弹幕相关配置
  late final enableTapDm = PlatformUtils.isMobile && Pref.enableTapDm;
  late final enableTwoFingerDoubleTapDm =
      PlatformUtils.isMobile && Pref.enableTwoFingerDoubleTapDm;
  late RuleFilter filters = Pref.danmakuFilterRule;
  // 关联弹幕控制器
  DanmakuController<DanmakuExtra>? danmakuController;
  bool showDanmaku = true;
  Set<int> dmState = <int>{};
  late final mergeDanmaku = Pref.mergeDanmaku;
  late final String midHash = getCrc32(
    ascii.encode(Accounts.main.mid.toString()),
    0,
  ).toRadixString(16);
  late final RxDouble danmakuOpacity = Pref.danmakuOpacity.obs;

  late List<double> speedList = Pref.speedList;
  late bool enableAutoLongPressSpeed = Pref.enableAutoLongPressSpeed;
  late final showControlDuration = Pref.enableLongShowControl
      ? const Duration(seconds: 30)
      : const Duration(seconds: 3);
  // 字幕
  late double subtitleFontScale = Pref.subtitleFontScale;
  late double subtitleFontScaleFS = Pref.subtitleFontScaleFS;
  late int subtitlePaddingH = Pref.subtitlePaddingH;
  int? tmpSubtitlePaddingB;
  late int subtitlePaddingB = Pref.subtitlePaddingB;
  late double subtitleBgOpacity = Pref.subtitleBgOpacity;
  final bool showVipDanmaku = Pref.showVipDanmaku; // loop unswitching
  late double subtitleStrokeWidth = Pref.subtitleStrokeWidth;
  late int subtitleFontWeight = Pref.subtitleFontWeight;

  // settings
  late final showFSActionItem = Pref.showFSActionItem;
  late final enableShrinkVideoSize = Pref.enableShrinkVideoSize;
  late final darkVideoPage = Pref.darkVideoPage;
  late final enableSlideVolumeBrightness = Pref.enableSlideVolumeBrightness;
  late final enableSlideFS = Pref.enableSlideFS;
  late final enableScrollVolume = Pref.enableScrollVolume;
  late final enableDragSubtitle = Pref.enableDragSubtitle;
  late final fastForBackwardInSeconds = Pref.fastForBackwardDuration;
  late final fastForBackwardDuration = Duration(
    seconds: fastForBackwardInSeconds,
  );

  late final horizontalSeasonPanel = Pref.horizontalSeasonPanel;
  late final preInitPlayer = Pref.preInitPlayer;
  late final showRelatedVideo = Pref.showRelatedVideo;
  late final showVideoReply = Pref.showVideoReply;
  late final showBangumiReply = Pref.showBangumiReply;
  late final reverseFromFirst = Pref.reverseFromFirst;
  late final horizontalPreview = Pref.horizontalPreview;
  late final showDmChart = Pref.showDmChart;
  late final showViewPoints = Pref.showViewPoints;
  late final showFsScreenshotBtn = Pref.showFsScreenshotBtn;
  late final showFsLockBtn = Pref.showFsLockBtn;
  late final keyboardControl = Pref.keyboardControl;
  late final uiScale = Pref.uiScale;

  late final bool autoEnterFullScreen = Pref.autoEnterFullScreen;
  late final bool autoExitFullscreen = Pref.autoExitFullscreen;
  late final bool autoPlayEnable = Pref.autoPlayEnable;
  late final bool enableVerticalExpand = Pref.enableVerticalExpand;
  late final bool pipNoDanmaku = Pref.pipNoDanmaku;

  late final bool tempPlayerConf = Pref.tempPlayerConf;

  late int? cacheVideoQa = PlatformUtils.isMobile || Platform.isLinux
      ? null
      : Pref.defaultVideoQa;
  late int cacheAudioQa = Pref.defaultAudioQa;
  Account? _heartbeatAccount;
  bool get enableHeart {
    final account = Accounts.heartbeat;
    return account.isLogin &&
        !Pref.historyPause &&
        (_heartbeatAccount == null || identical(_heartbeatAccount, account));
  }

  late final String? hwdec = Pref.enableHA ? Pref.hardwareDecoding : null;

  late final progressType = Pref.btmProgressBehavior;
  late final enableQuickDouble = Pref.enableQuickDouble;
  late final fullScreenGestureReverse = Pref.fullScreenGestureReverse;

  late final isRelative = Pref.useRelativeSlide;
  late final offset = isRelative
      ? Pref.sliderDuration / 100
      : Pref.sliderDuration * 1000;

  num get sliderScale => isRelative ? durationInMilliseconds * offset : offset;

  void updateSliderPositionSecond() {
    final newSecond = sliderPosition.inSeconds;
    if (sliderPositionSeconds.value != newSecond) {
      sliderPositionSeconds.value = newSecond;
    }
  }

  void updatePositionSecond() {
    final newSecond = position.inSeconds;
    if (positionSeconds.value != newSecond) {
      positionSeconds.value = newSecond;
    }
  }

  void updateBufferedSecond() {
    final newSecond = buffered.value.inSeconds;
    if (bufferedSeconds.value != newSecond) {
      bufferedSeconds.value = newSecond;
    }
  }

  // 播放顺序相关
  late PlayRepeat playRepeat = Pref.playRepeat;

  TextStyle get subTitleStyle => TextStyle(
    height: 1.5,
    fontSize:
        16 * (isFullScreen.value ? subtitleFontScaleFS : subtitleFontScale),
    letterSpacing: 0.1,
    wordSpacing: 0.1,
    color: Colors.white,
    fontWeight: FontWeight.values[subtitleFontWeight],
    backgroundColor: subtitleBgOpacity == 0
        ? null
        : Colors.black.withValues(alpha: subtitleBgOpacity),
  );

  late final Rx<SubtitleViewConfiguration> subtitleConfig = getSubConfig.obs;

  SubtitleViewConfiguration get getSubConfig {
    final subTitleStyle = this.subTitleStyle;
    return SubtitleViewConfiguration(
      style: subTitleStyle,
      strokeStyle: subtitleBgOpacity == 0
          ? subTitleStyle.copyWith(
              color: null,
              background: null,
              backgroundColor: null,
              foreground: Paint()
                ..color = Colors.black
                ..style = PaintingStyle.stroke
                ..strokeWidth = subtitleStrokeWidth,
            )
          : null,
      padding: EdgeInsets.only(
        left: subtitlePaddingH.toDouble(),
        right: subtitlePaddingH.toDouble(),
        bottom: subtitlePaddingB.toDouble(),
      ),
      textScaleFactor: 1,
    );
  }

  void updateSubtitleStyle() {
    subtitleConfig.value = getSubConfig;
  }

  void onUpdatePadding(EdgeInsets padding) {
    tmpSubtitlePaddingB = null;
    subtitlePaddingB = padding.bottom.round().clamp(0, 200);
    updateSubtitleStyle();
    putSubtitleSettings();
  }

  static PlPlayerController? get instance => _instance;
  static PlPlayerController? get controlledPlayer =>
      _mediaControlsPlayer ?? _instance;

  static bool instanceExists() {
    return _instance != null;
  }

  static void setPlayCallBack(
    PlayCallback? playCallBack, {
    PlayOwner? playOwner,
  }) {
    _playCallBack = playCallBack;
    _playOwner = playOwner;
  }

  void bindMediaControls(PlayCallback callback, PlayOwner owner) {
    _localPlayCallback = callback;
    _localPlayOwner = owner;
    activateMediaControls();
  }

  void activateMediaControls() {
    if (_disposed || _localPlayCallback == null) return;
    _mediaControlsPlayer = this;
    setPlayCallBack(_localPlayCallback, playOwner: _localPlayOwner);
  }

  void unbindMediaControls([String? tag]) {
    if (tag != null && _localPlayOwner?.tag != tag) return;
    _localPlayCallback = null;
    _localPlayOwner = null;
    if (!identical(_mediaControlsPlayer, this)) return;
    _mediaControlsPlayer = null;
    setPlayCallBack(null);
    if (!identical(this, _instance)) _instance?.activateMediaControls();
  }

  static PlayOwner? _playOwner;
  static PlayOwner? get playOwner => _playOwner;
  static PlayCallback? _playCallBack;

  static Future<void>? playIfExists() {
    return _playCallBack?.call();
  }

  // try to get PlayerStatus
  static PlayerStatus? getPlayerStatusIfExists() {
    return _instance?.playerStatus.value;
  }

  static Future<void>? pauseIfExists({
    bool notify = true,
    bool isInterrupt = false,
  }) {
    final player = controlledPlayer;
    if (player?.playerStatus.isPlaying ?? false) {
      return player?.pause(notify: notify, isInterrupt: isInterrupt);
    }
    return null;
  }

  static Future<void>? seekToIfExists(
    Duration position, {
    bool isSeek = true,
  }) {
    return controlledPlayer?.seekTo(position, isSeek: isSeek);
  }

  static double? getVolumeIfExists() {
    return controlledPlayer?.volume.value;
  }

  static Future<void>? setVolumeIfExists(
    double volumeNew, {
    bool showIndicator = true,
  }) {
    return controlledPlayer?.setVolume(
      volumeNew,
      showIndicator: showIndicator,
    );
  }

  Box video = GStorage.video;

  bool visible = true;

  DeviceOrientation? _orientation;
  late final checkIsAutoRotate = Platform.isAndroid && mode != .gravity;
  StreamSubscription<OrientationParams>? _orientationListener;

  void _stopOrientationListener() {
    _orientationListener?.cancel();
    _orientationListener = null;
  }

  void _onOrientationChanged(OrientationParams param) {
    _orientation = param.orientation;
    if (Platform.isIOS && !visible) return;
    if (controlsLock.value) return;
    final orientation = param.orientation;
    final isFullScreen = this.isFullScreen.value;
    if (checkIsAutoRotate &&
        param.isAutoRotate != true &&
        (!isFullScreen ||
            _isVertical ||
            orientation == .portraitUp ||
            orientation == .portraitDown)) {
      return;
    }
    switch (orientation) {
      case .portraitUp:
        if (!horizontalScreen && !_isVertical && isFullScreen) {
          if (!isManualFS) {
            triggerFullScreen(status: false, orientation: orientation);
          }
        } else {
          portraitUpMode();
        }
      case .portraitDown:
        if (!horizontalScreen) return;
        portraitDownMode();
      case .landscapeLeft:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeLeftMode();
        }
      case .landscapeRight:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeRightMode();
        }
    }
  }

  // 添加一个私有构造函数
  PlPlayerController._([this._playbackWindow, this._navigatorKey]) {
    if (PlatformUtils.isMobile && !DeviceUtils.isChromeOS) {
      _orientationListener = NativeDeviceOrientationPlatform.instance
          .onOrientationChanged(
            checkIsAutoRotate: checkIsAutoRotate,
            angleDegrees: Platform.isAndroid ? Pref.angleDegrees : null,
          )
          .listen(_onOrientationChanged);
    }

    if (Platform.isAndroid && autoPiP && PiliAndroidHelper.isPipAvailable) {
      if (DeviceUtils.sdkInt < 31) {
        final func = Runnable.implement($Runnable(run: _onUserLeaveHint));
        AndroidHelper$ToDart.onUserLeaveHint = func;
        func.release();
      } else {
        _isAutoEnterPip = true;
      }
    } else if (Platform.isIOS && autoPiP && IOSPipHelper.isAvailable) {
      _isAutoEnterPip = true;
    }
  }

  factory PlPlayerController.forWindow(
    DesktopWindow window,
    GlobalKey<NavigatorState> navigatorKey,
  ) => PlPlayerController._(window, navigatorKey);

  void _onUserLeaveHint() {
    if (playerStatus.isPlaying && _isCurrVideoPage) {
      enterPip();
    }
  }

  // 获取实例 传参
  static PlPlayerController getInstance({bool isLive = false}) {
    return (_instance ??= PlPlayerController._()).retain(isLive: isLive);
  }

  PlPlayerController retain({bool isLive = false}) => this
    ..isLive = isLive
    .._playerCount += 1;

  bool _processing = false;
  bool get processing => _processing;

  /// true 期间 stream.error 抛出的事件属于媒体切换噪音，应静默丢弃
  bool _isSwitchingMedia = false;

  int _beginMediaSwitch() {
    _progressGeneration = null;
    _cancelPendingCompleted(reason: 'media_switch');
    _stopWakeLockTimer();
    _cancelSubForSeek();
    _isSwitchingMedia = true;
    return ++_mediaSwitchGeneration;
  }

  void _scheduleClearMediaSwitch(int generation) {
    Future.delayed(const Duration(milliseconds: 500), () {
      if (generation != _mediaSwitchGeneration) return;
      _isSwitchingMedia = false;
      if (kDebugMode && Platform.isWindows) {
        debugPrint('[PlPlayerController] media switch flag reset');
      }
    });
  }

  bool get _hasPlaybackProgress =>
      position > Duration.zero || buffered.value > Duration.zero;

  bool get _hasUsableBuffer => buffered.value > position;

  bool _isTransientNetworkError(String event) {
    final lowerEvent = event.toLowerCase();
    return lowerEvent.contains('tls') ||
        lowerEvent.contains('ssl') ||
        lowerEvent.contains('handshake') ||
        lowerEvent.contains('stream ends prematurely') ||
        lowerEvent.contains('unexpected end of file') ||
        lowerEvent.contains('ffurl_read returned') ||
        lowerEvent.contains('failed to open https://') ||
        lowerEvent.contains('can not open external file https://') ||
        lowerEvent.contains('connection reset') ||
        lowerEvent.contains('connection aborted') ||
        lowerEvent.contains('network is unreachable') ||
        lowerEvent.contains('timed out');
  }

  bool _shouldSilenceRecoverableError(String event) {
    if (!_isTransientNetworkError(event)) {
      return false;
    }
    return playerStatus.isPlaying ||
        (!isBuffering.value && _hasPlaybackProgress) ||
        (isBuffering.value && _hasUsableBuffer);
  }

  // offline
  bool get isFileSource => dataSource is FileSource;

  // 初始化资源
  Future<void> setDataSource(
    DataSource dataSource, {
    bool isLive = false,
    bool autoplay = true,
    // 初始化播放位置
    Duration? seekTo,
    // 初始化播放速度
    double speed = 1.0,
    int? width,
    int? height,
    Duration? duration,
    // 方向
    bool? isVertical,
    // 记录历史记录
    int? aid,
    String? bvid,
    int? cid,
    int? epid,
    int? seasonId,
    int? pgcType,
    VideoType? videoType,
    String? ownerTag,
    bool Function()? isCurrent,
    VoidCallback? onInit,
    Volume? volume,
    bool autoFullScreenFlag = false,
    int? rotate,
  }) async {
    if (_disposed || isCurrent?.call() == false) return;
    final heartbeatAccount = Accounts.heartbeat;
    final switchGeneration = _beginMediaSwitch();
    _ownerTag = ownerTag;
    _processing = true;
    bool isCurrentInit() =>
        !_disposed &&
        _playerCount > 0 &&
        switchGeneration == _mediaSwitchGeneration &&
        (isCurrent?.call() ?? true);
    final run = _mediaInitQueue.then((_) async {
      try {
        if (!isCurrentInit()) return;
        _heartbeatAccount = heartbeatAccount;
        this.isLive = isLive;
        _videoType = videoType ?? VideoType.ugc;
        this.width = width;
        this.height = height;
        this.dataSource = dataSource;
        _autoPlay = autoplay;
        // 初始化数据加载状态
        dataStatus.value = DataStatus.loading;
        // 初始化全屏方向
        _isVertical = isVertical ?? false;
        debugPrint(
          '[PlPlayerController] setPlayer: isVertical param=$isVertical, _isVertical=$_isVertical, width=$width, height=$height',
        );
        _aid = aid;
        _bvid = bvid;
        this.cid = cid;
        _epid = epid;
        _seasonId = seasonId;
        _pgcType = pgcType;

        if (showSeekPreview) {
          _clearPreview();
        }
        cancelLongPressTimer();
        if (_videoPlayerController != null &&
            _videoPlayerController!.state.playing) {
          await pause(notify: false);
        }

        if (!isCurrentInit()) return;
        // 配置Player 音轨、字幕等等
        await _createVideoController(
          dataSource,
          seekTo,
          volume,
          isCurrentInit,
          rotate,
        );
        if (!isCurrentInit()) return;

        updateDuration(duration ?? _videoPlayerController!.state.duration);
        position = seekTo ?? Duration.zero;
        sliderPosition = position;
        buffered.value = Duration.zero;
        updatePositionSecond();
        updateSliderPositionSecond();
        updateBufferedSecond();

        dataStatus.value = .loaded;

        if (autoFullScreenFlag && autoEnterFullScreen) {
          triggerFullScreen(status: true);
        }

        await _initializePlayer(isCurrentInit);
        if (!isCurrentInit()) return;
        _progressGeneration = switchGeneration;
        _processing = false;
        onInit?.call();
      } catch (err, stackTrace) {
        if (!isCurrentInit()) return;
        dataStatus.value = DataStatus.error;
        if (kDebugMode) {
          debugPrint(stackTrace.toString());
          debugPrint('plPlayer err:  $err');
        }
      } finally {
        _scheduleClearMediaSwitch(switchGeneration);
        if (switchGeneration == _mediaSwitchGeneration) {
          _processing = false;
        }
      }
    });
    _mediaInitQueue = run.catchError((_) {});
    await run;
  }

  String? shadersDirPath;
  Future<String> get copyShadersToExternalDirectory async {
    if (shadersDirPath != null) {
      return shadersDirPath!;
    }

    return shadersDirPath = await AssetUtils.getOrCopy(
      'assets/shaders',
      Assets.mpvAnime4KShaders.followedBy(Assets.mpvAnime4KShadersLite),
      path.join(appSupportDirPath, 'anime_shaders'),
    );
  }

  late final isAnim = _pgcType == 1 || _pgcType == 4;
  late final Rx<SuperResolutionType> superResolutionType =
      (isAnim ? Pref.superResolutionType : SuperResolutionType.disable).obs;
  Future<void> setShader([SuperResolutionType? type, Player? pp]) async {
    if (type == null) {
      type = superResolutionType.value;
    } else {
      superResolutionType.value = type;
      if (isAnim && !tempPlayerConf) {
        setting.put(SettingBoxKey.superResolutionType, type.index);
      }
    }
    pp ??= _videoPlayerController;
    if (pp == null) return;
    switch (type) {
      case SuperResolutionType.disable:
        return pp.command(const ['change-list', 'glsl-shaders', 'clr', '']);
      case SuperResolutionType.efficiency:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShadersLite,
          ),
        ]);
      case SuperResolutionType.quality:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShaders,
          ),
        ]);
    }
  }

  Future<Player?> _initPlayer(bool Function() isCurrent) async {
    assert(_videoPlayerController == null);
    final opt = {
      'video-sync': Pref.videoSync,
      if (Platform.isAndroid) 'ao': Pref.audioOutput,
    };
    if (hwdec != null) {
      opt['hwdec'] = hwdec!;
    }
    final autosync = Pref.autosync;
    if (autosync != '0') {
      opt['autosync'] = autosync;
    }

    final player = await Player.create(
      configuration: PlayerConfiguration(
        logLevel: kDebugMode ? .warn : .error,
        options: opt,
      ),
    );

    if (!isCurrent()) {
      await player.dispose();
      return null;
    }
    await setVolumeCapped(
      player,
      PlatformUtils.isMobile ? Pref.playerVolume / 100 : volume.value,
    );
    if (!isCurrent()) {
      await player.dispose();
      return null;
    }
    assert(_videoController == null);

    final VideoController videoController;
    try {
      videoController = await VideoController.create(
        player,
        configuration: VideoControllerConfiguration(
          enableHardwareAcceleration: hwdec != null,
          androidAttachSurfaceAfterVideoParameters: false,
          hwdec: hwdec,
        ),
      );
    } catch (_) {
      await player.dispose();
      rethrow;
    }
    if (!isCurrent()) {
      await player.dispose();
      return null;
    }
    _videoController = videoController;

    if (Platform.isAndroid) {
      // Avoid sizing the surface using mpv's idle window between media loads.
      player.setProperty('force-window', 'no');
    }

    player.setMediaHeader(
      userAgent: BrowserUa.pc,
      referer: HttpString.baseUrl,
    );

    _startListeners(player);

    return player;
  }

  late final buffer = Pref.initBuffer(_playbackSpeed.value);
  late final liveBuffer = Pref.initLiveBuffer();

  // 配置播放器
  Future<void> _createVideoController(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    bool Function() isCurrent,
    int? rotate,
  ) async {
    if (!isCurrent()) return;
    isBuffering.value = false;
    _heartDuration = 0;
    danmakuController?.clear();

    var player = _videoPlayerController;

    if (kDebugMode && Platform.isWindows) {
      debugPrint(
        '[PlPlayerController] createVideoController start playerExists=${player != null} playerCount=$_playerCount aid=$_aid bvid=$_bvid cid=$cid seekTo=$seekTo isLive=$isLive',
      );
    }

    if (Platform.isWindows && player != null && _playerCount <= 1) {
      if (kDebugMode) {
        debugPrint(
          '[PlPlayerController] Windows media switch: disposing current native player before reopen',
        );
      }
      await _disposeCurrentPlayer();
      if (!isCurrent()) return;
      player = null;
    }

    if (player == null) {
      player = await _initPlayer(isCurrent);
      if (player == null) return;
      if (!isCurrent()) {
        _removeListeners();
        await player.dispose();
        player = null;
        _videoController = null;
        return;
      }
      _videoPlayerController = player;
      if (kDebugMode && Platform.isWindows) {
        debugPrint(
          '[PlPlayerController] created new native player for current media',
        );
      }
      if (isAnim && superResolutionType.value != .disable) {
        await setShader();
      }
    }

    if (!isCurrent()) return;
    final Map<String, String> extras = {
      if (dataSource is FileSource)
        'cache': 'no'
      else if (isLive)
        ...liveBuffer
      else
        ...buffer,
      'video-rotate': ?rotate?.toString(),
    };

    String video = dataSource.videoSource;
    if (dataSource.audioSource case final audio? when (audio.isNotEmpty)) {
      if (onlyPlayAudio.value) {
        video = audio;
      } else {
        // dely_open need provide length
        video =
            ('edl://'
            '!no_chapters;'
            // '!delay_open,media_type=video;'
            '%${isFileSource ? utf8.encode(video).length : video.length}%$video;'
            '!new_stream;!no_chapters;'
            // '!delay_open,media_type=audio;'
            '%${isFileSource ? utf8.encode(audio).length : audio.length}%$audio');
      }
      audioFilterExtras(volume, map: extras);
    }

    assert(!isLive || seekTo == null);
    if (kDebugMode && Platform.isWindows) {
      debugPrint(
        '[PlPlayerController] opening media video=${dataSource.videoSource} audio=${dataSource.audioSource} seekTo=$seekTo',
      );
    }
    await player.open(
      Media(
        video,
        start: seekTo,
        extras: extras.isEmpty ? null : extras,
      ),
      play: false,
    );
  }

  Future<void> _disposeCurrentPlayer() async {
    final player = _videoPlayerController;
    if (player == null) {
      _videoController = null;
      return;
    }

    if (kDebugMode && Platform.isWindows) {
      debugPrint(
        '[PlPlayerController] disposeCurrentPlayer playerCount=$_playerCount aid=$_aid bvid=$_bvid cid=$cid',
      );
    }

    _cancelSubForSeek();
    _removeListeners();
    _videoPlayerController = null;
    _videoController = null;

    try {
      await player.stop();
    } catch (_) {}

    await player.dispose();

    if (kDebugMode && Platform.isWindows) {
      debugPrint('[PlPlayerController] disposeCurrentPlayer completed');
    }
  }

  Future<void>? refreshPlayer() {
    if (dataSource is FileSource) {
      return null;
    }
    if (_videoPlayerController case final ctr? when (ctr.current.isNotEmpty)) {
      var media = ctr.current.last;
      if (!isLive) media = media.copyWith(start: ctr.state.position);
      return ctr.open(media, play: true);
    }
    if (dataSource.videoSource.isEmpty) {
      showToast('视频源为空，请重新进入本页面');
      return null;
    }
    String? audioUri;
    if (!isLive) {
      final audioSource = dataSource.audioSource;
      if (audioSource == null || audioSource.isEmpty) {
        showToast('音频源为空');
      } else {
        audioUri = Platform.isWindows
            ? audioSource.replaceAll(';', '\\;')
            : audioSource.replaceAll(':', '\\:');
      }
    }
    final switchGeneration = _beginMediaSwitch();
    return _videoPlayerController!
        .open(
          Media(
            dataSource.videoSource,
            start: position,
            extras: audioUri == null ? null : {'audio-files': '"$audioUri"'},
          ),
          play: true,
        )
        .whenComplete(() {
          _scheduleClearMediaSwitch(switchGeneration);
        });
  }

  // 开始播放
  Future<void> _initializePlayer(bool Function() isCurrent) async {
    if (!isCurrent()) return;
    // 设置倍速
    if (_videoPlayerController != null) {
      final speed = isLive ? 1.0 : playbackSpeed;
      if (_videoPlayerController!.state.rate != speed) {
        await setPlaybackSpeed(speed);
      }
    }
    if (!isCurrent()) return;
    _initVideoFit();
    if (_autoPlay) {
      await play(isCurrent: isCurrent);
    }
  }

  List<StreamSubscription>? _subscriptions;
  final Set<ValueChanged<Duration>> _positionListeners = {};
  final Set<ValueChanged<Duration>> _seekListeners = {};
  final Set<ValueChanged<PlayerStatus>> _statusListeners = {};

  Timer? _wakeLockTimer;
  static final _wakeLockOwners = <PlPlayerController>{};

  void _setWakeLock(bool enabled) {
    final wasEnabled = _wakeLockOwners.isNotEmpty;
    if (enabled) {
      _wakeLockOwners.add(this);
    } else {
      _wakeLockOwners.remove(this);
    }
    final shouldEnable = _wakeLockOwners.isNotEmpty;
    if (shouldEnable != wasEnabled) WakelockPlus.toggle(enable: shouldEnable);
  }

  void _startWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = Timer(
      const Duration(milliseconds: 500),
      _stopWakeLock,
    );
  }

  void _stopWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = null;
  }

  void _stopWakeLock() {
    _setWakeLock(false);
    _updatePlaybackState(debugLabel: 'onVideoPaused');
  }

  void _updatePlaybackState({Duration? position, String? debugLabel}) {
    if (ownsMediaControls) {
      videoPlayerServiceHandler?.onUpdateState(
        playerStatus.value,
        isBuffering.value,
        isLive,
        position:
            position ?? _videoPlayerController?.state.position ?? this.position,
        speed: playbackSpeed,
        debugLabel: debugLabel,
      );
    }
    _updateIOSPip(position);
  }

  /// 播放事件监听
  void _publishPlayerStatus(PlayerStatus status) {
    final changed = playerStatus.value != status;
    playerStatus.value = status;
    if (status.isPlaying) {
      _stopWakeLockTimer();
      _setWakeLock(true);
      _updatePlaybackState();
    } else {
      _startWakeLockTimer();
    }
    if (!status.isPlaying) {
      _disableAutoEnterPip();
    }
    if (!changed) return;
    for (final element in List<ValueChanged<PlayerStatus>>.of(
      _statusListeners,
    )) {
      element(status);
    }
  }

  void _cancelPendingCompleted({required String reason}) {
    // Seeks, manual controls, and media switches all make the pending completed
    // candidate stale.
    _completedGateGeneration += 1;
    _pendingCompleted = false;
    final hadPending = _completedGateScheduler.cancel();
    final hadPendingPause = _pendingNearTailPauseTimer != null;
    _pendingNearTailPauseTimer?.cancel();
    _pendingNearTailPauseTimer = null;
    if (kDebugMode &&
        (hadPending ||
            hadPendingPause ||
            (reason != 'seek' && reason != 'playing'))) {
      debugPrint('[PlPlayerController] cancel pending completed: $reason');
    }
  }

  void _handlePlayingChanged(bool playing) {
    if (playing) {
      _manualPausePending = false;
      _cancelPendingCompleted(reason: 'playing');
      if (_isAutoEnterPip) {
        if (_isCurrVideoPage) {
          enterPip(autoEnter: true);
        } else {
          _disableAutoEnterPip();
        }
      }
      _publishPlayerStatus(PlayerStatus.playing);
      return;
    }

    final isManualPause = _manualPausePending;
    _manualPausePending = false;
    final currentPlayer = _videoPlayerController;
    final remaining = currentPlayer == null
        ? null
        : _completedRemaining(currentPlayer);
    if (!isManualPause && !_isSwitchingMedia && remaining != null) {
      // Suppress the near-tail paused status that media_kit can emit before
      // the visible position reaches duration.
      final generation = _completedGateGeneration;
      _pendingNearTailPauseTimer?.cancel();
      _pendingNearTailPauseTimer = Timer(
        CompletedGate.tailWait(remaining, playbackRate: playbackSpeed),
        () {
          if (generation != _completedGateGeneration || _pendingCompleted) {
            return;
          }
          _publishPlayerStatus(PlayerStatus.paused);
        },
      );
      if (kDebugMode) {
        debugPrint(
          '[PlPlayerController] hold near-tail pause: '
          'remaining=${remaining.inMilliseconds}ms',
        );
      }
      return;
    }

    _publishPlayerStatus(PlayerStatus.paused);
  }

  Duration? _completedRemaining(Player currentPlayer) {
    final stateDuration = currentPlayer.state.duration > Duration.zero
        ? currentPlayer.state.duration
        : duration.value;
    final stateRemaining = CompletedGate.remaining(
      total: stateDuration,
      position: currentPlayer.state.position,
    );
    final publishedRemaining = CompletedGate.remaining(
      total: stateDuration,
      position: position,
      // Published position can lag raw state by a partial second; the larger
      // remaining value keeps completed conservative.
      maxAllowed: CompletedGate.maxRemaining + const Duration(seconds: 1),
    );
    return CompletedGate.longer(stateRemaining, publishedRemaining);
  }

  void _scheduleCompletedStatus(Player completedPlayer) {
    final stateRemaining = CompletedGate.remaining(
      total: completedPlayer.state.duration,
      position: completedPlayer.state.position,
    );
    final publishedRemaining = CompletedGate.remaining(
      total: completedPlayer.state.duration > Duration.zero
          ? completedPlayer.state.duration
          : duration.value,
      position: position,
      maxAllowed: CompletedGate.maxRemaining + const Duration(seconds: 1),
    );
    final remaining = CompletedGate.longer(stateRemaining, publishedRemaining);
    if (remaining == null) {
      if (kDebugMode) {
        debugPrint(
          '[PlPlayerController] drop completed candidate: not near tail',
        );
      }
      return;
    }

    _pendingNearTailPauseTimer?.cancel();
    _pendingNearTailPauseTimer = null;
    _pendingCompleted = true;
    final generation = ++_completedGateGeneration;
    // Wait only for the remaining playback tail here; the final settle buffer
    // is scheduled after the completed position is published below.
    final tailDelay = CompletedGate.isReady(remaining)
        ? Duration.zero
        : CompletedGate.tailPlaybackWait(
            remaining,
            playbackRate: playbackSpeed,
          );
    if (kDebugMode) {
      debugPrint(
        '[PlPlayerController] schedule completed status: '
        'delay=${tailDelay.inMilliseconds}ms '
        'remaining=${remaining.inMilliseconds}ms '
        'stateRemaining=${stateRemaining?.inMilliseconds}ms '
        'publishedRemaining=${publishedRemaining?.inMilliseconds}ms',
      );
    }

    bool isSameCompletedPlayback() =>
        // Delayed completed publication is valid only while the same player
        // instance is still completed and no media switch has superseded it.
        generation == _completedGateGeneration &&
        !_isSwitchingMedia &&
        identical(_videoPlayerController, completedPlayer) &&
        completedPlayer.state.completed &&
        _completedRemaining(completedPlayer) != null;

    _completedGateScheduler.schedule(tailDelay, () {
      if (!isSameCompletedPlayback()) {
        return;
      }

      final completedDuration = completedPlayer.state.duration > Duration.zero
          ? completedPlayer.state.duration
          : duration.value;
      if (completedDuration > Duration.zero) {
        // Publish the final position before completed so page listeners consume
        // a fully-ended playback state, not the stale raw media_kit position.
        duration.value = completedDuration;
        position = completedDuration;
        updatePositionSecond();
        if (!isSeeking.value) {
          sliderPosition = completedDuration;
          updateSliderPositionSecond();
        }
        for (final element in List<ValueChanged<Duration>>.of(
          _positionListeners,
        )) {
          element(completedDuration);
        }
      }

      if (kDebugMode) {
        debugPrint('PlPlayerController: settle completed position');
      }
      _completedGateScheduler.schedule(CompletedGate.buffer, () {
        if (!isSameCompletedPlayback()) {
          return;
        }

        _pendingCompleted = false;
        if (kDebugMode) {
          debugPrint('PlPlayerController: publish gated completed status');
        }
        _publishPlayerStatus(PlayerStatus.completed);
      });
    });
  }

  void _startListeners(NativePlayer player) {
    assert(_subscriptions == null);
    final stream = player.stream;
    _subscriptions = [
      stream.playing.listen((event) {
        _handlePlayingChanged(event);

        /// 触发回调事件
        if (!_isSwitchingMedia &&
            videoPlayerController!.state.position.inSeconds != 0) {
          makeHeartBeat(positionSeconds.value, type: HeartBeatType.status);
        }
      }),
      stream.completed.listen((event) {
        if (!event || _isSwitchingMedia) return;
        if (kDebugMode) {
          debugPrint('PlPlayerController: 播放完成，准备切换下一个');
        }
        _scheduleCompletedStatus(player);

        /// 触发回调事件
      }),
      stream.position.listen((event) {
        if (_isSwitchingMedia) return;
        final previousSecond = positionSeconds.value;
        position = event;
        updatePositionSecond();
        if (!isSeeking.value) {
          sliderPosition = event;
          updateSliderPositionSecond();
        }
        if (positionSeconds.value != previousSecond ||
            (event == Duration.zero && playerStatus.isPlaying)) {
          _updatePlaybackState(position: event);
        }
        if (positionSeconds.value != previousSecond) {
          makeHeartBeat(positionSeconds.value);
        }

        for (final element in _positionListeners) {
          element(event);
        }
      }),
      stream.duration.listen((Duration duration) {
        updateDuration(duration);
        _updateIOSPip();
      }),
      stream.buffer.listen((Duration buffer) {
        buffered.value = buffer;
        updateBufferedSecond();
      }),
      stream.buffering.listen((bool buffering) {
        isBuffering.value = buffering;
        if (!playerStatus.isCompleted) {
          _stopWakeLockTimer();
          _updatePlaybackState();
        }
      }),
      if (kDebugMode)
        stream.log.listen(((PlayerLog log) {
          if (log.level == 'error' || log.level == 'fatal') {
            if (_shouldSilenceRecoverableError(log.text) ||
                _isTransientNetworkError(log.text)) {
              debugPrint(
                'PlPlayerController: ignore recoverable ffmpeg log: ${log.level}: ${log.prefix}: ${log.text}',
              );
              return;
            }
            Utils.reportError(
              '${log.level}: ${log.prefix}: ${log.text}\n${player.state.playlist}',
              null,
            );
          } else {
            debugPrint(log.toString());
          }
        })),
      stream.error.listen((String event) {
        if (_isSwitchingMedia) return;
        if (dataSource is FileSource &&
            event.startsWith("Failed to open file")) {
          return;
        }
        if (_shouldSilenceRecoverableError(event)) {
          if (kDebugMode) {
            debugPrint('PlPlayerController: ignore recoverable error: $event');
          }
          return;
        }
        if (isLive) {
          if (event.startsWith('tcp: ffurl_read returned ') ||
              event.startsWith("Failed to open https://") ||
              event.startsWith("Can not open external file https://")) {
            Timer(const Duration(milliseconds: 3000), refreshPlayer);
          }
          return;
        }
        if (event.startsWith("Failed to open https://") ||
            event.startsWith("Can not open external file https://") ||
            //tcp: ffurl_read returned 0xdfb9b0bb
            //tcp: ffurl_read returned 0xffffff99
            event.startsWith('tcp: ffurl_read returned ')) {
          EasyThrottle.throttle(
            'controllerStream.error.listen',
            const Duration(milliseconds: 10000),
            () => Timer(const Duration(milliseconds: 3000), () {
              // if (kDebugMode) {
              //   debugPrint("isBuffering.value: ${isBuffering.value}");
              // }
              // if (kDebugMode) {
              //   debugPrint("_buffered.value: ${_buffered.value}");
              // }
              if (isBuffering.value && buffered.value == Duration.zero) {
                showToast(
                  '视频链接打开失败，重试中',
                  displayTime: const Duration(milliseconds: 500),
                );
                refreshPlayer();
              }
            }),
          );
        } else if (event.startsWith('Could not open codec')) {
          if (Platform.isAndroid) {
            try {
              if (dataSource.onCodecOpenError?.call(event) == true) {
                return;
              }
            } catch (err, stackTrace) {
              if (kDebugMode) {
                debugPrint(stackTrace.toString());
                debugPrint('codec open error handler failed: $err');
              }
            }
          }
          showToast('无法加载解码器, $event，可能会切换至软解');
        } else if (!onlyPlayAudio.value) {
          if (event.startsWith("error running") ||
              event.startsWith("Failed to open .") ||
              event.startsWith("Cannot open") ||
              event.startsWith("Can not open")) {
            return;
          }
          if (_hasPlaybackProgress && _isTransientNetworkError(event)) {
            if (kDebugMode) {
              debugPrint(
                'PlPlayerController: suppress transient playback toast: $event',
              );
            }
            return;
          }
          if (!kDebugMode) {
            Utils.reportError('$event\n${player.state.playlist}');
          }
          // showToast('视频加载错误, $event');
        }
      }),
    ];
  }

  /// 移除事件监听
  void _removeListeners() {
    _cancelPendingCompleted(reason: 'remove_listeners');
    _subscriptions?.forEach((e) => e.cancel());
    _subscriptions?.clear();
    _subscriptions = null;
  }

  void _cancelSubForSeek({
    bool completePending = true,
    bool invalidateSeek = true,
  }) {
    if (invalidateSeek) {
      _seekGeneration += 1;
    }
    _subForSeek?.cancel();
    _subForSeek = null;
    _pendingSeekTimer?.cancel();
    _pendingSeekTimer = null;
    final completer = _pendingSeekCompleter;
    _pendingSeekCompleter = null;
    if (completePending && completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// 跳转至指定位置
  Future<void> seekTo(Duration position, {bool isSeek = true}) async {
    if (_playerCount == 0) {
      return;
    }
    if (position < Duration.zero) {
      position = Duration.zero;
    }
    final targetPlayer = _videoPlayerController;
    if (targetPlayer == null) {
      return;
    }
    _cancelPendingCompleted(reason: 'seek');
    final completedSeekStatus = playerStatus.isCompleted
        ? targetPlayer.state.playing
              ? PlayerStatus.playing
              : PlayerStatus.paused
        : null;
    final seekGeneration = ++_seekGeneration;
    bool isCurrentSeek() =>
        seekGeneration == _seekGeneration &&
        identical(_videoPlayerController, targetPlayer);
    for (final listener in _seekListeners) {
      listener(position);
    }
    this.position = position;
    updatePositionSecond();
    _heartDuration = position.inSeconds;
    var completedSeekStatusPublished = false;

    void publishCompletedSeekStatus() {
      if (completedSeekStatus == null || completedSeekStatusPublished) {
        return;
      }
      completedSeekStatusPublished = true;
      _publishPlayerStatus(completedSeekStatus);
    }

    Future<bool> seek() async {
      if (!isCurrentSeek()) {
        return false;
      }
      if (isSeek) {
        /// 拖动进度条调节时，不等待第一帧，防止抖动
        await targetPlayer.stream.buffer.first.timeout(
          _seekDurationWaitTimeout,
          onTimeout: () => targetPlayer.state.buffer,
        );
        if (!isCurrentSeek()) {
          return false;
        }
      }
      if (!isCurrentSeek()) {
        return false;
      }
      danmakuController?.clear();
      try {
        if (!isCurrentSeek()) {
          return false;
        }
        await targetPlayer.seek(position);
        if (!isCurrentSeek()) return false;
        _updateIOSPip(position);
        return true;
      } catch (e) {
        if (kDebugMode) debugPrint('seek failed: $e');
        return false;
      }
    }

    if (duration.value != Duration.zero) {
      if (await seek()) {
        publishCompletedSeekStatus();
      }
    } else {
      // if (kDebugMode) debugPrint('seek duration else');
      _cancelSubForSeek(invalidateSeek: false);
      final completer = Completer<void>();
      _pendingSeekCompleter = completer;
      _pendingSeekTimer = Timer(_seekDurationWaitTimeout, () {
        if (isCurrentSeek() && !completer.isCompleted) {
          completer.complete();
        }
      });
      _subForSeek = duration.listen((value) {
        if (isCurrentSeek() &&
            value != Duration.zero &&
            !completer.isCompleted) {
          completer.complete();
        }
      });
      await completer.future;
      if (!identical(_pendingSeekCompleter, completer) || !isCurrentSeek()) {
        return;
      }
      _cancelSubForSeek(completePending: false, invalidateSeek: false);
      if (await seek()) {
        publishCompletedSeekStatus();
      }
    }
  }

  /// 设置倍速
  Future<void> setPlaybackSpeed(double speed) async {
    lastPlaybackSpeed = playbackSpeed;

    if (speed == _videoPlayerController?.state.rate) return;

    await _videoPlayerController?.setRate(speed);
    if (!isLive) _playbackSpeed.value = speed;
    _updatePlaybackState();
    if (danmakuController != null) {
      try {
        danmakuController?.updateOption(
          danmakuController!.option.copyWith(
            duration: DanmakuOptions.danmakuDuration / speed,
            staticDuration: DanmakuOptions.danmakuStaticDuration / speed,
          ),
        );
      } catch (_) {}
    }
  }

  /// 播放视频
  Future<void> play({
    bool repeat = false,
    bool hideControls = true,
    bool Function()? isCurrent,
  }) async {
    if (_playerCount == 0 || isCurrent?.call() == false) return;
    _playbackControlRevision++;
    _cancelPendingCompleted(reason: 'play');
    // 播放时自动隐藏控制条
    if (hideControls) controls = false;
    // repeat为true，将从头播放
    if (repeat) {
      final player = _videoPlayerController;
      if (player == null || player.disposed) return;
      final generation = _mediaSwitchGeneration;
      final revision = _playbackControlRevision;
      await seekTo(Duration.zero);
      if (_disposed ||
          !identical(_videoPlayerController, player) ||
          player.disposed ||
          generation != _mediaSwitchGeneration ||
          revision != _playbackControlRevision ||
          isCurrent?.call() == false) {
        return;
      }
    }

    await _videoPlayerController?.play();

    if (_disposed || isCurrent?.call() == false) return;

    audioSessionHandler?.setActive(true);

    if (_videoPlayerController?.state.playing == true &&
        !playerStatus.isPlaying) {
      _publishPlayerStatus(PlayerStatus.playing);
    }
  }

  /// 暂停播放
  Future<void> pause({bool notify = true, bool isInterrupt = false}) async {
    _playbackControlRevision++;
    _cancelPendingCompleted(reason: 'pause');
    _manualPausePending = true;
    final currentPlayer = _videoPlayerController;
    if (currentPlayer == null) {
      _manualPausePending = false;
      return;
    }
    await currentPlayer.pause();
    if (!playerStatus.isPaused) {
      _publishPlayerStatus(PlayerStatus.paused);
    }

    // 主动暂停时让出音频焦点
    if (!isInterrupt) {
      audioSessionHandler?.setActive(false);
    }
  }

  bool tripling = false;

  /// 隐藏控制条
  void hideTaskControls() {
    _timer?.cancel();
    _timer = Timer(showControlDuration, () {
      if (!isSeeking.value && !tripling && hoverDx == null) {
        controls = false;
      }
      _timer = null;
    });
  }

  void onSeekStart(Duration seekFrom) {
    seekPosition.value = seekFrom;
    isSeeking.value = true;
  }

  void onSeekEnd() {
    hidePreviewIfNeeded();
    hasToasted = false;
    isSeeking.value = false;
    hideTaskControls();
  }

  final RxBool volumeIndicator = false.obs;
  Timer? volumeTimer;
  bool volumeInterceptEventStream = false;

  final double maxVolume = PlatformUtils.isDesktop ? Pref.maxVolume : 1.0;
  Future<void> setVolume(double volume, {bool showIndicator = true}) async {
    if (this.volume.value != volume) {
      this.volume.value = volume;
      try {
        if (PlatformUtils.isDesktop) {
          await setVolumeCapped(_videoPlayerController, volume);
        } else {
          FlutterVolumeController.updateShowSystemUI(false);
          await FlutterVolumeController.setVolume(volume);
        }
      } catch (err) {
        if (kDebugMode) debugPrint(err.toString());
      }
    }
    if (showIndicator) {
      volumeIndicator.value = true;
    }
    volumeInterceptEventStream = true;
    volumeTimer?.cancel();
    volumeTimer = Timer(const Duration(milliseconds: 200), () {
      volumeIndicator.value = false;
      volumeInterceptEventStream = false;
      if (PlatformUtils.isDesktop) {
        setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
      }
    });
  }

  /// Toggle Change the videofit accordingly
  void toggleVideoFit(VideoFitType value) {
    _prefFit = videoFit.value = value;
    video.put(VideoBoxKey.cacheVideoFit, value.index);
  }

  /// 读取fit
  var _prefFit = VideoFitType.values[Pref.cacheVideoFit];
  void _initVideoFit() {
    if (_prefFit == .fill && _isVertical) {
      videoFit.value = .contain;
    } else {
      videoFit.value = _prefFit;
    }
  }

  /// 设置后台播放
  void setBackgroundPlay(bool val) {
    videoPlayerServiceHandler?.enableBackgroundPlay = val;
    if (!tempPlayerConf) {
      setting.put(SettingBoxKey.enableBackgroundPlay, val);
    }
  }

  set controls(bool visible) {
    showControls.value = visible;
    _timer?.cancel();
    if (visible) {
      hideTaskControls();
    }
  }

  Timer? longPressTimer;
  void cancelLongPressTimer() {
    longPressTimer?.cancel();
    longPressTimer = null;
  }

  /// 设置长按倍速状态 live模式下禁用
  Future<void> setLongPressStatus(bool val) async {
    if (isLive) {
      return;
    }
    if (controlsLock.value) {
      return;
    }
    if (longPressStatus.value == val) {
      return;
    }
    if (val) {
      if (playerStatus.isPlaying) {
        longPressStatus.value = val;
        HapticFeedback.lightImpact();
        await setPlaybackSpeed(
          enableAutoLongPressSpeed ? playbackSpeed * 2 : longPressSpeed,
        );
      }
    } else {
      // if (kDebugMode) debugPrint('$playbackSpeed');
      longPressStatus.value = val;
      await setPlaybackSpeed(lastPlaybackSpeed);
    }
  }

  bool get isCompleted {
    // The overlay can rebuild before the native player exists or after disposal.
    final player = _videoPlayerController;
    if (player == null || player.disposed) return false;
    return player.state.completed ||
        (durationInMilliseconds > 0 &&
            durationInMilliseconds - player.state.position.inMilliseconds <=
                50);
  }

  void toggleDanmaku() {
    final newVal = !enableShowDanmakuAdaptive.value;
    enableShowDanmakuAdaptive.value = newVal;
    if (!tempPlayerConf) {
      setting.put(
        isLive
            ? SettingBoxKey.enableShowLiveDanmaku
            : SettingBoxKey.enableShowDanmaku,
        newVal,
      );
    }
  }

  // 双击播放、暂停
  Future<void> onDoubleTapCenter() async {
    final player = _videoPlayerController;
    if (player == null || player.disposed) return;
    if (!isLive && isCompleted) {
      await play(repeat: true);
    } else if (player.state.playing) {
      await pause();
    } else {
      await play(hideControls: false);
    }
  }

  final RxBool mountSeekBackwardButton = false.obs;
  final RxBool mountSeekForwardButton = false.obs;

  void onDoubleTapSeekBackward() {
    mountSeekBackwardButton.value = true;
  }

  void onDoubleTapSeekForward() {
    mountSeekForwardButton.value = true;
  }

  void onForward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position + duration);
  }

  void onBackward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position - duration);
  }

  void multiBackwardStart([_]) {
    if (!isSeeking.value || hoverDx != null) {
      hoverDx = null;
      onSeekStart(position);
    }
    seekPosition.value = (seekPosition.value - fastForBackwardDuration).clamp(
      Duration.zero,
      duration.value,
    );
  }

  void multiBackwardEnd() {
    if (isSeeking.value) {
      final target = seekPosition.value;
      onSeekEnd();
      onForwardBackward(target);
    } else {
      onBackward(fastForBackwardDuration);
    }
  }

  void onForwardBackward(Duration duration) {
    seekTo(
      duration.clamp(Duration.zero, videoPlayerController!.state.duration),
    ).whenComplete(play);
  }

  void doubleTapFuc(DoubleTapType type) {
    if (!enableQuickDouble) {
      onDoubleTapCenter();
      return;
    }
    switch (type) {
      case DoubleTapType.left:
        // 双击左边区域 👈
        onDoubleTapSeekBackward();
        break;
      case DoubleTapType.center:
        onDoubleTapCenter();
        break;
      case DoubleTapType.right:
        // 双击右边区域 👈
        onDoubleTapSeekForward();
        break;
    }
  }

  /// 关闭控制栏
  void onLockControl(bool val) {
    feedBack();
    controlsLock.value = val;
    if (!val && showControls.value) {
      showControls.refresh();
    }
    controls = !val;
  }

  void _setFullScreen(bool val) {
    isFullScreen.value = val;
    updateSubtitleStyle();
  }

  double screenRatio = 0.0;
  bool isManualFS = true;
  late final FullScreenMode mode = Pref.fullScreenMode;
  late final horizontalScreen = GlobalData().horizontalScreen;
  late final removeSafeArea = Pref.removeSafeArea;

  Future<void>? changeOrientation({
    required bool isVertical,
    DeviceOrientation? orientation,
  }) {
    if (orientation == null && (mode == .none || mode == .gravity)) {
      return null;
    }
    if (orientation == null &&
        (mode == .vertical ||
            (mode == .auto && isVertical) ||
            (mode == .ratio && (isVertical || screenRatio < kScreenRatio)))) {
      return portraitUpMode();
    } else {
      // https://github.com/flutter/flutter/issues/73651
      // https://github.com/flutter/flutter/issues/183708
      if (Platform.isAndroid) {
        if ((orientation ?? _orientation) == .landscapeRight) {
          return landscapeRightMode();
        } else {
          return landscapeLeftMode();
        }
      } else {
        if (orientation == .landscapeLeft) {
          return landscapeLeftMode();
        } else {
          return landscapeRightMode();
        }
      }
    }
  }

  // 全屏
  bool _fsProcessing = false;
  Future<void> triggerFullScreen({
    bool status = true,
    bool inAppFullScreen = false,
    DeviceOrientation? orientation,
    bool isManualFS = true,
  }) async {
    if (isDesktopPip) return;
    if (isFullScreen.value == status) return;

    if (_fsProcessing) return;
    _fsProcessing = true;
    this.isManualFS = isManualFS;
    try {
      debugPrint(
        '[PlPlayerController] triggerFullScreen: status=$status, mode=$mode, isVertical=$_isVertical',
      );
      if (status) {
        if (PlatformUtils.isMobile) {
          hideSystemBar();
          await changeOrientation(
            isVertical: isVertical,
            orientation: orientation,
          );
        } else if (!inAppFullScreen) {
          await desktopWindow?.setFullScreen(true);
        }
      } else {
        if (PlatformUtils.isMobile) {
          if (!removeSafeArea) {
            showSystemBar();
          }
          if (orientation == null && mode == .none) {
            return;
          }
          await resetScreenRotation();
        } else {
          await desktopWindow?.setFullScreen(false);
        }
      }
    } finally {
      _setFullScreen(status);
      _fsProcessing = false;
    }
  }

  void addPositionListener(ValueChanged<Duration> listener) {
    if (_playerCount == 0) return;
    _positionListeners.add(listener);
  }

  void removePositionListener(ValueChanged<Duration> listener) =>
      _positionListeners.remove(listener);

  void addSeekListener(ValueChanged<Duration> listener) {
    if (_playerCount == 0) return;
    _seekListeners.add(listener);
  }

  void removeSeekListener(ValueChanged<Duration> listener) =>
      _seekListeners.remove(listener);

  void addStatusLister(ValueChanged<PlayerStatus> listener) {
    if (_playerCount == 0) return;
    _statusListeners.add(listener);
  }

  void removeStatusLister(ValueChanged<PlayerStatus> listener) =>
      _statusListeners.remove(listener);

  // 记录播放记录
  Future<void>? makeHeartBeat(
    int progress, {
    HeartBeatType type = .playing,
    bool isManual = false,
    dynamic aid,
    dynamic bvid,
    dynamic cid,
    dynamic epid,
    dynamic seasonId,
    dynamic pgcType,
    VideoType? videoType,
    Duration? completedPosition,
    Duration? completedDuration,
  }) {
    if (isLive ||
        !enableHeart ||
        progress == 0 ||
        (playerStatus.isPaused && !isManual)) {
      return null;
    }

    Future<void> send() {
      return VideoHttp.heartBeat(
        aid: aid ?? _aid,
        bvid: bvid ?? _bvid,
        cid: cid ?? this.cid,
        progress: progress,
        epid: epid ?? _epid,
        seasonId: seasonId ?? _seasonId,
        subType: pgcType ?? _pgcType,
        videoType: videoType ?? _videoType,
      );
    }

    switch (type) {
      case .playing:
        if (progress - _heartDuration >= 5) {
          _heartDuration = progress;
          return send();
        }
      case .status:
        if (progress - _heartDuration >= 2) {
          _heartDuration = progress;
          return send();
        }
      case .completed:
        final eventDuration = completedDuration ?? duration.value;
        final eventPosition = completedPosition ?? position;
        if (playerStatus.isCompleted &&
            (eventDuration - eventPosition).inMilliseconds <= 1000) {
          progress = -1;
        }
        return send();
    }
    return null;
  }

  void setPlayRepeat(PlayRepeat type) {
    playRepeat = type;
    if (!tempPlayerConf) video.put(VideoBoxKey.playRepeat, type.index);
  }

  void putSubtitleSettings() {
    setting.putAllNE({
      SettingBoxKey.subtitleFontScale: subtitleFontScale,
      SettingBoxKey.subtitleFontScaleFS: subtitleFontScaleFS,
      SettingBoxKey.subtitlePaddingH: subtitlePaddingH,
      SettingBoxKey.subtitlePaddingB: subtitlePaddingB,
      SettingBoxKey.subtitleBgOpacity: subtitleBgOpacity,
      SettingBoxKey.subtitleStrokeWidth: subtitleStrokeWidth,
      SettingBoxKey.subtitleFontWeight: subtitleFontWeight,
    });
  }

  bool _isCloseAll = false;
  bool get isCloseAll => _isCloseAll;

  Future<void>? resetScreenRotation() {
    if (horizontalScreen) {
      return fullMode();
    } else {
      return portraitUpMode();
    }
  }

  void onCloseAll() {
    unawaited(closePlayback());
    Get.until((route) => route.isFirst);
  }

  Future<void>? _disposal;

  Future<void> closePlayback() {
    _isCloseAll = true;
    return dispose();
  }

  void releasePage() {
    if (isDetached) {
      if (_playerCount > 0) _playerCount--;
    } else {
      unawaited(dispose());
    }
  }

  Future<void> dispose() {
    if (_disposal case final disposal?) return disposal;
    resetScreenRotation();
    cancelLongPressTimer();
    if (!_isCloseAll && _playerCount > 1) {
      _playerCount -= 1;
      _heartDuration = 0;
      return Future<void>.value();
    }

    return _disposal = _disposePlayback();
  }

  Future<void> _disposePlayback() async {
    _playerCount = 0;
    _disposed = true;
    _mediaSwitchGeneration++;
    _ownerTag = null;
    _progressGeneration = null;
    if (removeSafeArea) {
      showSystemBar();
    }
    danmakuController = null;
    _stopOrientationListener();
    _disableAutoEnterPip();
    final ownedMediaControls = ownsMediaControls;
    unbindMediaControls();
    if (identical(_instance, this)) _instance = null;
    dmState.clear();
    if (showSeekPreview) {
      _clearPreview();
    }
    if (Platform.isAndroid) {
      AndroidHelper$ToDart.onUserLeaveHint = null;
    } else if (Platform.isIOS) {
      IOSPipHelper.dispose();
    }
    _timer?.cancel();
    _timerForSeek?.cancel();
    _timerForShowingVolume?.cancel();
    // _position.close();
    // _playerEventSubs?.cancel();
    // _sliderPosition.close();
    // _sliderTempPosition.close();
    // _isSliderMoving.close();
    // _duration.close();
    // _buffered.close();
    // _showControls.close();
    // _controlsLock.close();

    _cancelSubForSeek();
    _removeListeners();
    playerStatus.close();

    if (PlatformUtils.isDesktop) {
      await desktopWindow?.setFullScreen(false);
      if (isDesktopPip) exitDesktopPip();
    }

    _positionListeners.clear();
    _seekListeners.clear();
    _statusListeners.clear();
    _stopWakeLockTimer();
    _setWakeLock(false);
    if (kDebugMode) {
      debugPrint(
        '[PlPlayerController] dispose player playerCount=$_playerCount isCloseAll=$_isCloseAll aid=$_aid bvid=$_bvid cid=$cid',
      );
    }
    if (ownedMediaControls && _mediaControlsPlayer == null) {
      videoPlayerServiceHandler?.clear(force: true);
    }
    await _mediaInitQueue;
    await _disposeCurrentPlayer();
  }

  void setContinuePlayInBackground() {
    continuePlayInBackground.toggle();
    if (!tempPlayerConf) {
      setting.put(
        SettingBoxKey.continuePlayInBackground,
        continuePlayInBackground.value,
      );
    }
  }

  late final Map<String, ui.Image?> previewCache = {};
  LoadingState<VideoShotData>? videoShot;
  double? hoverDx;
  late final RxBool showPreview = false.obs;
  late final showSeekPreview = Pref.showSeekPreview;
  late final previewIndex = RxnInt();

  void updatePreviewIndex(int seconds) {
    if (videoShot == null) {
      videoShot = LoadingState.loading();
      getVideoShot();
      return;
    }
    if (videoShot case Success(:final response)) {
      showPreview.value = true;
      final index = max(
        0,
        (response.index.where((item) => item <= seconds).length - 2),
      );
      if (previewIndex.value != index) {
        previewIndex.value = index;
      } else if (hoverDx != null) {
        previewIndex.refresh();
      }
    }
  }

  void hidePreviewIfNeeded() {
    if (showSeekPreview) {
      hidePreview();
    }
  }

  void hidePreview() {
    hoverDx = null;
    showPreview.value = false;
  }

  void _clearPreview() {
    hidePreview();
    previewIndex.value = null;
    videoShot = null;
    for (final i in previewCache.values) {
      i?.dispose();
    }
    previewCache.clear();
  }

  Future<void> getVideoShot() async {
    videoShot = await VideoHttp.videoshot(bvid: bvid, cid: cid!);
  }

  int _screenshotState = 0;
  Future<void> takeScreenshot() async {
    if (_screenshotState > 0) return;
    final navigator = this.navigator;
    if (navigator == null || !navigator.mounted) return;
    final context = navigator.context;
    _screenshotState = 1;
    PlayerWindowNavigation.showToast(context, '截图中');
    final image = await videoPlayerController?.screenshot();
    if (image != null) {
      if (!context.mounted) {
        image.dispose();
        _screenshotState = 0;
        return;
      }
      PlayerWindowNavigation.showToast(context, '点击弹窗或按 Enter 保存截图');
      await showDialog(
        context: context,
        requestFocus: true,
        useRootNavigator: false,
        builder: (dialogContext) {
          final route = ModalRoute.of(dialogContext);
          Future<void> save() async {
            if (_screenshotState > 1) return;
            _screenshotState = 2;
            final bytes = await image.toByteData(format: .png);
            if (bytes != null) {
              final time = DurationUtils.formatDuration(
                positionInMilliseconds / 1000,
              ).replaceAll(':', '-');
              ImageUtils.saveByteImg(
                bytes: bytes.buffer.asUint8List(),
                fileName: 'screenshot_${cid}_$time',
                onToast: (message) =>
                    PlayerWindowNavigation.showToast(context, message),
              );
            } else if (context.mounted) {
              PlayerWindowNavigation.showToast(context, '保存失败');
            }
            if (route?.isCurrent == true) navigator.pop();
          }

          return Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                final key = event.logicalKey;
                if (key == .keyS || key == .enter || key == .numpadEnter) {
                  save();
                  return .handled;
                }
              }
              return .ignored;
            },
            child: GestureDetector(
              onTap: save,
              child: ScreenshotLayout(
                color: ColorScheme.of(context).onInverseSurface,
                child: RawImage(image: image),
              ),
            ),
          );
        },
      );
      image.dispose();
    } else if (context.mounted) {
      PlayerWindowNavigation.showToast(context, '截图失败');
    }
    _screenshotState = 0;
  }

  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (didPop) {
      if (playerStatus.isPlaying) {
        pause();
      }

      unbindMediaControls();

      if (Platform.isAndroid && _playerCount <= 1) {
        _disableAutoEnterPip();
        if (!setSystemBrightness) {
          ScreenBrightnessPlatform.instance.resetApplicationScreenBrightness();
        }
      }

      return;
    }

    if (controlsLock.value) {
      onLockControl(false);
      return;
    }
    if (isDesktopPip) {
      exitDesktopPip();
      return;
    }
    if (isFullScreen.value) {
      triggerFullScreen(status: false);
      return;
    }
    final navigator = this.navigator;
    if (navigator?.canPop() ?? false) navigator!.pop();
  }
}
