import 'package:flutter_test/flutter_test.dart';
import 'package:mnchat/core/services/chat/notify_gate.dart';

NotifyGateInput _in({
  bool notificationsEnabled = true,
  int senderUin = 2,
  int myUin = 1,
  bool isTransient = false,
  bool dndActive = false,
  bool sessionMuted = false,
  bool inBackground = true,
  bool isGroup = false,
  bool mentionOnlyGroups = false,
  bool mentionsMe = false,
}) => NotifyGateInput(
  notificationsEnabled: notificationsEnabled,
  senderUin: senderUin,
  myUin: myUin,
  isTransient: isTransient,
  dndActive: dndActive,
  sessionMuted: sessionMuted,
  inBackground: inBackground,
  isGroup: isGroup,
  mentionOnlyGroups: mentionOnlyGroups,
  mentionsMe: mentionsMe,
);

void main() {
  test('后台收到他人消息 → 弹', () {
    expect(shouldNotifyMessage(_in()), isTrue);
  });

  test('全局开关关闭 → 不弹', () {
    expect(shouldNotifyMessage(_in(notificationsEnabled: false)), isFalse);
  });

  test('自己发的消息 → 不弹', () {
    expect(shouldNotifyMessage(_in(senderUin: 1)), isFalse);
  });

  test('正在输入的临时信封 → 不弹', () {
    expect(shouldNotifyMessage(_in(isTransient: true)), isFalse);
  });

  test('免打扰时段 → 不弹', () {
    expect(shouldNotifyMessage(_in(dndActive: true)), isFalse);
  });

  test('会话级免打扰 → 不弹（这是以前漏掉的开关）', () {
    expect(shouldNotifyMessage(_in(sessionMuted: true)), isFalse);
  });

  test('前台 → 不弹系统通知', () {
    expect(shouldNotifyMessage(_in(inBackground: false)), isFalse);
  });

  test('群里仅 @我：未提及不弹，提及弹', () {
    final base = _in(isGroup: true, mentionOnlyGroups: true);
    expect(shouldNotifyMessage(base), isFalse);
    expect(shouldNotifyMessage(_in(isGroup: true, mentionOnlyGroups: true, mentionsMe: true)), isTrue);
  });

  test('群里未开「仅 @我」：不提及也弹', () {
    expect(shouldNotifyMessage(_in(isGroup: true)), isTrue);
  });

  test('好友会话不受「仅 @我」影响', () {
    expect(
      shouldNotifyMessage(_in(isGroup: false, mentionOnlyGroups: true)),
      isTrue,
    );
  });
}
