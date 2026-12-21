import 'package:material_ui/material_ui.dart';

import '../../providers/controllers/diary_peer_preview_controller.dart';
import '../../providers/controllers/diary_zoom_controller.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../diary_markdown.dart';
import 'diary_zoom_view.dart';

/// 只读栏的内容区：只负责把快照画出来，不读写任何日记状态。
class DiaryPeerPane extends StatelessWidget {
  const DiaryPeerPane({
    super.key,
    required this.snapshot,
    required this.onRefresh,
    required this.zoomController,
    this.scrollKey,
  });

  final DiaryPeerPreviewSnapshot snapshot;
  final VoidCallback onRefresh;
  final DiaryZoomController zoomController;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    final surfaces = AppSurfaces.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: surfaces.card,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: surfaces.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: switch (snapshot.status) {
        DiaryPeerPreviewStatus.idle ||
        DiaryPeerPreviewStatus.loading =>
          const Center(child: CircularProgressIndicator()),
        DiaryPeerPreviewStatus.remote ||
        DiaryPeerPreviewStatus.localPending ||
        DiaryPeerPreviewStatus.localOnly =>
          _content(context, colorScheme),
        DiaryPeerPreviewStatus.empty ||
        DiaryPeerPreviewStatus.ambiguous ||
        DiaryPeerPreviewStatus.unavailable =>
          _message(context, colorScheme),
      },
    );
  }

  Widget _content(BuildContext context, ColorScheme colorScheme) {
    final isPending = snapshot.status == DiaryPeerPreviewStatus.localPending;
    final noteColor =
        isPending ? colorScheme.primary : colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              Icon(_sourceIcon(snapshot.status), size: 16, color: noteColor),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  snapshot.message ?? '',
                  style: AppText.caption.copyWith(color: noteColor),
                ),
              ),
              if (snapshot.canRetry)
                IconButton(
                  tooltip: '刷新这篇日记',
                  visualDensity: VisualDensity.compact,
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh, size: AppSpacing.block),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: DiaryZoomView(
            controller: zoomController,
            scrollKey: scrollKey,
            padding: AppSpacing.cardComfortable,
            child: snapshot.hasContent
                ? DiaryMarkdown(snapshot.body)
                : Text(
                    '这一天没有正文',
                    style: AppText.body.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _message(BuildContext context, ColorScheme colorScheme) {
    final unavailable = snapshot.status == DiaryPeerPreviewStatus.unavailable;
    return Center(
      child: Padding(
        padding: AppSpacing.cardComfortable,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              unavailable
                  ? Icons.cloud_off_outlined
                  : snapshot.status == DiaryPeerPreviewStatus.ambiguous
                      ? Icons.description_outlined
                      : Icons.menu_book_outlined,
              size: 32,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              snapshot.message ?? '这一天还没有日记',
              textAlign: TextAlign.center,
              style: AppText.body.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (snapshot.canRetry) ...[
              const SizedBox(height: AppSpacing.md),
              TextButton.icon(
                onPressed: onRefresh,
                icon: const Icon(Icons.refresh, size: AppSpacing.block),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  IconData _sourceIcon(DiaryPeerPreviewStatus status) => switch (status) {
        DiaryPeerPreviewStatus.remote => Icons.cloud_done_outlined,
        DiaryPeerPreviewStatus.localPending => Icons.edit_note,
        _ => Icons.offline_pin_outlined,
      };
}
