import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/providers/time_provider.dart';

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

Future<TimeProvider> _createProvider() async {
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

  final provider = TimeProvider();
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!provider.shellStatus.isInitialLoadFinished &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dispose 会释放全部八个读视图', () async {
    final provider = await _createProvider();
    final views = <Listenable>[
      provider.scheduleQuery,
      provider.shellStatus,
      provider.syncStatus,
      provider.settingsStatus,
      provider.categorySidebar,
      provider.statistics,
      provider.targetStats,
      provider.eventHistory,
    ];

    provider.dispose();

    for (final view in views) {
      expect(
        () => view.addListener(() {}),
        throwsFlutterError,
        reason: '视图应当随门面一起释放',
      );
    }
  });

  test('dispose 之后门面自身不再通知', () async {
    final provider = await _createProvider();
    var notified = 0;
    provider.addListener(() => notified++);

    provider.dispose();
    provider.notifyListeners();

    expect(notified, 0);
  });
}
