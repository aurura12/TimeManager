/// 日记阅读显示偏好（目前只有缩放比例）的读写端口。
///
/// 页面与控制器只依赖这个接口，不关心底层是 SharedPreferences 还是别的存储。
abstract interface class DiaryReadingPreferences {
  Future<double?> loadZoom();

  Future<void> saveZoom(double zoom);
}
