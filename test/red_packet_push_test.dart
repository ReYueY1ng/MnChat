import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/models/red_packet.dart';

void main() {
  test('send_red_packet 推送解析出可领取字段', () {
    final invite = RedPacketInvite.fromPush({
      'cmd': 'send_red_packet',
      'rp_id': 12,
      'rp_index': 'abc_17',
      'op_uin': 2001,
      'redpocketType': 2,
      'end_time': 1700000300,
      'family_id': 9,
      'fri_name': '好友',
    });

    expect(invite, isNotNull);
    expect(invite!.rpIndex, 'abc_17');
    expect(invite.rpId, 12);
    expect(invite.opUin, 2001);
    expect(invite.redpocketType, 2);
    expect(invite.familyId, 9);
  });
}
