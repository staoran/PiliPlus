import 'dart:async';
import 'dart:math' as math;
import 'dart:math';

import 'package:PiliPlus/common/widgets/button/icon_button.dart';
import 'package:PiliPlus/common/widgets/scroll_physics.dart' show ReloadMixin;
import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/member.dart';
import 'package:PiliPlus/http/search.dart';
import 'package:PiliPlus/http/user.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/video/source_type.dart';
import 'package:PiliPlus/models_new/media_list/media_list.dart';
import 'package:PiliPlus/models_new/member_card_info/data.dart';
import 'package:PiliPlus/models_new/relation/data.dart';
import 'package:PiliPlus/models_new/video/video_ai_conclusion/model_result.dart';
import 'package:PiliPlus/models_new/video/video_detail/dimension.dart';
import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/episode.dart';
import 'package:PiliPlus/models_new/video/video_detail/page.dart';
import 'package:PiliPlus/models_new/video/video_detail/staff.dart';
import 'package:PiliPlus/models_new/video/video_detail/stat_detail.dart';
import 'package:PiliPlus/pages/common/common_intro_controller.dart';
import 'package:PiliPlus/pages/dynamics_repost/view.dart';
import 'package:PiliPlus/pages/video/related/controller.dart';
import 'package:PiliPlus/pages/video/reply/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/services/multi_window/player_window_navigation.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/android/android_helper.dart';
import 'package:PiliPlus/utils/extension/size_ext.dart';
import 'package:PiliPlus/utils/extension/string_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/id_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/request_utils.dart';
import 'package:PiliPlus/utils/share_utils.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

class UgcIntroController extends CommonIntroController with ReloadMixin {
  UgcIntroController({super.arguments});

  late final RxBool expand;
  int _changeEpisodeGeneration = 0;

  final RxBool status = true.obs;

  // up主粉丝数
  final Rx<MemberCardInfoData> userStat = MemberCardInfoData().obs;
  // 关注状态 默认未关注
  late final Rx<RelationData> followStatus = Rx(RelationData());
  late final RxMap staffRelations = {}.obs;

  // 是否点踩
  final RxBool hasDislike = false.obs;

  late final showArgueMsg = Pref.showArgueMsg;
  late final enableAi = Pref.enableAi;
  late final horizontalMemberPage = Pref.horizontalMemberPage;

  AiConclusionResult? aiConclusionResult;

  late final Map<int?, bool> seasonFavState = {};

  int? _seasonCid;
  int? get seasonCid => _seasonCid;
  late int _sectionIndex = 0;
  int get sectionIndex => _sectionIndex;
  late int _seasonIndex = 0;
  int get seasonIndex => _seasonIndex;
  late int _partIndex = 0;
  int get partIndex => _partIndex;
  final indexNotifier = ValueNotifier(null);

  @override
  bool get hasEpisodes {
    if (videoDetailCtr.isPlayAll) {
      return videoDetailCtr.mediaList.length > 1;
    }
    return videoDetail.rawValue.hasSeasonOrParts;
  }

