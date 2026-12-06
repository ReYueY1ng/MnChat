// 加密备份：容器往返、错误口令、篡改、以及 BackupService 的加密封装。
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/services/backup.dart';
import 'package:mnchat/core/services/backup_crypto.dart';
import 'package:mnchat/core/storage/app_database.dart';

import 'support/harness.dart';

void main() {
  final plain = utf8.encode('{"app":"mnchat","secret":"hello"}');

  group('容器', () {
    test('往返一致；两次加密的盐/密文不同', () async {
      final a = await encryptBackup(
        plain,
        passphrase: 'correct horse',
        iterations: 1000,
      );
      final b = await encryptBackup(
        plain,
        passphrase: 'correct horse',
        iterations: 1000,
      );
      expect(a, isNot(equals(b)));
      expect(isEncryptedBackup(a), isTrue);
      expect(
        await decryptBackup(a, passphrase: 'correct horse'),
        plain,
      );
    });

    test('错误口令抛 BackupDecryptException', () async {
      final box = await encryptBackup(
        plain,
        passphrase: 'right',
        iterations: 1000,
      );
      await expectLater(
        decryptBackup(box, passphrase: 'wrong'),
        throwsA(isA<BackupDecryptException>()),
      );
    });

    test('篡改密文/标签会被 GCM 拒绝', () async {
      final box = await encryptBackup(
        plain,
        passphrase: 'pw',
        iterations: 1000,
      );
      final map = jsonDecode(utf8.decode(box)) as Map<String, dynamic>;
      final cipher = base64Decode(map['ciphertext'] as String);
      cipher[0] ^= 0xFF;
      map['ciphertext'] = base64Encode(cipher);
      await expectLater(
        decryptBackup(
          utf8.encode(jsonEncode(map)),
          passphrase: 'pw',
        ),
        throwsA(isA<BackupDecryptException>()),
      );
    });

    test('明文 JSON 不会被误判为加密', () {
      expect(isEncryptedBackup(plain), isFalse);
      expect(isEncryptedBackup(utf8.encode('not json')), isFalse);
    });
  });

  group('BackupService 加密封装', () {
    late AppDatabase db;

    setUp(() async {
      db = newTestDb();
      await db.insertMessage(
        ChatMessagesCompanion.insert(
          content: '秘密消息',
          sessionKey: 'friend_1001',
          uin: 1001,
          time: 1700000000,
          isSuccess: true,
          isSystemMsg: false,
          isTime: false,
          direction: 'in',
          ownerUin: const Value(7),
        ),
      );
    });
    tearDown(() => db.close());

    test('加密导出：明文不出现在文件里，正确口令可导入', () async {
      final service = BackupService(db);
      final bytes = await service.exportJson(7, passphrase: 'pw-123');
      expect(isEncryptedBackup(bytes), isTrue);
      expect(utf8.decode(bytes, allowMalformed: true), isNot(contains('秘密消息')));

      final target = newTestDb();
      addTearDown(target.close);
      final result = await BackupService(
        target,
      ).importJson(bytes, passphrase: 'pw-123');
      expect(result.messages, 1);
      final rows = await target.allMessages(7);
      expect(rows.single.content, '秘密消息');
    });

    test('加密备份缺少/错误口令都拒绝，不写入任何数据', () async {
      final bytes = await BackupService(db).exportJson(7, passphrase: 'pw');
      final target = newTestDb();
      addTearDown(target.close);

      await expectLater(
        BackupService(target).importJson(bytes),
        throwsA(isA<BackupDecryptException>()),
      );
      await expectLater(
        BackupService(target).importJson(bytes, passphrase: 'bad'),
        throwsA(isA<BackupDecryptException>()),
      );
      expect(await target.countMessages(7), 0);
    });

    test('不加密导出仍可导入（旧格式回归）', () async {
      final service = BackupService(db);
      final bytes = await service.exportJson(7);
      expect(isEncryptedBackup(bytes), isFalse);

      final target = newTestDb();
      addTearDown(target.close);
      final result = await BackupService(target).importJson(bytes);
      expect(result.messages, 1);
    });
  });

  group('BackupService 收藏与发件箱', () {
    late AppDatabase db;

    setUp(() async {
      db = newTestDb();
      await db.insertMessage(
        ChatMessagesCompanion.insert(
          content: '被收藏的消息',
          sessionKey: 'friend_1001',
          uin: 1001,
          time: 1700000000,
          isSuccess: true,
          isSystemMsg: false,
          isTime: false,
          direction: 'in',
          ownerUin: const Value(7),
        ),
      );
      await db.setMessageMark(
        ownerUin: 7,
        sessionKey: 'friend_1001',
        msgUin: 1001,
        msgTime: 1700000000,
        kind: 'favorite',
        on: true,
      );
      await db.enqueueOutbox(
        ChatOutboxCompanion.insert(
          ownerUin: 7,
          sessionKey: 'friend_1001',
          typeId: 1,
          sessionId: 1001,
          content: '没发出去的话',
          extendData: const Value('enc-quote'),
          msgType: const Value(4),
          createdAt: 1700000001,
          nextAttemptAt: 1700000003,
        ),
      );
    });
    tearDown(() => db.close());

    test('导出/导入保留收藏标记与发件箱（含 extend_data / msg_type）', () async {
      final bytes = await BackupService(db).exportJson(7);
      final target = newTestDb();
      addTearDown(target.close);

      final result = await BackupService(target).importJson(bytes);
      expect(result.marks, 1);
      expect(result.outbox, 1);

      final marks = await target.messageMarkKeys(
        7,
        'favorite',
        sessionKey: 'friend_1001',
      );
      expect(marks, contains('1001_1700000000'));

      final outbox = await target.allOutbox(7);
      expect(outbox, hasLength(1));
      expect(outbox.single.content, '没发出去的话');
      expect(outbox.single.extendData, 'enc-quote');
      expect(outbox.single.msgType, 4);
    });

    test('重复导入幂等：第二次不再插入', () async {
      final bytes = await BackupService(db).exportJson(7);
      final target = newTestDb();
      addTearDown(target.close);
      await BackupService(target).importJson(bytes);
      final again = await BackupService(target).importJson(bytes);
      expect(again.marks, 0);
      expect(again.outbox, 0);
    });

    test('v1 备份（无 marks/outbox 字段）仍能导入', () async {
      final v1 = utf8.encode(
        jsonEncode({
          'app': 'mnchat',
          'version': 1,
          'ownerUin': 7,
          'messages': <Object>[],
          'sessions': <Object>[],
          'friends': <Object>[],
        }),
      );
      final target = newTestDb();
      addTearDown(target.close);
      final result = await BackupService(target).importJson(v1);
      expect(result.marks, 0);
      expect(result.outbox, 0);
    });
  });
}
