import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/app_log_service.dart';
import '../theme/app_semantic_colors.dart';
import 'error_reference.dart';

enum SafeErrorPageKind { render, startup }

/// 运行期界面恢复：只重建当前界面子树，保留已有 Provider。
///
/// 启动失败不走这里——那种情况由 [StartupRecoveryController] 重新执行启动。
class AppRecoveryController extends ValueNotifier<int> {
  AppRecoveryController() : super(0);

  void reloadCurrentInterface() {
    value++;
  }
}

typedef StartupRetryCallback = Future<void> Function();

/// 重新执行启动流程，同时避免并发重试。
class StartupRecoveryController {
  StartupRecoveryController(this._retryStartup);

  final StartupRetryCallback _retryStartup;
  bool _isRetrying = false;

  bool get isRetrying => _isRetrying;

  Future<void> retry() async {
    if (_isRetrying) return;
    _isRetrying = true;
    try {
      await _retryStartup();
    } finally {
      _isRetrying = false;
    }
  }
}

/// 用 generation 作 key，重建当前界面子树。
class AppRecoveryBoundary extends StatelessWidget {
  const AppRecoveryBoundary({
    required this.controller,
    required this.child,
    super.key,
  });

  final AppRecoveryController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: controller,
      child: child,
      builder: (context, generation, child) {
        return KeyedSubtree(
          key: ValueKey<int>(generation),
          child: child!,
        );
      },
    );
  }
}

String safeErrorTitle(SafeErrorPageKind kind) {
  switch (kind) {
    case SafeErrorPageKind.render:
      return '页面暂时无法显示';
    case SafeErrorPageKind.startup:
      return '应用暂时无法启动';
  }
}

String safeErrorDescription(SafeErrorPageKind kind) {
  switch (kind) {
    case SafeErrorPageKind.render:
      return '问题详情已记录。你可以返回上一页，或重新加载当前界面。';
    case SafeErrorPageKind.startup:
      return '问题详情已记录。重新加载会重新执行应用启动和依赖初始化。';
  }
}

/// 渲染失败或启动失败时展示的兜底页。
class SafeErrorPage extends StatelessWidget {
  const SafeErrorPage({
    required this.kind,
    required this.errorCode,
    required this.onReload,
    super.key,
  });

  final SafeErrorPageKind kind;
  final String errorCode;
  final VoidCallback onReload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    final canReturn = navigator?.canPop() ?? false;

    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 48,
                        color: AppSemanticColors.dangerDeep,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        safeErrorTitle(kind),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        safeErrorDescription(kind),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      SelectableText(
                        '错误编号：${normalizeErrorReferenceCode(errorCode)}',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 20),
                      if (canReturn) ...[
                        OutlinedButton.icon(
                          onPressed: () {
                            final currentNavigator = Navigator.maybeOf(
                              context,
                              rootNavigator: true,
                            );
                            if (currentNavigator != null) {
                              unawaited(currentNavigator.maybePop());
                            }
                          },
                          icon: const Icon(Icons.arrow_back),
                          label: const Text('返回上一页'),
                        ),
                        const SizedBox(height: 8),
                      ],
                      ElevatedButton.icon(
                        onPressed: onReload,
                        icon: const Icon(Icons.refresh),
                        label: const Text('重新加载当前界面'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 渲染异常时记录日志并换成兜底页，避免白屏。
void installSafeErrorWidgetBuilder({
  required AppLogService service,
  required AppRecoveryController recoveryController,
}) {
  ErrorWidget.builder = (details) {
    final code = buildErrorReferenceCode(
      scope: 'UI',
      error: details.exception,
      stackTrace: details.stack,
    );
    service.error(
      '界面渲染失败 [$code]',
      source: 'flutter_ui',
      error: details.exception,
      stackTrace: details.stack,
    );
    return SafeErrorPage(
      kind: SafeErrorPageKind.render,
      errorCode: code,
      onReload: recoveryController.reloadCurrentInterface,
    );
  };
}
