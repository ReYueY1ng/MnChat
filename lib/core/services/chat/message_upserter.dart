import '../../models/chat_envelope.dart'
    show MnEnvelopeKind, envelopeFromExtendData, splitMnMessage;
import '../../models/messages.dart';
import 'message_store.dart';

/// 内存消息写入：把一条消息 upsert 进会话缓存（去重、未读计数、补建会话），
/// 再落盘、发事件、发快照。并**不**持有缓存本身——缓存与副作用经构造注入。
///
/// 与 [MessageStore]（纯写库）配合：本类只管内存与通知，落盘委托后者。
class MessageUpserter {
  MessageUpserter({
    required this._messagesCache,
    required this._friendSessions,
    required this._groupSessions,
    required this._getMyUin,
    required this._isViewing,
    required this._isHistoryExpanded,
    required this._emitEvent,
    required this._store,
    required this._emitSessionSnapshot,
  });

  final Map<String, List<ChatMessage>> _messagesCache;
  final Map<int, ChatSession> _friendSessions;
  final Map<int, ChatSession> _groupSessions;
  final int Function() _getMyUin;
  final bool Function(ChatSessionType type, int id) _isViewing;

  /// 该会话是否已经主动展开过历史（加载过更早的页）。
  ///
  /// 展开后不再按 50/100 裁剪：否则用户刚往上翻了几百条，来一条新消息就把
  /// 列表裁回最近 50 条，表现为「历史突然消失」。
  final bool Function(String sessionKey) _isHistoryExpanded;
  final void Function(ChatSessionType type, int id, ChatMessage m) _emitEvent;
  final MessageStore _store;
  final void Function() _emitSessionSnapshot;

  /// 内存里每个会话保留的消息条数上限（好友/群）。
  static const int friendMessageCap = 50;
  static const int groupMessageCap = 100;

  /// 同一逻辑消息判定：与 [message_adapter] 的确定性消息 id 一致，
  /// (uin, time, text) 三元组唯一决定一条消息。
  static bool sameMessage(ChatMessage a, ChatMessage b) =>
      a.uin == b.uin && a.time == b.time && a.text == b.text;

  /// 「正在输入」是私有信封的临时信号（正文为空），不是一条消息。
  ///
  /// 它仍进内存缓存，供 [ChatBridge] 扫描并转成输入提示；但不加未读、不改
  /// 「最后一条」、不落库 —— 否则后台收到对方打字会弹一条「新消息」通知 + 红点。
  static bool _isTransient(ChatMessage m) =>
      envelopeFromExtendData(decodeChatExtendData(m.extendData))?.kind ==
          MnEnvelopeKind.typing ||
      splitMnMessage(m.text).$2?.kind == MnEnvelopeKind.typing;
  /// 好友消息 upsert。
  void upsertFriend(int uin2, ChatMessage m) {
    final key = MessageStore.sessionKey(ChatSessionType.friend, uin2);
    final list = _messagesCache.putIfAbsent(key, () => []);
    // 去重：乐观本地回显与服务器确认推送是同一逻辑消息（共享 uin/time/text →
    // 同一 id），已存在则跳过（flutter_chat_core 控制器 debug 下断言 id 唯一）。
    if (list.any((e) => sameMessage(e, m))) return;
    list.add(m);
    if (list.length > friendMessageCap && !_isHistoryExpanded(key)) {
      list.removeRange(0, list.length - friendMessageCap);
    }
    if (_isTransient(m)) {
      _emitEvent(ChatSessionType.friend, uin2, m);
      return;
    }

    final existing = _friendSessions[uin2];
    // 自己发的、或正在查看该会话 → 不计未读。
    final muted = m.uin == _getMyUin() || _isViewing(ChatSessionType.friend, uin2);
    if (existing != null) {
      _friendSessions[uin2] = existing.copyWith(
        lastMessage: m,
        unreadCount: muted ? existing.unreadCount : existing.unreadCount + 1,
      );
    } else {
      // 会话不存在时补建：从好友列表直接进聊天时可能还没有会话对象，若不补建，
      // 消息虽落库却没有 chat_sessions 行 → 重启后该会话不出现（「会话丢失」）。
      // 昵称先用迷你号兜底，登录时会补成真昵称。
      _friendSessions[uin2] = ChatSession(
        id: uin2,
        type: ChatSessionType.friend,
        name: '$uin2',
        lastMessage: m,
        unreadCount: muted ? 0 : 1,
      );
    }
    _emitEvent(ChatSessionType.friend, uin2, m);
    _store.persistMessage(ChatSessionType.friend, uin2, m);
    _emitSessionSnapshot();
  }

  /// 群消息 upsert。
  void upsertGroup(int groupId, ChatMessage m) {
    final key = MessageStore.sessionKey(ChatSessionType.group, groupId);
    final list = _messagesCache.putIfAbsent(key, () => []);
    if (list.any((e) => sameMessage(e, m))) return;
    list.add(m);
    if (list.length > groupMessageCap && !_isHistoryExpanded(key)) {
      list.removeRange(0, list.length - groupMessageCap);
    }
    if (_isTransient(m)) {
      _emitEvent(ChatSessionType.group, groupId, m);
      return;
    }

    final existing = _groupSessions[groupId];
    final muted = m.uin == _getMyUin() || _isViewing(ChatSessionType.group, groupId);
    if (existing != null) {
      _groupSessions[groupId] = existing.copyWith(
        lastMessage: m,
        unreadCount: muted ? existing.unreadCount : existing.unreadCount + 1,
      );
    } else if (!muted) {
      _groupSessions[groupId] = ChatSession(
        id: groupId,
        type: ChatSessionType.group,
        name: '群 $groupId',
        lastMessage: m,
        unreadCount: 1,
      );
    }
    _emitEvent(ChatSessionType.group, groupId, m);
    _store.persistMessage(ChatSessionType.group, groupId, m);
    _emitSessionSnapshot();
  }

