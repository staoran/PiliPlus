import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

LoginAccount _account() => LoginAccount(
  cookieJar: BiliCookieJar.fromJson({
    'DedeUserID': '123',
    'bili_jct': 'csrf',
  }),
  accessKey: 'access-key',
  refresh: 'refresh-token',
  buvid: 'fixture-buvid',
);

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-account-test-');
    Hive.init(tempDir.path);
    GStorage.regAdapter();
    GStorage.setting = await Hive.openBox('setting');
    await GStorage.setting.put(SettingBoxKey.buvid, 'test-buvid');
    Accounts.account = await Hive.openBox<LoginAccount>('account');
  });

  setUp(() => Accounts.account.clear());

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  for (final valid in [true, false]) {
    test(
      valid
          ? 'a refresh stays bound to its owner and updates cached headers'
          : 'an incomplete refresh cannot confirm or change credentials',
      () async {
        final account = _account();
        await account.onChange();
        expect(account.csrf, 'csrf');
        final previousHeader = account.grpcHeaders['authorization'];
        Request();
        final calls = <RequestOptions>[];
        final mock = InterceptorsWrapper(
          onRequest: (options, handler) {
            calls.add(options);
            final data = switch (options.path) {
              Api.oauthInfo => {'expires_in': 1},
              Api.refreshToken => {
                'status': 0,
                'token_info': {
                  'access_token': 'updated',
                  'refresh_token': valid ? 'renewed' : '',
                  'expires_in': 864000,
                },
                'cookie_info': {
                  'cookies': [
                    {'name': 'SESSDATA', 'value': 'fixture'},
                    {'name': 'bili_jct', 'value': 'updated-csrf'},
                  ],
                },
              },
              _ => null,
            };
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'code': 0, 'data': data},
              ),
            );
          },
        );
        Request.dio.interceptors.insert(0, mock);
        addTearDown(() => Request.dio.interceptors.remove(mock));
        await account.refreshTokenIfNeeded();
        expect(calls.map((o) => o.path), [
          Api.oauthInfo,
          Api.refreshToken,
          if (valid) Api.confirmRefresh,
        ]);
        expect(
          calls.map((o) => o.extra['account']),
          everyElement(same(account)),
        );
        if (!valid) {
          expect(account.csrf, 'csrf');
          expect(account.grpcHeaders['authorization'], previousHeader);
          expect(account.accessKey, 'access-key');
          expect(account.refresh, 'refresh-token');
          return;
        }
        expect(account.csrf, 'updated-csrf');
        expect(account.grpcHeaders['authorization'], isNot(previousHeader));
        expect(account.accessKey, 'updated');
      },
    );
  }

  test('a delayed refresh cannot overwrite a replacement account', () async {
    final original = _account();
    await original.onChange();
    Request();
    final started = Completer<void>();
    final resume = Completer<void>();
    final mock = InterceptorsWrapper(
      onRequest: (options, handler) async {
        started.complete();
        await resume.future;
        handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'code': 0,
              'data': {'expires_in': 864000},
            },
          ),
        );
      },
    );
    Request.dio.interceptors.insert(0, mock);
    addTearDown(() => Request.dio.interceptors.remove(mock));
    final pending = original.refreshTokenIfNeeded();
    await started.future;
    final replacement = _account();
    await replacement.onChange();
    resume.complete();
    await pending;
    expect(Accounts.account.get('123'), same(replacement));
    expect(original.expiresIn, isNull);
  });

  test('late account changes cannot recreate a deleted account', () async {
    final account = _account();
    await account.onChange();
    expect(Accounts.account.containsKey('123'), isTrue);

    final lateResponse = Completer<void>();
    final persistLateResponse = lateResponse.future.then((_) {
      account.cookieJar.saveFromResponse(
        Uri.parse('https://www.bilibili.com'),
        [Cookie('SESSDATA', 'late-cookie')..setBiliDomain()],
      );
      return account.onChange();
    });

    await account.delete();
    lateResponse.complete();
    await persistLateResponse;

    expect(Accounts.account.containsKey('123'), isFalse);
  });

  test(
    'delete tombstone is active before asynchronous deletion completes',
    () async {
      final account = _account();
      await account.onChange();

      final deletion = account.delete();
      await account.onChange();
      await deletion;

      expect(Accounts.account.containsKey('123'), isFalse);
    },
  );
}
