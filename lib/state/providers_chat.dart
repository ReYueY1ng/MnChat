part of 'providers.dart';

// ── 数据流 ───────────────────────────────────────────────────────────────

/// 会话列表（由 ChatService.sessionStream 驱动）。
final sessionListProvider = StreamProvider<SessionSnapshot>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.sessionStream;
});

/// 联系人列表。
final contactsProvider = StreamProvider<List<Contact>>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.sessionStream.map((snap) => snap.contacts);
});

/// 待处理好友申请列表（由 applyed_notify 推送驱动）。
final friendRequestStreamProvider = StreamProvider<List<FriendRequest>>((ref) {
  final service = ref.watch(chatServiceProvider);
  return service.friendRequestStream;
});

/// 待处理好友申请数（红点）。
final friendRequestCountProvider = Provider<int>((ref) {
  ref.watch(friendRequestStreamProvider);
  return ref.watch(chatServiceProvider).friendRequestCount;
});

/// 会话排序方式。
enum SessionSortMode {
  time('time', '按时间'),
  name('name', '按名称'),
  unread('unread', '按未读');

  const SessionSortMode(this.key, this.label);
  final String key;
  final String label;

  static SessionSortMode fromKey(String? k) => SessionSortMode.values
      .firstWhere((m) => m.key == k, orElse: () => SessionSortMode.time);
}

/// 会话排序方式（持久化到设置）。
final sessionSortModeProvider =
    NotifierProvider<SessionSortModeNotifier, SessionSortMode>(
      SessionSortModeNotifier.new,
    );

class SessionSortModeNotifier extends Notifier<SessionSortMode> {
  @override
  SessionSortMode build() {
    // 初始化：从设置读取（异步；provider 可能先被 dispose，用 ref.mounted 保护）
    ref
        .read(settingsProvider)
        .getString(SettingsKeys.sortMode)
        .then((k) {
          if (!ref.mounted) return;
          final m = SessionSortMode.fromKey(k);
          if (m != state) state = m;
        })
        .catchError((Object _) {
          // 设置读取失败保持默认值
        });
    return SessionSortMode.time;
  }

  Future<void> setMode(SessionSortMode mode) async {
    state = mode;
    await ref.read(settingsProvider).setString(SettingsKeys.sortMode, mode.key);
  }
}

/// 发件箱：失败消息的持久化重试队列。
///
/// 发送失败时由聊天页入队；连接恢复（[ChatServiceState.connected]）自动冲刷，
/// 退避由 [OutboxService] 自己调度。
final outboxServiceProvider = Provider<OutboxService>((ref) {
  final chat = ref.read(chatServiceProvider);
  final service = OutboxService(
    // 测试环境没有 databaseProvider：整体降级为无队列，不抛。
    getDb: () {
      try {
        return ref.read(databaseProvider);
      } catch (_) {
        return null;
      }
    },
    getMyUin: () => ref.read(myUinProvider),
    send: (m) async {
      final extend = m.extendData;
      if (extend != null && extend.isNotEmpty) {
        // 引用 / 语音 / 图片卡片：带原信封重发，不退化成纯文本。
        await chat.sendMessageWithExtend(
          type: m.type,
          sessionId: m.sessionId,
          text: m.text,
          extendData: extend,
          msgType: m.msgType,
        );
      } else if (m.type == ChatSessionType.friend) {
        await chat.sendFriendMessage(m.sessionId, m.text);
      } else {
        await chat.sendGroupMessage(m.sessionId, m.text);
      }
      // 成功：把本地那条失败回显标回成功（秒级时间 + 正文定位）。
      chat.confirmOutboxMessage(
        type: m.type,
        id: m.sessionId,
        text: m.text,
        localTime: m.createdAt,
      );
      return true;
    },
  );
  final sub = chat.stateStream.listen((state) {
    if (state == ChatServiceState.connected) {
      unawaited(service.flushDue());
    }
  });
  ref.onDispose(() {
    sub.cancel();
    service.dispose();
  });
  return service;
});

// ── 红包邀请（主连接 send_red_packet）──────────────────────────────────

/// 发送者 uin → 待领取红包。红包卡据此显示「领取」而不是去游戏里领。
final redPacketInvitesProvider =
    NotifierProvider<RedPacketInviteNotifier, Map<int, RedPacketInvite>>(
      RedPacketInviteNotifier.new,
    );

class RedPacketInviteNotifier
    extends Notifier<Map<int, RedPacketInvite>> {
  StreamSubscription<RedPacketInvite>? _sub;

  @override
  Map<int, RedPacketInvite> build() {
    // 账号切换/登出时重建，清掉上一账号的红包邀请。
    ref.watch(myUinProvider);
    final service = ref.watch(chatServiceProvider);
    _sub?.cancel();
    _sub = service.redPacketInvites.listen((invite) {
      if (!ref.mounted) return;
      state = {...state, invite.opUin: invite};
    });
    ref.onDispose(() {
      _sub?.cancel();
      _sub = null;
    });
    return {...service.pendingRedPackets};
  }

  /// 领取成功后由聊天卡调用，避免同一红包重复显示。
  void take(int uin) {
    if (!state.containsKey(uin)) return;
    state = {...state}..remove(uin);
  }
}

