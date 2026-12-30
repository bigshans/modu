import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/adaptive_image.dart';
import '../services/image_saver.dart';
import '../services/image_url.dart';
import '../services/net.dart';
import '../theme.dart';
import 'app_menu.dart';
import 'motion.dart';
import 'notice.dart';

/// 图片统一走这里：带上浏览器 UA 和 Referer。
///
/// 很多站点的图床会校验 Referer（sspai 的 CDN 不带就是 403），
/// Flutter 默认的 Image.network 两样都没有，于是图全是空白。
class ArticleImage extends StatefulWidget {
  const ArticleImage({
    super.key,
    required this.url,
    this.referer,
    this.inline = false,
  });

  final String url;
  final String? referer;

  /// 正文段落里的行内图：不强行撑满宽度
  final bool inline;


  @override
  State<ArticleImage> createState() => _ArticleImageState();
}

class _ArticleImageState extends State<ArticleImage> {
  /// 移动网络下失败一次很常见，自动重试 1 次，之后交给用户点
  int _attempt = 0;
  bool _autoRetrying = false;

  String get _resolved => normalizeImageUrl(widget.url);

  Map<String, String> get _headers => {
    'User-Agent': kUserAgent,
    if (widget.referer != null && widget.referer!.isNotEmpty) 'Referer': widget.referer!,
  };

  void _retry({bool auto = false}) {
    if (!mounted) return;
    imageCache.evict(AdaptiveImage(_resolved, headers: _headers));
    setState(() {
      _attempt++;
      _autoRetrying = false;
    });
  }

  void _openViewer() {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.black.withValues(alpha: 0.9),
        transitionDuration: Motion.press,
        pageBuilder: (_, _, _) => _ImageViewer(
          image: AdaptiveImage(_resolved, headers: _headers),
          url: _resolved,
          referer: widget.referer,
        ),
        transitionsBuilder: (_, anim, _, child) => AnimatedBuilder(
          animation: anim,
          child: child,
          builder: (_, child) => Opacity(
            opacity: Motion.ease.transform(anim.value.clamp(0.0, 1.0)),
            child: child,
          ),
        ),
      ),
    );
  }

  /// 长按：保存图片 / 复制图片地址 / 在浏览器打开
  void _showMenu(Offset? at) {
    showMenuOrSheet(context, at, [
      MenuEntry(icon: Icons.download_rounded, label: '保存图片', onTap: _saveImage),
      MenuEntry(
        icon: Icons.link_rounded,
        label: '复制图片地址',
        onTap: _copyUrl,
      ),
      MenuEntry(
        icon: Icons.open_in_browser_rounded,
        label: '在浏览器打开',
        onTap: () => launchUrl(Uri.parse(_resolved), mode: LaunchMode.externalApplication),
      ),
    ], sheetTitle: '图片');
  }

  /// 复制图片地址：加载失败时唯一的出路，能贴到浏览器里看看/另存
  Future<void> _copyUrl() async {
    await Clipboard.setData(ClipboardData(text: _resolved));
    if (!mounted) return;
    showNotice(context, '图片地址已复制', duration: const Duration(seconds: 2));
  }

  Future<void> _saveImage() async {
    // 先把 messenger 拿出来：await 之后 context 可能已经失效
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final saved = await saveImageFromUrl(_resolved, referer: widget.referer);
      if (saved == null) return; // 用户取消
      if (!mounted) return;
      showNoticeFrom(messenger, saved.label, duration: const Duration(seconds: 3));
    } catch (e) {
      if (!mounted) return;
      showNoticeFrom(messenger, '保存失败：$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final url = _resolved;
    final inline = widget.inline;

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: GestureDetector(
        // 点开大图看细节；长按存图 / 去浏览器打开
        onTap: _openViewer,
        onLongPressStart: (d) => _showMenu(d.globalPosition),
        child: Image(
          key: ValueKey('$_attempt-$url'),
          image: AdaptiveImage(url, headers: _headers),
          width: inline ? null : double.infinity,
          fit: inline ? BoxFit.contain : BoxFit.fitWidth,
        frameBuilder: (ctx, child, frame, wasSync) {
          // 同步命中的缓存图直接显示，避免每次滚动回来都闪一下淡入
          if (wasSync) return child;
          // 占位 → 图片：240ms 淡入淡出，高度变化也跟着平滑，不跳变
          return AnimatedSize(
            duration: Motion.normal,
            curve: Motion.ease,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: Motion.normal,
              switchInCurve: Motion.ease,
              switchOutCurve: Motion.ease,
              child: frame != null
                  ? child
                  : Container(
                      key: const ValueKey('article-image-placeholder'),
                      height: 150,
                      alignment: Alignment.center,
                      color: p.surfaceAlt,
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: p.muted,
                        ),
                      ),
                    ),
            ),
          );
        },
        errorBuilder: (ctx, error, stack) {
          // 第一次失败先自动重试一次（移动网络常见抖动），再不行就交给用户
          if (_attempt == 0 && !_autoRetrying) {
            _autoRetrying = true;
            Future<void>.delayed(const Duration(milliseconds: 900), () {
              if (mounted && _autoRetrying) _retry(auto: true);
            });
          }
          return _FadeIn(
            child: GestureDetector(
              onTap: () => _retry(),
              onLongPressStart: (d) => _showMenu(d.globalPosition),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: p.surfaceAlt,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.image_not_supported_outlined, size: 15, color: p.muted),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _attempt == 0 ? '图片加载失败 · 正在重试…' : '图片加载失败 · 点击重试',
                            style: TextStyle(fontSize: 12, color: p.muted),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // 失败时把地址也亮出来：能选中复制，也能点一下整个拷走
                    Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            url,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.4,
                              color: p.muted.withValues(alpha: 0.85),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: _copyUrl,
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.copy_rounded, size: 13, color: p.muted),
                                const SizedBox(width: 4),
                                Text(
                                  '复制地址',
                                  style: TextStyle(fontSize: 11.5, color: p.muted),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
        ),
      ),
    );
  }
}

