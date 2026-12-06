import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mnchat/core/models/messages.dart';
import 'package:mnchat/core/storage/app_database.dart';
import 'package:mnchat/core/storage/settings_store.dart';
import 'package:mnchat/state/providers.dart';
import 'package:mnchat/ui/session_list_page.dart';
import 'package:mnchat/ui/theme/app_theme.dart';

ChatSession _s(int id, {int unread = 0, int time = 100}) => ChatSession(
  id: id,
  type: ChatSessionType.friend,
  name: '好友$id',
  unreadCount: unread,
  lastMessage: ChatMessage(uin: id, text: 'x$id', time: time),
);

void main() {
  Future<ProviderContainer> pumpList(
    WidgetTester tester, {
    required List<ChatSession> sessions,
    required AppDatabase db,
    required int owner,
  }) async {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        myUinProvider.overrideWithValue(owner),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(body: SessionListPage(sessions: sessions)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return container;
  }

  testWidgets('置顶会话排到最前，并显示置顶图标', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await SettingsStore(
      db,
    ).setPinned('friend_2', true, ownerUin: 7);

    await pumpList(
      tester,
      // 2 号消息更旧，但被置顶 → 应排在 1 号前面。
      sessions: [_s(1, time: 500), _s(2, time: 100)],
      db: db,
      owner: 7,
    );
    await tester.pumpAndSettle();

    final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    expect(tiles, hasLength(2));
    final firstTitle = find.descendant(
      of: find.byWidget(tiles.first),
      matching: find.textContaining('好友2'),
    );
    expect(firstTitle, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('session_pin_icon')), findsOneWidget);
  });

  testWidgets('免打扰会话显示静音图标，备注替换显示名', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = SettingsStore(db);
    await settings.setMuted('friend_1', true, ownerUin: 7);
    await settings.setFriendNote(1, '老王', ownerUin: 7);

    await pumpList(
      tester,
      sessions: [_s(1)],
      db: db,
      owner: 7,
    );
    await tester.pumpAndSettle();

    expect(find.text('老王'), findsOneWidget);
    expect(find.text('好友1'), findsNothing);
    expect(find.byKey(const ValueKey<String>('session_mute_icon')), findsOneWidget);
  });

  testWidgets('账号隔离：另一个账号看不到同一会话的置顶/免打扰', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await SettingsStore(db).setPinned('friend_1', true, ownerUin: 7);

    await pumpList(
      tester,
      sessions: [_s(1)],
      db: db,
      owner: 8,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('session_pin_icon')), findsNothing);
  });
}
