import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show showDatePicker;
import 'package:forui/forui.dart';

import '../state/providers.dart';
import '../theme.dart';
import 'motion.dart';

/// 打开日期筛选弹窗。
///
/// 弹窗里改的只是一份草稿：点「确定」才写进 [dateFilterProvider] 并过滤列表，
/// 点「取消」原样丢弃。
Future<void> showDateFilterDialog(BuildContext context) {
  return showFDialog<void>(
    context: context,
    useSafeArea: true,
    builder: (context, style, animation) => DateFilterDialog(animation: animation),
  );
}

enum _Preset { today, yesterday, last7 }

DateFilter _presetFilter(_Preset preset, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  return switch (preset) {
    _Preset.today => DateFilter(from: today, to: today),
    _Preset.yesterday => DateFilter(
      from: DateTime(today.year, today.month, today.day - 1),
      to: DateTime(today.year, today.month, today.day - 1),
    ),
    _Preset.last7 => DateFilter(
      from: DateTime(today.year, today.month, today.day - 6),
      to: today,
    ),
  };
}

class DateFilterDialog extends ConsumerStatefulWidget {
  const DateFilterDialog({super.key, this.animation});

  /// Forui 弹窗的入场/退场动画，由 [showFDialog] 传入。
  final Animation<double>? animation;

  @override
  ConsumerState<DateFilterDialog> createState() => _DateFilterDialogState();
}

class _DateFilterDialogState extends ConsumerState<DateFilterDialog> {
  /// 弹窗里正在编辑的草稿，点「确定」前不会影响列表
  late DateFilter _draft = ref.read(dateFilterProvider);