/// 出现时轻淡入（错误态 / 看图加载态用），只做一次，不随重建重播。
class _FadeIn extends StatelessWidget {
  const _FadeIn({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.normal,
      curve: Motion.ease,
      builder: (context, v, child) => Opacity(opacity: v, child: child),
      child: child,
    );
  }
}

/// 全屏看图：双指/滚轮缩放，双击放大，点一下关；右上角可以存图
class _ImageViewer extends StatefulWidget {
  const _ImageViewer({required this.image, required this.url, this.referer});

  final ImageProvider image;
  final String url;
  final String? referer;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _zoom = AnimationController(
    vsync: this,
    duration: Motion.row,
  );
  Animation<Matrix4>? _zoomTween;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(() {
      final tween = _zoomTween;
      if (tween != null) _transform.value = tween.value;
    });
  }

  @override
  void dispose() {
    _zoom.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _tweenTo(Matrix4 target) {
    _zoomTween = Matrix4Tween(begin: _transform.value, end: target).animate(
      CurvedAnimation(parent: _zoom, curve: Motion.easeOut),
    );
    _zoom.forward(from: 0);
  }

  void _toggleZoom(TapDownDetails detail) {
    if (_transform.value.getMaxScaleOnAxis() > 1.01) {
      _tweenTo(Matrix4.identity());
      return;
    }
    // 从点到的地方放大 2.5 倍
    const s = 2.5;
    final at = detail.localPosition;
    final m = Matrix4.identity()
      ..setEntry(0, 0, s)
      ..setEntry(1, 1, s)
      ..setEntry(0, 3, -at.dx * (s - 1))
      ..setEntry(1, 3, -at.dy * (s - 1));
    _tweenTo(m);
  }

  Future<void> _save() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final saved = await saveImageFromUrl(widget.url, referer: widget.referer);
      if (saved == null) return;
      if (!mounted) return;
      showNoticeFrom(messenger, saved.label, duration: const Duration(seconds: 3));
    } catch (e) {
      if (!mounted) return;
      showNoticeFrom(messenger, '保存失败：$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      color: Colors.transparent,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => Navigator.of(context).maybePop(),
              child: InteractiveViewer(
                transformationController: _transform,
                minScale: 1,
                maxScale: 5,
                child: GestureDetector(
                  onDoubleTapDown: _toggleZoom,
                  onDoubleTap: () {},
                  child: Center(
                    child: Image(
                      image: widget.image,
                      fit: BoxFit.contain,
                      frameBuilder: (ctx, child, frame, wasSync) {
                        if (wasSync) return child;
                        return AnimatedSwitcher(
                          duration: Motion.normal,
                          switchInCurve: Motion.ease,
                          switchOutCurve: Motion.ease,
                          child: frame != null
                              ? child
                              : const Center(
                                  key: ValueKey('image-viewer-loading'),
                                  child: SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              child: Row(
                children: [
                  IconButton(
                    tooltip: '保存图片',
                    onPressed: _save,
                    icon: const Icon(Icons.download_rounded, color: Colors.white70),
                  ),
                  IconButton(
                    tooltip: '在浏览器打开',
                    onPressed: () => launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.open_in_browser_rounded, color: Colors.white70),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white70),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
