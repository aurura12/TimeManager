import '../contracts/diary_remote_source.dart';
import 'diary_gitee_service.dart';

/// 生产环境的远端日记端口：转给 DiaryGiteeService。
class GiteeDiaryRemoteSource implements DiaryRemoteSource {
  const GiteeDiaryRemoteSource();

  @override
  Future<DiaryGiteeListWithShaResult> listPaths({required String token}) =>
      DiaryGiteeService.listDiaryPathsWithSha(token: token);

  @override
  Future<DiaryGiteePullResult> pull({
    required String token,
    required String path,
  }) =>
      DiaryGiteeService.pullDiary(token: token, path: path);
}
