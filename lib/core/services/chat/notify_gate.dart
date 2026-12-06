/// 后台新消息「要不要弹系统通知」的纯函数决策。
///
/// 从 `main.dart` 的监听回调里抽出来：那里混着通知开关、自己发的消息、免打扰
/// 时段、会话级免打扰、前台判定和「群里仅 @我」，顺序错一个就会让某个开关
/// 静默失效（免打扰曾经就是这样：写进设置但没有任何消费者）。
///
/// 纯逻辑、无 IO、无 Flutter，便于单测；调用方负责按顺序传入事实。
library;

/// 一条新消息的通知决策输入。
class NotifyGateInput {
  const NotifyGateInput({
    required this.notificationsEnabled,
    required this.senderUin,
    required this.myUin,
    required this.isTransient,
    required this.dndActive,
    required this.sessionMuted,
    required this.inBackground,
    required this.isGroup,
    required this.mentionOnlyGroups,
    required this.mentionsMe,
  });

  /// 全局通知总开关。
  final bool notificationsEnabled;

  /// 消息发送者 uin。
  final int senderUin;

  /// 当前账号 uin。
  final int myUin;

  /// 「正在输入」这类私有信封临时信号。
  final bool isTransient;

  /// 全局免打扰时段是否生效。
  final bool dndActive;

  /// 该会话是否被设为免打扰。
  final bool sessionMuted;

  /// 应用是否真的在后台（前台由 UI 自己展示）。
  final bool inBackground;

  /// 是否群消息。
  final bool isGroup;

  /// 「群里仅 @我 时提醒」开关。
  final bool mentionOnlyGroups;

  /// 消息正文是否提到了本人（仅群消息有意义）。
  final bool mentionsMe;
}

/// 是否应该为该消息弹系统通知。
bool shouldNotifyMessage(NotifyGateInput input) {
  if (!input.notificationsEnabled) return false;
  if (input.senderUin == input.myUin) return false;
  if (input.isTransient) return false;
  if (input.dndActive) return false;
  if (input.sessionMuted) return false;
  if (!input.inBackground) return false;
  if (input.isGroup && input.mentionOnlyGroups && !input.mentionsMe) {
    return false;
  }
  return true;
}
