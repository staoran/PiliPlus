import 'dart:io';

import 'package:PiliPlus/pages/setting/models/extra_settings.dart';
import 'package:PiliPlus/pages/setting/models/model.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('pili_plus_test');
    Hive.init(tempDir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
  });

  test('invalid imports leave both settings boxes untouched', () async {
    await GStorage.setting.put('keep', 1);
    await GStorage.video.put('keep', 2);
    for (final data in [
      {
        'setting': {'new': 1},
      },
      {
        'video': {'new': 2},
        'setting': false,
      },
      {'setting': <String, dynamic>{}, 'video': []},
    ]) {
      await expectLater(
        Future.sync(() => GStorage.importAllJsonSettings(data)),
        throwsArgumentError,
      );
      expect(GStorage.setting.toMap(), {'keep': 1});
      expect(GStorage.video.toMap(), {'keep': 2});
    }
    await GStorage.importAllSettings('{"setting":{"new":3},"video":{}}');
    expect(GStorage.setting.toMap(), {'new': 3});
    expect(GStorage.video.isEmpty, isTrue);
  });

  test('dynamic layout accepts old percentages and prefers valid V2', () async {
    await GStorage.setting.put('dynamicDetailRatio', [75.0, 25.0]);
    expect(Pref.dynamicDetailRatioV2, 0.75);
    await GStorage.setting.put(SettingBoxKey.dynamicDetailRatioV2, 0.4);
    expect(Pref.dynamicDetailRatioV2, 0.4);
    await GStorage.setting.put(SettingBoxKey.dynamicDetailRatioV2, 7);
    await GStorage.setting.put('dynamicDetailRatio', [double.nan, 0]);
    expect(Pref.dynamicDetailRatioV2, 0.6);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'extra settings includes download task count and mobile restriction',
    () {
      final items = extraSettings;

      expect(
        items.whereType<NormalModel>().any((item) => item.title == '同时缓存任务'),
        isTrue,
      );
      expect(
        items.whereType<SwitchModel>().any(
          (item) => item.title == '禁止移动流量下载',
        ),
        isTrue,
      );
    },
  );
}
