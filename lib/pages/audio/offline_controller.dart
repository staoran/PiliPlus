import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart'
    show BiliDownloadEntryInfo;
import 'package:PiliPlus/pages/audio/base_controller.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:get/get.dart';

class OfflineAudioController extends GetxController
    with
        GetSingleTickerProviderStateMixin,
        BlockConfigMixin,
        BlockMixin,
        AudioNormalizationMixin,
        BaseAudioController<BiliDownloadEntryInfo>,
        OfflineAudioPlayback<BiliDownloadEntryInfo> {
  @override
  int? get currentCid => audioItem.value?.cid;
  @override
  bool get isUgc => true;

  @override
  bool get isFileSource => true;

  @override
  void onInit() {
    super.onInit();
    final args = Get.arguments;
    playlist = List<BiliDownloadEntryInfo>.of(args['playlist']);
    final int index = args['index'];
    playIndex(index);
  }

  @override
  void updateCurrItem(BiliDownloadEntryInfo item) {
    super.updateCurrItem(item);
    videoPlayerServiceHandler?.onVideoDetailChange(
      item,
      item.cid,
      hashCode.toString(),
    );
  }

  @override
  bool playNext() {
    if (index != null && playlist != null && player != null) {
      final next = index! + 1;
      if (next < playlist!.length) {
        playIndex(next);
        return true;
      }
    }
    return false;
  }

  @override
  bool playPrev() {
    if (index != null && playlist != null && player != null) {
      final prev = index! - 1;
      if (prev >= 0) {
        playIndex(prev);
        return true;
      }
    }
    return false;
  }

  @override
  void playIndex(int index) {
    if (index < 0 || index >= playlist!.length || index == this.index) return;
    this.index = index;
    final entry = playlist![index];
    final fileSource = FileSource.fromEntry(entry);
    updateCurrItem(entry);
    resetBlock();
    onOpenMedia(fileSource.audioSource ?? fileSource.videoSource)
        .then((opened) {
          if (opened && !isClosed && identical(audioItem.value, entry)) {
            _initLocalSkipIfNeeded(entry);
          }
        });
  }

  void _initLocalSkipIfNeeded(BiliDownloadEntryInfo entry) {
    if (enableBlock) {
      if (entry.segments case final list? when list.isNotEmpty) {
        handleSBData(list);
      }
    }
  }
}