/// 发件箱快照（按会话计数）：UI 用它显示「N 条待重发」。
final outboxSnapshotProvider = StreamProvider<OutboxSnapshot>((ref) async* {
  final service = ref.watch(outboxServiceProvider);
  yield await service.snapshot();
  yield* service.changes;
});

// ── 会话本地偏好（免打扰 / 置顶 / 好友备注）────────────────────────────

/// 会话本地偏好快照：免打扰、置顶与好友备注。
///
/// 同一份状态被三个地方读：会话列表的排序与图标、通知闸门（后台弹不弹、
/// 未读加不加）、显示名解析。以前设置写进了 [SettingsStore] 但没有任何消费者，
/// 菜单提示「已开启免打扰」而通知照弹。这里做成 provider 唯一来源。
class SessionPrefs {
  const SessionPrefs({
    this.muted = const <String>{},
    this.pinned = const <String>{},
    this.notes = const <int, String>{},
  });

  /// 免打扰的会话 key（[SettingsKeys.sessionKey] 形态，已按当前账号过滤）。
  final Set<String> muted;

  /// 置顶的会话 key。
  final Set<String> pinned;

  /// 好友备注：uin → note。
  final Map<int, String> notes;

  bool isMuted(String sessionKey) => muted.contains(sessionKey);
  bool isPinned(String sessionKey) => pinned.contains(sessionKey);

  /// 有备注时用备注，否则返回 [fallback]（通常是会话原名）。
  String displayName(int? uin, String fallback) {
    if (uin == null) return fallback;
    final note = notes[uin];
    return (note == null || note.isEmpty) ? fallback : note;
  }
}

/// 会话本地偏好（账号隔离；登录后按当前 uin 重新加载）。
final sessionPrefsProvider =
    NotifierProvider<SessionPrefsNotifier, SessionPrefs>(
      SessionPrefsNotifier.new,
    );

class SessionPrefsNotifier extends Notifier<SessionPrefs> {
  @override
  SessionPrefs build() {
    final owner = ref.watch(myUinProvider);
    if (owner == 0) return const SessionPrefs();
    unawaited(_load(owner));
    return const SessionPrefs();
  }

  /// 设置存储不可用（未注入 databaseProvider 的 widget 测试）时返回 null：
  /// 偏好退化为内存态，不抛 —— 否则每个直接挂 ChatPage 的测试都会炸。
  SettingsStore? _trySettings() {
    try {
      return ref.read(settingsProvider);
    } catch (_) {
      return null;
    }
  }

  Future<void> _load(int owner) async {
    final settings = _trySettings();
    if (settings == null) return;
    try {
      final muted = await settings.mutedSessions(ownerUin: owner);
      final pinned = await settings.pinnedSessions(ownerUin: owner);
      final notes = await settings.friendNotes(ownerUin: owner);
      if (!ref.mounted) return;
      state = SessionPrefs(muted: muted, pinned: pinned, notes: notes);
    } catch (e) {
      log.warn('会话偏好加载失败: $e', tag: 'SessionPrefs');
    }
  }

  Future<void> setMuted(String sessionKey, bool on) async {
    final owner = ref.read(myUinProvider);
    final next = {...state.muted};
    if (on) {
      next.add(sessionKey);
    } else {
      next.remove(sessionKey);
    }
    state = SessionPrefs(muted: next, pinned: state.pinned, notes: state.notes);
    try {
      await _trySettings()?.setMuted(sessionKey, on, ownerUin: owner);
    } catch (e) {
      log.warn('免打扰持久化失败: $e', tag: 'SessionPrefs');
    }
  }

  Future<void> setPinned(String sessionKey, bool on) async {
    final owner = ref.read(myUinProvider);
    final next = {...state.pinned};
    if (on) {
      next.add(sessionKey);
    } else {
      next.remove(sessionKey);
    }
    state = SessionPrefs(muted: state.muted, pinned: next, notes: state.notes);
    try {
      await _trySettings()?.setPinned(sessionKey, on, ownerUin: owner);
    } catch (e) {
      log.warn('置顶持久化失败: $e', tag: 'SessionPrefs');
    }
  }

  Future<void> setNote(int uin, String note) async {
    final owner = ref.read(myUinProvider);
    final next = {...state.notes};
    if (note.trim().isEmpty) {
      next.remove(uin);
    } else {
      next[uin] = note.trim();
    }
    state = SessionPrefs(muted: state.muted, pinned: state.pinned, notes: next);
    try {
      await _trySettings()?.setFriendNote(uin, note, ownerUin: owner);
    } catch (e) {
      log.warn('备注持久化失败: $e', tag: 'SessionPrefs');
    }
  }
}

/// 会话显示名：好友有备注用备注，否则沿用会话名。
///
/// 单点实现，供会话列表 / 聊天标题 / 通知标题共用。
final sessionDisplayNameProvider = Provider.family<String, ChatSession>((
  ref,
  s,
) {
  if (s.type != ChatSessionType.friend) return s.name;
  final prefs = ref.watch(sessionPrefsProvider);
  return prefs.displayName(s.id, s.name);
});
