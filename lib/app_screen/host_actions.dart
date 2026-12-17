part of '../app_screen.dart';

extension _AppScreenHostActions on _AppScreenState {
  bool get _siteMonitorInForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  Future<void> _checkFailedRequest(
    NavigationRequestContext request,
    String failedHost, {
    required Object error,
  }) async {
    bool stillCurrent() =>
        _siteMonitorInForeground &&
        !_reachability.isOffline &&
        _canCommitRequest(request);
    final failedDuringFailover = _shell.isFailingOver;
    await _reachability.check();
    if (failedDuringFailover || !stillCurrent() || _shell.isFailingOver) return;
    final hosts = _services.hostManager;
    _shell.isFailingOver = true;
    try {
      // 入口能响应 HEAD 时，实际页面仍可能遇到连接错误，沿用备用域名测速。
      bool canFailOver() =>
          hosts.currentHost == failedHost && hosts.sessionPinnedHost == null;
      if (canFailOver() && _isRecoverableNetworkError(error.toString())) {
        await hosts.refreshProbes(force: true);
        if (stillCurrent() && canFailOver()) {
          await hosts.failover(refresh: false);
        }
      }
      if (!stillCurrent() || hosts.currentHost == failedHost) return;
      await _syncHostCookies();
      if (!stillCurrent()) return;
      _showNotice('已切换到备用站点');
      await _reloadCurrentRoute(bypassCache: true);
    } catch (error) {
      DebugTrace.log('host.recovery_failed', {'error': error.toString()});
    } finally {
      _shell.isFailingOver = false;
    }
  }

  bool get _currentPageUsesSite {
    if (isLocalComic(_currentUri.toString())) return false;
    if (!isProfileUri(_currentUri)) return true;
    return _services.session.isAuthenticated &&
        !AppConfig.profileSubviewForUri(_currentUri).isLocalOnly;
  }

  void _handleReachabilityChanged(bool offline) {
    if (!mounted) return;
    final usesSite = _currentPageUsesSite;
    final reload =
        usesSite &&
        (!_isReaderMode || _isLoading) &&
        (!offline || _isLoading || _errorMessage != null);
    if (offline) {
      _pageRepository.discardPendingLoads();
      if (usesSite) {
        _abandonCurrentRequest(_nav.selectedIndex, phase: 'network-offline');
      }
    }
    _setStateIfMounted();
    _showNotice(offline ? '已切换到无网络模式' : '网络已恢复');
    if (reload) {
      unawaited(_reloadCurrentRoute(bypassCache: !offline));
    } else if (!offline && _isReaderMode) {
      _ui.readerScreenKey.currentState?.retryNetworkImages();
    }
  }

  Future<void> _reloadCurrentRoute({required bool bypassCache}) => _loadUri(
    _currentUri,
    bypassCache: bypassCache,
    preserveVisiblePage: _page != null,
    targetTabIndexOverride: _nav.selectedIndex,
    historyMode: NavigationIntent.preserve,
  );

  Future<void> _refreshHostsAfterBootstrap() async {
    final hosts = _services.hostManager;
    final previousHost = hosts.currentHost;
    final previousCheck = hosts.probeSnapshot?.checkedAt;
    try {
      await hosts.refreshProbes();
      final changed = hosts.currentHost != previousHost;
      if (changed) await _syncHostCookies();
      if (changed || hosts.probeSnapshot?.checkedAt != previousCheck) {
        _setStateIfMounted();
      }
    } catch (error) {
      DebugTrace.log('host.bootstrap_probe_failed', {
        'bootId': _shell.bootId,
        'currentHost': previousHost,
        'error': error.toString(),
      });
    }
  }

