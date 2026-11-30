import 'package:flutter_miuix/miuix.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../services/chaoxing_client.dart';
import '../services/session_store.dart';

/// 手机号验证码登录：内嵌学习通官方登录页。
///
/// 发送短信前必须先过 captcha.chaoxing.com 的点选验证码（`textclick`），
/// 这一步只能由人完成，因此这里不模拟协议，而是让用户在官方页面里登录，
/// 成功后把 WebView 里的 Cookie 交给 [ChaoxingClient] 继续用。
class WebLoginScreen extends StatefulWidget {
  const WebLoginScreen({super.key});

  /// 手机号验证码登录页（移动版，含「获取验证码」）。
  static final Uri loginUri = Uri.parse(
    'https://passport2.chaoxing.com/mlogin?loginType=2&newversion=true&fid=',
  );

  @override
  State<WebLoginScreen> createState() => _WebLoginScreenState();
}

class _WebLoginScreenState extends State<WebLoginScreen> {
  static const List<String> _cookieUrls = [
    'https://i.chaoxing.com/',
    'https://mooc1.chaoxing.com/',
    'https://mooc1-api.chaoxing.com/',
    'https://mooc2-ans.chaoxing.com/',
    'https://passport2.chaoxing.com/',
    'https://chaoxing.com/',
  ];

  final SessionStore _store = SessionStore();
  late final WebViewController _controller;

