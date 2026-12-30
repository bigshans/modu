import 'package:material_ui/material_ui.dart';

import '../services/rsshub.dart';
import '../theme.dart';
import 'motion.dart';

/// RSSHub 路由预览 + 实例选择。
///
/// 新增和编辑共用：只要输入/订阅是 RSSHub，就把「是什么路由、发到哪个实例」
/// 明明白白摆在输入框下面，不用翻「更多设置」才能选实例。
class RssHubRoutePanel extends StatelessWidget {
  const RssHubRoutePanel({
    super.key,
    required this.route,
    required this.base,
    required this.instances,
    required this.onBaseChanged,
    this.enabled = true,
  });

  final String route;
  final String? base;
  final List<String> instances;
  final ValueChanged<String> onBaseChanged;
  final bool enabled;

  static String _label(String base) {
    final uri = Uri.tryParse(base);
    if (uri == null || uri.host.isEmpty) return base;
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.host}$port$path';
  }

  Future<void> _pick(BuildContext context, List<String> choices, String? selected) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => _InstancePickerDialog(instances: choices, selected: selected),
    );
    if (picked != null) onBaseChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final choices = <String>[...instances];
    if (base != null && base!.isNotEmpty && !choices.contains(base)) {
      choices.insert(0, base!);
    }
    final selected = base != null && choices.contains(base)
        ? base
        : (choices.isEmpty ? null : choices.first);

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: p.surfaceAlt.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border.withValues(alpha: 0.8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.hub_outlined, size: 14, color: p.accent),
              const SizedBox(width: 6),
              Text(
                'RSSHub 路由',
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  route,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: p.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Row(
            children: [
              Text(
                '实例',
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
              const SizedBox(width: 8),
              if (selected == null)
                Expanded(
                  child: Text(
                    '还没有可用实例，请先去 设置 → RSSHub',
                    style: TextStyle(fontSize: 11.5, color: p.accent),
                  ),
                )
              else
                Flexible(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: enabled ? () => _pick(context, choices, selected) : null,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
                      decoration: BoxDecoration(
                        color: p.accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: p.accent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              _label(selected),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: p.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            Icons.expand_more_rounded,
                            size: 14,
                            color: p.accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (selected != null) ...[
            const SizedBox(height: 4),
            Text(
              RssHub.join(selected, route),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: p.muted),
            ),
          ],
        ],
      ),
    );
  }
}

class _InstancePickerDialog extends StatelessWidget {
  const _InstancePickerDialog({
    required this.instances,
    required this.selected,
  });

  final List<String> instances;
  final String? selected;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 420,
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
              child: Text(
                '选择 RSSHub 实例',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: instances.length,
                itemBuilder: (context, i) {
                  final base = instances[i];
                  final active = base == selected;
                  return InkWell(
                    onTap: () => Navigator.pop(context, base),
                    child: AnimatedContainer(
                      duration: Motion.hover,
                      curve: Motion.colorEase,
                      color: active
                          ? p.accent.withValues(alpha: 0.08)
                          : Colors.transparent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          AnimatedSwitcher(
                            duration: Motion.hover,
                            switchInCurve: Motion.ease,
                            switchOutCurve: Motion.ease,
                            child: Icon(
                              active
                                  ? Icons.check_circle_rounded
                                  : Icons.circle_outlined,
                              key: ValueKey(active),
                              size: 16,
                              color: active ? p.accent : p.muted,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: AnimatedDefaultTextStyle(
                              duration: Motion.hover,
                              curve: Motion.colorEase,
                              style: TextStyle(
                                fontSize: 13,
                                color: active ? p.accent : p.text,
                                fontWeight: active
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                              child: Text(
                                RssHubRoutePanel._label(base),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
