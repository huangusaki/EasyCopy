part of '../site_html_page_parser.dart';

extension _SiteHtmlHelpers on SiteHtmlPageParser {
  Map<int, String> _chapterTypeLabels(Object? rawTypes) {
    final Map<int, String> labels = <int, String>{1: '话', 2: '卷', 3: '番外篇'};
    for (final Object? item in asObjectList(rawTypes)) {
      final Map<String, Object?> map = asStringKeyMap(item);
      final int? id = (map['id'] as num?)?.toInt();
      final String name = _stringValue(map['name']);
      if (id != null && name.isNotEmpty) {
        labels[id] = name;
      }
    }
    return labels;
  }

  Iterable<Map<String, Object?>> _chapterGroupMaps(Object? rawGroups) {
    final groups = rawGroups is Map
        ? rawGroups.values
        : asObjectList(rawGroups);
    return groups.whereType<Map>().map(asStringKeyMap);
  }

  List<ChapterData> _flattenChapters(List<ChapterGroupData> groups) {
    return _uniqueBy<ChapterData>(
      groups.expand((group) => group.chapters),
      (chapter) => chapter.href,
    );
  }

  String _normalizeGroupName(String name, {required String pathWord}) {
    final String normalized = _cleanText(name);
    if (normalized.isEmpty ||
        normalized == '默認' ||
        normalized == '默认' ||
        normalized.toLowerCase() == 'default' ||
        normalized == pathWord) {
      return '全部';
    }
    return normalized;
  }

  Uint8List _aesCbcDecrypt({
    required String keyMaterial,
    required String encrypted,
  }) {
    final Uint8List key = utf8.encode(keyMaterial);
    final Uint8List iv = utf8.encode(encrypted.substring(0, 16));
    final Uint8List cipherBytes = _decodeCipherText(encrypted.substring(16));
    final PaddedBlockCipher cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    );
    cipher.init(
      false,
      PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
        ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
        null,
      ),
    );
    return cipher.process(cipherBytes);
  }

  Uint8List _decodeCipherText(String payload) {
    final String normalized = _cleanText(payload);
    if (SiteHtmlPageParser._hexPattern.hasMatch(normalized) &&
        normalized.length.isEven) {
      return _hexDecode(normalized);
    }
    return base64Decode(normalized);
  }

  Uint8List _hexDecode(String value) {
    int digit(int unit) => unit <= 57 ? unit - 48 : (unit | 0x20) - 87;
    final bytes = Uint8List(value.length ~/ 2);
    for (int i = 0; i < bytes.length; i++) {
      bytes[i] =
          digit(value.codeUnitAt(i * 2)) * 16 +
          digit(value.codeUnitAt(i * 2 + 1));
    }
    return bytes;
  }

  String _stringValue(Object? value) {
    return value is String ? _cleanText(value) : '';
  }

  List<T> _uniqueBy<T>(Iterable<T> items, String Function(T item) keyFactory) {
    final Set<String> seen = <String>{};
    final List<T> unique = <T>[];
    for (final T item in items) {
      final String key = keyFactory(item);
      if (key.isEmpty || !seen.add(key)) {
        continue;
      }
      unique.add(item);
    }
    return unique;
  }

  List<String> _uniqueStrings(Iterable<String> items) {
    return _uniqueBy<String>(items.map(_cleanText), (item) => item);
  }

  String _cleanText(String? value) {
    return (value ?? '')
        .replaceAll(SiteHtmlPageParser._spacePattern, ' ')
        .trim();
  }

  String _scriptStringValue(String html, String variableName) {
    return _cleanText(extractAssignedJavaScriptString(html, variableName));
  }
}
