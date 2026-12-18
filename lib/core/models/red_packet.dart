/// 好友/地图红包的待领取信息。
///
/// 来源是账号主连接推送的 `send_red_packet`（`redpocketservice.lua:439`）：
/// `rp_id` 是红包模板，`rp_index` 是这一次红包的实例号，`map_id`/`room_id`
/// 用于 `grab_red_packet` 定位房间；`redpocketType` 1=地图/好友，2=家族，3=组队。
library;

class RedPacketInvite {
  const RedPacketInvite({
    required this.rpIndex,
    required this.rpId,
    required this.opUin,
    required this.redpocketType,
    required this.endTime,
    this.mapId = 0,
    this.roomId = 0,
    this.familyId = 0,
    this.teamId = 0,
    this.textId = 0,
    this.friendName = '',
  });

  final Object rpIndex;
  final int rpId;
  final int opUin;
  final int redpocketType;

  /// 过期时间（epoch 秒）；0 表示服务端没给。
  final int endTime;
  final int mapId;
  final int roomId;
  final int familyId;
  final int teamId;
  final int textId;
  final String friendName;

  bool expiredAt(DateTime now) =>
      endTime > 0 && now.millisecondsSinceEpoch ~/ 1000 >= endTime;

  /// 从 `send_red_packet` 推送的 data 解析；缺 `rp_index` 时返回 null（无法领取）。
  static RedPacketInvite? fromPush(Map<String, Object?> data) {
    int asInt(Object? v) {
      if (v is num) return v.toInt();
      return int.tryParse('$v') ?? 0;
    }

    final rawIndex = data['rp_index'];
    if (rawIndex == null) return null;
    final indexText = '$rawIndex'.trim();
    if (indexText.isEmpty || indexText == '0') return null;
    final rpIndex = rawIndex is num ? rawIndex.toInt() : indexText;
    final rawType = asInt(
      data['redpocketType'] ?? data['red_pocket_type'],
    );
    return RedPacketInvite(
      rpIndex: rpIndex,
      rpId: asInt(data['rp_id']),
      opUin: asInt(data['op_uin']),
      redpocketType: rawType == 0 ? 1 : rawType,
      endTime: asInt(data['end_time']),
      mapId: asInt(data['map_id']),
      roomId: asInt(data['room_id']),
      familyId: asInt(data['family_id']),
      teamId: asInt(data['team_id'] ?? data['pri_id']),
      textId: asInt(data['text_id']),
      friendName: data['fri_name']?.toString() ?? '',
    );
  }
}
