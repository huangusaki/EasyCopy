part of '../app_screen.dart';

extension _AppScreenWebviewPipeline on _AppScreenState {
  // WKWebView 的取消回调不带导航标识，旧请求的回调可能晚于新请求开始。
  // 仅凭 -999 无法确定哪一次导航结束，未收到结果时由本次加载自身的超时处理。
  bool _isWebKitCancelledError(WebResourceError error) =>
      error is WebKitWebResourceError &&
      error.domain == 'NSURLErrorDomain' &&
      error.errorCode == -999;

  void _disposeWebViewPipeline() {
    final load = _web.download;
    _web.download = null;
    if (load != null && !load.result.isCompleted) {
      load.result.completeError(StateError('页面已关闭，章节解析已中止'));
    }
  }

  WebViewController get _primaryWebViewController {
    final WebViewController? controller = _controller;
    if (controller == null) {
      throw StateError('当前平台不支持移动端 WebView 管线');
    }
    return controller;
  }

  WebViewController get _downloadWebViewController {
    final WebViewController? controller = _downloadController;
    if (controller == null) {
      throw StateError('当前平台不支持移动端 WebView 管线');
    }
    return controller;
  }

  Future<WebViewController> _buildController({
    required void Function(JavaScriptMessage) onMessage,
    required NavigationDelegate delegate,
  }) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setUserAgent(AppConfig.desktopUserAgent);
    // WKWebView 在文档开始加载时注入通道，必须等注册完成才能导航。
    await controller.addJavaScriptChannel(
      'easyCopyBridge',
      onMessageReceived: onMessage,
    );
    await controller.setNavigationDelegate(delegate);
    return controller;
  }

  Future<WebViewController> _buildPrimaryController() => _buildController(
    onMessage: _handleBridgeMessage,
    delegate: NavigationDelegate(
      onNavigationRequest: (NavigationRequest request) {
        final Uri? nextUri = Uri.tryParse(request.url);
        final StandardPageLoadHandle<SitePage>? pendingLoad = _pendingPageLoad;
        final bool hasActivePendingLoad =
            pendingLoad != null && !pendingLoad.completer.isCompleted;
        final allowed = AppConfig.isAllowedNavigationUri(nextUri);
        final login = allowed && isLoginUri(nextUri);
        if (!allowed || login) {
          if (request.isMainFrame &&
              hasActivePendingLoad &&
              pendingLoad.lastStartedAcceptedUri != null &&
              _canCommitRequest(pendingLoad.requestContext)) {
            _failPendingPageLoad(
              login ? _loginRequiredMessage : _blockedNavigationMessage,
            );
            if (login) unawaited(_openAuthFlow());
          }
          return NavigationDecision.prevent;
        }

        final Uri rewrittenUri = AppConfig.rewriteToCurrentHost(
          nextUri ?? _currentUri,
        );
        final StandardPageLoadHandle<SitePage>? acceptedLoad =
            acceptedPendingNavigationLoad(
              pendingLoad,
              rewrittenUri,
              source: StandardPageLoadEventSource.navigationRequest,
            );
        if (acceptedLoad == null) {
          if (hasActivePendingLoad) {
            _recordDiscardedCallback(
              pendingLoad.requestContext,
              phase: 'navigation-request',
            );
          }
          return NavigationDecision.prevent;
        }
        _setPendingLocation(rewrittenUri, pendingLoad: acceptedLoad);
        return NavigationDecision.navigate;
      },
      onPageStarted: (String url) {
        final Uri startedUri = AppConfig.rewriteToCurrentHost(
          Uri.tryParse(url) ?? _currentUri,
        );
        final StandardPageLoadHandle<SitePage>? pendingLoad =
            acceptedPendingNavigationLoad(
              _pendingPageLoad,
              startedUri,
              source: StandardPageLoadEventSource.pageStarted,
            );
        if (pendingLoad == null) {
          final StandardPageLoadHandle<SitePage>? activeLoad = _pendingPageLoad;
          if (activeLoad != null && !activeLoad.completer.isCompleted) {
            _recordDiscardedCallback(
              activeLoad.requestContext,
              phase: 'page-started',
            );
          }
          return;
        }
        _startLoading(startedUri, pendingLoad: pendingLoad);
      },
      onPageFinished: (String url) async {
        final StandardPageLoadHandle<SitePage>? pendingLoad = _pendingPageLoad;
        if (pendingLoad == null || pendingLoad.completer.isCompleted) {
          _detachPrimaryWebViewIfIdle();
          return;
        }
        final Uri finishedUri = AppConfig.rewriteToCurrentHost(
          Uri.tryParse(url) ?? _currentUri,
        );
        if (!pendingLoad.accepts(
          finishedUri,
          source: StandardPageLoadEventSource.pageFinished,
        )) {
          return;
        }
        try {
          await _primaryWebViewController.runJavaScript(
            buildPageExtractionScript(pendingLoad.loadId),
          );
        } catch (_) {
          if (!mounted || !_standardPageLoadController.isCurrent(pendingLoad)) {
            _detachPrimaryWebViewIfIdle();
            return;
          }
          _failPendingPageLoad('页面已加载，但转换内容失败。');
        }
      },
      onUrlChange: (UrlChange change) {
        if (change.url == null) {
          return;
        }
        final Uri changedUri = AppConfig.rewriteToCurrentHost(
          Uri.tryParse(change.url!) ?? _currentUri,
        );
        final StandardPageLoadHandle<SitePage>? pendingLoad =
            acceptedPendingNavigationLoad(
              _pendingPageLoad,
              changedUri,
              source: StandardPageLoadEventSource.urlChange,
            );
        if (pendingLoad != null) {
          _setPendingLocation(changedUri, pendingLoad: pendingLoad);
        } else {
          final StandardPageLoadHandle<SitePage>? activeLoad = _pendingPageLoad;
          if (activeLoad != null && !activeLoad.completer.isCompleted) {
            _recordDiscardedCallback(
              activeLoad.requestContext,
              phase: 'url-change',
            );
          }
        }
      },
      onWebResourceError: (WebResourceError error) {
        if (error.isForMainFrame == false || _isWebKitCancelledError(error)) {
          return;
        }
        final StandardPageLoadHandle<SitePage>? pendingLoad = _pendingPageLoad;
        if (pendingLoad == null || pendingLoad.completer.isCompleted) {
          _detachPrimaryWebViewIfIdle();
          return;
        }
        final Uri? failingUri = error.url == null
            ? null
            : Uri.tryParse(error.url!);
        if (failingUri != null &&
            !pendingLoad.accepts(
              AppConfig.rewriteToCurrentHost(failingUri),
              source: StandardPageLoadEventSource.mainFrameError,
            )) {
          _recordDiscardedCallback(
            pendingLoad.requestContext,
            phase: 'main-frame-error',
          );
          return;
        }
        _failPendingPageLoad(error);
      },
    ),
  );

  Future<WebViewController> _buildDownloadController() => _buildController(
    onMessage: _handleDownloadBridgeMessage,
    delegate: NavigationDelegate(
      onNavigationRequest: (NavigationRequest request) {
        final load = _web.download;
        if (load == null || load.result.isCompleted) {
          return NavigationDecision.prevent;
        }
        if (!AppConfig.isAllowedNavigationUri(Uri.tryParse(request.url)) ||
            (request.isMainFrame &&
                !ReaderPageDownloadResolver.matchesChapter(
                  load.uri,
                  request.url,
                ))) {
          if (request.isMainFrame) {
            load.result.completeError('页面已跳转，无法确认章节。');
          }
          return NavigationDecision.prevent;
        }
        return NavigationDecision.navigate;
      },
      onPageFinished: (String url) async {
        final load = _web.download;
        if (load == null ||
            load.result.isCompleted ||
            !ReaderPageDownloadResolver.matchesChapter(load.uri, url)) {
          return;
        }
        try {
          await _downloadWebViewController.runJavaScript(
            buildPageExtractionScript(load.id),
          );
        } catch (error) {
          if (load == _web.download && !load.result.isCompleted) {
            load.result.completeError(error);
          }
        }
      },
      onWebResourceError: (WebResourceError error) {
        final load = _web.download;
        if (load == null ||
            load.result.isCompleted ||
            error.isForMainFrame == false ||
            _isWebKitCancelledError(error) ||
            (error.url != null &&
                !ReaderPageDownloadResolver.matchesChapter(
                  load.uri,
                  error.url!,
                ))) {
          return;
        }
        load.result.completeError(
          error.description.isEmpty ? '章节解析失败' : error.description,
        );
      },
    ),
  );

  Future<SitePage?> _decodeBridgeMessage(
    JavaScriptMessage message,
    int expectedLoadId,
  ) async {
    final Object? payload = jsonDecode(message.message);
    if (payload is! Map<String, Object?> ||
        payload.remove('loadId') != expectedLoadId) {
      return null;
    }
    return WebViewPagePayloadDecoder.restore(payload);
  }

  Future<void> _handleBridgeMessage(JavaScriptMessage message) async {
    final StandardPageLoadHandle<SitePage>? pendingLoad = _pendingPageLoad;
    if (pendingLoad == null || pendingLoad.completer.isCompleted) {
      _detachPrimaryWebViewIfIdle();
      return;
    }
    try {
      final page = await _decodeBridgeMessage(message, pendingLoad.loadId);
      if (page == null ||
          !_standardPageLoadController.isCurrent(pendingLoad) ||
          pendingLoad.completer.isCompleted) {
        return;
      }
      final Uri pageUri = AppConfig.rewriteToCurrentHost(Uri.parse(page.uri));
      if (!pendingLoad.accepts(
        pageUri,
        source: StandardPageLoadEventSource.payload,
      )) {
        _recordDiscardedCallback(
          pendingLoad.requestContext,
          phase: 'bridge-payload',
        );
        return;
      }
      pendingLoad.completer.complete(page);
      _standardPageLoadController.clear(pendingLoad);
      _detachPrimaryWebViewIfIdle();
    } catch (_) {
      if (_standardPageLoadController.isCurrent(pendingLoad) &&
          !pendingLoad.completer.isCompleted) {
        _failPendingPageLoad('转换数据解析失败。');
      }
    }
  }

  Future<void> _handleDownloadBridgeMessage(JavaScriptMessage message) async {
    final load = _web.download;
    if (load == null || load.result.isCompleted) return;
    try {
      final page = await _decodeBridgeMessage(message, load.id);
      if (page == null || load != _web.download || load.result.isCompleted) {
        return;
      }
      if (page is ReaderPageData &&
          ReaderPageDownloadResolver.matchesChapter(load.uri, page.uri)) {
        load.result.complete(page);
      } else {
        load.result.completeError('章节解析失败');
      }
    } catch (error) {
      if (load == _web.download && !load.result.isCompleted) {
        load.result.completeError(error);
      }
    }
  }

  Future<ReaderPageData> _extractDownloadPageWithWebView(Uri uri) async {
    if (_web.preparingDownload) {
      throw StateError('正在准备其他章节下载，请稍后再试。');
    }
    _web.preparingDownload = true;
    try {
      await _syncHostCookies();
      await _ensureDownloadWebViewAttached();
      if (!NetworkTransportManager.instance.allowsWebView()) {
        throw StateError('当前网络模式无法使用系统网页加载章节。');
      }
      // 重新挂载期间可能收到上次导航的回调，发起本次请求时再接收结果。
      final load = (
        id: ++_web.nextDownloadId,
        uri: AppConfig.rewriteToCurrentHost(uri),
        result: Completer<ReaderPageData>(),
      );
      _web.download = load;
      unawaited(
        _downloadWebViewController.loadRequest(load.uri).catchError((
          Object error,
        ) {
          if (load == _web.download && !load.result.isCompleted) {
            load.result.completeError(error);
          }
        }),
      );
      return await load.result.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () => throw TimeoutException('章节解析超时'),
      );
    } finally {
      _web.download = null;
      _web.preparingDownload = false;
      _setDownloadWebViewAttached(false);
    }
  }

  void _setPrimaryWebViewAttached(bool attached) {
    if (_web.isPrimaryWebViewAttached == attached) {
      return;
    }
    perfLog('[webview] primary ${attached ? 'attach' : 'detach'}');
    if (!mounted) {
      _web.isPrimaryWebViewAttached = attached;
      return;
    }
    _setStateIfMounted(() {
      _web.isPrimaryWebViewAttached = attached;
    });
  }

  void _setDownloadWebViewAttached(bool attached) {
    if (_web.isDownloadWebViewAttached == attached) {
      return;
    }
    if (!mounted) {
      _web.isDownloadWebViewAttached = attached;
      return;
    }
    _setStateIfMounted(() {
      _web.isDownloadWebViewAttached = attached;
    });
  }

  Future<void> _ensurePrimaryWebViewAttached() => _web.primaryAttachment ??=
      _attachPrimaryWebView().whenComplete(() => _web.primaryAttachment = null);

  Future<void> _attachPrimaryWebView() async {
    if (_web.isPrimaryWebViewAttached) return;
    _controller ??= await _buildPrimaryController();
    if (!mounted || _pendingPageLoad == null) return;
    _setPrimaryWebViewAttached(true);
    await WidgetsBinding.instance.endOfFrame;
  }

  Future<void> _ensureDownloadWebViewAttached() =>
      _web.downloadAttachment ??= _attachDownloadWebView().whenComplete(
        () => _web.downloadAttachment = null,
      );

  Future<void> _attachDownloadWebView() async {
    if (!PlatformCapabilities.usesMobileWebView) {
      throw StateError('当前平台不支持移动端 WebView 管线');
    }
    if (!mounted) {
      throw StateError('页面已关闭，章节解析已中止');
    }
    if (_web.isDownloadWebViewAttached) {
      return;
    }
    _downloadController ??= await _buildDownloadController();
    if (!mounted) {
      throw StateError('页面已关闭，章节解析已中止');
    }
    _setDownloadWebViewAttached(true);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) {
      throw StateError('页面已关闭，章节解析已中止');
    }
  }

  void _detachPrimaryWebViewIfIdle() {
    final StandardPageLoadHandle<SitePage>? pendingLoad = _pendingPageLoad;
    if (pendingLoad != null && !pendingLoad.completer.isCompleted) {
      return;
    }
    _setPrimaryWebViewAttached(false);
  }

  List<Widget> _buildHiddenWebViewHosts() {
    if (!PlatformCapabilities.usesMobileWebView) {
      return const <Widget>[];
    }
    final WebViewController? controller = _controller;
    final WebViewController? downloadController = _downloadController;
    return <Widget>[
      if (_web.isPrimaryWebViewAttached && controller != null)
        _buildHiddenWebViewHost(controller: controller, left: -8, top: -8),
      if (_web.isDownloadWebViewAttached && downloadController != null)
        _buildHiddenWebViewHost(
          controller: downloadController,
          left: -16,
          top: -16,
        ),
    ];
  }

  Widget _buildHiddenWebViewHost({
    required WebViewController controller,
    required double left,
    required double top,
  }) {
    return Positioned(
      left: left,
      top: top,
      width: 4,
      height: 4,
      child: IgnorePointer(child: WebViewWidget(controller: controller)),
    );
  }
}
