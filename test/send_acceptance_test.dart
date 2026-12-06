// 发送受理判定：服务端业务码非 0（`{"result":2}` / `{"code":9}`）必须抛，
// 否则 UI 只在真异常时进失败分支 —— 被拒绝的消息会显示成功、不进发件箱、不重试。
//
// 用真实 ChatService + 假登录/推送/好友/群客户端（不碰网络）；数据库为内存 Drift，
// 验证失败回显确实落库。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/models/messages.dart' show ChatSessionType;
import 'package:mnchat/core/services/app_failure.dart' show BusinessFailure;
import 'package:mnchat/core/services/auth.dart';
import 'package:mnchat/core/services/chat_service.dart';
import 'package:mnchat/core/services/chatpush.dart';
import 'package:mnchat/core/services/friend.dart';
import 'package:mnchat/core/services/group.dart';
import 'package:mnchat/core/storage/app_database.dart';

/// 假登录：直接返回成功认证，不碰 login_v3。
class _FakeLoginClient extends LoginClient {
  _FakeLoginClient() : super();
  @override
  Future<MiniAuth> login({
    required int uin,
    required String passwd,
    int apiId = 110,
    String deviceId = 'MNClientDefault',
  }) async => MiniAuth(
    uin: uin,
    apiId: apiId,
    name: 'Tester',
    s2: 's2',
    s2t: 's2t',
    jwt: 'jwt',
  );
}

/// 假 chatpush：alloc 必抛，登录后建连失败只降级重连，不影响 send 用例。
class _FakeChatPushClient extends ChatPushClient {
  _FakeChatPushClient() : super();
  @override
  Future<(String, String)> alloc({
    required int uin,
    required String s2,
    required String s2t,
    required String jwt,
  }) async => throw StateError('not expected');
}

/// 每次发送都返回构造器里给的业务信封。
class _RespondingFriendClient extends FriendClient {
  _RespondingFriendClient(this.response) : super(uin: 1, s2: 'x', s2t: 'y');

  final Map<String, Object?> response;
  int calls = 0;

  @override
  Future<Map<String, Object?>> queryFriendList({String? relation}) async => {};

  @override
  Future<Map<String, Object?>> sendChatMsg({
    required Object desUin,
    required String msg,
    int showType = 1,
    int msgtype = 1,
    int issys = 0,
    Object? extendData,
    Object? uinOverride,
  }) async {
    calls++;
    return response;
  }
}

class _RespondingGroupClient extends GroupClient {
  _RespondingGroupClient(this.response) : super(uin: 1, s2: 'x', s2t: 'y');

  final Map<String, Object?> response;
  int calls = 0;

  @override
  Future<Map<String, Object?>> queryUserGroups() async => {};

  @override
  Future<Map<String, Object?>> sendMsg({
    required Object groupId,
    required String text,
    int msgtype = 1,
    Object? extendData,
  }) async {
    calls++;
    return response;
  }
}

/// 已登录的 ChatService：全部网络客户端是假件，心跳走假实现。
Future<ChatService> _loggedIn({
  AppDatabase? db,
  required FriendClient friend,
  GroupClient? group,
}) async {
  final service = ChatService.forTest(
    db: db,
    loginClient: _FakeLoginClient(),
    chatPushClient: _FakeChatPushClient(),
    friendClient: friend,
    groupClient: group ?? _RespondingGroupClient(const {'result': 0}),
    heartbeatOverride: (auth) async => ('s2', 's2t'),
  );
  await service.login(uin: 1, password: 'p');
  return service;
}

void main() {
  group('好友发送', () {
    test('result:0 视为成功，原样返回信封', () async {
      final friend = _RespondingFriendClient({'send_time': 1, 'result': 0});
      final service = await _loggedIn(friend: friend);
      addTearDown(service.dispose);

      final resp = await service.sendFriendMessage(2, 'hi');
      expect(resp['result'], 0);
      expect(friend.calls, 1);
    });

    test('result:2 抛 BusinessFailure，异常里带业务码', () async {
      final friend = _RespondingFriendClient({'result': 2});
      final service = await _loggedIn(friend: friend);
      addTearDown(service.dispose);

      await expectLater(
        service.sendFriendMessage(2, 'hi'),
        throwsA(isA<BusinessFailure>().having((e) => e.code, 'code', 2)),
      );
    });

    test('网关 code:9 同样抛，错误文案取服务端 msg', () async {
      final friend = _RespondingFriendClient({'code': 9, 'msg': 'queued'});
      final service = await _loggedIn(friend: friend);
      addTearDown(service.dispose);

      await expectLater(
        service.sendFriendMessage(2, 'hi'),
        throwsA(
          isA<BusinessFailure>()
              .having((e) => e.code, 'code', 9)
              .having((e) => e.message, 'message', 'queued'),
        ),
      );
    });

    test('空响应（无任何状态键）视为失败而不是成功', () async {
      final friend = _RespondingFriendClient(const <String, Object?>{});
      final service = await _loggedIn(friend: friend);
      addTearDown(service.dispose);

      await expectLater(
        service.sendFriendMessage(2, 'hi'),
        throwsA(isA<BusinessFailure>()),
      );
    });
  });

  group('群发送', () {
    test('result:2 抛 BusinessFailure', () async {
      final group = _RespondingGroupClient({'result': 2});
      final service = await _loggedIn(
        friend: _RespondingFriendClient(const {'result': 0}),
        group: group,
      );
      addTearDown(service.dispose);

      await expectLater(
        service.sendGroupMessage(99, 'hi'),
        throwsA(isA<BusinessFailure>().having((e) => e.code, 'code', 2)),
      );
    });

    test('result:0 视为成功', () async {
      final group = _RespondingGroupClient({'result': 0});
      final service = await _loggedIn(
        friend: _RespondingFriendClient(const {'result': 0}),
        group: group,
      );
      addTearDown(service.dispose);

      final resp = await service.sendGroupMessage(99, 'hi');
      expect(resp['result'], 0);
    });
  });

  test('图片分享卡被服务端拒绝时同样抛（msgtype=4 走同一判定）', () async {
    final friend = _RespondingFriendClient({'result': 2});
    final service = await _loggedIn(friend: friend);
    addTearDown(service.dispose);

    await expectLater(
      service.sendImageShare(2, url: 'http://cdn/x.png'),
      throwsA(isA<BusinessFailure>()),
    );
  });

  test('失败回显落库为 is_success=0（UI 据此标红并给长按重发）', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final friend = _RespondingFriendClient({'result': 2});
    final service = await _loggedIn(db: db, friend: friend);
    addTearDown(service.dispose);

    // 这正是 ChatPage._send 的失败分支：抛 → 本地失败回显。
    try {
      await service.sendFriendMessage(2, 'rejected');
      fail('result:2 必须抛');
    } on BusinessFailure {
      service.addLocalMessage(
        ChatSessionType.friend,
        2,
        'rejected',
        isSuccess: false,
      );
    }
    await service.flushWrites();

    final rows = await db.latestMessages(1, 'friend_2', limit: 10);
    expect(rows, hasLength(1));
    expect(rows.single.content, 'rejected');
    expect(rows.single.isSuccess, isFalse);
  });
}
