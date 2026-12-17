import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 应用网络传输模式。
enum NetworkConnectionMode {
  /// 默认模式：检测到系统代理自动走代理；直连时按域名自动 QUIC / TCP 竞速与回退。
  auto,

  /// 仅直连 QUIC (HTTP/3)，忽略系统代理。
  quicOnly,

  /// 仅直连 TCP (HTTP/2 / HTTP/1.1)，忽略系统代理。
  tcpOnly,

  /// 跟随系统代理；若未检测到系统代理则回退 TCP 直连。
  systemProxy,

  /// 使用应用内自定义代理（支持 HTTP / HTTPS / SOCKS5）。
  customProxy,
}

String networkConnectionModeLabel(NetworkConnectionMode mode) {
  return switch (mode) {
    NetworkConnectionMode.auto => '智能自适应',
    NetworkConnectionMode.quicOnly => '仅 QUIC 直连',
    NetworkConnectionMode.tcpOnly => '仅 TCP 直连',
    NetworkConnectionMode.systemProxy => '跟随系统代理',
    NetworkConnectionMode.customProxy => '自定义代理',
  };
}

String networkConnectionModeDescription(NetworkConnectionMode mode) {
  return switch (mode) {
    NetworkConnectionMode.auto => '有系统代理时自动走代理；直连按域名自动优选 QUIC 并支持回退 TCP。',
    NetworkConnectionMode.quicOnly => '跳过代理，所有请求强制走 UDP 443 HTTP/3 (QUIC)。',
    NetworkConnectionMode.tcpOnly => '跳过代理，所有请求走标准 TCP HTTP/2 / HTTP/1.1。',
    NetworkConnectionMode.systemProxy => '优先读取系统代理；未配置系统代理时回退 TCP 直连。',
    NetworkConnectionMode.customProxy => '使用下方填写的 HTTP / SOCKS5 代理服务器。',
  };
}

@immutable
class DohPreset {
  const DohPreset({required this.label, required this.url});

  final String label;
  final String url;
}

@immutable
class ProxyCredentials {
  const ProxyCredentials({required this.username, required this.password});

  factory ProxyCredentials.fromJson(Map<String, Object?> json) {
    return ProxyCredentials(
      username: (json['username'] as String?) ?? '',
      password: (json['password'] as String?) ?? '',
    );
  }

  final String username;
  final String password;

  bool get isEmpty => username.isEmpty && password.isEmpty;

  Map<String, Object?> toJson() {
    return <String, Object?>{'username': username, 'password': password};
  }

  @override
  bool operator ==(Object other) {
    return other is ProxyCredentials &&
        other.username == username &&
        other.password == password;
  }

  @override
  int get hashCode => Object.hash(username, password);
}

@immutable
class NetworkPreferences {
  const NetworkPreferences({
    this.mode = NetworkConnectionMode.auto,
    this.customProxyUrl = '',
    this.dohEnabled = false,
    this.dohUrl = defaultDohUrl,
    this.hostIpOverrides = const <String, List<String>>{},
  });

  static const String defaultDohUrl = 'https://dns.alidns.com/dns-query';

  static const List<DohPreset> dohPresets = <DohPreset>[
    DohPreset(label: '阿里 DNS', url: 'https://dns.alidns.com/dns-query'),
    DohPreset(label: '腾讯 DNSPod', url: 'https://doh.pub/dns-query'),
    DohPreset(label: 'Cloudflare', url: 'https://cloudflare-dns.com/dns-query'),
    DohPreset(label: 'Google', url: 'https://dns.google/dns-query'),
  ];

  factory NetworkPreferences.fromJson(Map<String, Object?> json) {
    final String rawMode = (json['mode'] as String?)?.trim() ?? '';
    final NetworkConnectionMode mode =
        NetworkConnectionMode.values
            .where((NetworkConnectionMode entry) => entry.name == rawMode)
            .firstOrNull ??
        NetworkConnectionMode.auto;
    final String rawProxy = (json['customProxyUrl'] as String?)?.trim() ?? '';
    final String normalizedProxy = normalizeProxyUrl(rawProxy) ?? '';
    final String rawDoh = (json['dohUrl'] as String?)?.trim() ?? '';
    final String normalizedDoh = normalizeDohUrl(rawDoh) ?? defaultDohUrl;
    final Map<String, List<String>> overrides = _parseHostIpOverrides(
      json['hostIpOverrides'],
    );
    return NetworkPreferences(
      mode: mode,
      customProxyUrl: normalizedProxy,
      dohEnabled: (json['dohEnabled'] as bool?) ?? false,
      dohUrl: normalizedDoh,
      hostIpOverrides: overrides,
    );
  }

