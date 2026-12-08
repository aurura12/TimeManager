import '../services/diary_gitee_service.dart';

/// 远端日记仓库的只读端口：列清单 + 拉取单篇。
///
/// 上下文控制器只需要这两个动作就能判断冲突、应用远端版本，所以依赖这个
/// 窄接口而不是整个 DiaryGiteeService。测试注入假实现即可，不用碰网络。
abstract class DiaryRemoteSource {
  Future<DiaryGiteeListWithShaResult> listPaths({required String token});

  Future<DiaryGiteePullResult> pull({
    required String token,
    required String path,
  });
}
