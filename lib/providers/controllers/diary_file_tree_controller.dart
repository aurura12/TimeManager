import '../../contracts/diary_remote_source.dart';
import '../../models/diary_remote_results.dart';
import '../../services/gitee_diary_remote_source.dart';

/// 日记文件树需要的远端动作：列清单、拉单篇。
///
/// 页面之前直接调 DiaryGiteeService 的静态方法，既拿不到测试替身，也让
/// 屏幕和具体后端绑在一起；这里只依赖 DiaryRemoteSource 端口。
class DiaryFileTreeController {
  DiaryFileTreeController({DiaryRemoteSource source = const GiteeDiaryRemoteSource()})
      : _source = source;

  final DiaryRemoteSource _source;

  Future<DiaryGiteeListWithShaResult> loadListing({
    required String token,
  }) =>
      _source.listPaths(token: token);

  Future<DiaryGiteePullResult> pullFile({
    required String token,
    required String path,
  }) =>
      _source.pull(token: token, path: path);
}