  /// 手机上用系统/原生风格的日期选择器；Forui 的日历弹层在小屏上格子太窄，
  /// 中文日期（如 30日）会换行、布局错乱。
  Future<void> _pickMobileDate({required bool isFrom}) async {
    final now = DateTime.now();
    final initial =
        (isFrom ? _draft.from : _draft.to) ?? _draft.from ?? _draft.to ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1990),
      lastDate: DateTime(2100),
      helpText: isFrom ? '选择开始日期' : '选择结束日期',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _draft = isFrom
          ? DateFilter(from: picked, to: _draft.to)
          : DateFilter(from: _draft.from, to: picked);
    });
  }

  void _apply() {
    ref
        .read(dateFilterProvider.notifier)
        .setRange(from: _draft.from, to: _draft.to);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final presets = <({String id, String label, DateFilter filter})>[
      for (final e in const {
        _Preset.today: '今天',
        _Preset.yesterday: '昨天',
        _Preset.last7: '近 7 天',
      }.entries)
        (id: e.key.name, label: e.value, filter: _presetFilter(e.key, now)),
    ];

    final narrow = MediaQuery.sizeOf(context).width < 600;
    return FDialog(
      animation: widget.animation,
      constraints: BoxConstraints(
        minWidth: narrow ? 0 : 420,
        maxWidth: 440,
      ),
      builder: (context, style) {
        final content = Padding(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('按日期筛选', style: style.titleTextStyle),
            const SizedBox(height: 8),
            Text(
              '按文章发布时间筛选列表。开始和结束日期都选就是区间，'
              '只选一个也可以；没有发布时间的文章按入库时间算。'
              '选好后点「确定」生效。',
              style: style.bodyTextStyle.copyWith(fontSize: 12, height: 1.6),
            ),
            const SizedBox(height: 16),
            _PresetSegmented(
              selectedIndex: presets.indexWhere(
                (preset) => _draft == preset.filter,
              ),
              children: [
                for (final preset in presets)
                  _PresetSegment(
                    key: ValueKey('date-filter-preset-${preset.id}'),
                    label: preset.label,
                    selected: _draft == preset.filter,
                    onTap: () => setState(() => _draft = preset.filter),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            if (narrow) ...[
              _MobileDateField(
                key: const ValueKey('date-filter-from'),
                label: '开始日期',
                date: _draft.from,
                onTap: () => _pickMobileDate(isFrom: true),
                onClear: _draft.from == null
                    ? null
                    : () => setState(
                        () => _draft = DateFilter(to: _draft.to),
                      ),
              ),
              const SizedBox(height: 12),
              _MobileDateField(
                key: const ValueKey('date-filter-to'),
                label: '结束日期',
                date: _draft.to,
                onTap: () => _pickMobileDate(isFrom: false),
                onClear: _draft.to == null
                    ? null
                    : () => setState(
                        () => _draft = DateFilter(from: _draft.from),
                      ),
              ),
            ] else ...[
              FDateField.calendar(
                key: const ValueKey('date-filter-from'),
                label: const Text('开始日期'),
                clearable: true,
                selectionControl: FDateSelectionControl.liftedSingle(
                  value: _draft.from,
                  onChange: (d) => setState(
                    () => _draft = DateFilter(from: d, to: _draft.to),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FDateField.calendar(
                key: const ValueKey('date-filter-to'),
                label: const Text('结束日期'),
                clearable: true,
                selectionControl: FDateSelectionControl.liftedSingle(
                  value: _draft.to,
                  onChange: (d) => setState(
                    () => _draft = DateFilter(from: _draft.from, to: d),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                FButton(
                  key: const ValueKey('date-filter-dialog-clear'),
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.sm,
                  onPress: _draft.isActive
                      ? () => setState(() => _draft = DateFilter())
                      : null,
                  child: const Text('清除'),
                ),
                const SizedBox(width: 8),
                FButton(
                  key: const ValueKey('date-filter-dialog-cancel'),
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.sm,
                  onPress: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 8),
                FButton(
                  key: const ValueKey('date-filter-dialog-apply'),
                  size: FButtonSizeVariant.sm,
                  onPress: _apply,
                  child: const Text('确定'),
                ),
              ],
            ),
          ],
        ),
      );
        final animation = widget.animation;
        if (animation == null) return content;
        return AnimatedBuilder(
          animation: animation,
          child: content,
          builder: (context, child) => Transform.translate(
            // Magpie 弹窗：从下方 24px 处按阻尼弹簧升到位
            offset: Offset(
              0,
              24 * (1 - Motion.spring.transform(animation.value)),
            ),
            child: child,
          ),
        );
      },
    );
  }
}

/// 手机端日期选择行：外观对齐 Forui 输入框，点击后弹系统风格的日期选择器。
class _MobileDateField extends StatelessWidget {
  const _MobileDateField({
    super.key,
    required this.label,
    required this.date,
    required this.onTap,
    this.onClear,
  });

  final String label;
  final DateTime? date;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String _fmt(DateTime d) =>
      '${d.year}-${_two(d.month)}-${_two(d.day)}';

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final theme = context.theme;
    final d = date;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 1, bottom: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: p.text,
            ),
          ),
        ),
        Container(
          height: 44,
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        IconTheme(
                          data: IconThemeData(size: 17, color: p.muted),
                          child: theme.icons.calendar(context),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          d == null ? '选择日期' : _fmt(d),
                          style: TextStyle(
                            fontSize: 13.5,
                            color: d == null ? p.muted : p.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (onClear != null)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClear,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: IconTheme(
                      data: IconThemeData(size: 16, color: p.muted),
                      child: theme.icons.x(context),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 预设日期分段控件：灰底 track + 白色选中 pill，切换时用弹簧滑动。
class _PresetSegmented extends StatefulWidget {
  const _PresetSegmented({
    required this.selectedIndex,
    required this.children,
  });

  /// -1 表示当前是自定义/无日期，不显示选中 pill。
  final int selectedIndex;
  final List<Widget> children;

  @override
  State<_PresetSegmented> createState() => _PresetSegmentedState();
}

class _PresetSegmentedState extends State<_PresetSegmented>
    with SingleTickerProviderStateMixin {
  final _stackKey = GlobalKey();
  final _keys = <GlobalKey>[];
  late final AnimationController _ctrl;
  Rect? _from;
  Rect? _to;
  bool _visible = false;
  bool _animating = false;
  int? _pendingFrom;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: Motion.slideDuration)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _animating = false;
      });
  }

  @override
  void didUpdateWidget(covariant _PresetSegmented old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) {
      _pendingFrom = old.selectedIndex;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  GlobalKey _keyAt(int i) {
    while (_keys.length <= i) {
      _keys.add(GlobalKey());
    }
    return _keys[i];
  }

  Rect? _rectFor(int i) {
    if (i < 0 || i >= _keys.length) return null;
    final stackBox = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final box = _keys[i].currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null || !stackBox.attached) return null;
    if (box == null || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: stackBox);
    final raw = topLeft & box.size;
    // 分段高 36，选中 pill 缩进上下各 3
    return Rect.fromLTRB(raw.left, raw.top + 3, raw.right, raw.bottom - 3);
  }

  void _sync() {
    if (!mounted) return;
    final oldSelected = _pendingFrom;
    _pendingFrom = null;
    final next = widget.selectedIndex < 0
        ? null
        : _rectFor(widget.selectedIndex);
    if (next == null) {
      if (_visible) {
        _ctrl.stop();
        _visible = false;
        _animating = false;
        _from = null;
        _to = null;
        setState(() {});
      }
      return;
    }
    if (!_visible) {
      _from = next;
      _to = next;
      _visible = true;
      _animating = false;
      _ctrl.value = 1;
      setState(() {});
      return;
    }
    if (oldSelected != null &&
        oldSelected >= 0 &&
        oldSelected != widget.selectedIndex) {
      final current = (_animating && _from != null && _to != null)
          ? Rect.lerp(_from, _to, Motion.slideSpring.transform(_ctrl.value))!
          : (_to ?? next);
      _from = current;
      _to = next;
      _animating = true;
      _ctrl.forward(from: 0);
      setState(() {});
    } else if (_to != next) {
      // 布局变化：直接贴到新位置
      _from = next;
      _to = next;
      _animating = false;
      _ctrl.value = 1;
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    final shadowColor = Color(0xFF000000).withValues(
      alpha: p.brightness == Brightness.dark ? 0.28 : 0.06,
    );
    final from = _from;
    final to = _to;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Stack(
          key: _stackKey,
          clipBehavior: Clip.none,
          children: [
            if (_visible && from != null && to != null)
              AnimatedBuilder(
                animation: _ctrl,
                builder: (context, _) {
                  final t = Motion.slideSpring.transform(_ctrl.value);
                  final rect = Rect.lerp(from, to, t)!;
                  return Positioned(
                    left: rect.left,
                    top: rect.top,
                    width: rect.width,
                    height: rect.height,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: p.border.withValues(alpha: 0.85),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: shadowColor,
                              blurRadius: 2,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < widget.children.length; i++)
                  KeyedSubtree(key: _keyAt(i), child: widget.children[i]),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PresetSegment extends StatelessWidget {
  const _PresetSegment({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return SizedBox(
      height: 36,
      child: PressScale(
        scale: 0.96,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: FTappable(
            behavior: HitTestBehavior.opaque,
            onPress: onTap,
            style: FTappableStyle(motion: FTappableMotion.none),
            builder: (context, variants, child) {
              final hovered = variants.contains(FTappableVariant.hovered);
              final pressed = variants.contains(FTappableVariant.pressed);
              final overlay = pressed
                  ? p.accent.withValues(alpha: 0.07)
                  : hovered
                  ? p.accent.withValues(alpha: 0.045)
                  : const Color(0x00000000);
              return AnimatedContainer(
                duration: Motion.hover,
                curve: Motion.colorEase,
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: overlay,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: child,
              );
            },
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? p.text : p.muted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
