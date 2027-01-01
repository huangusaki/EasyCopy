part of '../profile_page_view.dart';

class _NetworkSettingsEntryRow extends StatelessWidget {
  const _NetworkSettingsEntryRow({
    required this.preferences,
    required this.onChanged,
    this.hostManager,
  });

  final NetworkPreferences preferences;
  final FutureOr<void> Function(NetworkPreferences next) onChanged;
  final HostManager? hostManager;

  @override
  Widget build(BuildContext context) {
    final List<String> tags = <String>[
      networkConnectionModeLabel(preferences.mode),
      if (preferences.dohEnabled) 'DoH',
      if (preferences.hostIpOverrides.isNotEmpty)
        '${preferences.hostIpOverrides.length}条映射',
    ];
    return _SettingsEntryRow(
      label: '网络设置',
      valueLabel: tags.join(' · '),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) {
              return _NetworkSettingsPage(
                initialPreferences: preferences,
                onChanged: onChanged,
                hostManager: hostManager,
              );
            },
          ),
        );
      },
    );
  }
}

Color _networkNestedSurface(ColorScheme colorScheme) {
  return colorScheme.brightness == Brightness.light
      ? colorScheme.surface
      : colorScheme.surfaceContainer;
}

Color _networkNestedBorder(ColorScheme colorScheme) {
  return colorScheme.outlineVariant.withValues(
    alpha: colorScheme.brightness == Brightness.light ? 0.56 : 0.4,
  );
}

IconData _networkModeIcon(NetworkConnectionMode mode) {
  return switch (mode) {
    NetworkConnectionMode.auto => Icons.auto_awesome_rounded,
    NetworkConnectionMode.quicOnly => Icons.bolt_rounded,
    NetworkConnectionMode.tcpOnly => Icons.swap_horiz_rounded,
    NetworkConnectionMode.systemProxy => Icons.settings_ethernet_rounded,
    NetworkConnectionMode.customProxy => Icons.vpn_key_rounded,
  };
}

class _NetworkSettingsPage extends StatefulWidget {
  const _NetworkSettingsPage({
    required this.initialPreferences,
    required this.onChanged,
    this.hostManager,
  });

  final NetworkPreferences initialPreferences;
  final FutureOr<void> Function(NetworkPreferences next) onChanged;
  final HostManager? hostManager;

  @override
  State<_NetworkSettingsPage> createState() => _NetworkSettingsPageState();
}

class _NetworkSettingsPageState extends State<_NetworkSettingsPage> {
  static const List<String> _proxySchemes = <String>[
    'http://',
    'https://',
    'socks5://',
  ];

  late NetworkPreferences _preferences = widget.initialPreferences;
  late NetworkConnectionMode _selectedMode = widget.initialPreferences.mode;
  final _proxyController = TextEditingController();
  final _credentialsController = TextEditingController();
  late final TextEditingController _dohController = TextEditingController(
    text: _preferences.effectiveDohUrl,
  );
  bool _isRefreshingStatus = false;
  bool _showProxyCredentials = false;
  String? _savedCredentialAddress;

  @override
  void initState() {
    super.initState();
    _setProxy(_preferences.customProxyUrl);
    unawaited(_refreshSystemProxyStatus(clearProtocols: false));
  }

  @override
  void dispose() {
    _proxyController.dispose();
    _credentialsController.dispose();
    _dohController.dispose();
    super.dispose();
  }

  Future<bool> _commit(
    NetworkPreferences next, {
    String? notice,
    TopNoticeTone tone = TopNoticeTone.success,
  }) async {
    if (next != _preferences) {
      try {
        await widget.onChanged(next);
      } catch (_) {
        if (!mounted) return false;
        if (next.mode != NetworkConnectionMode.customProxy) {
          setState(() => _selectedMode = _preferences.mode);
        }
        _showNotice('网络设置保存失败，请重试', tone: TopNoticeTone.error);
        return false;
      }
      if (!mounted) return false;
      setState(() => _preferences = next);
    }
    if (notice != null) _showNotice(notice, tone: tone);
    return true;
  }

