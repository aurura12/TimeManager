import 'diary_kind.dart';
import 'google_calendar_user.dart';

/// The two ways the app can decide who is using it.
enum AppIdentityMode { manual, google }

extension AppIdentityModeX on AppIdentityMode {
  String get code => this == AppIdentityMode.google ? 'google' : 'manual';

  static AppIdentityMode fromCode(String? value) {
    return value?.trim().toLowerCase() == 'google'
        ? AppIdentityMode.google
        : AppIdentityMode.manual;
  }
}

/// The effective identity used by app-owned data and business services.
///
/// The remote repositories already partition data by the logical person (g/j),
/// so both a manual identity and its matching Google identity intentionally
/// resolve to the same [person].
class AppIdentity {
  final AppIdentityMode mode;
  final DiaryKind person;
  final String stableId;
  final String email;
  final GoogleCalendarUser? googleUser;

  const AppIdentity({
    required this.mode,
    required this.person,
    required this.stableId,
    required this.email,
    this.googleUser,
  });
}
