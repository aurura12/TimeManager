import '../contracts/diary_search_index.dart';

/// 等待日记索引就绪，提升「那年今日」与搜索的命中率。
///
/// 首次进入时最多等 [timeout]，超时后按当前结果继续，不阻塞页面。
Future<void> waitForDiaryIndex(
  DiarySearchIndex search, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  if (search.isLoaded || !search.isLoading) return;
  final deadline = DateTime.now().add(timeout);
  while (!search.isLoaded && search.isLoading) {
    if (DateTime.now().isAfter(deadline)) return;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}
