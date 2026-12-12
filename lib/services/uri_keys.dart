/// 站点 href/URI 的稳定 key 归一化。
///
/// [pathKey] 用于内存态匹配；[rawPathKey] 用于持久化主键，不能改口径。
class UriKeys {
  const UriKeys._();

  static String pathKey(String href) {
    final Uri? uri = Uri.tryParse(href);
    if (uri == null) {
      return '';
    }
    return Uri(path: uri.path).toString();
  }

  static String rawPathKey(String href) {
    final Uri? uri = Uri.tryParse(href.trim());
    if (uri == null) {
      return '';
    }
    return uri.path.trim();
  }

  static String catalogPath(String href) {
    final path = rawPathKey(href);
    return path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  }

  static bool matchesCatalog(Uri target, String href) {
    final candidate = Uri.tryParse(href);
    return candidate != null &&
        candidate.path == target.path &&
        (candidate.scheme == 'local') == (target.scheme == 'local');
  }
}
