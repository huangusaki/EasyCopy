import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:reader/models/network_preferences.dart';
import 'package:reader/services/debug_trace.dart';

/// DNS 记录类型常量（RFC 1035 / RFC 3596）。
abstract final class DnsRecordType {
  static const int a = 1;
  static const int aaaa = 28;
}

@immutable
class DnsAnswerRecord {
  const DnsAnswerRecord({
    required this.address,
    required this.type,
    required this.ttlSeconds,
  });

  final String address;
  final int type;
  final int ttlSeconds;
}

/// 纯 Dart RFC 1035 / RFC 8484 DNS 线格式编解码器，用于兼容所有标准 DoH 服务。
class DnsWireCodec {
  DnsWireCodec._();

  static Uint8List encodeQuery(String host, {required int recordType}) {
    final String normalized = host.trim().toLowerCase().replaceAll(
      RegExp(r'\.+$'),
      '',
    );
    if (normalized.isEmpty) {
      throw ArgumentError.value(host, 'host', '域名不能为空');
    }
    final BytesBuilder builder = BytesBuilder(copy: false);
    // RFC 8484 建议 DoH 查询 ID 置 0 以利于 HTTP 缓存。
    builder.add(const <int>[
      0x00, 0x00, // ID = 0
      0x01, 0x00, // Flags: standard query, RD=1
      0x00, 0x01, // QDCOUNT = 1
      0x00, 0x00, // ANCOUNT = 0
      0x00, 0x00, // NSCOUNT = 0
      0x00, 0x00, // ARCOUNT = 0
    ]);

    for (final String label in normalized.split('.')) {
      final List<int> bytes = ascii.encode(label);
      if (bytes.isEmpty || bytes.length > 63) {
        throw ArgumentError.value(host, 'host', '非法域名标签：$label');
      }
      builder.addByte(bytes.length);
      builder.add(bytes);
    }
    builder.addByte(0); // 根标签结束符
    builder.add(<int>[
      (recordType >> 8) & 0xFF,
      recordType & 0xFF,
      0x00,
      0x01, // QCLASS = IN
    ]);
    return builder.toBytes();
  }

  static List<DnsAnswerRecord> decodeResponse(Uint8List packet) {
    if (packet.length < 12) {
      return const <DnsAnswerRecord>[];
    }
    final ByteData view = ByteData.sublistView(packet);
    final int flags = view.getUint16(2);
    final int rcode = flags & 0x0F;
    if (rcode != 0) {
      return const <DnsAnswerRecord>[];
    }
    final int qdCount = view.getUint16(4);
    final int anCount = view.getUint16(6);
    int offset = 12;

    for (int i = 0; i < qdCount; i += 1) {
      final int? nextOffset = _skipDomainName(packet, offset);
      if (nextOffset == null || nextOffset + 4 > packet.length) {
        return const <DnsAnswerRecord>[];
      }
      offset = nextOffset + 4; // QTYPE(2) + QCLASS(2)
    }

    final List<DnsAnswerRecord> records = <DnsAnswerRecord>[];
    for (int i = 0; i < anCount; i += 1) {
      final int? nameEnd = _skipDomainName(packet, offset);
      if (nameEnd == null || nameEnd + 10 > packet.length) {
        break;
      }
      final int type = view.getUint16(nameEnd);
      final int recordClass = view.getUint16(nameEnd + 2);
      final int ttl = view.getUint32(nameEnd + 4);
      final int rdLength = view.getUint16(nameEnd + 8);
      final int rdataStart = nameEnd + 10;
      final int rdataEnd = rdataStart + rdLength;
      if (rdataEnd > packet.length) {
        break;
      }
      offset = rdataEnd;
      if (recordClass != 1) {
        continue;
      }
      if (type == DnsRecordType.a && rdLength == 4) {
        final InternetAddress addr = InternetAddress.fromRawAddress(
          Uint8List.sublistView(packet, rdataStart, rdataEnd),
          type: InternetAddressType.IPv4,
        );
        records.add(
          DnsAnswerRecord(address: addr.address, type: type, ttlSeconds: ttl),
        );
      } else if (type == DnsRecordType.aaaa && rdLength == 16) {
        final InternetAddress addr = InternetAddress.fromRawAddress(
          Uint8List.sublistView(packet, rdataStart, rdataEnd),
          type: InternetAddressType.IPv6,
        );
        records.add(
          DnsAnswerRecord(address: addr.address, type: type, ttlSeconds: ttl),
        );
      }
    }
    return records;
  }