  /// 拉回某会话历史（网络/离线历史拉回时）：与已有历史**合并** → 升序归位 →  /// 落盘 → 回填会话摘要 → 发快照 → 通知已打开的聊天窗口刷新。
  ///
  /// 注意是「合并」而非「替换」：`buddysvr.chat_query` 是**消费式读取**，返回的
  /// 只是离线队列，既不含已经通过推送（WS）收到的消息，也不含更早的历史；直接
  /// 整体覆盖会把它们从内存和库里删掉（用户侧表现为「收到消息后进会话就少了几条」）。
  void replaceHistory(ChatSessionType type, int id, List<ChatMessage> msgs) {
    if (msgs.isEmpty) return;
    final key = MessageStore.sessionKey(type, id);
    final prev = _messagesCache[key];
    // 离线队列**是带** `extend_data` 的（五元组第 4 个元素，见
    // [ChatMessage.fromChatQueryTriple]）；这里只在本次消息确实没带时，才用内存里
    // 已有的同名消息回填丢失的字段 —— 例如同一条消息先经推送、后又被离线队列带回。
    final merged = preserveEmojiFields(msgs, prev);
    final sorted = sortMessagesAscending(mergeHistory(merged, prev));
    _messagesCache[key] = sorted;
    _store.persistHistory(type, id, sorted);
    final map = type == ChatSessionType.friend
        ? _friendSessions
        : _groupSessions;
    final existing = map[id];
    if (existing != null) {
      map[id] = existing.copyWith(lastMessage: sorted.last);
      _store.persistSession(type, id);
    }
    _emitSessionSnapshot();
    // 通知已打开的聊天窗口刷新（复用 ChatEvent：provider 只按 type/id 匹配）。
    _emitEvent(type, id, sorted.last);
  }

  /// 发件箱重试成功：把 (自己, 本地时间, 正文) 对应的失败回显标成已发送。
  ///
  /// 内存里没有这条（重启后还没打开会话）时只改库；下次打开会话自然读成成功。
  void markSent(
    ChatSessionType type,
    int id, {
    required int time,
    required String text,
  }) {
    final key = MessageStore.sessionKey(type, id);
    final list = _messagesCache[key];
    if (list != null) {
      final myUin = _getMyUin();
      for (var i = 0; i < list.length; i++) {
        final m = list[i];
        if (m.uin == myUin && m.time == time && m.text == text) {
          if (!m.isSuccess) {
            list[i] = m.copyWith(isSuccess: true);
            _emitEvent(type, id, list[i]);
            _emitSessionSnapshot();
          }
          break;
        }
      }
    }
    _store.markSent(type, id, time: time, text: text);
  }
}

/// 把「本次拉到的历史」与「已有的内存历史」合并成并集（按 `(uin,time,text)` 去重，
/// 顺序为先 incoming 后 existing 里多出来的）。纯函数，便于单测。
///
/// 存在的意义：`chat_query` 消费式读取只回离线队列，不含已收到的推送/更早历史，
/// 若用本次结果整体替换，就会把这些消息删掉。
List<ChatMessage> mergeHistory(
  List<ChatMessage> incoming,
  List<ChatMessage>? existing,
) {
  if (existing == null || existing.isEmpty) return incoming;
  String keyOf(ChatMessage m) => '${m.uin}:${m.time}:${m.text}';
  final seen = <String>{for (final m in incoming) keyOf(m)};
  final out = <ChatMessage>[...incoming];
  for (final m in existing) {
    if (seen.add(keyOf(m))) out.add(m);
  }
  return out;
}

/// 用旧消息里已有的表情字段，补回新拉到的历史消息上。
///
/// `buddysvr.chat_query` 回的是**消费式**离线队列（`[who, ts, text, extend, "0"]`），
/// 不含已收到的推送/更早历史，
/// 而动态/互动表情的真身在 `extend_data.interCode` 里 —— 直接整段覆盖会让
/// 收到的表情退化回「请升级到最新版本查看」。这里按 (uin,time,text) 匹配，
/// 把新消息缺的 [ChatMessage.interCode] / [ChatMessage.extendData] 补回来。
///
/// 纯函数，便于单测。
List<ChatMessage> preserveEmojiFields(
  List<ChatMessage> incoming,
  List<ChatMessage>? existing,
) {
  if (existing == null || existing.isEmpty) return incoming;
  final prior = <String, ChatMessage>{};
  for (final m in existing) {
    final hasEmoji =
        (m.interCode ?? '').isNotEmpty || (m.extendData ?? '').isNotEmpty;
    if (hasEmoji) prior['${m.uin}:${m.time}:${m.text}'] = m;
  }
  if (prior.isEmpty) return incoming;

  final out = <ChatMessage>[];
  for (final m in incoming) {
    final prev = prior['${m.uin}:${m.time}:${m.text}'];
    // 新消息自己带了表情/扩展字段就别动它（离线队列现在也会带 extend_data，
    // 用旧值覆盖等于又把它抹掉）。
    if (prev == null ||
        (m.interCode ?? '').isNotEmpty ||
        (m.extendData ?? '').isNotEmpty) {
      out.add(m);
      continue;
    }
    out.add(
      m.copyWith(interCode: prev.interCode, extendData: prev.extendData),
    );
  }
  return out;
}