  @override
  void onInit() {
    super.onInit();
    final alwaysExpandIntroPanel = Pref.alwaysExpandIntroPanel;
    expand = RxBool(alwaysExpandIntroPanel);
    if (!alwaysExpandIntroPanel && Pref.expandIntroPanelH) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!expand.value &&
            !videoDetailCtr.plPlayerController.windowSize.isPortrait) {
          expand.toggle();
        }
      });
    }
    videoDetail.value.title = routeArguments['title'] ?? '';
  }

  @override
  void onClose() {
    indexNotifier.dispose();
    super.onClose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!videoDetail.subject.isClosed) videoDetail.close();
    });
  }

  // 获取视频简介&分p
  @override
  Future<void> queryVideoIntro() => _queryVideoIntro();

  /// A canceled switch may have updated the player identity before this intro.
  /// Call after audio has handed back its final media identity.
  Future<void> restorePlaybackIdentity() async {
    if (isClosed || !videoDetailCtr.canStartPlayback) return;
    final targetBvid = videoDetailCtr.bvid;
    final targetCid = videoDetailCtr.cid.value;
    final detailChanged = videoDetail.value.bvid != targetBvid;
    if (detailChanged) {
      reload = true;
      aiConclusionResult = null;
      hasLater.value = videoDetailCtr.sourceType == SourceType.watchLater;
    }
    if (detailChanged) {
      await queryVideoIntro();
    } else {
      updateIndex(force: true);
      final pages = videoDetail.value.pages;
      final page = pages?.firstWhereOrNull((e) => e.cid == targetCid);
      await videoDetailCtr.updateDesktopWindowTitle(
        title: videoDetail.value.title,
        subTitle: page?.part,
      );
      if (isClosed || !videoDetailCtr.canStartPlayback) return;
      videoPlayerServiceHandler?.onVideoDetailChange(
        videoDetail.value,
        targetCid,
        heroTag,
      );
      restoreListControlMode();
    }
  }

  Future<void> queryVideoIntroForSwitch(int switchGeneration) {
    return _queryVideoIntro(
      isCurrent: () => videoDetailCtr.isCurrentVideoSwitch(switchGeneration),
    );
  }

  @protected
  Future<LoadingState<VideoDetailData>> requestVideoIntro(String bvid) =>
      VideoHttp.videoIntro(bvid: bvid);

  // 简介和标签请求可能晚于分 P 切换返回，isCurrent 用来防止旧 bvid/cid 回写。
  Future<void> _queryVideoIntro({bool Function()? isCurrent}) async {
    final pageIsActive = videoDetailCtr.capturePageActivity();
    final requestBvid = bvid;
    bool isCurrentIntro() =>
        !isClosed &&
        pageIsActive() &&
        bvid == requestBvid &&
        videoDetailCtr.bvid == requestBvid &&
        (isCurrent?.call() ?? true);
    if (!isCurrentIntro()) return;
    // 请求发出时记录 bvid，避免 await 期间控制器已经切到另一个视频。
    queryVideoTags(isCurrent: isCurrentIntro);
    final res = await requestVideoIntro(requestBvid);
    if (!isCurrentIntro() || bvid != requestBvid) {
      return;
    }
    if (res case Success(:final response)) {
      if (response.redirectUrl != null &&
          videoDetailCtr.epId == null &&
          videoDetailCtr.seasonId == null) {
        if (!isClosed) {
          PageUtils.viewPgcFromUri(response.redirectUrl!, off: true);
        }
        return;
      }
      if (isClosed) {
        return;
      }
      videoPlayerServiceHandler?.onVideoDetailChange(
        response,
        cid.value,
        heroTag,
      );
      final currentDetail = videoDetail.value;
      if (currentDetail.ugcSeason?.id == response.ugcSeason?.id) {
        // keep reversed season
        response.ugcSeason = currentDetail.ugcSeason;
      }
      if (currentDetail.cid == response.cid) {
        // keep reversed pages
        response
          ..pages = currentDetail.pages
          ..isPageReversed = currentDetail.isPageReversed;
      }
      videoDetail.value = response;
      try {
        if (videoDetailCtr.cover.value.isEmpty ||
            (videoDetailCtr.videoUrl.isNullOrEmpty &&
                !videoDetailCtr.isQuerying)) {
          videoDetailCtr.cover.value = response.pic ?? '';
        }
        if (videoDetailCtr.showReply) {
          try {
            Get.find<VideoReplyController>(tag: heroTag)
              ..count.value = response.stat?.reply ?? 0
              ..intro = response.desc?.trim();
          } catch (_) {}
        }
      } catch (_) {}
      final pages = videoDetail.value.pages;
      if (pages != null && pages.isNotEmpty && cid.value == 0) {
        cid.value = pages.first.cid!;
      }
      updateIndex(data: response);
      String? partTitle;
      final pagesForTitle = videoDetail.value.pages;
      if (pagesForTitle != null && pagesForTitle.isNotEmpty) {
        for (final page in pagesForTitle) {
          if (page.cid == cid.value) {
            partTitle = page.part;
            break;
          }
        }
      }
      await videoDetailCtr.updateDesktopWindowTitle(
        title: videoDetail.value.title,
        subTitle: partTitle,
      );
      if (!isCurrentIntro()) return;
      queryUserStat(response.staff);

      // 更新媒体通知列表控制模式
      _updateListControlMode();
    } else {
      res.toast();
      status.value = false;
    }

    if (isLogin) {
      queryAllStatus();
      queryFollowStatus();
    }
  }

  /// 更新媒体通知列表控制模式
  void _updateListControlMode() {
    if (isClosed || !videoDetailCtr.canStartPlayback) return;
    final data = videoDetail.value;
    // 检查是否有多P、合集或播放列表
    final hasMultiParts = (data.pages?.length ?? 0) > 1;
    final hasSeason = data.ugcSeason != null;
    final isPlayAll = videoDetailCtr.isPlayAll;

    final enableListControl = hasMultiParts || hasSeason || isPlayAll;

    videoPlayerServiceHandler?.setListControlMode(
      enabled: enableListControl,
      onNext: enableListControl ? nextPlay : null,
      onPrevious: enableListControl ? prevPlay : null,
    );
  }

  @override
  void restoreListControlMode() => _updateListControlMode();

  void updateIndex({VideoDetailData? data, bool force = false}) {
    if (isClosed) return;
    data ??= videoDetail.rawValue;
    final pages = data.pages;
    final currentCid = cid.rawValue;
    _partIndex = pages == null || pages.isEmpty
        ? 0
        : math.max(0, pages.indexWhere((e) => e.cid == currentCid));

    final seasonCid = data.isPageReversed && pages?.isNotEmpty == true
        ? pages!.last.cid
        : data.cid ?? currentCid;
    if (force || _seasonCid != seasonCid) {
      _seasonCid = seasonCid;
      _sectionIndex = 0;
      _seasonIndex = 0;
      final sections = data.ugcSeason?.sections;
      if (sections != null) {
        var found = false;
        for (final (sectionIndex, section) in sections.indexed) {
          final episodes = section.episodes;
          if (episodes == null) continue;
          final episodeIndex = episodes.indexWhere((e) => e.cid == seasonCid);
          if (episodeIndex >= 0) {
            _sectionIndex = sectionIndex;
            _seasonIndex = episodeIndex;
            found = true;
            break;
          }
        }
        if (!found) {
          _sectionIndex = sections.indexWhere(
            (e) => e.episodes?.isNotEmpty == true,
          );
          if (_sectionIndex < 0) _sectionIndex = 0;
        }
      }
    }
    // ignore: invalid_use_of_visible_for_testing_member, invalid_use_of_protected_member
    indexNotifier.notifyListeners();
  }

  // 获取up主粉丝数
  Future<void> queryUserStat(List<Staff>? staff) async {
    if (staff != null && staff.isNotEmpty) {
      final res = await Request().get(
        Api.relations,
        queryParameters: {'fids': staff.map((item) => item.mid).join(',')},
      );
      if (res.data['code'] == 0) {
        staffRelations.addAll({'status': true, ...?res.data['data']});
      }
    } else {
      final mid = videoDetail.value.owner?.mid;
      if (mid == null) {
        return;
      }
      final res = await MemberHttp.memberCardInfo(mid: mid);
      if (res case Success(:final response)) {
        userStat.value = response;
      }
    }
  }

  Future<void> queryAllStatus() async {
    final result = await VideoHttp.videoRelation(bvid: bvid);
    if (result case Success(:final response)) {
      late final stat = videoDetail.value.stat;
      if (response.like!) {
        stat?.like = max(1, stat.like);
      }
      if (response.favorite!) {
        stat?.favorite = max(1, stat.favorite);
      }
      hasLike.value = response.like!;
      hasDislike.value = response.dislike!;
      coinNum.value = response.coin!;
      hasFav.value = response.favorite!;
    }
  }

  // 一键三连
  @override
  Future<void> actionTriple() async {
    await runWithActionLoading(IntroAction.triple, () async {
      feedBack();
      if (!isLogin) {
        SmartDialog.showToast('账号未登录');
        return;
      }
      if (hasLike.value && hasCoin && hasFav.value) {
        // 已点赞、投币、收藏
        SmartDialog.showToast('已三连');
        return;
      }
      final result = await VideoHttp.ugcTriple(bvid: bvid);
      if (result case Success(:final response)) {
        late final stat = videoDetail.value.stat;
        if (response.like == true && !hasLike.value) {
          stat?.like++;
          hasLike.value = true;
        }
        if (response.coin == true && !hasCoin) {
          stat?.coin += 2;
          coinNum.value = 2;
          GlobalData().afterCoin(2);
        }
        if (response.fav == true && !hasFav.value) {
          stat?.favorite++;
          hasFav.value = true;
        }
        hasDislike.value = false;
        if (!hasCoin) {
          SmartDialog.showToast('投币失败');
        } else {
          SmartDialog.showToast('三连成功');
        }
      } else {
        result.toast();
      }
    });
  }

  // （取消）点赞
  @override
  Future<void> actionLikeVideo() async {
    await runWithActionLoading(IntroAction.like, () async {
      if (!isLogin) {
        videoDetailCtr.showToast('账号未登录');
        return;
      }
      if (videoDetail.value.stat == null) {
        return;
      }
      final newVal = !hasLike.value;
      final target = bvid;
      final account = Accounts.main;
      final result = await VideoHttp.likeVideo(
        bvid: target,
        type: newVal,
        showErrorToast: false,
      );
      if (isClosed || bvid != target || !identical(account, Accounts.main)) {
        return;
      }
      if (result case Success(:final response)) {
        videoDetailCtr.showToast(newVal ? response : '取消赞');
        videoDetail.value.stat?.like += newVal ? 1 : -1;
        hasLike.value = newVal;
        if (newVal) {
          hasDislike.value = false;
        }
      } else {
        videoDetailCtr.showToast(result.toString());
      }
    });
  }

  Future<void> actionDislikeVideo() async {
    await runWithActionLoading(IntroAction.dislike, () async {
      if (!isLogin) {
        videoDetailCtr.showToast('账号未登录');
        return;
      }
      final target = bvid;
      final account = Accounts.main;
      final res = await VideoHttp.dislikeVideo(
        bvid: target,
        type: !hasDislike.value,
        showErrorToast: false,
      );
      if (isClosed || bvid != target || !identical(account, Accounts.main)) {
        return;
      }
      if (res.isSuccess) {
        if (!hasDislike.value) {
          videoDetailCtr.showToast('点踩成功');
          hasDislike.value = true;
          if (hasLike.value) {
            videoDetail.value.stat?.like--;
            hasLike.value = false;
          }
        } else {
          videoDetailCtr.showToast('取消踩');
          hasDislike.value = false;
        }
      } else {
        videoDetailCtr.showToast(res.toString());
      }
    });
  }

  @override
  int get copyright => videoDetail.value.copyright ?? 1;

  @override
  (Object, int) get getFavRidType => (aid, 2);

  @override
  StatDetail? getStat() => videoDetail.value.stat;

  // 分享视频
  @override
  void actionShareVideo(BuildContext context) {
    final videoDetail = this.videoDetail.value;
    final cid = this.cid.value;
    final partIndex = videoDetail.pages?.indexWhere((e) => e.cid == cid);
    final addIndex = partIndex != null && partIndex > 0;
    final playedTimePos = videoDetailCtr.playedTimePos(addIndex);
    final videoUrl =
        '${HttpString.baseUrl}/video/$bvid/${addIndex ? '?p=${partIndex + 1}' : ''}';
    showDialog(
      context: context,
      builder: (_) => SimpleDialog(
        clipBehavior: Clip.hardEdge,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          ListTile(
            dense: true,
            title: const Text(
              '复制链接',
              style: TextStyle(fontSize: 14),
            ),
            onTap: () {
              Navigator.of(context).pop();
              Utils.copyText(videoUrl);
            },
            trailing: playedTimePos.isNotEmpty
                ? iconButton(
                    tooltip: '精确分享',
                    icon: const Icon(Icons.timer_outlined),
                    onPressed: () {
                      Navigator.of(context).pop();
                      Utils.copyText('$videoUrl$playedTimePos');
                    },
                  )
                : null,
          ),
          ListTile(
            dense: true,
            title: const Text(
              '其它app打开',
              style: TextStyle(fontSize: 14),
            ),
            onTap: () {
              Navigator.of(context).pop();
              PiliAndroidHelper.openUrl(videoUrl);
            },
          ),
          if (PlatformUtils.isMobile)
            ListTile(
              dense: true,
              title: const Text(
                '分享视频',
                style: TextStyle(fontSize: 14),
              ),
              onTap: () {
                Navigator.of(context).pop();
                ShareUtils.shareText(
                  '${videoDetail.title} '
                  'UP主: ${videoDetail.owner!.name!}'
                  ' - $videoUrl',
                );
              },
            ),
          if (isLogin)
            ListTile(
              dense: true,
              title: const Text(
                '分享至动态',
                style: TextStyle(fontSize: 14),
              ),
              onTap: () {
                Navigator.of(context).pop();
                showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (context) => RepostPanel(
                    rid: videoDetail.aid,
                    dynType: 8,
                    pic: videoDetail.pic,
                    title: videoDetail.title,
                    uname: videoDetail.owner?.name,
                    replyInfo: (
                      oid: videoDetailCtr.aid,
                      replyType: videoDetailCtr.videoType.replyType,
                    ),
                    mentionItem: videoDetail.owner?.mentionItem,
                  ),
                );
              },
            ),
          if (isLogin)
            ListTile(
              dense: true,
              title: const Text(
                '分享至消息',
                style: TextStyle(fontSize: 14),
              ),
              onTap: () {
                Navigator.of(context).pop();
                try {
                  PageUtils.pmShare(
                    context,
                    content: {
                      "id": videoDetail.aid!.toString(),
                      "title": videoDetail.title!,
                      "headline": videoDetail.title!,
                      "source": 5,
                      "thumb": videoDetail.pic!,
                      "author": videoDetail.owner!.name!,
                      "author_id": videoDetail.owner!.mid!.toString(),
                    },
                  );
                } catch (e) {
                  SmartDialog.showToast(e.toString());
                }
              },
            ),
        ],
      ),
    );
  }

  // 查询关注状态
  Future<void> queryFollowStatus() async {
    final videoDetail = this.videoDetail.value;
    if (videoDetail.owner == null || videoDetail.staff?.isNotEmpty == true) {
      return;
    }
    final res = await UserHttp.userRelation(videoDetail.owner!.mid!);
    if (res case Success(:final response)) {
      if (response.special == 1) response.attribute = -10;
      followStatus.value = response;
    }
  }

  // 关注/取关up
  Future<void> actionRelationMod(BuildContext context) async {
    await runWithActionLoading(IntroAction.relation, () async {
      if (!isLogin) {
        videoDetailCtr.showToast('账号未登录');
        return;
      }
      final videoDetail = this.videoDetail.value;
      if (videoDetail.staff?.isNotEmpty == true) {
        return;
      }
      int? mid = videoDetail.owner?.mid;
      if (mid == null) {
        return;
      }
      int attr = followStatus.value.attribute ?? 0;
      if (attr == 128) {
        final res = await VideoHttp.relationMod(
          mid: mid,
          act: 6,
          reSrc: 11,
        );
        if (res.isSuccess) {
          followStatus
            ..value.attribute = 0
            ..refresh();
        }
        return;
      } else {
        await RequestUtils.actionRelationMod(
          context: context,
          mid: mid,
          isFollow: attr != 0,
          followStatus: followStatus.value,
          requestLoading: (value) =>
              setActionLoading(IntroAction.relation, value),
          afterMod: (attribute) {
            followStatus
              ..value.attribute = attribute
              ..refresh();
            Future.delayed(
              const Duration(milliseconds: 500),
              queryFollowStatus,
            );
          },
        );
      }
    });
  }

  Future<int> _resolveMediaListHistoryCid(
    MediaListItemModel episode,
    String bvid,
    int fallbackCid,
    bool Function() isCurrent,
  ) async {
    final pages = episode.pages;
    if (pages == null || pages.length <= 1) {
      return fallbackCid;
    }

    // 合集条目可能代表一个多分 P 视频，进入条目时优先恢复该视频的历史播放分 P。
    bool containsCid(int cid) => pages.any((page) => page.id == cid);
    if (!containsCid(fallbackCid)) {
      return fallbackCid;
    }

    try {
      final res = await VideoHttp.playInfo(bvid: bvid, cid: fallbackCid);
      if (!isCurrent()) {
        return fallbackCid;
      }
      if (res case Success(:final response)) {
        final lastPlayCid = response.lastPlayCid;
        if (lastPlayCid != null &&
            lastPlayCid > 0 &&
            containsCid(lastPlayCid)) {
          return lastPlayCid;
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('resolve media list history cid failed: $e');
      }
    }
    return fallbackCid;
  }

  bool _shouldRestoreHistoryPartForListTarget(BaseEpisodeItem episode) {
    if (episode is! MediaListItemModel) {
      return false;
    }
    final pages = episode.pages;
    if (pages == null || pages.length <= 1) {
      return false;
    }

    // 只有跨稿件进入多P稿件时才恢复历史分P；同稿件内切P要保留明确的顺序目标。
    final targetBvid = episode.bvid;
    if (targetBvid != null && targetBvid.isNotEmpty) {
      return targetBvid != bvid;
    }
    final targetAid = episode.aid;
    return targetAid != null && targetAid != videoDetailCtr.aid;
  }

  // 修改分P或番剧分集
  @override
  Future<bool> onChangeEpisode(
    BaseEpisodeItem episode, {
    bool isStein = false,
    bool preferHistoryPart = true,
    bool fromAudioPage = false, // 从听视频页返回时为true，跳过保存进度
    Duration? audioPosition, // 从听视频页返回时的播放进度
  }) async {
    final changeGeneration = ++_changeEpisodeGeneration;
    bool isCurrentChange() =>
        !isClosed && changeGeneration == _changeEpisodeGeneration;
    int? switchGeneration;
    // UGC 自身的 changeGeneration 与视频控制器的 switchGeneration 都匹配时，才继续本轮切换。
    bool isCurrentSwitch() {
      final generation = switchGeneration;
      return generation != null &&
          isCurrentChange() &&
          videoDetailCtr.isCurrentVideoSwitch(generation);
    }

    // 只取消本次 onChangeEpisode 拥有的 switch，避免连续点击时清掉更新的一轮切换。
    Future<void> cancelOwnedSwitch({required String reason}) async {
      final generation = switchGeneration;
      if (generation != null) {
        await videoDetailCtr.cancelVideoSwitch(
          switchGeneration: generation,
          reason: reason,
        );
      }
    }

    try {
      final String bvid = episode.bvid ?? this.bvid;
      final int aid = episode.aid ?? IdUtils.bv2av(bvid);
      int? cid = episode.cid;
      Dimension? dimension;
      if (cid == null) {
        final res = await SearchHttp.ab2cWithDimension(aid: aid, bvid: bvid);
        if (!isCurrentChange()) {
          return false;
        }
        if (res case final res?) {
          cid = res.cid;
          dimension = res.dimension;
        }
      }
      if (cid == null) {
        return false;
      }

      if (!fromAudioPage &&
          preferHistoryPart &&
          episode is MediaListItemModel) {
        // 用户直接进入合集条目时恢复历史分 P；顺序播放和听视频返回会关闭该行为。
        cid = await _resolveMediaListHistoryCid(
          episode,
          bvid,
          cid,
          isCurrentChange,
        );
        if (!isCurrentChange()) {
          return false;
        }
      }

      final String? cover = episode.cover;

      // 重新获取视频资源
      if (videoDetailCtr.isPlayAll) {
        if (videoDetailCtr.mediaList.indexWhere((item) => item.bvid == bvid) ==
            -1) {
          if (dimension == null && episode is EpisodeItem) {
            dimension = episode.page?.dimension;
          }
          PageUtils.toVideoPage(
            context: videoDetailCtr.pageContext,
            bvid: bvid,
            cid: cid,
            cover: cover,
            dimension: dimension,
            title: episode.title,
          );
          return false;
        }
      }

      if (!fromAudioPage &&
          videoDetailCtr.bvid == bvid &&
          videoDetailCtr.cid.value == cid) {
        return false;
      }

      // 视频切换生命周期由 VideoDetailController 管理，UGC 只持有本轮 generation 做过期校验。
      final currentSwitchGeneration = videoDetailCtr.beginVideoSwitch(
        reason: 'ugc_switch',
      );
      switchGeneration = currentSwitchGeneration;
      await videoDetailCtr.ensureVideoSwitchProtection(
        switchGeneration: currentSwitchGeneration,
        reason: 'ugc_switch',
        text: '正在切换视频…',
      );
      if (!isCurrentSwitch()) {
        await cancelOwnedSwitch(reason: 'ugc_switch_stale');
        return false;
      }

      videoDetailCtr.plPlayerController.pause();

      if (!isCurrentSwitch()) {
        await cancelOwnedSwitch(reason: 'ugc_switch_stale');
        return false;
      }

      // 从听视频页返回时，进度已经在听视频切换时保存过了，不需要再保存
      if (!fromAudioPage) {
        // 切换前先保存当前视频的进度（特别是新窗口模式）
        videoDetailCtr
          ..saveProgressBeforeChange()
          ..makeHeartBeat();
      }

      if (!isCurrentSwitch()) {
        await cancelOwnedSwitch(reason: 'ugc_switch_stale');
        return false;
      }
      final lastBvid = videoDetailCtr.bvid;

      videoDetailCtr
        ..updateMediaListHistory(aid)
        ..onReset(isStein: isStein)
        ..bvid = bvid
        ..aid = aid
        ..cid.value = cid;

      // 重要：在后台/锁屏场景下，必须等待 queryVideoUrl 完成才能继续
      // 否则播放器尚未初始化好，自动播放会失败
      // 从听视频页返回时，需要传递 audioPosition 以同步进度
      final Duration? progressToPass =
          (fromAudioPage &&
              audioPosition != null &&
              audioPosition > Duration.zero)
          ? audioPosition
          : null;
      if (progressToPass != null) {
        if (!isCurrentSwitch()) {
          await cancelOwnedSwitch(reason: 'ugc_switch_stale');
          return false;
        }
        videoDetailCtr
          ..playedTime = progressToPass
          ..defaultST = progressToPass;
      }
      await videoDetailCtr.queryVideoUrl(
        defaultST: progressToPass,
        fromSwitch: true,
        switchGeneration: switchGeneration,
      );
      if (!isCurrentSwitch()) {
        return false;
      }
      if (videoDetailCtr.bvid != bvid || videoDetailCtr.cid.value != cid) {
        await cancelOwnedSwitch(reason: 'ugc_switch_identity_mismatch');
        return false;
      }

      if (lastBvid != bvid) {
        reload = true;
        aiConclusionResult = null;

        if (!isCurrentSwitch()) {
          return false;
        }
        if (cover != null && cover.isNotEmpty) {
          videoDetailCtr.cover.value = cover;
        }

        // 重新请求相关视频（异步，不阻止切换）
        if (videoDetailCtr.plPlayerController.showRelatedVideo) {
          if (!isCurrentSwitch()) {
            return false;
          }
          try {
            Get.find<RelatedController>(tag: heroTag).loadForBvid(bvid);
          } catch (_) {}
        }

        // 重新请求评论（异步，不阻止切换）
        if (videoDetailCtr.showReply) {
          if (!isCurrentSwitch()) {
            return false;
          }
          try {
            final replyCtr = Get.find<VideoReplyController>(tag: heroTag);
            if (replyCtr.loadingState.value is! Loading) {
              replyCtr.onReload();
            }
          } catch (_) {}
        }

        if (!isCurrentSwitch()) {
          return false;
        }
        hasLater.value = videoDetailCtr.sourceType == SourceType.watchLater;

        // 异步查询视频简介，不阻止播放切换；旧 switch 返回时会被 generation 拦截。
        queryVideoIntroForSwitch(currentSwitchGeneration).onError((
          error,
          stackTrace,
        ) {
          if (kDebugMode) debugPrint('queryVideoIntro failed: $error');
          return null;
        });
      } else {
        updateIndex();
        if (episode is Part) {
          final videoDetail = this.videoDetail.value;
          if (isClosed || !isCurrentSwitch()) {
            return true;
          }
          videoPlayerServiceHandler?.onVideoDetailChange(
            episode,
            cid,
            heroTag,
            artist: videoDetail.owner?.name,
            cover: videoDetail.pic,
          );
        }
      }

      if (!isCurrentSwitch()) {
        return false;
      }
      queryOnlineTotal(isCurrent: isCurrentSwitch);
      return true;
    } catch (e, s) {
      await cancelOwnedSwitch(reason: 'ugc_switch_failed');
      if (kDebugMode) debugPrint('ugc onChangeEpisode: $e');
      Utils.reportError(e, s);
      return false;
    }
  }

  /// 播放上一个
  @override
  bool prevPlay({bool skipPart = false}) {
    final List<BaseEpisodeItem> episodes = <BaseEpisodeItem>[];
    bool isPart = false;
    final videoDetail = this.videoDetail.value;
    if (!skipPart && videoDetail.hasParts) {
      isPart = true;
      episodes.addAll(videoDetail.pages!);
    } else if (videoDetailCtr.isPlayAll) {
      episodes.addAll(videoDetailCtr.mediaList);
    } else if (videoDetail.hasSeason) {
      for (final section in videoDetail.ugcSeason!.sections!) {
        episodes.addAll(section.episodes!);
      }
    }

    if (episodes.isEmpty) return false;
    final targetCid = skipPart ? seasonCid : this.cid.rawValue;
    final currIndex = episodes.indexWhere((e) => e.cid == targetCid);

    if (currIndex < 0) return false;
    int prevIndex = currIndex - 1;
    final playRepeat = videoDetailCtr.plPlayerController.playRepeat;

    // 列表循环
    if (prevIndex < 0) {
      if (isPart && (videoDetailCtr.isPlayAll || videoDetail.hasSeason)) {
        return prevPlay(skipPart: true);
      }
      if (playRepeat == PlayRepeat.listCycle) {
        prevIndex = episodes.length - 1;
      } else {
        return false;
      }
    }

    int? cid = episodes[prevIndex].cid;
    while (cid == null) {
      prevIndex--;
      if (prevIndex < 0) {
        return false;
      }
      cid = episodes[prevIndex].cid;
    }

    if (cid != this.cid.value) {
      final episode = episodes[prevIndex];
      onChangeEpisode(
        episode,
        preferHistoryPart: _shouldRestoreHistoryPartForListTarget(episode),
      );
      return true;
    } else {
      return false;
    }
  }

  /// 列表循环或者顺序播放时，自动播放下一个
  @override
  bool nextPlay({bool skipPart = false}) {
    try {
      final List<BaseEpisodeItem> episodes = <BaseEpisodeItem>[];
      bool isPart = false;
      final videoDetail = this.videoDetail.value;

      // part -> playall -> season
      if (!skipPart && videoDetail.hasParts) {
        isPart = true;
        final List<Part> pages = videoDetail.pages!;
        episodes.addAll(pages);
      } else if (videoDetailCtr.isPlayAll) {
        episodes.addAll(videoDetailCtr.mediaList);
      } else if (videoDetail.ugcSeason != null) {
        for (final section in videoDetail.ugcSeason!.sections!) {
          episodes.addAll(section.episodes!);
        }
      }

      final PlayRepeat playRepeat =
          videoDetailCtr.plPlayerController.playRepeat;

      if (episodes.isEmpty) {
        if (playRepeat == PlayRepeat.listCycle) {
          videoDetailCtr.plPlayerController.play(repeat: true);
          return true;
        }
        if (playRepeat == PlayRepeat.autoPlayRelated &&
            videoDetailCtr.plPlayerController.showRelatedVideo) {
          return playRelated();
        }
        return false;
      }

      final targetCid = skipPart ? seasonCid : this.cid.rawValue;
      final currIndex = episodes.indexWhere((e) => e.cid == targetCid);

      if (episodes.isEmpty || currIndex < 0) return false;
      int nextIndex = currIndex + 1;

      if (!isPart &&
          videoDetailCtr.isPlayAll &&
          currIndex == episodes.length - 2) {
        videoDetailCtr.getMediaList();
      }

      // 列表循环
      if (nextIndex >= episodes.length) {
        if (isPart &&
            (videoDetailCtr.isPlayAll || videoDetail.ugcSeason != null)) {
          return nextPlay(skipPart: true);
        }

        if (playRepeat == PlayRepeat.listCycle) {
          nextIndex = 0;
        } else if (playRepeat == PlayRepeat.autoPlayRelated &&
            videoDetailCtr.plPlayerController.showRelatedVideo) {
          return playRelated();
        } else {
          return false;
        }
      }

      int? cid = episodes[nextIndex].cid;
      while (cid == null) {
        nextIndex++;
        if (nextIndex >= episodes.length) {
          return false;
        }
        cid = episodes[nextIndex].cid;
      }

      if (cid != this.cid.value) {
        final episode = episodes[nextIndex];
        onChangeEpisode(
          episode,
          preferHistoryPart: _shouldRestoreHistoryPartForListTarget(episode),
        );
        return true;
      } else {
        return false;
      }
    } catch (_) {
      return false;
    }
  }

  bool playRelated() {
    final String currentBvid = videoDetailCtr.bvid;
    RelatedController relatedCtr;
    if (Get.isRegistered<RelatedController>(tag: heroTag)) {
      relatedCtr = Get.find<RelatedController>(tag: heroTag);
    } else {
      final controller = RelatedController();
      relatedCtr = videoDetailCtr.plPlayerController.isDetached
          ? PlayerWindowNavigation.putController(controller, tag: heroTag)
          : Get.put(controller, tag: heroTag);
    }

    if (relatedCtr.bvid != currentBvid) {
      relatedCtr.loadForBvid(currentBvid).whenComplete(playRelated);
      return false;
    }

    if (relatedCtr.loadingState.value case Success(:final response)) {
      final firstItem = response?.firstOrNull;
      if (firstItem == null) {
        videoDetailCtr.showToast('暂无相关视频，停止连播');
        return false;
      }
      onChangeEpisode(
        BaseEpisodeItem(
          aid: firstItem.aid,
          bvid: firstItem.bvid,
          cid: firstItem.cid,
          cover: firstItem.cover,
        ),
      );
      return true;
    }

    return false;
  }

  // ai总结
  static Future<AiConclusionResult?> getAiConclusion(
    BuildContext context,
    String bvid,
    int cid,
    int? mid,
  ) async {
    if (!Accounts.heartbeat.isLogin) {
      PlayerWindowNavigation.showToast(context, '账号未登录');
      return null;
    }
    final account = Accounts.heartbeat;
    final res = await VideoHttp.aiConclusion(
      bvid: bvid,
      cid: cid,
      upMid: mid,
    );
    if (!context.mounted || !identical(account, Accounts.heartbeat)) {
      return null;
    }
    if (res case Success(:final response)) {
      return response.modelResult;
    } else if (res is Error && res.code == 1) {
      PlayerWindowNavigation.showToast(context, 'AI处理中，请稍后再试');
    } else {
      PlayerWindowNavigation.showToast(context, '当前视频暂不支持AI视频总结');
    }
    return null;
  }

  Future<void> aiConclusion(BuildContext context) async {
    final target = (bvid, cid.value);
    final result = await getAiConclusion(
      context,
      target.$1,
      target.$2,
      videoDetail.value.owner?.mid,
    );
    if (!isClosed && target == (bvid, cid.value)) aiConclusionResult = result;
  }
}