  static int? _skipDomainName(Uint8List packet, int startOffset) {
    int offset = startOffset;
    int hops = 0;
    while (offset < packet.length && hops < 128) {
      final int length = packet[offset];
      if (length == 0) {
        return offset + 1;
      }
      if ((length & 0xC0) == 0xC0) {
        if (offset + 1 >= packet.length) {
          return null;
        }
        return offset + 2;
      }
      if ((length & 0xC0) != 0) {
        return null;
      }
      offset += 1 + length;
      hops += 1;
    }
    return null;
  }
}

typedef DohPacketFetcher =
    Future<Uint8List> Function(Uri dohUri, Uint8List queryPacket);
typedef SystemDnsLookup = Future<List<String>> Function(String host);

class _DnsCacheEntry {
  const _DnsCacheEntry({required this.addresses, required this.expiresAt});

  final List<String> addresses;
  final DateTime expiresAt;
}

/// 统一 DNS 解析器：
/// 优先级：IP 字面量 -> 自定义 Host→IP 映射 -> DoH（开启时，带 TTL 缓存）-> 系统 DNS 兜底。
class AppDnsResolver {
  AppDnsResolver({
    NetworkPreferences Function()? preferencesProvider,
    DohPacketFetcher? dohFetcher,
    SystemDnsLookup? systemLookup,
    DateTime Function()? now,
  }) : _preferencesProvider = preferencesProvider,
       _dohFetcher = dohFetcher,
       _systemLookup = systemLookup ?? _defaultSystemLookup,
       _now = now ?? DateTime.now;

  static const Duration _minCacheTtl = Duration(seconds: 60);
  static const Duration _maxCacheTtl = Duration(minutes: 30);
  static const Duration _dohTimeout = Duration(seconds: 4);

  /// 常见 DoH 域名的静态引导 IP，避免解析 DoH 服务器自身时陷入递归或遭 DNS 污染。
  static const Map<String, List<String>> bootstrapDohHosts =
      <String, List<String>>{
        'dns.alidns.com': <String>['223.5.5.5', '223.6.6.6'],
        'doh.pub': <String>['1.12.12.12', '120.53.53.53'],
        'cloudflare-dns.com': <String>['1.1.1.1', '1.0.0.1'],
        'dns.google': <String>['8.8.8.8', '8.8.4.4'],
      };

  final NetworkPreferences Function()? _preferencesProvider;
  final DohPacketFetcher? _dohFetcher;
  final SystemDnsLookup _systemLookup;
  final DateTime Function() _now;

  NetworkPreferences _preferences = const NetworkPreferences();
  int _generation = 0;
  final Map<String, _DnsCacheEntry> _cache = <String, _DnsCacheEntry>{};
  final Map<String, Future<List<String>>> _inFlight =
      <String, Future<List<String>>>{};

  NetworkPreferences get preferences =>
      _preferencesProvider?.call() ?? _preferences;

  void updatePreferences(NetworkPreferences next) {
    if (_preferences == next) {
      return;
    }
    _preferences = next;
    clearCache();
  }

  void clearCache() {
    _generation += 1;
    _cache.clear();
    _inFlight.clear();
  }