  bool _loading = true;
  bool _finishing = false;
  String? _pageError;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) {
            if (!mounted) return;
            setState(() {
              _loading = true;
              _pageError = null;
            });
          },
          onPageFinished: (url) {
            if (!mounted) return;
            setState(() => _loading = false);
            _handleUrl(url);
          },
          onUrlChange: (change) {
            final url = change.url;
            if (url != null) _handleUrl(url);
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame != true || !mounted) return;
            setState(() {
              _loading = false;
              _pageError = error.description;
            });
          },
        ),
      )
      ..loadRequest(WebLoginScreen.loginUri);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tuneWebView();
    });
  }

  /// 登录页里的点选验证码来自 captcha.chaoxing.com（第三方域），且页面与部分
  /// 资源仍在用 http://。API 30 起 WebView 默认拒绝第三方 Cookie，Android 9 起
  /// 默认拒绝明文请求（ERR_CLEARTEXT_NOT_PERMITTED），两者都会让登录走不下去。
  /// 明文已在 network_security_config 里只对学习通域名放开，这里再允许 https
  /// 页面加载 http 子资源。
  Future<void> _tuneWebView() async {
    final cookies = WebViewCookieManager().platform;
    final controller = _controller.platform;
    if (controller is! AndroidWebViewController) return;
    if (cookies is AndroidWebViewCookieManager) {
      try {
        await cookies.setAcceptThirdPartyCookies(controller, true);
      } catch (_) {
        // 老系统不支持时忽略，页面自身仍可用。
      }
    }
    try {
      await controller.setMixedContentMode(MixedContentMode.alwaysAllow);
    } catch (_) {
      // 同上。
    }
  }

  bool _looksLoggedIn(Uri uri) {
    final host = uri.host;
    if (host.isEmpty || !host.endsWith('chaoxing.com')) return false;
    if (host.contains('passport')) return false;
    if (host.startsWith('homewh') || host.startsWith('photo')) return false;
    if (uri.path.contains('login') || uri.path.contains('agree')) return false;
    if (host == 'i.chaoxing.com') return true;
    return uri.path == '/base' || uri.path.startsWith('/space/');
  }

  void _handleUrl(String url) {
    if (_finishing || _error != null) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !_looksLoggedIn(uri)) return;
    _finish();
  }

  /// 登录成功：取 Cookie → 落盘 → 用 Cookie 实际请求一次首页确认有效。
  Future<void> _finish() async {
    if (_finishing) return;
    setState(() {
      _finishing = true;
      _error = null;
    });
    ChaoxingClient? client;
    try {
      // WebView 的 Cookie 与网络栈同步有延迟，稍等再读。
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final cookies = await _readCookies();
      if (cookies.isEmpty) {
        throw const ChaoxingException('没能读到登录状态，请重试');
      }
      client = ChaoxingClient(_store);
      await client.adoptWebSession(cookies);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _finishing = false;
        _error = e is ChaoxingException ? e.message : '登录失败：$e';
      });
    } finally {
      client?.dispose();
    }
  }

  Future<Map<String, String>> _readCookies() async {
    final manager = WebViewCookieManager().platform;
    final cookies = <String, String>{};
    for (final url in _cookieUrls) {
      final list = await manager.getCookies(Uri.parse(url));
      for (final cookie in list) {
        cookies[cookie.name] = cookie.value;
      }
    }
    return cookies;
  }

  @override
  Widget build(BuildContext context) {
    final theme = MiuixTheme.of(context);
    return PopScope(
      // 校验中不允许退出，避免半截会话被写进本机。
      canPop: !_finishing,
      child: MiuixScaffold(
        containerColor: theme.colors.background,
        content: (padding) => Padding(
          padding: EdgeInsets.only(top: padding.top),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(theme, padding),
              if (_error != null) _buildError(theme),
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: _pageError == null
                          ? WebViewWidget(controller: _controller)
                          : _buildPageError(theme),
                    ),
                    if (_loading || _finishing)
                      Positioned.fill(child: _buildOverlay(theme)),
                    if (_finishing) Positioned.fill(child: _buildProgress(theme)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(MiuixThemeData theme, EdgeInsets padding) {
    return Padding(
      padding: EdgeInsets.fromLTRB(8, 4, 16, 8),
      child: Row(
        children: [
          MiuixIconButton(
            onPressed: _finishing ? null : () => Navigator.of(context).pop(),
            minWidth: 40,
            minHeight: 40,
            child: const MiuixIcon(icon: Icons.arrow_back_ios_new_rounded, size: 18),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MiuixText(
                  '手机号验证码登录',
                  style: theme.textStyles.body1.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                MiuixText(
                  '在下方页面接收短信验证码，登录成功后自动返回',
                  style: theme.textStyles.footnote2,
                  color: theme.colors.onSurfaceVariantSummary,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(MiuixThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: MiuixSurface(
        cornerRadius: 10,
        color: theme.colors.errorContainer,
        contentColor: theme.colors.onErrorContainer,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              MiuixIcon(
                icon: Icons.error_outline_rounded,
                size: 16,
                tint: theme.colors.onErrorContainer,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: MiuixText(
                  _error!,
                  style: theme.textStyles.footnote2.copyWith(height: 1.4),
                  color: theme.colors.onErrorContainer,
                ),
              ),
              const SizedBox(width: 8),
              MiuixTextButton(
                '重试',
                onPressed: _finishing ? null : _restart,
                minWidth: 48,
                minHeight: 32,
                insideMargin: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPageError(MiuixThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MiuixIcon(
              icon: Icons.wifi_off_rounded,
              size: 28,
              tint: theme.colors.onSurfaceVariantSummary,
            ),
            const SizedBox(height: 10),
            MiuixText(
              '页面加载失败：${_pageError ?? ''}',
              style: theme.textStyles.footnote2.copyWith(height: 1.5),
              color: theme.colors.onSurfaceVariantSummary,
            ),
            const SizedBox(height: 12),
            MiuixButton(
              onPressed: _restart,
              minHeight: 36,
              child: const MiuixText('重新加载'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverlay(MiuixThemeData theme) {
    return IgnorePointer(
      child: ColoredBox(
        color: theme.colors.background.withValues(alpha: 0.55),
        child: const Center(
          child: MiuixCircularProgressIndicator(size: 20, strokeWidth: 2.2),
        ),
      ),
    );
  }

  Widget _buildProgress(MiuixThemeData theme) {
    return ColoredBox(
      color: theme.colors.background.withValues(alpha: 0.75),
      child: Center(
        child: MiuixSurface(
          cornerRadius: 14,
          color: theme.colors.surface,
          contentColor: theme.colors.onSurface,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MiuixCircularProgressIndicator(
                  size: 20,
                  strokeWidth: 2.2,
                ),
                const SizedBox(height: 10),
                MiuixText(
                  '正在校验登录状态…',
                  style: theme.textStyles.footnote2,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _restart() {
    setState(() {
      _error = null;
      _pageError = null;
      _finishing = false;
      _loading = true;
    });
    _controller.loadRequest(WebLoginScreen.loginUri);
  }
}
