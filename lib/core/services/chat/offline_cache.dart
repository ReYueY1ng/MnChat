import '../../models/messages.dart';
import '../../storage/app_database.dart';
import '../../storage/chat_mapper.dart';
import '../../utils/log.dart';
import 'message_store.dart' show HistoryCursor;

/// 离线缓存加载：启动时从 SQLite 恢复上次的会话、消息与好友信息（按账号隔离），
/// 让 UI 立即有内容。
///
/// 含两处历史兜底（见行内注释）：库里有消息却无会话行、会话行缺 last_message。
/// 缓存与副作用经构造注入；`loadGroupNames` 用于顺带恢复群名。
class OfflineCache {
  OfflineCache({
    required this._getDb,
    required this._getMyUin,
    required this._friendSessions,
    required this._groupSessions,
    required this._contacts,
    required this._messagesCache,
    required this._historyCursors,
    required this._loadGroupNames,
    required this._emitSessionSnapshot,
  });

  final AppDatabase? Function() _getDb;
  final int Function() _getMyUin;
  final Map<int, ChatSession> _friendSessions;
  final Map<int, ChatSession> _groupSessions;
  final List<Contact> _contacts;
  final Map<String, List<ChatMessage>> _messagesCache;

  /// 每会话已载入历史的游标（最老一条的 time/id），供「加载更早」继续翻。
  final Map<String, HistoryCursor> _historyCursors;
  final Future<void> Function() _loadGroupNames;
  final void Function() _emitSessionSnapshot;

  static const String _logTag = 'OfflineCache';

  /// 启动时每个会话恢复的条数：只取**最新**的这么多条。
  static const int kRestorePerSession = 200;

  /// 已完整载入过哪个账号的离线缓存；同账号重复调用直接跳过。
  int _loadedOwner = 0;

  /// 登出/切换账号后允许重新载入。
  void reset() => _loadedOwner = 0;