  Future<void> _refreshSystemProxyStatus({bool clearProtocols = true}) async {
    if (_isRefreshingStatus) return;
    setState(() => _isRefreshingStatus = true);
    try {
      await NetworkTransportManager.instance.refreshNetworkEnvironment(
        clearProtocols: clearProtocols,
      );
      if (clearProtocols && mounted) {
        _showNotice('已刷新网络状态', tone: TopNoticeTone.success);
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshingStatus = false);
      }
    }
  }

  Future<void> _selectMode(NetworkConnectionMode mode) async {
    setState(() {
      _selectedMode = mode;
      _showProxyCredentials = false;
    });
    if (mode == NetworkConnectionMode.customProxy) {
      final String? normalized = _normalizedProxy;
      if (normalized == null) {
        // 尚未填写有效代理地址时仅平滑展开配置面板，不提前切换全局模式。
        return;
      }
      _setProxy(normalized);
      await _commit(
        _preferences.copyWith(mode: mode, customProxyUrl: normalized),
      );
      return;
    }
    await _commit(_preferences.copyWith(mode: mode));
  }

  String _formatCredentials(ProxyCredentials credentials) =>
      credentials.password.isEmpty
      ? credentials.username
      : '${credentials.username}:${credentials.password}';

  void _setProxy(String url) {
    final credentials = NetworkPreferences.extractProxyCredentials(url);
    _credentialsController.text = credentials == null
        ? ''
        : _formatCredentials(credentials);
    _proxyController.text = credentials == null
        ? url
        : (NetworkPreferences.stripProxyCredentials(url) ?? url);
    _savedCredentialAddress = credentials == null
        ? null
        : _proxyController.text;
    _showProxyCredentials = false;
  }

  // Accept credentials inline, then leave the cursor in the address field.
  void _editProxyAddress(String text) {
    final at = text.lastIndexOf('@');
    if (at < 0) {
      // Editing a saved endpoint must not silently send its secret to another host.
      if (text.isEmpty ||
          (_savedCredentialAddress != null &&
              text != _savedCredentialAddress)) {
        _credentialsController.clear();
        _savedCredentialAddress = null;
      }
      return;
    }
    final scheme = text.indexOf('://');
    final start = scheme < 0 ? 0 : scheme + 3;
    if (at < start) return;
    _savedCredentialAddress = null;
    final parsedCredentials = NetworkPreferences.extractProxyCredentials(text);
    _credentialsController.text = parsedCredentials == null
        ? text.substring(start, at)
        : _formatCredentials(parsedCredentials);
    _showProxyCredentials = false;
    final address = text.replaceRange(start, at + 1, '');
    _proxyController.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
  }

  String? get _normalizedProxy {
    final address = NetworkPreferences.normalizeProxyUrl(_proxyController.text);
    if (address == null) return null;
    final rawCredentials = _credentialsController.text;
    if (rawCredentials.isEmpty) return address;
    final sep = rawCredentials.indexOf(':');
    final credentials = ProxyCredentials(
      username: sep < 0 ? rawCredentials : rawCredentials.substring(0, sep),
      password: sep < 0 ? '' : rawCredentials.substring(sep + 1),
    );
    return NetworkPreferences.applyProxyCredentials(address, credentials);
  }

  void _applyProxySchemePrefix(String scheme) {
    final String current = _proxyController.text.trim();
    final String stripped = current.replaceFirst(
      RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://'),
      '',
    );
    final String nextText = '$scheme$stripped';
    _proxyController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    _editProxyAddress(nextText);
  }

  Future<void> _saveCustomProxy() async {
    final String? normalized = _normalizedProxy;
    if (normalized == null) {
      _showNotice(
        '代理格式无效，示例：http://127.0.0.1:7890 或 socks5://127.0.0.1:10808',
        tone: TopNoticeTone.error,
      );
      return;
    }
    setState(() => _setProxy(normalized));
    final saved = await _commit(
      _preferences.copyWith(
        mode: NetworkConnectionMode.customProxy,
        customProxyUrl: normalized,
      ),
    );
    if (!saved) return;
    _showNotice(
      DesktopWebViewEnvironment.instance.hasProxyMismatch
          ? '代理已保存，网页登录需重启应用'
          : '已保存自定义代理',
      tone: TopNoticeTone.success,
    );
  }

  Future<void> _saveDohUrl() async {
    final String? normalized = NetworkPreferences.normalizeDohUrl(
      _dohController.text,
    );
    if (normalized == null) {
      _showNotice('DoH 地址必须为有效的 https:// 链接', tone: TopNoticeTone.error);
      return;
    }
    _dohController.text = normalized;
    await _commit(
      _preferences.copyWith(dohUrl: normalized),
      notice: '已保存 DoH 服务器地址',
    );
  }

  Future<void> _openOverrideSheet({
    String? initialHost,
    List<String>? initialIps,
  }) async {
    final ({String host, List<String> ips})? result =
        await showModalBottomSheet<({String host, List<String> ips})>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (BuildContext context) {
            return _HostOverrideEditorSheet(
              initialHost: initialHost,
              initialIps: initialIps,
            );
          },
        );
    if (!mounted || result == null) {
      return;
    }
    final Map<String, List<String>> updated = Map<String, List<String>>.of(
      _preferences.hostIpOverrides,
    );
    if (initialHost != null && initialHost != result.host) {
      updated.remove(initialHost);
    }
    updated[result.host] = result.ips;
    await _commit(
      _preferences.copyWith(hostIpOverrides: updated),
      notice: initialHost == null
          ? '已添加 ${result.host} 映射'
          : '已更新 ${result.host} 映射',
    );
  }

  Future<void> _removeHostOverride(String hostPattern) async {
    final Map<String, List<String>> updated = Map<String, List<String>>.of(
      _preferences.hostIpOverrides,
    )..remove(hostPattern);
    await _commit(
      _preferences.copyWith(hostIpOverrides: updated),
      notice: '已删除 $hostPattern 映射',
      tone: TopNoticeTone.info,
    );
  }

  void _showNotice(String message, {TopNoticeTone tone = TopNoticeTone.info}) {
    if (!mounted) return;
    TopNotice.show(context, message, tone: tone);
  }

  String _currentSiteTransportLabel(
    NetworkTransportManager transport,
    String currentHost,
  ) {
    if (_preferences.mode == NetworkConnectionMode.customProxy) {
      return _preferences.hasValidCustomProxy ? '自定义代理 (TCP)' : '等待配置代理';
    }
    if ((_preferences.mode == NetworkConnectionMode.systemProxy ||
            _preferences.mode == NetworkConnectionMode.auto) &&
        transport.lastKnownSystemProxy.error != null) {
      return '系统代理不可用';
    }
    if (_preferences.mode == NetworkConnectionMode.systemProxy) {
      return transport.lastKnownSystemProxy.hasProxy
          ? '系统代理 (TCP)'
          : 'TCP 直连（无系统代理）';
    }
    if (_preferences.mode == NetworkConnectionMode.quicOnly) {
      return 'HTTP/3 (QUIC)';
    }
    if (_preferences.mode == NetworkConnectionMode.tcpOnly) {
      return 'TCP (HTTP/2 / 1.1)';
    }
    if (transport.lastKnownSystemProxy.hasProxy) {
      return '系统代理 (TCP)';
    }
    final TransportProtocol? negotiated = currentHost.isEmpty
        ? null
        : transport.protocolForHost(currentHost);
    return negotiated == null
        ? '自适应 · 待协商'
        : transportProtocolLabel(negotiated);
  }

  IconData _currentTransportHeroIcon(
    NetworkTransportManager transport,
    String currentHost,
  ) {
    if (_preferences.mode == NetworkConnectionMode.customProxy ||
        _preferences.mode == NetworkConnectionMode.systemProxy ||
        (_preferences.mode == NetworkConnectionMode.auto &&
            transport.lastKnownSystemProxy.hasProxy)) {
      return Icons.hub_rounded;
    }
    if (_preferences.mode == NetworkConnectionMode.quicOnly) {
      return Icons.bolt_rounded;
    }
    if (_preferences.mode == NetworkConnectionMode.tcpOnly) {
      return Icons.swap_horiz_rounded;
    }
    final TransportProtocol? negotiated = currentHost.isEmpty
        ? null
        : transport.protocolForHost(currentHost);
    if (negotiated == TransportProtocol.http3) {
      return Icons.bolt_rounded;
    }
    if (negotiated == TransportProtocol.tcp) {
      return Icons.swap_horiz_rounded;
    }
    return Icons.public_rounded;
  }

  String _activeDohPresetLabel() {
    final String activeUrl = _preferences.effectiveDohUrl;
    for (final DohPreset preset in NetworkPreferences.dohPresets) {
      if (preset.url == activeUrl) {
        return preset.label;
      }
    }
    final Uri? parsed = Uri.tryParse(activeUrl);
    return parsed != null && parsed.host.isNotEmpty ? parsed.host : '自定义节点';
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final AppSemanticColors? semanticColors = theme
        .extension<AppSemanticColors>();
    final NetworkTransportManager transport = NetworkTransportManager.instance;
    final List<Listenable> listenables = <Listenable>[
      transport,
      if (widget.hostManager != null) widget.hostManager!,
    ];

    return SettingsPageScaffold(
      title: '网络设置',
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge(listenables),
          builder: (BuildContext context, Widget? _) {
            final String currentHost = widget.hostManager?.currentHost ?? '';
            final systemProxy = transport.lastKnownSystemProxy;
            final sysProxyLabel = switch (_preferences.mode) {
              NetworkConnectionMode.auto || NetworkConnectionMode.systemProxy =>
                systemProxy.primaryDisplayUrl ?? systemProxy.error ?? '未检测到',
              _ => '未使用',
            };
            final List<MapEntry<String, List<String>>> overrideEntries =
                _preferences.hostIpOverrides.entries.toList(growable: false);

            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  children: <Widget>[
                    _buildStatusHeroCard(
                      colorScheme: colorScheme,
                      semanticColors: semanticColors,
                      transport: transport,
                      currentHost: currentHost,
                      sysProxyLabel: sysProxyLabel,
                      overrideCount: overrideEntries.length,
                    ),
                    const SizedBox(height: 16),
                    _buildConnectionModeCard(colorScheme: colorScheme),
                    const SizedBox(height: 16),
                    _buildDohCard(colorScheme: colorScheme),
                    const SizedBox(height: 16),
                    _buildHostOverridesCard(
                      colorScheme: colorScheme,
                      entries: overrideEntries,
                    ),
                    const SizedBox(height: 18),
                    _buildFooterHint(colorScheme),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStatusHeroCard({
    required ColorScheme colorScheme,
    required AppSemanticColors? semanticColors,
    required NetworkTransportManager transport,
    required String currentHost,
    required String sysProxyLabel,
    required int overrideCount,
  }) {
    final bool isNative = transport.isNativeReady;
    final Color engineAccent = isNative
        ? (semanticColors?.success ?? const Color(0xFF18794E))
        : colorScheme.secondary;
    final Color engineContainer = isNative
        ? (semanticColors?.successContainer ??
              colorScheme.primaryContainer.withValues(alpha: 0.65))
        : colorScheme.secondaryContainer;
    final Color engineForeground = isNative
        ? (semanticColors?.onSuccess ?? engineAccent)
        : colorScheme.onSecondaryContainer;
    final String transportLabel = _currentSiteTransportLabel(
      transport,
      currentHost,
    );

    final List<Widget> activeBadges = <Widget>[
      if (_preferences.dohEnabled)
        _NetworkInfoPill(
          icon: Icons.shield_outlined,
          label: 'DoH · ${_activeDohPresetLabel()}',
        ),
      if (overrideCount > 0)
        _NetworkInfoPill(
          icon: Icons.route_rounded,
          label: '$overrideCount 条优选 IP',
        ),
      if (_preferences.mode == NetworkConnectionMode.customProxy &&
          _preferences.hasValidCustomProxy)
        _NetworkInfoPill(
          icon: Icons.vpn_key_outlined,
          label:
              NetworkPreferences.stripProxyCredentials(
                _preferences.customProxyUrl,
              ) ??
              '自定义代理',
        ),
    ];

    return AppSurfaceCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(
                  _currentTransportHeroIcon(transport, currentHost),
                  color: colorScheme.primary,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          transportLabel,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: engineContainer,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: engineAccent,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                isNative ? 'Rust 内核' : '兼容内核',
                                style: TextStyle(
                                  color: engineForeground,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      currentHost.isEmpty ? '当前直连与代理运行状态' : '当前站点：$currentHost',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colorScheme.onSurface.withValues(alpha: 0.62),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '刷新网络状态',
                onPressed: _isRefreshingStatus
                    ? null
                    : () => _refreshSystemProxyStatus(),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                icon: _isRefreshingStatus
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 16),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: _NetworkMetricTile(
                    icon: Icons.tune_rounded,
                    label: '连接策略',
                    value: networkConnectionModeLabel(_preferences.mode),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _NetworkMetricTile(
                    icon: Icons.lan_outlined,
                    label: '系统代理',
                    value: sysProxyLabel,
                  ),
                ),
              ],
            ),
          ),
          if (activeBadges.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: activeBadges),
          ],
        ],
      ),
    );
  }

  Widget _buildProxyField() {
    return ValueListenableBuilder(
      valueListenable: _proxyController,
      builder: (context, value, _) => Column(
        children: [
          TextField(
            controller: _proxyController,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: '代理地址',
              hintText: 'http://127.0.0.1:7890',
              prefixIcon: const Icon(Icons.hub_outlined),
              suffixIcon: value.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空',
                      onPressed: () {
                        _savedCredentialAddress = null;
                        _showProxyCredentials = false;
                        _credentialsController.clear();
                        _proxyController.clear();
                      },
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
            ),
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onChanged: _editProxyAddress,
            onSubmitted: (_) => _saveCustomProxy(),
          ),
          if (_credentialsController.text.isNotEmpty) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _credentialsController,
              obscureText: !_showProxyCredentials,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: '账号和密码',
                hintText: '用户名:密码',
                prefixIcon: const Icon(Icons.lock_outline_rounded),
                suffixIcon: IconButton(
                  tooltip: _showProxyCredentials ? '隐藏' : '显示',
                  icon: Icon(
                    _showProxyCredentials
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18,
                  ),
                  onPressed: () => setState(
                    () => _showProxyCredentials = !_showProxyCredentials,
                  ),
                ),
              ),
              onSubmitted: (_) => _saveCustomProxy(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildConnectionModeCard({required ColorScheme colorScheme}) {
    final Color nestedBg = _networkNestedSurface(colorScheme);
    final Color nestedBorder = _networkNestedBorder(colorScheme);
    final bool showingCustomProxy =
        _selectedMode == NetworkConnectionMode.customProxy;
    final bool pendingCustomProxyCommit =
        showingCustomProxy &&
        _preferences.mode != NetworkConnectionMode.customProxy;

    return AppSurfaceCard(
      title: '连接方式',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(
              color: nestedBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: nestedBorder),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(17),
              child: Column(
                children: <Widget>[
                  for (
                    int index = 0;
                    index < NetworkConnectionMode.values.length;
                    index++
                  ) ...<Widget>[
                    if (index > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        indent: 62,
                        endIndent: 14,
                        color: nestedBorder.withValues(alpha: 0.65),
                      ),
                    _NetworkModeRow(
                      mode: NetworkConnectionMode.values[index],
                      selected:
                          _selectedMode == NetworkConnectionMode.values[index],
                      recommended:
                          NetworkConnectionMode.values[index] ==
                          NetworkConnectionMode.auto,
                      onTap: () =>
                          _selectMode(NetworkConnectionMode.values[index]),
                    ),
                  ],
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: showingCustomProxy
                ? Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: nestedBg,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: colorScheme.primary.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Text(
                                  '代理服务器',
                                  style: TextStyle(
                                    color: colorScheme.onSurface.withValues(
                                      alpha: 0.78,
                                    ),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const Spacer(),
                                Wrap(
                                  spacing: 6,
                                  children: <Widget>[
                                    for (final String scheme in _proxySchemes)
                                      _SchemeQuickTag(
                                        label: scheme.replaceAll('://', ''),
                                        onTap: () =>
                                            _applyProxySchemePrefix(scheme),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            _buildProxyField(),
                            const SizedBox(height: 12),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Row(
                                    children: <Widget>[
                                      Icon(
                                        pendingCustomProxyCommit
                                            ? Icons.info_outline_rounded
                                            : Icons.lock_outline_rounded,
                                        size: 14,
                                        color: pendingCustomProxyCommit
                                            ? colorScheme.primary
                                            : colorScheme.onSurface.withValues(
                                                alpha: 0.56,
                                              ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          pendingCustomProxyCommit
                                              ? '当前仍按「${networkConnectionModeLabel(_preferences.mode)}」，保存后生效'
                                              : '支持账密认证，凭据加密存储',
                                          style: TextStyle(
                                            color: pendingCustomProxyCommit
                                                ? colorScheme.primary
                                                : colorScheme.onSurface
                                                      .withValues(alpha: 0.6),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                FilledButton.icon(
                                  onPressed: _saveCustomProxy,
                                  icon: const Icon(
                                    Icons.check_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('保存'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildDohCard({required ColorScheme colorScheme}) {
    final bool enabled = _preferences.dohEnabled;
    final Color nestedBg = _networkNestedSurface(colorScheme);
    final Color nestedBorder = _networkNestedBorder(colorScheme);

    return AppSurfaceCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: enabled
                      ? colorScheme.primaryContainer.withValues(alpha: 0.72)
                      : nestedBg,
                  borderRadius: BorderRadius.circular(13),
                  border: enabled ? null : Border.all(color: nestedBorder),
                ),
                child: Icon(
                  Icons.shield_outlined,
                  size: 20,
                  color: enabled
                      ? colorScheme.primary
                      : colorScheme.onSurface.withValues(alpha: 0.62),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '加密 DNS (DoH)',
                      style: TextStyle(
                        color: colorScheme.onSurface,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      enabled
                          ? '已启用 · ${_activeDohPresetLabel()}'
                          : '直连模式下通过 HTTPS 解析域名，降低 DNS 污染影响',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colorScheme.onSurface.withValues(alpha: 0.62),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Switch(
                value: enabled,
                onChanged: (bool nextEnabled) {
                  unawaited(
                    _commit(_preferences.copyWith(dohEnabled: nextEnabled)),
                  );
                },
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: enabled
                ? Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Divider(
                          height: 1,
                          color: nestedBorder.withValues(alpha: 0.65),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '快速选择节点',
                          style: TextStyle(
                            color: colorScheme.onSurface.withValues(
                              alpha: 0.68,
                            ),
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            for (final DohPreset preset
                                in NetworkPreferences.dohPresets)
                              _NetworkPresetPill(
                                label: preset.label,
                                selected:
                                    _preferences.effectiveDohUrl == preset.url,
                                onTap: () {
                                  _dohController.text = preset.url;
                                  unawaited(
                                    _commit(
                                      _preferences.copyWith(dohUrl: preset.url),
                                      notice: '已切换至 ${preset.label}',
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _dohController,
                          decoration: const InputDecoration(
                            labelText: 'DoH 服务器地址',
                            hintText: NetworkPreferences.defaultDohUrl,
                            prefixIcon: Icon(Icons.dns_outlined),
                          ),
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _saveDohUrl(),
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton.tonalIcon(
                            onPressed: _saveDohUrl,
                            icon: const Icon(Icons.check_rounded, size: 18),
                            label: const Text('保存地址'),
                          ),
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildHostOverridesCard({
    required ColorScheme colorScheme,
    required List<MapEntry<String, List<String>>> entries,
  }) {
    final Color nestedBg = _networkNestedSurface(colorScheme);
    final Color nestedBorder = _networkNestedBorder(colorScheme);

    return AppSurfaceCard(
      title: '优选 IP 映射',
      action: FilledButton.tonalIcon(
        onPressed: () => _openOverrideSheet(),
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text('添加'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (entries.isEmpty)
            DecoratedBox(
              decoration: BoxDecoration(
                color: nestedBg,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: nestedBorder),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 20,
                ),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest.withValues(
                          alpha: 0.6,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.route_rounded,
                        size: 20,
                        color: colorScheme.onSurface.withValues(alpha: 0.56),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '尚未添加自定义映射',
                            style: TextStyle(
                              color: colorScheme.onSurface.withValues(
                                alpha: 0.86,
                              ),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '直连时可将指定域名或 *.example.com 指向自定义 IP，同时保留原域名 TLS 证书校验。',
                            style: TextStyle(
                              color: colorScheme.onSurface.withValues(
                                alpha: 0.6,
                              ),
                              fontSize: 12,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            DecoratedBox(
              decoration: BoxDecoration(
                color: nestedBg,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: nestedBorder),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(17),
                child: Column(
                  children: <Widget>[
                    for (
                      int index = 0;
                      index < entries.length;
                      index++
                    ) ...<Widget>[
                      if (index > 0)
                        Divider(
                          height: 1,
                          thickness: 1,
                          indent: 14,
                          endIndent: 14,
                          color: nestedBorder.withValues(alpha: 0.65),
                        ),
                      _HostOverrideRow(
                        hostPattern: entries[index].key,
                        ips: entries[index].value,
                        onEdit: () => _openOverrideSheet(
                          initialHost: entries[index].key,
                          initialIps: entries[index].value,
                        ),
                        onDelete: () => _removeHostOverride(entries[index].key),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFooterHint(ColorScheme colorScheme) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Icon(
          Icons.verified_user_outlined,
          size: 14,
          color: colorScheme.onSurface.withValues(alpha: 0.45),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            '网络策略即时生效 · 代理凭据由系统安全存储加密保护',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colorScheme.onSurface.withValues(alpha: 0.5),
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class _NetworkMetricTile extends StatelessWidget {
  const _NetworkMetricTile({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _networkNestedSurface(colorScheme),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: _networkNestedBorder(colorScheme)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  icon,
                  size: 13,
                  color: colorScheme.onSurface.withValues(alpha: 0.54),
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    color: colorScheme.onSurface.withValues(alpha: 0.58),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colorScheme.onSurface,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NetworkInfoPill extends StatelessWidget {
  const _NetworkInfoPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: colorScheme.primary),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colorScheme.onPrimaryContainer,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NetworkModeRow extends StatelessWidget {
  const _NetworkModeRow({
    required this.mode,
    required this.selected,
    required this.recommended,
    required this.onTap,
  });

  final NetworkConnectionMode mode;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? colorScheme.primaryContainer.withValues(alpha: 0.34)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: <Widget>[
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: selected
                      ? colorScheme.primary
                      : colorScheme.surfaceContainerHighest.withValues(
                          alpha: 0.68,
                        ),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  _networkModeIcon(mode),
                  size: 19,
                  color: selected
                      ? colorScheme.onPrimary
                      : colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            networkConnectionModeLabel(mode),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colorScheme.onSurface,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (recommended) ...<Widget>[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '推荐',
                              style: TextStyle(
                                color: colorScheme.onPrimaryContainer,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      networkConnectionModeDescription(mode),
                      style: TextStyle(
                        color: colorScheme.onSurface.withValues(alpha: 0.62),
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected ? colorScheme.primary : Colors.transparent,
                  border: Border.all(
                    color: selected
                        ? colorScheme.primary
                        : colorScheme.onSurface.withValues(alpha: 0.34),
                    width: 1.8,
                  ),
                ),
                child: selected
                    ? Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: colorScheme.onPrimary,
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SchemeQuickTag extends StatelessWidget {
  const _SchemeQuickTag({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            label.toUpperCase(),
            style: TextStyle(
              color: colorScheme.onSurface.withValues(alpha: 0.72),
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
        ),
      ),
    );
  }
}

class _NetworkPresetPill extends StatelessWidget {
  const _NetworkPresetPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? colorScheme.primaryContainer
          : _networkNestedSurface(colorScheme),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected
              ? colorScheme.primary
              : _networkNestedBorder(colorScheme),
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (selected) ...<Widget>[
                Icon(Icons.check_rounded, size: 15, color: colorScheme.primary),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  color: selected
                      ? colorScheme.onPrimaryContainer
                      : colorScheme.onSurface.withValues(alpha: 0.84),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HostOverrideRow extends StatelessWidget {
  const _HostOverrideRow({
    required this.hostPattern,
    required this.ips,
    required this.onEdit,
    required this.onDelete,
  });

  final String hostPattern;
  final List<String> ips;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool isWildcard = hostPattern.startsWith('*.');
    return InkWell(
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          hostPattern,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (isWildcard) ...<Widget>[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '通配',
                            style: TextStyle(
                              color: colorScheme.onSecondaryContainer,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final String ip in ips)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            ip,
                            style: TextStyle(
                              color: colorScheme.onSurface.withValues(
                                alpha: 0.78,
                              ),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '编辑映射',
              onPressed: onEdit,
              icon: Icon(
                Icons.edit_outlined,
                size: 19,
                color: colorScheme.onSurface.withValues(alpha: 0.62),
              ),
            ),
            IconButton(
              tooltip: '删除映射',
              onPressed: onDelete,
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 20,
                color: colorScheme.error.withValues(alpha: 0.85),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HostOverrideEditorSheet extends StatefulWidget {
  const _HostOverrideEditorSheet({this.initialHost, this.initialIps});

  final String? initialHost;
  final List<String>? initialIps;

  @override
  State<_HostOverrideEditorSheet> createState() =>
      _HostOverrideEditorSheetState();
}

class _HostOverrideEditorSheetState extends State<_HostOverrideEditorSheet> {
  late final TextEditingController _hostController = TextEditingController(
    text: widget.initialHost ?? '',
  );
  late final TextEditingController _ipsController = TextEditingController(
    text: widget.initialIps?.join(', ') ?? '',
  );
  String? _errorMessage;

  @override
  void dispose() {
    _hostController.dispose();
    _ipsController.dispose();
    super.dispose();
  }

  void _submit() {
    final String? hostPattern = NetworkPreferences.normalizeHostPattern(
      _hostController.text,
    );
    if (hostPattern == null) {
      setState(() {
        _errorMessage = '域名格式无效，示例：www.2026copy.com 或 *.2026copy.com';
      });
      return;
    }
    final List<String> ips = NetworkPreferences.parseIpList(
      _ipsController.text,
    );
    if (ips.isEmpty) {
      setState(() {
        _errorMessage = '请输入至少一个合法的 IPv4 或 IPv6 地址';
      });
      return;
    }
    Navigator.of(context).pop((host: hostPattern, ips: ips));
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final bool isEditing = widget.initialHost != null;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                isEditing ? '编辑优选 IP 映射' : '添加优选 IP 映射',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '直连时将匹配域名指向指定 IP，TLS SNI 与证书校验保持原域名不变。',
                style: TextStyle(
                  color: colorScheme.onSurface.withValues(alpha: 0.64),
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _hostController,
                autofocus: !isEditing,
                decoration: const InputDecoration(
                  labelText: '域名或通配规则',
                  hintText: '*.2026copy.com',
                  prefixIcon: Icon(Icons.language_rounded),
                ),
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                onChanged: (_) {
                  if (_errorMessage != null) {
                    setState(() => _errorMessage = null);
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ipsController,
                decoration: const InputDecoration(
                  labelText: '目标 IP（逗号或换行分隔）',
                  hintText: '104.21.1.1, 172.67.1.1',
                  prefixIcon: Icon(Icons.route_rounded),
                ),
                minLines: 1,
                maxLines: 3,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                onChanged: (_) {
                  if (_errorMessage != null) {
                    setState(() => _errorMessage = null);
                  }
                },
              ),
              if (_errorMessage != null) ...<Widget>[
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.error_outline_rounded,
                      size: 15,
                      color: colorScheme.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(
                          color: colorScheme.error,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _submit,
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(isEditing ? '保存修改' : '保存映射'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
