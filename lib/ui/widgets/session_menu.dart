/// 会话卡片的浮动操作菜单（长按 / 桌面右键 / 头像信息卡「更多」入口）。
///
/// [showSessionMenu] 用 `showMenu` + 指针位置换算的 `RelativeRect` 弹出真正
/// 的浮动菜单（替代原底部弹窗），保留原有全部操作并新增「移除会话」：
/// 好友会话 = 上线通知 / 置顶 / 免打扰 / 备注 / 移除会话 / 删除好友，
/// 群会话 = 置顶 / 免打扰 / 移除会话。
///
/// 移除会话由调用方通过 [onRemoved] 落库 / 刷新（本文件不持有会话列表状态）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/messages.dart';
import '../../core/models/nickname.dart' show plainNickname;
import '../../core/storage/settings_store.dart';
import '../../state/providers.dart';
import 'friend_tag_dialog.dart' show showFriendTagDialog;
import '../theme/app_tokens.dart';

import 'app_l10n.dart' show l10nOf;

/// 会话菜单操作项。
enum _SessionMenuAction {
  notify,
  pin,
  mute,
  pat,
  tag,
  note,
  remove,
  deleteFriend,
}

/// 在 [globalPosition]（长按 / 右键的指针全局坐标）弹出会话浮动菜单。
///
/// [onRemoved] 在用户选择「移除会话」后回调（由会话列表把该会话加入本地
/// 隐藏集合），其余操作就地完成。
Future<void> showSessionMenu(
  BuildContext context,
  WidgetRef ref, {
  required ChatSession session,
  required Offset globalPosition,
  VoidCallback? onRemoved,
}) async {
  final type = session.type;
  final uin = session.id;
  final isFriend = type == ChatSessionType.friend;
  // 锚点 / 主题在异步读取设置前先取好：await 之后只剩 showMenu 一处使用
  // context（由 context.mounted 守住），避免跨异步间隙继续解引用 context。
  final overlay = Overlay.of(context).context.findRenderObject();
  final overlaySize = overlay is RenderBox
      ? overlay.size
      : MediaQuery.sizeOf(context);
  final position = RelativeRect.fromRect(
    Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
    Offset.zero & overlaySize,
  );
  final theme = Theme.of(context);
  final errorColor = theme.colorScheme.error;

  final settings = ref.read(settingsProvider);
  final prefsNotify = ref.read(sessionPrefsProvider);
  final owner = ref.read(myUinProvider);
  final sessionKey2 = SettingsKeys.sessionKey(type.name, uin);
  // 偏好以 [sessionPrefsProvider] 为准（列表排序/通知闸门读同一份快照），
  // 设置层只用于本次读取最新持久值（避免 provider 尚未加载完时显示旧态）。
  final pinned =
      prefsNotify.isPinned(sessionKey2) ||
      await settings.isPinned(sessionKey2, ownerUin: owner);
  final muted =
      prefsNotify.isMuted(sessionKey2) ||
      await settings.isMuted(sessionKey2, ownerUin: owner);
  final notifyOn = isFriend ? await settings.friendOnlineNotify(uin) : false;
  if (!context.mounted) return;

  final action = await showMenu<_SessionMenuAction>(
    context: context,
    position: position,
    items: [
      // 上线通知（仅好友）
      if (isFriend)
        _menuItem(
          _SessionMenuAction.notify,
          notifyOn ? Icons.notifications_active : Icons.notifications_none,
          notifyOn ? l10nOf(context)?.sessionMenuCancelOnlineNotification ?? '取消上线通知' : l10nOf(context)?.friendsOnlineNotifications ?? '上线通知',
          color: notifyOn ? theme.colorScheme.primary : null,
        ),
      // 置顶
      _menuItem(
        _SessionMenuAction.pin,
        pinned ? Icons.push_pin : Icons.push_pin_outlined,
        pinned ? l10nOf(context)?.commonUnpin ?? '取消置顶' : l10nOf(context)?.commonPin ?? '置顶',
        color: pinned ? theme.colorScheme.primary : null,
      ),
      // 免打扰
      _menuItem(
        _SessionMenuAction.mute,
        muted ? Icons.notifications_off : Icons.notifications_outlined,
        muted ? l10nOf(context)?.sessionMenuCancelDoDisturb ?? '取消免打扰' : l10nOf(context)?.sessionMenuDoDisturb ?? '免打扰',
        color: muted ? theme.colorScheme.error : null,
      ),
      // 以下仅好友会话
      if (isFriend) ...[
        const PopupMenuDivider(),
        _menuItem(_SessionMenuAction.pat, Icons.touch_app_outlined, l10nOf(context)?.sessionMenuNudge ?? '拍一拍'),
        _menuItem(_SessionMenuAction.tag, Icons.label_outline, l10nOf(context)?.friendFilterTags ?? '标签'),
        _menuItem(_SessionMenuAction.note, Icons.edit_note, l10nOf(context)?.sessionMenuNote ?? '备注'),
      ],
      // 「移除会话」只在宿主能真的把它从列表里撤掉时才有意义
      //（好友页是按好友维度列人，不是会话列表 → 不传 onRemoved）。
      if (onRemoved != null) ...[
        const PopupMenuDivider(),
        _menuItem(_SessionMenuAction.remove, Icons.delete_outline, l10nOf(context)?.sessionMenuRemoveConversation ?? '移除会话'),
      ],
      if (isFriend)
        _menuItem(
          _SessionMenuAction.deleteFriend,
          Icons.person_remove_outlined,
          l10nOf(context)?.sessionMenuDeleteFriend ?? '删除好友',
          color: errorColor,
        ),
    ],
  );
  if (action == null || !context.mounted) return;

  switch (action) {
    case _SessionMenuAction.notify:
      await settings.setFriendOnlineNotify(uin, !notifyOn);
      if (context.mounted) {
        _toast(context, notifyOn ? l10nOf(context)?.sessionMenuOnlineNotificationOff ?? '已关闭上线通知' : l10nOf(context)?.sessionMenuOnlineNotification ?? '已开启上线通知');
      }
    case _SessionMenuAction.pin:
      await ref
          .read(sessionPrefsProvider.notifier)
          .setPinned(sessionKey2, !pinned);
      if (context.mounted) {
        _toast(context, pinned ? l10nOf(context)?.commonUnpinned ?? '已取消置顶' : l10nOf(context)?.commonPinned ?? '已置顶');
      }
    case _SessionMenuAction.mute:
      await ref
          .read(sessionPrefsProvider.notifier)
          .setMuted(sessionKey2, !muted);
      if (context.mounted) {
        _toast(context, muted ? l10nOf(context)?.sessionMenuDoDisturbOff ?? '已取消免打扰' : l10nOf(context)?.sessionMenuDoDisturb2 ?? '已开启免打扰');
      }
    case _SessionMenuAction.pat:
      var ok = false;
      try {
        ok = await ref.read(chatServiceProvider).patFriend(uin);
      } catch (_) {
        ok = false;
      }
      if (context.mounted) _toast(context, ok ? l10nOf(context)?.sessionMenuNudged ?? '已拍一拍' : l10nOf(context)?.sessionMenuFailedNudge ?? '拍一拍失败');
    case _SessionMenuAction.tag:
      await showFriendTagDialog(context, ref, uins: [uin]);
    case _SessionMenuAction.note:
      await _editFriendNote(context, ref, uin);
    case _SessionMenuAction.remove:
      onRemoved?.call();
    case _SessionMenuAction.deleteFriend:
      await _confirmRemoveFriend(context, ref, uin: uin, name: session.name);
  }
}

