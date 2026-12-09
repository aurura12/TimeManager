
import 'package:material_ui/material_ui.dart';
import 'app/app_recovery.dart';
import 'app/startup.dart';
import 'app/error_handling.dart';
import 'services/app_log_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final appLogService = AppLogService.instance;
  final recoveryController = AppRecoveryController();
  installGlobalLogErrorHandlers(appLogService);
  installSafeErrorWidgetBuilder(
    service: appLogService,
    recoveryController: recoveryController,
  );

  await startTimeManager(
    appLogService: appLogService,
    recoveryController: recoveryController,
  );
}