  Future<void> load({int? ownerOverride}) async {
    final db = _getDb();
    if (db == null) return;
    try {
      final owner = ownerOverride ?? _getMyUin();
      if (owner == 0 || owner == _loadedOwner) return;
      if (_loadedOwner != 0) {
        _friendSessions.clear();
        _groupSessions.clear();
        _contacts.clear();
        _messagesCache.clear();
        _historyCursors.clear();
      }
      // v6→v7 迁移：把旧数据（ownerUin=0）收养到当前账号，避免升级丢历史
      await db.adoptOrphanData(owner);
      final sessionRows = await db.allSessions(owner);
      // 一次查询全部消息再内存分组，消除逐会话查询的 N+1。
      // 取**最新**的一批：按 time 升序取前 10000 行会让消息多的账号永远恢复不到
      // 最近的消息（历史只增不减，最早的 10000 条很快就被更早的占满）。
      final allMsgs = await db.newestMessages(owner);
      final msgsByKey = <String, List<ChatMessageRecord>>{};
      for (final r in allMsgs) {
        msgsByKey.putIfAbsent(r.sessionKey, () => []).add(r);
      }
      for (final r in sessionRows) {
        final s = chatSessionFromRecord(r);
        if (s.type == ChatSessionType.friend) {
          _friendSessions[s.id] = s;
        } else {
          _groupSessions[s.id] = s;
        }
        final key = sessionKeyOf(s.type, s.id);
        final msgRows = msgsByKey[key];
        if (msgRows != null && msgRows.isNotEmpty) {
          // msgRows 是 time 降序（最新在前）：取最新 N 条后反转成升序渲染，
          // 并把这一页里最老的一条记为继续向前翻页的游标。
          final page = msgRows.take(kRestorePerSession).toList(growable: false);
          _messagesCache[key] = page.reversed
              .map(chatMessageFromRecord)
              .toList(growable: false);
          final oldest = page.last;
          _historyCursors[key] = (time: oldest.time, id: oldest.id);
        }
      }
      // 恢复好友信息缓存（昵称/头像/在线/游玩状态）
      final friendRows = await db.allFriends(owner);
      if (friendRows.isNotEmpty) {
        _contacts.clear();
        for (final r in friendRows) {
          _contacts.add(friendFromRecord(r));
          // 若会话尚未恢复（无历史），用好友缓存补建会话，保证列表完整
          final existing = _friendSessions[r.uin];
          if (existing == null) {
            _friendSessions[r.uin] = ChatSession(
              id: r.uin,
              type: ChatSessionType.friend,
              // 缓存昵称可能为空、或被历史插值 bug 写坏成 FriendRecord(...)，
              // 统一净化（见 friendDisplayName），否则坏名字会直接显示出来。
              name: friendDisplayName(r.nickname, r.uin),
              avatar: r.avatar,
              isOnline: r.isOnline,
              gameStatus: r.gameStatus,
              relation: r.relation,
            );
          } else {
            // 净化缓存昵称与已有会话名：空值 / 被写坏的 FriendRecord(...) 都
            // 视为无名字，优先沿用已有会话名，最后回退迷你号。
            final uinText = '${r.uin}';
            final cachedName = friendDisplayName(r.nickname, r.uin);
            final prevName = friendDisplayName(existing.name, r.uin);
            _friendSessions[r.uin] = ChatSession(
              id: existing.id,
              type: existing.type,
              name: cachedName != uinText
                  ? cachedName
                  : (prevName != uinText ? prevName : uinText),
              avatar: r.avatar ?? existing.avatar,
              isOnline: r.isOnline,
              gameStatus: r.gameStatus,
              lastMessage: existing.lastMessage,
              unreadCount: existing.unreadCount,
              lastReadTime: existing.lastReadTime,
              relation: r.relation,
              // 离线缓存里没有 head 字段（表未存），但内存中的旧值要保留。
              headType: existing.headType,
              headId: existing.headId,
              headFrameId: existing.headFrameId,
            );
          }
        }
      }
      // 群名缓存恢复：重启后群聊立刻用真实群名（否则会先闪「群 123456」）
      await _loadGroupNames();
      // 兜底一：库里有消息、却没有对应会话行时，用消息把会话补出来。
      // messages 才是真正的事实来源 —— 历史上出现过「消息写得进、会话行写不进」
      // 的 bug（见 app_database 的迁移说明），这类会话原先在列表里完全看不到。
      for (final entry in msgsByKey.entries) {
        final key = entry.key;
        final rows = entry.value;
        if (rows.isEmpty || _messagesCache.containsKey(key)) continue;
        final sep = key.lastIndexOf('_');
        if (sep <= 0) continue;
        final id = int.tryParse(key.substring(sep + 1));
        if (id == null || id == 0) continue;
        final isGroup = key.substring(0, sep) == ChatSessionType.group.name;
        final page = rows.take(kRestorePerSession).toList(growable: false);
        final msgs = page.reversed
            .map(chatMessageFromRecord)
            .toList(growable: false);
        _messagesCache[key] = msgs;
        final oldest = page.last;
        _historyCursors[key] = (time: oldest.time, id: oldest.id);
        final target = isGroup ? _groupSessions : _friendSessions;
        if (target.containsKey(id)) continue;
        // 名字先用迷你号 / 「群 N」兜底，登录后由好友列表、群列表刷新成真名。
        target[id] = ChatSession(
          id: id,
          type: isGroup ? ChatSessionType.group : ChatSessionType.friend,
          name: isGroup ? '群 $id' : '$id',
          lastMessage: msgs.last,
        );
      }
      // 兜底二：会话有本地消息、但会话行的 last_time/last_text 缺失（或会话是刚由
      // 好友缓存补建的）时，用本地最后一条消息补上 —— 否则列表按 lastMessage 排序
      // 会把它排到最后、也不显示消息预览。
      _messagesCache.forEach((key, msgs) {
        if (msgs.isEmpty) return;
        final sep = key.lastIndexOf('_');
        if (sep <= 0) return;
        final id = int.tryParse(key.substring(sep + 1));
        if (id == null || id == 0) return;
        final isGroup = key.substring(0, sep) == ChatSessionType.group.name;
        final target = isGroup ? _groupSessions : _friendSessions;
        final s = target[id];
        if (s == null || s.lastMessage != null) return;
        target[id] = s.copyWith(lastMessage: msgs.last);
      });
      _loadedOwner = owner;
      _emitSessionSnapshot();
    } catch (e) {
      log.warn('load offline cache failed: $e', tag: _logTag);
    }
  }
}