/// 菜单项：图标 + 文案，[color] 用于状态激活 / 危险项（如删除好友）。
PopupMenuItem<_SessionMenuAction> _menuItem(
  _SessionMenuAction action,
  IconData icon,
  String label, {
  Color? color,
}) {
  return PopupMenuItem<_SessionMenuAction>(
    value: action,
    child: Row(
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: AppSpacing.md),
        Text(label, style: TextStyle(color: color)),
      ],
    ),
  );
}

/// 轻提示。
void _toast(BuildContext context, String message) {
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));
}

/// 备注编辑对话框：预填当前备注，确认后写入本地设置与偏好 provider。
Future<void> _editFriendNote(
  BuildContext context,
  WidgetRef ref,
  int uin,
) async {
  final settings = ref.read(settingsProvider);
  final owner = ref.read(myUinProvider);
  final current = await settings.friendNote(uin, ownerUin: owner);
  if (!context.mounted) return;
  final ctrl = TextEditingController(text: current ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10nOf(context)?.sessionMenuNote ?? '备注'),
      content: TextField(
        controller: ctrl,
        maxLength: 20,
        autofocus: true,
        decoration: InputDecoration(
          labelText: l10nOf(context)?.sessionMenuNoteName ?? '备注名',
          hintText: l10nOf(context)?.sessionMenuEnterNoteNameLeave ?? '输入备注名，留空则清除',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(l10nOf(context)?.commonCancel ?? '取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(l10nOf(context)?.commonConfirm ?? '确定'),
        ),
      ],
    ),
  );
  if (ok == true) {
    // provider 负责账号隔离写入 + 刷新显示名（会话列表/聊天标题立即生效）。
    await ref
        .read(sessionPrefsProvider.notifier)
        .setNote(uin, ctrl.text);
    if (context.mounted) {
      _toast(context, l10nOf(context)?.sessionMenuNoteSaved ?? '备注已保存');
    }
  }
  ctrl.dispose();
}

/// 删除好友确认框；确认后调用 `buddysvr.buddy_rm`。
Future<void> _confirmRemoveFriend(
  BuildContext context,
  WidgetRef ref, {
  required int uin,
  required String name,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return AlertDialog(
        title: Text(l10nOf(context)?.sessionMenuDeleteFriend ?? '删除好友'),
        content: Text(l10nOf(context)?.sessionMenuDeleteFriend2(plainNickname(name)) ?? '确定删除好友「${plainNickname(name)}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10nOf(context)?.commonCancel ?? '取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10nOf(context)?.actionDelete ?? '删除'),
          ),
        ],
      );
    },
  );
  if (ok != true || !context.mounted) return;
  final removed = await ref.read(chatServiceProvider).removeFriend(uin);
  if (context.mounted) {
    _toast(context, removed ? l10nOf(context)?.sessionMenuFriendDeleted ?? '已删除好友' : l10nOf(context)?.dynamicsDetailDeleteFailed ?? '删除失败');
  }
}
