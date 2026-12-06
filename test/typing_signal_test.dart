// 「正在输入」是私有信封的临时信号：进内存供输入提示扫描，但不能加未读、
// 不能改「最后一条」，也不能落库 —— 否则后台收到对方打字会弹一条「新消息」通知。
//
// 用真实 MessageUpserter + 内存 Drift 验证。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/models/chat_envelope.dart';
import 'package:mnchat/core/models/messages.dart';
import 'package:mnchat/core/services/chat/message_store.dart';
import 'package:mnchat/core/services/chat/message_upserter.dart';
import 'package:mnchat/core/storage/app_database.dart';

void main() {
  late AppDatabase db;
  late Map<String, List<ChatMessage>> cache;
  late Map<int, ChatSession> friendSessions;
  late Map<int, ChatSession> groupSessions;
  late MessageStore store;
  late MessageUpserter upserter;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    cache = {};
    friendSessions = {};
    groupSessions = {};
    store = MessageStore(
      getDb: () => db,
      getMyUin: () => 1,
      friendSessions: friendSessions,
      groupSessions: groupSessions,
    );
    upserter = MessageUpserter(
      messagesCache: cache,
      friendSessions: friendSessions,
      groupSessions: groupSessions,
      getMyUin: () => 1,
      isViewing: (_, _) => false,
      isHistoryExpanded: (_) => false,
      emitEvent: (_, _, _) {},
      store: store,
      emitSessionSnapshot: () {},
    );
  });
  tearDown(() async {
    // 落盘是 fire-and-forget 的串行链：先等它写完再关库，否则会报
    // "Can't re-open a database after closing it"。
    await store.flush();
    await db.close();
  });

  ChatMessage typingFrom(int uin, {int time = 100}) => ChatMessage(
    uin: uin,
    text: '',
    time: time,
    extendData: encodeMnExtendData(
      const MnEnvelope(MnEnvelopeKind.typing, <String, Object?>{}),
    ),
  );

  test('好友：typing 信号不加未读、不改最后一条、不落库', () async {
    // 先来一条真实消息建立会话与未读。
    upserter.upsertFriend(
      2,
      ChatMessage(uin: 2, text: '你好', time: 90),
    );
    final unreadBefore = friendSessions[2]!.unreadCount;
    final lastBefore = friendSessions[2]!.lastMessage;

    upserter.upsertFriend(2, typingFrom(2, time: 100));
    await Future<void>.delayed(Duration.zero);

    expect(friendSessions[2]!.unreadCount, unreadBefore);
    expect(friendSessions[2]!.lastMessage?.text, lastBefore?.text);
    // 信号本身仍在缓存里（输入提示扫描读它）。
    expect(cache['friend_2']!.any((m) => m.text.isEmpty), isTrue);
    // 库里只有那条真实消息。
    final rows = await db.latestMessages(1, 'friend_2', limit: 10);
    expect(rows, hasLength(1));
    expect(rows.single.content, '你好');
  });

  test('群：typing 信号不建会话、不加未读', () async {
    upserter.upsertGroup(9, typingFrom(3, time: 100));
    await Future<void>.delayed(Duration.zero);

    expect(groupSessions[9], isNull);
    expect(await db.latestMessages(1, 'group_9', limit: 10), isEmpty);
  });

  test('typing 信号后仍能收到真实消息并正常计数', () async {
    upserter.upsertFriend(2, typingFrom(2, time: 100));
    upserter.upsertFriend(2, ChatMessage(uin: 2, text: '在吗', time: 101));
    expect(friendSessions[2]!.unreadCount, 1);
    expect(friendSessions[2]!.lastMessage?.text, '在吗');
  });
}
