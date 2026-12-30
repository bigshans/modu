import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../data/models.dart';
import '../state/providers.dart';
import 'motion.dart';

/// 新建 / 重命名文件夹的输入弹窗。返回去掉首尾空格的名字；取消或空名返回 null。
Future<String?> promptFolderName(BuildContext context, {String? renameFrom}) {
  return showFDialog<String>(
    context: context,
    useSafeArea: true,
    builder: (context, style, animation) =>
        _FolderNameDialog(renameFrom: renameFrom, animation: animation),
  );
}

class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog({this.renameFrom, this.animation});

  final String? renameFrom;
  final Animation<double>? animation;

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  // 弹窗自己持有控制器：pop 之后还有退场动画，外面提前 dispose 会炸
  late final _ctrl = TextEditingController(text: widget.renameFrom ?? '');

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _ctrl.text.trim();
    if (value.isEmpty) return;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return FDialog(
      animation: widget.animation,
      constraints: const BoxConstraints(minWidth: 320, maxWidth: 380),
      builder: (context, style) {
        final content = Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.renameFrom == null ? '新建文件夹' : '重命名文件夹',
                style: style.titleTextStyle,
              ),
              const SizedBox(height: 12),
              FTextField(
                control: FTextFieldControl.managed(controller: _ctrl),
                hint: '例如：科技、设计、每日必读',
                autofocus: true,
                onSubmit: (_) => _submit(),
              ),
              const SizedBox(height: 18),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 8,
                children: [
                  FButton(
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.sm,
                    onPress: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  FButton(
                    size: FButtonSizeVariant.sm,
                    onPress: _submit,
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

/// 建一个文件夹：空文件夹也立刻落库，不用等有订阅才出现。
/// [moveFeed] 给了就顺手把那一条移进去（侧栏「放到…」用）。
void createFolder(WidgetRef ref, String name, {Feed? moveFeed}) {
  final db = ref.read(dbProvider);
  db.createFolder(name);
  if (moveFeed != null) db.setFeedFolder(moveFeed.id, name);
  _refresh(ref);
}

/// 重命名文件夹，订阅跟着走；正选着这个文件夹的话选中项也换过去。
void renameFolder(WidgetRef ref, String from, String to) {
  ref.read(dbProvider).renameFolder(from, to);
  final sel = ref.read(selectionProvider);
  if (sel.folder == from) ref.read(selectionProvider.notifier).selectFolder(to);
  _refresh(ref);
}

/// 把 [dragged] 文件夹挪到 [target] 前面/后面，落库后刷新列表。
void moveFolder(
  WidgetRef ref,
  String dragged,
  String target, {
  bool after = false,
}) {
  if (dragged == target) return;
  final db = ref.read(dbProvider);
  final names = db.folderNames().toList();
  if (!names.contains(dragged) || !names.contains(target)) return;
  names.remove(dragged);
  var at = names.indexOf(target);
  if (at < 0) return;
  if (after) at++;
  names.insert(at, dragged);
  db.reorderFolders(names);
  _refresh(ref);
}

void _refresh(WidgetRef ref) {
  ref.read(feedsProvider.notifier).reload();
  ref.invalidate(articlesProvider);
}