  Future<void> _loadAppVersionInfo() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      _setStateIfMounted(() => _shell.appVersion = packageInfo.version.trim());
    } catch (error) {
      DebugTrace.log('app.version_failed', {'error': error.toString()});
    }
  }

  Future<void> _checkForUpdates() =>
      _runExclusive(ShellAction.checkUpdates, () async {
        if (_shell.appVersion.isEmpty) await _loadAppVersionInfo();
        final currentVersion = _shell.appVersion;
        if (currentVersion.isEmpty) {
          _showNotice('版本信息不可用');
          return;
        }
        try {
          final update = await AppUpdateChecker.instance.checkForUpdates(
            currentVersion: currentVersion,
          );
          if (!mounted) return;
          if (!update.hasUpdate) {
            _showNotice('已是最新版本');
            return;
          }
          if (await _confirmDialog(
            title: '发现新版本',
            content: '${update.currentVersion} -> ${update.latestVersion}',
            confirmLabel: '前往',
          )) {
            await _launchExternalUri(update.releaseUri);
          }
        } catch (_) {
          _showNotice('检查更新失败');
        }
      });

  Future<void> _launchExternalUri(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (error) {
      DebugTrace.log('app.launch_failed', {'error': error.toString()});
    }
    _showNotice('打开失败');
  }

  Future<void> _updateHostSettings(
    String action,
    Future<String> Function(HostManager hosts) change,
  ) => _runExclusive(ShellAction.hostSettings, () async {
    final hosts = _services.hostManager;
    final previous = hosts.currentHost;
    try {
      final message = await change(hosts);
      if (hosts.currentHost != previous) {
        await _syncHostCookies();
        unawaited(_reachability.check());
      }
      _showNotice(message);
    } catch (error) {
      _showNotice(error is StateError ? error.message : '$action失败，请稍后重试');
    }
  });

  Future<void> _refreshHostSettings() =>
      _updateHostSettings('测速', (hosts) async {
        await hosts.refreshProbes(force: true);
        return hosts.sessionPinnedHost != null
            ? '测速完成，当前仍手动锁定到域名 ${hosts.currentHost}'
            : '测速完成，已自动选择 ${hosts.currentHost}';
      });

  Future<void> _selectHost(String host) =>
      _updateHostSettings('切换域名', (hosts) async {
        await hosts.pinSessionHost(host);
        return '已切换到 ${hosts.currentHost}';
      });

  Future<String> _addHost(String value) async {
    var added = '';
    await _updateHostSettings('添加域名', (hosts) async {
      added = await hosts.addCustomHost(value);
      return '已添加 $added';
    });
    return added;
  }

  Future<void> _deleteHost(String host) =>
      _updateHostSettings('删除域名', (hosts) async {
        final previous = hosts.currentHost;
        await hosts.deleteHost(host);
        return hosts.currentHost == previous
            ? '已删除 $host'
            : '已删除 $host，当前域名 ${hosts.currentHost}';
      });

  Future<void> _useAutomaticHostSelection() =>
      _updateHostSettings('恢复自动选择', (hosts) async {
        await hosts.clearSessionPin();
        await hosts.refreshProbes(force: true);
        return '已恢复自动选择，当前域名 ${hosts.currentHost}';
      });

  void _showNotice(String message) {
    if (!mounted) {
      return;
    }
    TopNotice.show(context, message, tone: TopNotice.toneForMessage(message));
  }

  bool _isRecoverableNetworkError(String message) {
    final String normalized = message.trim().toLowerCase();
    const List<String> networkErrorKeywords = <String>[
      'err_connection_reset',
      'err_connection_closed',
      'err_connection_aborted',
      'err_connection_refused',
      'err_connection_timed_out',
      'err_timed_out',
      'err_name_not_resolved',
      'err_address_unreachable',
      'err_internet_disconnected',
      'err_network_changed',
      'err_proxy_connection_failed',
      'connection reset',
      'connection closed',
      'connection aborted',
      'connection refused',
      'connection timed out',
      'network is unreachable',
      'software caused connection abort',
      'failed to connect',
      'rhttpconnectionexception',
      'rhttptimeoutexception',
      'timed out',
      'unexpected eof',
      'broken pipe',
      'dns error',
      'failed to lookup address',
    ];
    return networkErrorKeywords.any(normalized.contains);
  }

  Future<void> _syncHostCookies() async {
    final WebViewCookieManager? cookieManager = _ui.cookieManager;
    if (cookieManager == null) return;
    await _services.session.ensureInitialized();
    final cookies = _services.session.cookies;
    if (cookies.isEmpty) return;
    final host = _services.hostManager.currentHost;
    // 未变化时跳过 CookieManager 平台调用。
    final fingerprint = '$host::${SiteSession.cookieFingerprint(cookies)}';
    if (fingerprint == _shell.syncedHostCookieFingerprint) {
      return;
    }
    for (final MapEntry<String, String> cookie in cookies.entries) {
      await cookieManager.setCookie(
        WebViewCookie(
          name: cookie.key,
          value: cookie.value,
          domain: host,
          path: '/',
        ),
      );
    }
    _shell.syncedHostCookieFingerprint = fingerprint;
  }

  Future<void> _clearPlatformCookies() async {
    _shell.syncedHostCookieFingerprint = null;
    if (PlatformCapabilities.usesMobileWebView) {
      await _ui.cookieManager?.clearCookies();
      return;
    }
    if (PlatformCapabilities.supportsDesktopWebView) {
      await DesktopWebViewEnvironment.instance.clearCookies();
    }
  }
}