  final NetworkConnectionMode mode;
  final String customProxyUrl;
  final bool dohEnabled;
  final String dohUrl;
  final Map<String, List<String>> hostIpOverrides;

  String get effectiveDohUrl => normalizeDohUrl(dohUrl) ?? defaultDohUrl;

  bool get hasValidCustomProxy => normalizeProxyUrl(customProxyUrl) != null;

  /// 用于日志、命令行和持久化 JSON 的脱敏代理地址（不含账号密码）。
  String get sanitizedCustomProxyUrl =>
      stripProxyCredentials(customProxyUrl) ?? '';

  bool get hasDnsCustomization => dohEnabled || hostIpOverrides.isNotEmpty;

  /// 是否包含通配符 Host 映射（如 `*.2026copy.com`）。
  bool get hasWildcardHostOverrides =>
      hostIpOverrides.keys.any((String key) => key.startsWith('*.'));

  /// 按精确域名优先、最长通配后缀其次的顺序匹配自定义 IP 列表。
  List<String> resolveOverrideIps(String host) {
    final String normalizedHost = host.trim().toLowerCase();
    if (normalizedHost.isEmpty || hostIpOverrides.isEmpty) {
      return const <String>[];
    }
    final List<String>? exact = hostIpOverrides[normalizedHost];
    if (exact != null && exact.isNotEmpty) {
      return exact;
    }
    List<String>? bestMatch;
    int bestSuffixLength = -1;
    for (final MapEntry<String, List<String>> entry
        in hostIpOverrides.entries) {
      final String pattern = entry.key;
      if (!pattern.startsWith('*.') || entry.value.isEmpty) {
        continue;
      }
      final String suffix = pattern.substring(1); // 包含前导 '.'
      final String bare = pattern.substring(2);
      final bool matched =
          normalizedHost == bare || normalizedHost.endsWith(suffix);
      if (matched && bare.length > bestSuffixLength) {
        bestSuffixLength = bare.length;
        bestMatch = entry.value;
      }
    }
    return bestMatch ?? const <String>[];
  }

  NetworkPreferences copyWith({
    NetworkConnectionMode? mode,
    String? customProxyUrl,
    bool? dohEnabled,
    String? dohUrl,
    Map<String, List<String>>? hostIpOverrides,
  }) {
    return NetworkPreferences(
      mode: mode ?? this.mode,
      customProxyUrl: customProxyUrl ?? this.customProxyUrl,
      dohEnabled: dohEnabled ?? this.dohEnabled,
      dohUrl: dohUrl ?? this.dohUrl,
      hostIpOverrides: hostIpOverrides ?? this.hostIpOverrides,
    );
  }

  /// 持久化到普通 JSON 文件时始终剥离代理账号密码，避免凭据明文落盘。
  Map<String, Object?> toJson() {
    final SplayTreeMap<String, List<String>> sortedOverrides =
        SplayTreeMap<String, List<String>>();
    for (final MapEntry<String, List<String>> entry
        in hostIpOverrides.entries) {
      if (entry.value.isNotEmpty) {
        sortedOverrides[entry.key] = List<String>.of(entry.value);
      }
    }
    return <String, Object?>{
      'mode': mode.name,
      'customProxyUrl': sanitizedCustomProxyUrl,
      'dohEnabled': dohEnabled,
      'dohUrl': effectiveDohUrl,
      'hostIpOverrides': sortedOverrides,
    };
  }

