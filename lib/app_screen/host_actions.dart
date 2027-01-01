part of '../app_screen.dart';

extension _AppScreenHostActions on _AppScreenState {
  bool get _siteMonitorInForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  static const List<Duration> _silentRetryDelays = <Duration>[
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2500),
    Duration(seconds: 5),
  ];
  static const Duration _silentRetryMaxDuration = Duration(seconds: 30);

  Future<void> _resumeNetworkMonitoring() async {
    final int token = ++_shell.resumeGeneration;
    await NetworkTransportManager.instance.refreshNetworkEnvironment();
    if (!mounted ||
        !_siteMonitorInForeground ||
        token != _shell.resumeGeneration ||
        !_shell.bootstrapReady) {
      return;
    }
    _reachability.start();
    await _reachability.check();
    if (!mounted ||
        !_siteMonitorInForeground ||
        token != _shell.resumeGeneration) {
      return;
    }
    _triggerImmediateRecoveryIfNeeded();
  }

  Future<void> _recoverAfterNetworkChange() async {
    await _reachability.check();
    if (!mounted || !_shell.bootstrapReady) {
      return;
    }
    _triggerImmediateRecoveryIfNeeded();
  }

  void _triggerImmediateRecoveryIfNeeded() {
    if (!mounted || _reachability.isOffline || !_currentPageUsesSite) {
      return;
    }
    final int tabIndex = _nav.selectedIndex;
    final String routeKey = _currentEntry.routeKey;
    final bool hasSilentRetry = _shell.silentRetry.isPendingFor(
      tabIndex,
      routeKey,
    );
    final bool hasRecoverableError =
        !_isLoading &&
        _errorMessage != null &&
        _shell.hasRecoverableErrorFor(tabIndex, routeKey);
    if (!hasSilentRetry && !hasRecoverableError) {
      return;
    }
    _shell.silentRetry.reset();
    _shell.clearRecoverableError();
    unawaited(_reloadCurrentRoute(bypassCache: true));
  }

  bool _scheduleSilentRetry(
    NavigationRequestContext request, {
    bool pausedInBackground = false,
  }) {
    if (_reachability.isOffline ||
        !_canCommitRequest(request) ||
        !_currentPageUsesSite) {
      return false;
    }
    final SilentRetryState retry = _shell.silentRetry;
    final DateTime now = _services.now();
    retry.beginCycle(
      tabIndex: request.targetTabIndex,
      routeKey: request.routeKey,
      startedAt: _shell.currentLoadStartedAt ?? now,
    );
    final Duration elapsed = now.difference(retry.startedAt!);
    if (retry.attempts >= _silentRetryDelays.length ||
        elapsed >= _silentRetryMaxDuration) {
      return false;
    }
    if (pausedInBackground || !_siteMonitorInForeground) {
      retry.pauseTimer();
      return true;
    }
    final Duration delay = _silentRetryDelays[retry.attempts];
    if (elapsed + delay > _silentRetryMaxDuration) {
      return false;
    }
    retry.attempts += 1;
    retry.pauseTimer();
    retry.timer = Timer(delay, () {
      retry.timer = null;
      if (!_siteMonitorInForeground ||
          _reachability.isOffline ||
          !_canCommitRequest(request)) {
        return;
      }
      DebugTrace.log('page.silent_retry', <String, Object?>{
        'uri': _currentUri.toString(),
        'attempt': retry.attempts,
      });
      unawaited(
        _reloadCurrentRoute(bypassCache: true, preserveSilentRetry: true),
      );
    });
    return true;
  }

  Future<void> _checkFailedRequest(
    NavigationRequestContext request,
    String failedHost, {
    required Object error,
    String? silentRetryFallbackMessage,
  }) async {
    final bool allowSilentRetry = silentRetryFallbackMessage != null;
    bool stillCurrent() =>
        _siteMonitorInForeground &&
        !_reachability.isOffline &&
        _canCommitRequest(request);

    void finishAsRecoverableError() {
      if (!allowSilentRetry || !_canCommitRequest(request)) {
        return;
      }
      _shell.silentRetry.reset();
      _shell.markRecoverableError(request.targetTabIndex, request.routeKey);
      _finishTabEntryLoading(request, message: silentRetryFallbackMessage);
    }

    final bool failedDuringFailover = _shell.isFailingOver;
    await _reachability.check();
    if (_reachability.isOffline || !_canCommitRequest(request)) {
      return;
    }
    if (!_siteMonitorInForeground) {
      if (allowSilentRetry &&
          !_scheduleSilentRetry(request, pausedInBackground: true)) {
        finishAsRecoverableError();
      }
      return;
    }

    // 同一页面的单轮静默恢复最多切站一次，避免多域名之间反复切换。
    final bool canTryFailover =
        !failedDuringFailover &&
        !_shell.isFailingOver &&
        !(allowSilentRetry && _shell.silentRetry.didFailover);
    if (canTryFailover) {
      final hosts = _services.hostManager;
      _shell.isFailingOver = true;
      bool switchedHost = false;
      try {
        // 入口能响应 HEAD 时，实际页面仍可能遇到连接错误，沿用备用域名测速。
        bool canFailOver() =>
            hosts.currentHost == failedHost && hosts.sessionPinnedHost == null;
        if (canFailOver() && _isTransientNetworkError(error)) {
          await hosts.refreshProbes(force: true);
          if (stillCurrent() && canFailOver()) {
            await hosts.failover(refresh: false);
          }
        }
        if (stillCurrent() && hosts.currentHost != failedHost) {
          await _syncHostCookies();
          if (stillCurrent()) {
            switchedHost = true;
            _showNotice('已切换到备用站点');
            if (allowSilentRetry) {
              _shell.silentRetry.beginCycle(
                tabIndex: request.targetTabIndex,
                routeKey: request.routeKey,
                startedAt: _shell.currentLoadStartedAt ?? _services.now(),
              );
              _shell.silentRetry.didFailover = true;
              _shell.silentRetry.pauseTimer();
              await _reloadCurrentRoute(
                bypassCache: true,
                preserveSilentRetry: true,
              );
            } else {
              _shell.silentRetry.reset();
              await _reloadCurrentRoute(bypassCache: true);
            }
          }
        }
      } catch (error) {
        DebugTrace.log('host.recovery_failed', {'error': error.toString()});
      } finally {
        _shell.isFailingOver = false;
      }
      if (switchedHost) {
        return;
      }
    }

    if (allowSilentRetry &&
        !_reachability.isOffline &&
        _canCommitRequest(request) &&
        !_scheduleSilentRetry(request)) {
      finishAsRecoverableError();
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
    _shell.silentRetry.reset();
    _shell.clearRecoverableError();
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
    final reason = _reachability.offlineReason;
    if (reason == null || !usesSite || _page != null) {
      _showNotice(reason ?? (offline ? '已切换到无网络模式' : '网络已恢复'));
    }
    if (reload) {
      unawaited(_reloadCurrentRoute(bypassCache: !offline));
    } else if (!offline && _isReaderMode) {
      _ui.readerScreenKey.currentState?.retryNetworkImages();
    }
  }

  Future<void> _reloadCurrentRoute({
    required bool bypassCache,
    bool preserveSilentRetry = false,
  }) => _loadUri(
    _currentUri,
    bypassCache: bypassCache,
    preserveVisiblePage: _page != null,
    preserveSilentRetry: preserveSilentRetry,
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

  bool _isNonRetryableClientError(Object error) {
    if (error is HandshakeException ||
        error is RequestAbortedException ||
        error is SystemProxyConfigurationException) {
      return true;
    }
    if (error is RhttpWrappedClientException) {
      final RhttpException inner = error.rhttpException;
      return inner is RhttpCancelException ||
          inner is RhttpInvalidCertificateException;
    }
    if (error is ClientException) {
      final String message = error.message;
      return message.contains('未配置有效的自定义代理地址') ||
          message.contains('不支持代理协议') ||
          message.contains('HTTP client has been closed');
    }
    return false;
  }

  /// 区分临时性传输/网关错误与永久性错误（如 403/404/429、证书错误、代理配置错误）。
  bool _isTransientNetworkError(Object error) {
    if (_isNonRetryableClientError(error)) {
      return false;
    }
    if (error is SiteHtmlPageLoadException) {
      return error.isTransient;
    }
    if (error is WebKitWebResourceError) {
      // iOS 的描述会随系统语言变化。仅重试超时、解析失败、无法连接、断线及离线。
      return error.domain == 'NSURLErrorDomain' &&
          const {
            -1001,
            -1003,
            -1004,
            -1005,
            -1006,
            -1009,
          }.contains(error.errorCode);
    }
    if (error is WebResourceError) {
      return switch (error.errorType) {
        WebResourceErrorType.connect ||
        WebResourceErrorType.hostLookup ||
        WebResourceErrorType.io ||
        WebResourceErrorType.timeout => true,
        // Chromium 部分网络错误没有对应的 Android 分类。
        WebResourceErrorType.unknown || null => const {
          'ERR_CONNECTION_RESET',
          'ERR_CONNECTION_CLOSED',
          'ERR_CONNECTION_ABORTED',
          'ERR_CONNECTION_REFUSED',
          'ERR_CONNECTION_TIMED_OUT',
          'ERR_TIMED_OUT',
          'ERR_NAME_NOT_RESOLVED',
          'ERR_ADDRESS_UNREACHABLE',
          'ERR_INTERNET_DISCONNECTED',
          'ERR_NETWORK_CHANGED',
          'ERR_PROXY_CONNECTION_FAILED',
        }.any(error.description.toUpperCase().contains),
        _ => false,
      };
    }
    return error is TimeoutException ||
        error is SocketException ||
        error is HttpException ||
        error is ClientException;
  }

  Future<void> _syncHostCookies() => _shell.cookieWrites.run(() async {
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
  });

  Future<void> _clearPlatformCookies() => _shell.cookieWrites.run(() async {
    _shell.syncedHostCookieFingerprint = null;
    if (PlatformCapabilities.usesMobileWebView) {
      await _ui.cookieManager?.clearCookies();
      return;
    }
    if (PlatformCapabilities.supportsDesktopWebView) {
      await DesktopWebViewEnvironment.instance.clearCookies();
    }
  });
}