  Future<List<String>> resolve(
    String host, {
    DohPacketFetcher? dohFetcherOverride,
  }) async {
    final String normalizedHost = host.trim().toLowerCase();
    if (normalizedHost.isEmpty) {
      return const <String>[];
    }
    if (InternetAddress.tryParse(normalizedHost) != null) {
      return <String>[normalizedHost];
    }

    final NetworkPreferences prefs = preferences;
    final List<String> overrideIps = prefs.resolveOverrideIps(normalizedHost);
    if (overrideIps.isNotEmpty) {
      return overrideIps;
    }

    if (!prefs.dohEnabled) {
      return _systemLookup(normalizedHost);
    }

    final _DnsCacheEntry? cached = _cache[normalizedHost];
    if (cached != null && _now().isBefore(cached.expiresAt)) {
      return cached.addresses;
    }

    final int generation = _generation;
    final String cacheKey =
        '$generation::$normalizedHost::${prefs.effectiveDohUrl}';
    final Future<List<String>>? existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }
    late final Future<List<String>> pending;
    pending =
        _resolveViaDohWithFallback(
          normalizedHost,
          generation: generation,
          dohUrl: prefs.effectiveDohUrl,
          fetcher: dohFetcherOverride ?? _dohFetcher ?? _defaultDohFetch,
        ).whenComplete(() {
          if (identical(_inFlight[cacheKey], pending)) {
            _inFlight.remove(cacheKey);
          }
        });
    _inFlight[cacheKey] = pending;
    return pending;
  }

  Future<List<String>> _resolveViaDohWithFallback(
    String host, {
    required int generation,
    required String dohUrl,
    required DohPacketFetcher fetcher,
  }) async {
    try {
      final Uri dohUri = Uri.parse(dohUrl);
      final List<DnsAnswerRecord> ipv4 = await _queryRecord(
        dohUri,
        host,
        DnsRecordType.a,
        fetcher,
      );
      List<DnsAnswerRecord> combined = ipv4;
      if (ipv4.isEmpty) {
        combined = await _queryRecord(
          dohUri,
          host,
          DnsRecordType.aaaa,
          fetcher,
        );
      }
      if (combined.isNotEmpty) {
        final List<String> addresses = <String>[];
        final Set<String> seen = <String>{};
        int minTtl = _maxCacheTtl.inSeconds;
        for (final DnsAnswerRecord record in combined) {
          if (seen.add(record.address)) {
            addresses.add(record.address);
          }
          if (record.ttlSeconds < minTtl) {
            minTtl = record.ttlSeconds;
          }
        }
        final int clampedTtl = minTtl.clamp(
          _minCacheTtl.inSeconds,
          _maxCacheTtl.inSeconds,
        );
        // 仅在 DNS 配置代次未变化时写入缓存，防止旧配置下的迟到响应污染新缓存。
        if (generation == _generation) {
          _cache[host] = _DnsCacheEntry(
            addresses: List<String>.unmodifiable(addresses),
            expiresAt: _now().add(Duration(seconds: clampedTtl)),
          );
        }
        return addresses;
      }
    } catch (error) {
      DebugTrace.log('net.doh_fallback', <String, Object?>{
        'host': host,
        'dohUrl': dohUrl,
        'error': error.toString(),
      });
    }
    return _systemLookup(host);
  }

  Future<List<DnsAnswerRecord>> _queryRecord(
    Uri dohUri,
    String host,
    int recordType,
    DohPacketFetcher fetcher,
  ) async {
    final Uint8List query = DnsWireCodec.encodeQuery(
      host,
      recordType: recordType,
    );
    final Uint8List responseBytes = await fetcher(
      dohUri,
      query,
    ).timeout(_dohTimeout);
    return DnsWireCodec.decodeResponse(responseBytes);
  }

  static Future<Uint8List> _defaultDohFetch(
    Uri dohUri,
    Uint8List queryPacket,
  ) async {
    final http.Client client = http.Client();
    try {
      final http.Response response = await client
          .post(
            dohUri,
            headers: const <String, String>{
              'Content-Type': 'application/dns-message',
              'Accept': 'application/dns-message',
            },
            body: queryPacket,
          )
          .timeout(_dohTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'DoH query failed: HTTP ${response.statusCode}',
          uri: dohUri,
        );
      }
      return response.bodyBytes;
    } finally {
      client.close();
    }
  }

  static Future<List<String>> _defaultSystemLookup(String host) async {
    try {
      final List<InternetAddress> addresses = await InternetAddress.lookup(
        host,
      ).timeout(const Duration(seconds: 3));
      final List<String> ipv4 = <String>[];
      final List<String> ipv6 = <String>[];
      for (final InternetAddress addr in addresses) {
        if (addr.type == InternetAddressType.IPv4) {
          ipv4.add(addr.address);
        } else if (addr.type == InternetAddressType.IPv6) {
          ipv6.add(addr.address);
        }
      }
      return <String>[...ipv4, ...ipv6];
    } catch (_) {
      return const <String>[];
    }
  }
}