  /// 校验并规范化代理地址，支持 http / https / socks5 / socks5h。
  /// - 未写协议头时默认按 `http://` 处理；
  /// - `http` / `https` 支持省略默认端口（80 / 443）或显式写出 `:80` / `:443`；
  /// - `socks5` / `socks5h` 必须显式指定有效端口（1–65535）。
  static String? normalizeProxyUrl(String raw) {
    String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    if (!trimmed.contains('://')) {
      trimmed = 'http://$trimmed';
    }
    final int schemeSep = trimmed.indexOf('://');
    if (schemeSep <= 0) {
      return null;
    }
    final String authorityWithRest = trimmed.substring(schemeSep + 3);
    final int pathStart = authorityWithRest.indexOf(RegExp(r'[/\?#]'));
    final String authority = pathStart >= 0
        ? authorityWithRest.substring(0, pathStart)
        : authorityWithRest;
    final int atIndex = authority.lastIndexOf('@');
    final String hostPort = atIndex >= 0
        ? authority.substring(atIndex + 1)
        : authority;
    final int? explicitPort = _parseExplicitPort(hostPort);
    if (explicitPort != null && (explicitPort <= 0 || explicitPort > 65535)) {
      return null;
    }

    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.trim().isEmpty) {
      return null;
    }
    final String scheme = uri.scheme.toLowerCase();
    const Set<String> allowedSchemes = <String>{
      'http',
      'https',
      'socks5',
      'socks5h',
    };
    if (!allowedSchemes.contains(scheme)) {
      return null;
    }
    final bool isHttpLike = scheme == 'http' || scheme == 'https';
    if (!isHttpLike) {
      if (explicitPort == null || !uri.hasPort) {
        return null;
      }
    }
    final int effectivePort =
        explicitPort ??
        (uri.hasPort
            ? uri.port
            : switch (scheme) {
                'http' => 80,
                'https' => 443,
                _ => 0,
              });
    if (effectivePort <= 0 || effectivePort > 65535) {
      return null;
    }
    return uri
        .replace(
          scheme: scheme,
          host: uri.host.toLowerCase(),
          port: effectivePort,
        )
        .toString();
  }

  /// 提取代理地址的端口（从原始 host[:port] 解析，避免 Dart `Uri` 丢弃 `:80` / `:443` 标记）。
  /// 返回 null 表示未显式写端口；返回 -1 表示端口语法非法。
  static int? _parseExplicitPort(String hostPort) {
    final String value = hostPort.trim();
    if (value.isEmpty) {
      return -1;
    }
    if (value.startsWith('[')) {
      final int closeBracket = value.indexOf(']');
      if (closeBracket < 0) {
        return -1;
      }
      final String rest = value.substring(closeBracket + 1);
      if (rest.isEmpty) {
        return null;
      }
      if (!rest.startsWith(':')) {
        return -1;
      }
      return int.tryParse(rest.substring(1)) ?? -1;
    }
    final int colon = value.lastIndexOf(':');
    if (colon < 0) {
      return null;
    }
    if (value.indexOf(':') != colon) {
      return -1;
    }
    return int.tryParse(value.substring(colon + 1)) ?? -1;
  }

  /// 剥离代理 URL 中的账号密码，返回安全可持久化/可展示的地址。
  static String? stripProxyCredentials(String raw) {
    final String? normalized = normalizeProxyUrl(raw);
    if (normalized == null) {
      return null;
    }
    final Uri uri = Uri.parse(normalized);
    if (uri.userInfo.isEmpty) {
      return normalized;
    }
    return uri.replace(userInfo: '').toString();
  }

  /// 提取代理 URL 中携带的账号密码；无凭据返回 null。
  static ProxyCredentials? extractProxyCredentials(String raw) {
    final String? normalized = normalizeProxyUrl(raw);
    if (normalized == null) {
      return null;
    }
    final Uri uri = Uri.parse(normalized);
    if (uri.userInfo.isEmpty) {
      return null;
    }
    final int sep = uri.userInfo.indexOf(':');
    final String rawUser = sep >= 0
        ? uri.userInfo.substring(0, sep)
        : uri.userInfo;
    final String rawPass = sep >= 0 ? uri.userInfo.substring(sep + 1) : '';
    final ProxyCredentials creds = ProxyCredentials(
      username: Uri.decodeComponent(rawUser),
      password: Uri.decodeComponent(rawPass),
    );
    return creds.isEmpty ? null : creds;
  }

  /// 将安全存储中恢复的凭据合并回内存中的代理 URL。
  static String? applyProxyCredentials(
    String rawUrl,
    ProxyCredentials? credentials,
  ) {
    final String? stripped = stripProxyCredentials(rawUrl);
    if (stripped == null) {
      return null;
    }
    if (credentials == null || credentials.isEmpty) {
      return stripped;
    }
    final Uri uri = Uri.parse(stripped);
    final String encodedUser = Uri.encodeComponent(credentials.username);
    final String encodedPass = Uri.encodeComponent(credentials.password);
    final String userInfo = credentials.password.isEmpty
        ? encodedUser
        : '$encodedUser:$encodedPass';
    return uri.replace(userInfo: userInfo).toString();
  }

  /// 校验并规范化 DoH 地址（仅允许 HTTPS）。
  static String? normalizeDohUrl(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.trim().isEmpty) {
      return null;
    }
    return uri
        .replace(
          scheme: 'https',
          host: uri.host.toLowerCase(),
          path: uri.path.isEmpty ? '/dns-query' : uri.path,
        )
        .toString();
  }

  /// 校验并规范化 Host 规则（支持精确域名与 `*.example.com` 通配）。
  static String? normalizeHostPattern(String raw) {
    String input = raw.trim().toLowerCase();
    if (input.isEmpty) {
      return null;
    }
    if (input.contains('://')) {
      final Uri? parsed = Uri.tryParse(input);
      if (parsed == null || parsed.host.isEmpty) {
        return null;
      }
      input = parsed.host.toLowerCase();
    } else {
      final int slash = input.indexOf(RegExp(r'[/\?#]'));
      if (slash >= 0) {
        input = input.substring(0, slash);
      }
      final int colon = input.lastIndexOf(':');
      if (colon > 0 && input.indexOf(':') == colon) {
        input = input.substring(0, colon);
      }
    }
    final bool wildcard = input.startsWith('*.');
    final String bare = wildcard ? input.substring(2) : input;
    if (bare.isEmpty ||
        bare.length > 253 ||
        bare.contains('..') ||
        bare.startsWith('.') ||
        bare.endsWith('.')) {
      return null;
    }
    final RegExp labelPattern = RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$');
    final List<String> labels = bare.split('.');
    if (labels.length < 2 ||
        !labels.every(
          (String label) =>
              label.isNotEmpty &&
              label.length <= 63 &&
              labelPattern.hasMatch(label),
        )) {
      return null;
    }
    return wildcard ? '*.$bare' : bare;
  }

  /// 解析并校验一组逗号/空格/换行分隔的 IPv4 或 IPv6 地址。
  static List<String> parseIpList(String raw) {
    final List<String> tokens = raw
        .split(RegExp(r'[\s,;，；]+'))
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .toList(growable: false);
    return normalizeIpList(tokens);
  }

  static List<String> normalizeIpList(Iterable<String> rawIps) {
    final List<String> valid = <String>[];
    final Set<String> seen = <String>{};
    for (final String raw in rawIps) {
      String candidate = raw.trim();
      if (candidate.startsWith('[') && candidate.endsWith(']')) {
        candidate = candidate.substring(1, candidate.length - 1);
      }
      final InternetAddress? parsed = InternetAddress.tryParse(candidate);
      if (parsed == null) {
        continue;
      }
      final String canonical = parsed.address;
      if (seen.add(canonical)) {
        valid.add(canonical);
      }
    }
    return List<String>.unmodifiable(valid);
  }

  static Map<String, List<String>> _parseHostIpOverrides(Object? raw) {
    if (raw is! Map) {
      return const <String, List<String>>{};
    }
    final SplayTreeMap<String, List<String>> result =
        SplayTreeMap<String, List<String>>();
    for (final MapEntry<Object?, Object?> entry in raw.entries) {
      final String? host = normalizeHostPattern(entry.key?.toString() ?? '');
      if (host == null) {
        continue;
      }
      final Object? value = entry.value;
      final List<String> ips = switch (value) {
        List<Object?> list => normalizeIpList(
          list.map((Object? item) => item?.toString() ?? ''),
        ),
        String text => parseIpList(text),
        _ => const <String>[],
      };
      if (ips.isNotEmpty) {
        result[host] = ips;
      }
    }
    return Map<String, List<String>>.unmodifiable(result);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! NetworkPreferences ||
        other.mode != mode ||
        other.customProxyUrl != customProxyUrl ||
        other.dohEnabled != dohEnabled ||
        other.effectiveDohUrl != effectiveDohUrl ||
        other.hostIpOverrides.length != hostIpOverrides.length) {
      return false;
    }
    for (final MapEntry<String, List<String>> entry
        in hostIpOverrides.entries) {
      final List<String>? otherIps = other.hostIpOverrides[entry.key];
      if (otherIps == null || !listEquals(entry.value, otherIps)) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode {
    final List<Object> overrideHashes = <Object>[
      for (final MapEntry<String, List<String>> entry
          in hostIpOverrides.entries)
        Object.hash(entry.key, Object.hashAll(entry.value)),
    ];
    return Object.hash(
      mode,
      customProxyUrl,
      dohEnabled,
      effectiveDohUrl,
      Object.hashAll(overrideHashes),
    );
  }
}
