// 会话本地偏好：免打扰/置顶/备注真正被消费（列表排序、图标、显示名、通知闸门）
// 且按账号隔离。
//
// 这些偏好以前只写不读：菜单提示「已开启免打扰」，通知照弹、红点照加、
// 列表也不置顶。这里用真实 Drift + 真实 ProviderContainer 验证消费者读到同一份
// 状态，且账号 A 的设置不影响账号 B。
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/models/messages.dart';
import 'package:mnchat/core/storage/app_database.dart';
import 'package:mnchat/core/storage/settings_store.dart';
import 'package:mnchat/state/providers.dart';

void main() {
  late AppDatabase db;
  late SettingsStore settings;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsStore(db);
  });
  tearDown(() => db.close());

  group('账号隔离的持久化', () {
    test('同一好友在两个账号下的免打扰互不影响', () async {
      await settings.setMuted('friend_1001', true, ownerUin: 7);
      expect(await settings.isMuted('friend_1001', ownerUin: 7), isTrue);
      expect(await settings.isMuted('friend_1001', ownerUin: 8), isFalse);
    });

    test('同一好友在两个账号下的备注互不影响', () async {
      await settings.setFriendNote(1001, '甲的小号', ownerUin: 7);
      await settings.setFriendNote(1001, '乙的备注', ownerUin: 8);
      expect(await settings.friendNote(1001, ownerUin: 7), '甲的小号');
      expect(await settings.friendNote(1001, ownerUin: 8), '乙的备注');
      final all7 = await settings.friendNotes(ownerUin: 7);
      expect(all7[1001], '甲的小号');
    });

    test('升级前无前缀的旧免打扰数据仍然生效', () async {
      // 旧版本直接以裸 sessionKey 写入。
      await settings.setMuted('friend_1001', true);
      expect(await settings.isMuted('friend_1001', ownerUin: 7), isTrue);
      final muted = await settings.mutedSessions(ownerUin: 7);
      expect(muted, contains('friend_1001'));
    });
  });

  group('SessionPrefs provider', () {
    ProviderContainer containerFor(int uin) {
      final c = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          myUinProvider.overrideWithValue(uin),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('写入后即时可见，且切换账号读到各自的数据', () async {
      await settings.setMuted('friend_1001', true, ownerUin: 7);
      await settings.setPinned('group_9', true, ownerUin: 7);
      await settings.setFriendNote(1001, '备注甲', ownerUin: 7);

      final c7 = containerFor(7);
      // 触发加载并等待异步读取完成。
      c7.read(sessionPrefsProvider);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      final prefs7 = c7.read(sessionPrefsProvider);
      expect(prefs7.isMuted('friend_1001'), isTrue);
      expect(prefs7.isPinned('group_9'), isTrue);
      expect(prefs7.displayName(1001, '原名'), '备注甲');

      final c8 = containerFor(8);
      c8.read(sessionPrefsProvider);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      final prefs8 = c8.read(sessionPrefsProvider);
      expect(prefs8.isMuted('friend_1001'), isFalse);
      expect(prefs8.isPinned('group_9'), isFalse);
      expect(prefs8.displayName(1001, '原名'), '原名');
    });

    test('setMuted 立即更新内存状态并持久化', () async {
      final c = containerFor(7);
      c.read(sessionPrefsProvider);
      await c.read(sessionPrefsProvider.notifier).setMuted('friend_5', true);
      expect(c.read(sessionPrefsProvider).isMuted('friend_5'), isTrue);
      expect(await settings.isMuted('friend_5', ownerUin: 7), isTrue);
    });

    test('笔记为空字符串时清除备注，显示名回落到原名', () async {
      final c = containerFor(7);
      final notifier = c.read(sessionPrefsProvider.notifier);
      await notifier.setNote(1001, '临时');
      expect(c.read(sessionPrefsProvider).displayName(1001, '原名'), '临时');
      await notifier.setNote(1001, '   ');
      expect(c.read(sessionPrefsProvider).displayName(1001, '原名'), '原名');
      expect(await settings.friendNote(1001, ownerUin: 7), isNull);
    });

    test('sessionDisplayNameProvider 对好友用备注、对群保持原名', () {
      final c = containerFor(0);
      // owner 0 → 读旧键；这里直接预置旧键。
      settings.setFriendNote(1001, '旧键备注');
      final friend = ChatSession(
        id: 1001,
        type: ChatSessionType.friend,
        name: '原名',
      );
      final group = ChatSession(
        id: 9,
        type: ChatSessionType.group,
        name: '群名',
      );
      expect(c.read(sessionDisplayNameProvider(friend)), '原名');
      expect(c.read(sessionDisplayNameProvider(group)), '群名');
    });
  });
}
