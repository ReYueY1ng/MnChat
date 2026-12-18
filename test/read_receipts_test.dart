import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/services/chat/read_receipts.dart';

void main() {
  test('同一会话只保留最新已读时间，drain 后清空', () {
    final buffer = ReadReceiptBuffer();
    buffer.markFriend(2001, 1700000000);
    buffer.markFriend(2001, 1700000200);
    buffer.markFriend(2001, 1700000100);
    buffer.markGroup(3001, 1700000300);

    expect(buffer.friendPairs(), [
      [2001, 1700000200],
    ]);
    expect(buffer.groupQueryInfo(), {'3001': 1700000300});

    final batch = buffer.drain();
    expect(batch.friends, [
      [2001, 1700000200],
    ]);
    expect(batch.groups, {'3001': 1700000300});
    expect(buffer.isEmpty, isTrue);
  });

  test('非法 uin / 时间被忽略', () {
    final buffer = ReadReceiptBuffer();
    buffer.markFriend(0, 1700000000);
    buffer.markFriend(2001, 0);
    buffer.markGroup(-1, 1700000000);
    expect(buffer.isEmpty, isTrue);
  });
}
