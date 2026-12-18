/// 已读回执的合并缓冲。
///
/// 游戏客户端把「最后已读时间」随好友/群列表请求一起上报：
/// - 好友：`buddysvr.friend_check_newchat([[uin, lastReadTime], ...])`
///   （`friendservice.lua` 3335 行附近）；
/// - 群：`miniw/group?act=group_red_dot_info`，body 为
///   `{query_info: {groupId: lastReadTime}}`（`newfriendservice.lua` 511 行附近）。
///
/// 进入/离开会话、点通知已读都会触发 markRead，短时间内多次调用合并成一批，
/// 避免每点一个会话就发一次请求。纯数据类，便于单测。
library;

/// 待上报的好友/群最后已读时间（epoch 秒）。
class ReadReceiptBuffer {
  final Map<int, int> _friends = <int, int>{};
  final Map<int, int> _groups = <int, int>{};

  /// 记下好友会话已读到 [time]；更旧的时间不会覆盖新时间。
  void markFriend(int uin, int time) {
    if (uin <= 0 || time <= 0) return;
    final prev = _friends[uin];
    if (prev == null || time > prev) _friends[uin] = time;
  }

  /// 记下群会话已读到 [time]。
  void markGroup(int groupId, int time) {
    if (groupId <= 0 || time <= 0) return;
    final prev = _groups[groupId];
    if (prev == null || time > prev) _groups[groupId] = time;
  }

  bool get isEmpty => _friends.isEmpty && _groups.isEmpty;

  /// 好友上报参数：`[[uin, time], ...]`。
  List<List<int>> friendPairs() => [
    for (final e in _friends.entries) [e.key, e.value],
  ];

  /// 群上报参数：`{'groupId': time}`。
  Map<String, Object?> groupQueryInfo() => {
    for (final e in _groups.entries) '${e.key}': e.value,
  };

  /// 取走当前批次并清空。
  ({List<List<int>> friends, Map<String, Object?> groups}) drain() {
    final out = (friends: friendPairs(), groups: groupQueryInfo());
    _friends.clear();
    _groups.clear();
    return out;
  }
}
