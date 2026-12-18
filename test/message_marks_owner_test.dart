// 账号切换时本机消息标记的隔离：同名会话 key 不能把上一个账号的
// 隐藏/收藏状态带进新账号，新账号自己的标记必须重新从库里载入。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/models/message_mark.dart';
import 'package:mnchat/core/services/chat/message_marks.dart';
import 'package:mnchat/core/storage/app_database.dart';

void main() {
  const key = 'friend_273640665';
  late AppDatabase db;
  late int owner;
  late MessageMarksStore store;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
    owner = 1001;
    store = MessageMarksStore(getDb: () => db, getMyUin: () => owner);
  });

  tearDown(() async {
    await db.close();
  });

  test('切换账号会丢弃上一账号的内存标记并重载新账号标记', () async {
    await store.ensureLoaded(key);
    await store.setHidden(key, 2002, 1700000000, true);
    await store.setFavorite(key, 2002, 1700000001, true);
    expect(store.isHidden(key, 2002, 1700000000), isTrue);
    expect(store.isFavorite(key, 2002, 1700000001), isTrue);

    owner = 2002;
    await db.setMessageMark(
      ownerUin: owner,
      sessionKey: key,
      msgUin: 2002,
      msgTime: 1700000100,
      kind: MessageMarkKind.favorite,
      on: true,
    );

    await store.ensureLoaded(key);

    expect(
      store.isHidden(key, 2002, 1700000000),
      isFalse,
      reason: '上一个账号的「本机删除」不能被新账号继承',
    );
    expect(
      store.isFavorite(key, 2002, 1700000001),
      isFalse,
      reason: '上一个账号的收藏不能被新账号继承',
    );
    expect(
      store.isFavorite(key, 2002, 1700000100),
      isTrue,
      reason: '新账号自己的收藏必须从库里重新载入',
    );
  });
}
