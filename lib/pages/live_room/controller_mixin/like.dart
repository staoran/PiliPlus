part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveLikeMixin on GetxController, _LiveDataMixin {
  int get _queryVersion;

  bool Function() captureLikeTarget() {
    final version = _queryVersion;
    final target = roomId;
    final account = Accounts.main;
    final reportingAccount = heartbeat;
    return () =>
        isPlaybackPageActive &&
        pageContext.mounted &&
        version == _queryVersion &&
        roomId == target &&
        isMainLogin &&
        identical(account, Accounts.main) &&
        identical(reportingAccount, heartbeat);
  }

  Future<void> onLike(int clicks) async {
    final isCurrent = captureLikeTarget();
    if (clicks <= 0 || !isCurrent()) return;
    final res = await LiveHttp.liveLikeReport(
      clickTime: clicks,
      roomId: roomId,
      uid: mid,
      anchorId: roomInfoH5.value?.roomInfo?.uid,
    );
    if (!isCurrent() || !pageContext.mounted) return;
    PlayerWindowNavigation.showToast(
      pageContext,
      res.isSuccess ? '点赞成功' : res.toString(),
    );
  }
}
