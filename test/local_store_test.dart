import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/services/local_store.dart';
import 'package:material_ui/material_ui.dart';

import 'support/memory_local_store.dart';

/// 只是为了让 TimeProvider 能在没有 Google 插件的环境里构造。
class _FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?> attemptLightweightAuthentication(
          AttemptLightweightAuthenticationParameters params) async =>
      null;

  @override
  bool supportsAuthenticate() => false;

  @override
  Future<AuthenticationResults> authenticate(AuthenticateParameters params) {
    throw UnimplementedError();
  }

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
          ClientAuthorizationTokensForScopesParameters params) async =>
      null;

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
          ServerAuthorizationTokensForScopesParameters params) async =>
      null;

  @override
  Future<void> clearAuthorizationToken(
      ClearAuthorizationTokenParams params) async {}

  @override
  Future<void> signOut(SignOutParams params) async {}

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MemoryLocalStore', () {
    test('按类型读写，类型不符读回 null', () async {
      final store = MemoryLocalStore();

      await store.setString('s', 'v');
      await store.setStringList('sl', ['a', 'b']);
      await store.setBool('b', true);
      await store.setInt('i', 42);
      await store.setDouble('d', 1.5);

      expect(store.getString('s'), 'v');
      expect(store.getStringList('sl'), ['a', 'b']);
      expect(store.getBool('b'), isTrue);
      expect(store.getInt('i'), 42);
      expect(store.get('d'), 1.5); // double 只有写，没有类型化读
      expect(store.getString('i'), isNull);
      expect(store.getBool('s'), isNull);
    });

    test('remove 与 containsKey', () async {
      final store = MemoryLocalStore({'k': 'v'});
      expect(store.containsKey('k'), isTrue);
      await store.remove('k');
      expect(store.containsKey('k'), isFalse);
      expect(store.getString('k'), isNull);
    });

    test('getStringList 返回副本，外部修改不污染存储', () async {
      final store = MemoryLocalStore();
      await store.setStringList('l', ['a']);
      store.getStringList('l')!.add('b');
      expect(store.getStringList('l'), ['a']);
    });

    test('初始值可直接注入', () {
      final store = MemoryLocalStore({'flag': true});
      expect(store.getBool('flag'), isTrue);
      expect(store.snapshot['flag'], isTrue);
    });
  });

  group('SharedPreferencesStore', () {
    test('代理到 SharedPreferences，读写一致', () async {
      SharedPreferences.setMockInitialValues({'existing': 'x'});
      final store = await SharedPreferencesStore.open();

      expect(store.getString('existing'), 'x');
      expect(store.containsKey('existing'), isTrue);
      expect(store.get('existing'), 'x');

      await store.setString('new', 'y');
      await store.setStringList('list', ['1', '2']);
      await store.setInt('count', 3);
      expect(store.getString('new'), 'y');
      expect(store.getStringList('list'), ['1', '2']);
      expect(store.getInt('count'), 3);

      await store.remove('existing');
      expect(store.containsKey('existing'), isFalse);
    });
  });

  test('注入 LocalStore 后，Provider 的持久化写到该实现而不是全局 SharedPreferences',
      () async {
    SharedPreferences.setMockInitialValues({});
    GoogleSignInPlatform.instance = _FakeGoogleSignInPlatform();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('home_widget'),
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );

    final store = MemoryLocalStore();
    final provider = TimeProvider(localStore: store);
    addTearDown(provider.dispose);

    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!provider.shellStatus.isInitialLoadFinished && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(provider.shellStatus.isInitialLoadFinished, isTrue);

    provider.scheduleActions.assignCategoryToSlots(
      const {10},
      Category(id: 'work', name: '工作', color: Colors.blue),
    );
    expect(await provider.syncActions.retryLocalSave(), isTrue);

    expect(
      store.snapshot.keys.any((key) => key.contains('daily_slots')),
      isTrue,
      reason: '写入应落在注入的 LocalStore 上，实际键：${store.snapshot.keys}',
    );
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getKeys().where((key) => key.contains('daily_slots')),
      isEmpty,
      reason: 'Provider 不应再直接写 SharedPreferences',
    );
  });
}
