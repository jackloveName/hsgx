import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

class AgreementWebView extends StatefulWidget {
  const AgreementWebView({
    super.key,
    required this.url,
    required this.onMessage,
    this.onExternalUrl,
  });

  final String url;
  final ValueChanged<Object?> onMessage;
  final ValueChanged<String>? onExternalUrl;

  @override
  State<AgreementWebView> createState() => _AgreementWebViewState();
}

class _AgreementWebViewState extends State<AgreementWebView> {
  static const _channelName = 'UniAppBridge';
  static const _bridgeScript = r'''
(function () {
  function send(value) {
    try {
      if (window.UniAppBridge) {
        window.UniAppBridge.postMessage(JSON.stringify({
          __uniapp_bridge__: true,
          data: value
        }));
      }
    } catch (_) {}
  }
  function install() {
    var uni = window.uni || {};
    uni.postMessage = function (message) { send(message); };
    uni.getEnv = function (callback) {
      if (typeof callback === 'function') {
        callback({
          plus: true,
          app: true,
          appPlus: true,
          nvue: false,
          miniProgram: false,
          h5: false
        });
      }
    };
    window.uni = uni;
    setTimeout(function () {
      document.dispatchEvent(new Event('plusready'));
      document.dispatchEvent(new Event('UniAppJSBridgeReady'));
    }, 0);
  }
  if (!window.__HSGX_UNI_MESSAGE_LISTENER__) {
    window.__HSGX_UNI_MESSAGE_LISTENER__ = true;
    window.addEventListener('message', function (event) {
      if (event && event.data) send(event.data);
    }, false);
  }
  install();
  document.addEventListener('DOMContentLoaded', install);
})();
''';

  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController(onPermissionRequest: _handlePermission)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..addJavaScriptChannel(
        _channelName,
        onMessageReceived: (message) => widget.onMessage(message.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => _injectBridge(),
          onPageFinished: (_) => _injectBridge(),
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null) return NavigationDecision.prevent;
            if (uri.scheme == 'http' || uri.scheme == 'https') {
              final external = widget.onExternalUrl;
              if (external != null &&
                  RegExp(
                    r'apps\.apple\.com|open_external=true|\.(?:apk|plist)(?:$|[?#])',
                    caseSensitive: false,
                  ).hasMatch(request.url)) {
                external(request.url);
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            }
            if (request.isMainFrame && uri.hasScheme) {
              widget.onExternalUrl?.call(request.url);
            }
            return NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
    _configureFileSelector();
  }

  Future<void> _configureFileSelector() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final platform = _controller.platform;
    if (platform is! AndroidWebViewController) return;
    await platform.setOnShowFileSelector(_selectImage);
  }

  Future<List<String>> _selectImage(FileSelectorParams params) async {
    if (!mounted || params.mode == FileSelectorMode.save) {
      return const <String>[];
    }

    final source = params.isCaptureEnabled
        ? ImageSource.camera
        : await showModalBottomSheet<ImageSource>(
            context: context,
            showDragHandle: true,
            builder: (sheetContext) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.photo_camera_outlined),
                    title: const Text('拍照'),
                    onTap: () =>
                        Navigator.pop(sheetContext, ImageSource.camera),
                  ),
                  ListTile(
                    leading: const Icon(Icons.photo_library_outlined),
                    title: const Text('从相册选择'),
                    onTap: () =>
                        Navigator.pop(sheetContext, ImageSource.gallery),
                  ),
                ],
              ),
            ),
          );
    if (source == null || !mounted) return const <String>[];

    try {
      final image = await ImagePicker().pickImage(
        source: source,
        requestFullMetadata: false,
      );
      if (image == null || image.path.isEmpty) return const <String>[];
      return <String>[Uri.file(image.path).toString()];
    } on PlatformException catch (error) {
      if (source == ImageSource.camera && error.code.contains('camera')) {
        _showPermissionHint(const <String>['相机'], permanentlyDenied: true);
      } else {
        _showError('无法读取图片，请重试');
      }
      return const <String>[];
    } on Object {
      _showError('无法读取图片，请重试');
      return const <String>[];
    }
  }

  Future<void> _injectBridge() async {
    try {
      await _controller.runJavaScript(_bridgeScript);
    } on Object {
      // The page may still be starting or leaving; the load callbacks retry.
    }
  }

  Future<void> _handlePermission(WebViewPermissionRequest request) async {
    final permissions = <Permission>{
      if (request.types.contains(WebViewPermissionResourceType.camera))
        Permission.camera,
      if (request.types.contains(WebViewPermissionResourceType.microphone))
        Permission.microphone,
    };
    if (permissions.isEmpty) {
      await request.grant();
      return;
    }
    final result = await permissions.toList().request();
    if (result.values.every((status) => status.isGranted)) {
      await request.grant();
    } else {
      await request.deny();
      if (!mounted) return;
      final deniedNames = <String>[
        if (result[Permission.camera]?.isGranted == false) '相机',
        if (result[Permission.microphone]?.isGranted == false) '麦克风',
      ];
      _showPermissionHint(
        deniedNames,
        permanentlyDenied: result.values.any(
          (status) => status.isPermanentlyDenied || status.isRestricted,
        ),
      );
    }
  }

  void _showPermissionHint(
    List<String> names, {
    required bool permanentlyDenied,
  }) {
    if (!mounted || names.isEmpty) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('${names.join('、')}权限未开启，请允许后重试'),
          action: permanentlyDenied
              ? SnackBarAction(label: '去设置', onPressed: openAppSettings)
              : null,
        ),
      );
  }

  void _showError(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return WebViewWidget(controller: _controller);
  }
}
