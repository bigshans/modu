import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// 添加 / 编辑订阅共用的文件夹选择区：
/// 标题行放「新建文件夹」「AI 建议」，下面一排文件夹 chips，AI 新分类建议单独用一条提示卡。
class FolderPicker extends StatelessWidget {
  const FolderPicker({
    super.key,
    required this.folders,
    required this.selected,
    required this.onSelected,
    required this.onNewFolder,
    this.onAiSuggest,
    this.aiBusy = false,
    this.aiHint,
    this.aiSuggestedFolder,
    this.onAcceptAiSuggestedFolder,
    this.aiNewFolder,
    this.onAcceptAiNewFolder,
    this.enabled = true,
    this.label = '文件夹',
  });

  final List<String> folders;
  final String? selected;
  final ValueChanged<String?> onSelected;
  final VoidCallback? onNewFolder;
  final VoidCallback? onAiSuggest;
  final bool aiBusy;
  final String? aiHint;

  /// AI 从已有文件夹里选出的建议：显示「AI 建议分类」，点「选择」才生效
  final String? aiSuggestedFolder;
  final VoidCallback? onAcceptAiSuggestedFolder;

  /// AI 提议的新分类：显示「AI 建议新建分类」，点「新增」才创建
  final String? aiNewFolder;
  final VoidCallback? onAcceptAiNewFolder;
  final bool enabled;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.folder_outlined, size: 14, color: p.muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.muted),
              ),
            ),
            _HeaderAction(
              p: p,
              icon: Icons.create_new_folder_outlined,
              label: '新建',
              onTap: enabled ? onNewFolder : null,
            ),
            if (onAiSuggest != null)
              _HeaderAction(
                p: p,
                icon: Icons.auto_awesome_rounded,
                label: aiBusy ? '建议中…' : 'AI 建议',
                accent: true,
                busy: aiBusy,
                onTap: enabled && !aiBusy ? onAiSuggest : null,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _FolderChip(
              p: p,
              label: '未分类',
              selected: selected == null,
              onTap: enabled ? () => onSelected(null) : null,
            ),
            for (final name in folders)
              _FolderChip(
                p: p,
                label: name,
                selected: selected == name,
                onTap: enabled ? () => onSelected(name) : null,
              ),
          ],
        ),
        if (aiSuggestedFolder != null || aiNewFolder != null) ...[
          const SizedBox(height: 8),
          _AiSuggestionCard(
            p: p,
            select: aiSuggestedFolder,
            newFolder: aiNewFolder,
            onSelect: enabled ? onAcceptAiSuggestedFolder : null,
            onNew: enabled ? onAcceptAiNewFolder : null,
          ),
        ],
        if (aiHint != null && aiHint!.trim().isNotEmpty) ...[
          const SizedBox(height: 7),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.info_outline_rounded, size: 13, color: p.muted),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  aiHint!,
                  style: TextStyle(fontSize: 11.5, height: 1.5, color: p.muted),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _AiSuggestionCard extends StatelessWidget {
  const _AiSuggestionCard({
    required this.p,
    this.select,
    this.newFolder,
    this.onSelect,
    this.onNew,
  });

  final AppPalette p;
  final String? select;
  final String? newFolder;
  final VoidCallback? onSelect;
  final VoidCallback? onNew;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 14, color: p.accent),
              const SizedBox(width: 6),
              Text(
                'AI 分类建议',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: p.accent,
                ),
              ),
            ],
          ),
          if (select case final name?)
            _Row(
              p: p,
              icon: Icons.folder_outlined,
              text: '选择分类「$name」',
              actionLabel: '选择',
              onTap: onSelect,
            ),
          if (newFolder case final name?)
            _Row(
              p: p,
              icon: Icons.create_new_folder_outlined,
              text: '新建分类「$name」',
              actionLabel: '新增',
              onTap: onNew,
            ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.p,
    required this.icon,
    required this.text,
    required this.actionLabel,
    this.onTap,
  });

  final AppPalette p;
  final IconData icon;
  final String text;
  final String actionLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(icon, size: 14, color: p.muted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, height: 1.4, color: p.text),
            ),
          ),
          TextButton(
            onPressed: onTap,
            style: TextButton.styleFrom(
              foregroundColor: p.accent,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 26),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: const TextStyle(fontSize: 12),
            ),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    required this.p,
    required this.icon,
    required this.label,
    this.onTap,
    this.accent = false,
    this.busy = false,
  });

  final AppPalette p;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool accent;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: accent ? p.accent : p.muted,
        disabledForegroundColor: p.muted.withValues(alpha: 0.5),
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 12),
      ),
      icon: busy
          ? const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.6),
            )
          : Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 12)),
    );
  }
}

class _FolderChip extends StatelessWidget {
  const _FolderChip({
    required this.p,
    required this.label,
    required this.selected,
    this.onTap,
  });

  final AppPalette p;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      side: BorderSide(
        color: selected ? p.accent.withValues(alpha: 0.55) : p.border,
        width: 1,
      ),
      backgroundColor: p.surface,
      selectedColor: p.accent.withValues(alpha: 0.12),
      labelStyle: TextStyle(
        fontSize: 12,
        color: selected ? p.accent : p.text,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
      ),
      onSelected: onTap == null ? null : (_) => onTap!(),
    );
  }
}
