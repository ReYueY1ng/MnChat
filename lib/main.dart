import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'app/deep_link_coordinator.dart' show DeepLinkCoordinator;
import 'app/desktop_shell.dart'
    show initDesktopShell, syncDesktopUnread, showDesktopWindow;
import 'core/models/deep_link.dart';
import 'core/models/messages.dart';
import 'core/models/mention.dart' show textMentions;
import 'core/models/nickname.dart' show plainNickname;
import 'core/models/skin_head_catalog.dart' show headIconAsset;
import 'core/services/app_lock.dart';
import 'core/services/diagnostics.dart' show installCrashHandlers;
import 'core/services/chat/notify_gate.dart'
    show NotifyGateInput, shouldNotifyMessage;
import 'core/services/chat/online_notify.dart'
    show newlyOnlineFriends, onlineFriendUins;
import 'core/services/chat_service.dart'
    show ChatService, ChatEvent, SessionSnapshot;
import 'core/services/notification_service.dart';
import 'core/storage/app_database.dart';
import 'core/storage/settings_store.dart';
import 'core/utils/log.dart';
import 'core/utils/rotating_log.dart' show RotatingLogFile;
import 'chat/message_adapter.dart' show isTransientSignal;
import 'l10n/app_localizations.dart';
import 'state/providers.dart';
import 'ui/home_shell.dart' show MainShell;
import 'ui/lock_page.dart';
import 'ui/login_page.dart';
import 'ui/theme/app_theme.dart';
import 'ui/theme/app_tokens.dart' show AppContrast, isDesktopPlatform;

/// 本模块日志标签。
const String _logTag = 'Main';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // media_kit（视频播放，深链 `mnchat://video?url=…`）需要在建 Player 前初始化
  // 原生内核；不初始化会在打开视频时直接报错。
  MediaKit.ensureInitialized();
  // 桌面端深链：命令行参数（如 `mnchat://friend/123`）。Linux/Windows 的 Flutter
  // runner 会把 argv 交给入口函数，无需操作系统级协议注册即可打开指定会话。
  // 日志落盘 + 全局错误钩子：必须在业务代码之前装好，否则启动期崩溃无处可查。
  // 落盘失败（只读文件系统等）只降级为控制台日志，绝不阻断启动。
  try {
    final support = await getApplicationSupportDirectory();
    final logFile = RotatingLogFile(
      directory: Directory('${support.path}/logs'),
    );
    await logFile.init();
    Log.addSink(logFile.write);
    installCrashHandlers(flush: () => unawaited(logFile.flush()));
  } catch (e) {
    log.warn('日志文件初始化失败（已降级为控制台输出）: $e', tag: _logTag);
  }

  final initialLink = parseDeepLink(args.isEmpty ? null : args.first);
  final db = AppDatabase(openAppDatabaseConnection());
  // 托盘/窗口初始化必须在 runApp **之后**、且不能 await：
  // 它要走平台通道（window_manager）与根 bundle（图标解码），这两者在
  // hot restart 后可能迟迟不返回；若像以前那样在 runApp 之前 await，
  // runApp 永远执行不到，界面会卡在旧帧上（表现为"热重启后整个 UI 卡死"）。
  // 放到首帧之后再初始化，最坏情况只是"没有托盘"，界面不受影响。
  runApp(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MnChatApp(initialLink: initialLink),
    ),
  );
  unawaited(initDesktopShell(db));
}

class MnChatApp extends ConsumerStatefulWidget {
  const MnChatApp({super.key, this.initialLink});

  /// 冷启动深链（桌面命令行参数，或移动端的初始 intent/短链接）。
  final DeepLink? initialLink;

  @override
  ConsumerState<MnChatApp> createState() => _MnChatAppState();
}

class _MnChatAppState extends ConsumerState<MnChatApp>
    with WidgetsBindingObserver {
  bool _autoLoginTried = false;

  /// 是否存在可用的自动登录凭据（启动时先读一次，用于跳过登录页停留）。
  bool _autoLoginAvailable = false;

  /// 应用锁是否启用（启动时读一次，设置变更时同步）。
  bool _lockEnabled = false;

  /// 当前是否处于锁定态（启动 / 从后台回前台时置位）。
  bool _locked = false;

  /// 是否**真的**进过后台（paused / hidden）。
  ///
  /// 桌面端「窗口失焦」只会上报 `inactive`，不算后台；只有最小化 / 隐藏窗口
  /// 才会上报 `hidden`。用这个粘性标记（而非"上一次状态"）判断，可避免
  /// `hidden → inactive → resumed` 这类多步恢复序列被漏判。
  bool _wasBackground = false;

  /// 后台通知订阅（dispose 时必须取消，否则泄漏）。
  StreamSubscription<ChatEvent>? _notifySub;

  /// 通知服务（按平台选择实现）；dispose 时释放。
  NotificationService? _notifications;

  /// 通知点击订阅（点通知 → 打开对应会话）。
  StreamSubscription<String>? _tapSub;

  /// 通知上的「标记已读」订阅。
  StreamSubscription<String>? _readSub;

  /// 通知内联回复订阅（Android RemoteInput）。
  StreamSubscription<NotificationReply>? _replySub;

  /// 冷启动时收到的、登录前还不能发送的通知回复。
  final List<NotificationReply> _pendingReplies = <NotificationReply>[];

  /// 每个会话最近的若干条正文，供通知折叠面板展示。
  final Map<String, List<String>> _recentTexts = {};

  /// 登录前点到通知：先记住 key，登录成功后补开。
  String? _pendingTapSessionKey;

  /// 深链路由用的 Navigator key（固定页面靠它 push；会话不压栈，仍走
  /// `activeSessionProvider`）。
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

  /// 深链/快捷方式路由（解析、挂起、登录后落地）。
  late final DeepLinkCoordinator _links;

  /// 通知权限是否已申请过（只申请一次）。
  bool _notifyPermissionAsked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 监听登录态：曾登录后变为未登录（手动登出）→ 清除"可自动登录"
    // 标记，回到登录页。否则 _autoLoginAvailable 保持 true，登出后
    // home 仍进入 MainShell，表现为"无法退出登录"。
    ref.listenManual(authProvider, (prev, next) {
      if (prev?.isLoggedIn == true && next.isLoggedIn == false && mounted) {
        if (_autoLoginAvailable) setState(() => _autoLoginAvailable = false);
        _clearNotificationState();
      }
      // 登录成功：申请通知权限（Android 13+）并补开「登录前点击的通知」
      if (prev?.isLoggedIn != true && next.isLoggedIn) _afterLogin();
    });
    // 设置页开关变化即时同步（关闭时立刻取消锁定态）
    ref.listenManual(lockEnabledProvider, (_, next) {
      if (!mounted) return;
      setState(() {
        _lockEnabled = next;
        if (!next) _locked = false;
      });
    });
    // 冷启动深链（桌面命令行 / 移动端 intent）与快捷方式：与通知点击共用同一条导航通道。
    _links = DeepLinkCoordinator(
      navKey: _navKey,
      isDesktop: isDesktopPlatform,
      isReady: () =>
          ref.read(authProvider).isLoggedIn || _autoLoginAvailable,
      isAlive: () => mounted,
      openSession: (type, id) =>
          ref.read(activeSessionProvider.notifier).open(type, id),
    );
    _links.setInitial(widget.initialLink);
    unawaited(_links.init());
    _prepareAutoLogin();
  }

  /// 启动即读取设置：若有自动登录凭据 → 直接走"正在自动登录"启动页。
  Future<void> _prepareAutoLogin() async {
    final settings = ref.read(settingsProvider);
    final enabled = await settings.getBool(SettingsKeys.autoLogin);
    final creds = enabled ? await settings.loadCredentials() : null;
    // 应用锁：仅当开关开启且已设置密码时才需要解锁。
    final lockOn = await settings.getBool(SettingsKeys.lockEnabled);
    final hasPin = lockOn && await AppLockService(settings).isPinSet();
    if (!mounted) return;
    setState(() {
      _autoLoginAvailable = creds != null;
      _lockEnabled = lockOn;
      _locked = hasPin;
    });
    // 后台新消息通知监听（含通知点击跳转 / 平台通知实现初始化）
    await _initNotifications();
    // 等设置读取完成后再尝试自动登录，消除与启动页的竞态
    await _tryAutoLogin();
  }

  /// 初始化通知服务，并接上事件流与点击回调。
  Future<void> _initNotifications() async {
    final svc = ref.read(notificationServiceProvider);
    _notifications = svc;
    // 先订阅再 init：冷启动时 pending 回复会在 init 里回放，晚订阅会丢。
    _tapSub = svc.taps.listen(_openSessionFromKey);
    _readSub = svc.readRequests.listen(_markReadFromKey);
    _replySub = svc.replies.listen(_replyFromNotification);
    await svc.init();
    // 点击通知 → 打开对应会话（热启动）
    // 通知上的「标记已读」动作（目前只有 Linux 提供）
    // 冷启动：应用是被点击通知拉起来的 → 直接进那个会话
    final initial = await svc.initialTapSessionKey();
    if (initial != null && initial.isNotEmpty) _openSessionFromKey(initial);
    _subscribeNotifications(svc);
  }

  /// 点击通知 → 打开对应会话（key 形如 `friend_123` / `group_456`）。
  void _openSessionFromKey(String key) {
    final parsed = _parseSessionKey(key);
    if (parsed == null) return;
    // 尚未登录（冷启动早期）→ 先记住，登录成功后补开
    if (!mounted || !ref.read(authProvider).isLoggedIn) {
      _pendingTapSessionKey = key;
      return;
    }
    ref.read(activeSessionProvider.notifier).open(parsed.type, parsed.id);
    if (isDesktopPlatform) unawaited(showDesktopWindow());
  }

  /// 通知内联回复：直接发到对应会话（好友/群），成功后撤掉通知。
  void _replyFromNotification(NotificationReply reply) {
    final parsed = _parseSessionKey(reply.sessionKey);
    if (parsed == null) return;
    if (!mounted || !ref.read(authProvider).isLoggedIn) {
      // 只有「正在自动登录」的冷启动才排队；已登出状态下的回复直接丢弃，
      // 避免把内容发到下一个登录的账号。
      if (_autoLoginAvailable) _pendingReplies.add(reply);
      return;
    }
    unawaited(_sendNotificationReply(parsed, reply));
  }

  Future<void> _sendNotificationReply(
    ({ChatSessionType type, int id}) parsed,
    NotificationReply reply,
  ) async {
    final service = ref.read(chatServiceProvider);
    try {
      if (parsed.type == ChatSessionType.friend) {
        await service.sendFriendMessage(parsed.id, reply.text);
      } else {
        await service.sendGroupMessage(parsed.id, reply.text);
      }
      service.addLocalMessage(parsed.type, parsed.id, reply.text);
      await _notifications?.cancel(reply.sessionKey);
    } catch (e) {
      log.warn('通知回复发送失败: $e', tag: _logTag);
    }
  }

  /// 通知上的「标记已读」→ 清掉该会话未读并撤掉通知。
  void _markReadFromKey(String key) {
    final parsed = _parseSessionKey(key);
    if (parsed == null) return;
    if (!mounted || !ref.read(authProvider).isLoggedIn) return;
    ref.read(chatServiceProvider).markRead(parsed.type, parsed.id);
    unawaited(_notifications?.cancel(key) ?? Future<void>.value());
  }

  /// 解析会话 key；格式非法返回 null。
  ({ChatSessionType type, int id})? _parseSessionKey(String key) {
    final sep = key.lastIndexOf('_');
    if (sep <= 0) return null;
    final id = int.tryParse(key.substring(sep + 1));
    if (id == null || id == 0) return null;
    final type = key.substring(0, sep) == ChatSessionType.group.name
        ? ChatSessionType.group
        : ChatSessionType.friend;
    return (type: type, id: id);
  }

  /// 登录成功后的通知相关动作：申请权限 + 补开「登录前点击的通知」。
  void _afterLogin() {
    // 账号切换后，上一账号的会话预览与在线好友集合不能继续参与通知判断；
    // 但登录前排队等待补开的目标（通知点击/内联回复）要保留到下面处理。
    _recentTexts.clear();
    _onlineSeen.clear();
    if (!_notifyPermissionAsked) {
      _notifyPermissionAsked = true;
      // Android 13+ 必须在运行时申请，否则系统静默丢弃所有通知
      unawaited(ref.read(notificationServiceProvider).requestPermission());
    }
    final pending = _pendingTapSessionKey;
    if (pending != null) {
      _pendingTapSessionKey = null;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _openSessionFromKey(pending),
      );
    }
    // 登录前收到的通知回复（冷启动补发）现在可以发了。
    for (final reply in _pendingReplies) {
      _replyFromNotification(reply);
    }
    _pendingReplies.clear();
    // 登录前到的深链 / 快捷方式在这里补做。
    _links.apply();
  }

  /// 清空账号级的通知辅助状态（登出 / 换账号时调用）。
  void _clearNotificationState() {
    _recentTexts.clear();
    _onlineSeen.clear();
    _pendingTapSessionKey = null;
    _pendingReplies.clear();
  }

  /// 是否处于「用户看不到界面」的状态。
  ///
  /// **`inactive` 不算后台**：Android 上它只表示「可见但失焦」（系统弹窗、下拉
  /// 通知栏、切换任务都会触发），把它当后台正是「前台也在弹通知」的来源。
  bool get _isBackground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.hidden ||
        lifecycle == AppLifecycleState.detached;
  }

  /// 前后台切换时同步保活：Android 只在后台启动前台服务（前台通知栏保持干净）。
  void _syncBackgroundService(AppLifecycleState state) {
    final svc = _notifications;
    if (svc == null) return;
    final background =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    svc.setBackgroundMode(background && ref.read(keepAliveProvider));
  }

  /// 订阅 ChatService 事件流：仅**后台**弹系统通知，且按会话聚合。
  /// 上一次看到的"在线好友"集合 —— 用来识别「离线 → 在线」的跳变。
  final Set<int> _onlineSeen = <int>{};
  ProviderSubscription<AsyncValue<SessionSnapshot>>? _onlineSub;

  /// 好友上线通知：对齐反编译 `friendservice.lua:7618-7624` 的
  /// `DoFriendOnlineNotify` —— 只有**离线→在线**且开了「上线通知」才提醒。
  void _subscribeOnlineNotify(NotificationService svc) {
    _onlineSub?.close();
    _onlineSub = ref.listenManual<AsyncValue<SessionSnapshot>>(
      sessionListProvider,
      (prev, next) {
        final snap = next.asData?.value;
        if (snap == null) return;
        // 桌面端：窗口标题/托盘提示带未读总数（移动端空操作）。
        unawaited(
          syncDesktopUnread(
            snap.sessions.fold<int>(0, (a, s) => a + s.unreadCount),
          ),
        );
        final online = onlineFriendUins(snap.sessions);
        // 首次只记录基线，不提醒（刚启动时人人都是"新上线"）。
        final baseline = _onlineSeen.isEmpty && prev?.asData?.value == null;
        final fresh = newlyOnlineFriends(_onlineSeen, online);
        _onlineSeen
          ..clear()
          ..addAll(online);
        if (baseline || !_isBackground) return;
        for (final uin in fresh) {
          unawaited(_notifyOnline(svc, snap, uin));
        }
      },
    );
  }

  Future<void> _notifyOnline(
    NotificationService svc,
    SessionSnapshot snap,
    int uin,
  ) async {
    try {
      if (!ref.read(notifyEnabledProvider)) return;
      if (ref.read(dndEnabledProvider) &&
          ref.read(dndWindowProvider).contains(DateTime.now())) {
        return;
      }
      final store = ref.read(settingsProvider);
      if (!await store.friendOnlineNotify(uin)) return;
      ChatSession? session;
      for (final s in snap.sessions) {
        if (s.type == ChatSessionType.friend && s.id == uin) {
          session = s;
          break;
        }
      }
      final name = session?.name ?? '$uin';
      svc.showMessage(
        MessageNotification(
          // 用独立 key：不要顶掉这个好友的新消息通知。
          sessionKey: 'online_$uin',
          title: '好友上线',
          text: '你的好友「$name」上线了',
          group: false,
          avatarUrl: session?.avatar,
          avatarAsset: _headAssetOf(session),
          sound: ref.read(notifySoundProvider),
          vibrate: ref.read(notifyVibrateProvider),
        ),
      );
    } catch (_) {
      // 通知失败不影响其它流程
    }
  }

  void _subscribeNotifications(NotificationService svc) {
    final service = ref.read(chatServiceProvider);
    _notifySub?.cancel();
    _subscribeOnlineNotify(svc);
    _notifySub = service.eventStream.listen((event) {
      if (!mounted) return;
      final l10n = _l10n(context);
      final raw = event.message.text;
      final isGroup = event.sessionType == ChatSessionType.group;
      final key = '${event.sessionType.name}_${event.sessionId}';
      final nick = service.myNickname;
      final mentionsMe = isGroup &&
          (textMentions(raw, nick) ||
              textMentions(raw, plainNickname(nick)));
      final allowed = shouldNotifyMessage(
        NotifyGateInput(
          notificationsEnabled: ref.read(notifyEnabledProvider),
          senderUin: event.message.uin,
          myUin: service.myUin,
          isTransient: isTransientSignal(event.message),
          dndActive:
              ref.read(dndEnabledProvider) &&
              ref.read(dndWindowProvider).contains(DateTime.now()),
          sessionMuted: ref.read(sessionPrefsProvider).isMuted(key),
          inBackground: _isBackground,
          isGroup: isGroup,
          mentionOnlyGroups: ref.read(notifyMentionOnlyProvider),
          mentionsMe: mentionsMe,
        ),
      );
      if (!allowed) {
        // 未提及本人的群消息不弹，但记下正文供后续折叠展示仍要更新。
        return;
      }
      final hide = ref.read(hideNotifyContentProvider);
      // 该会话最近几条正文（隐私模式下不收集）
      final recent = _recentTexts.putIfAbsent(key, () => <String>[]);
      if (!hide && raw.isNotEmpty) {
        recent.add(raw.length > 60 ? '${raw.substring(0, 60)}…' : raw);
        if (recent.length > 5) recent.removeRange(0, recent.length - 5);
      }
      final session = _sessionOf(service, event);
      svc.showMessage(
        MessageNotification(
          sessionKey: key,
          title: hide
              ? l10n?.notificationMnChatNew ?? 'MnChat · 新消息'
              : _sessionTitleOf(session, isGroup, l10n),
          text: hide
              ? l10n?.notificationOneNew ?? '你有一条新消息'
              : (raw.isEmpty
                    ? l10n?.notificationNewMessage ?? '新消息'
                    : (raw.length > 30
                          ? '${raw.substring(0, 30)}…'
                          : raw)),
          lines: hide ? const [] : List<String>.from(recent),
          group: isGroup,
          // 通知头像：优先本地头像本体图标（无需联网），其次网络头像
          avatarUrl: session?.avatar,
          avatarAsset: _headAssetOf(session),
          sound: ref.read(notifySoundProvider),
          vibrate: ref.read(notifyVibrateProvider),
        ),
      );
    });
  }

  /// 事件对应的会话（取通知标题与头像用）；找不到返回 null。
  ChatSession? _sessionOf(ChatService service, ChatEvent event) {
    for (final s in service.sessions) {
      if (s.type == event.sessionType && s.id == event.sessionId) return s;
    }
    return null;
  }

  /// 通知标题：会话名（群聊加前缀，好友优先本地备注）；取不到时退化为「新消息」。
  String _sessionTitleOf(
    ChatSession? session,
    bool isGroup,
    AppLocalizations? l10n,
  ) {
    final raw = session?.name.trim() ?? '';
    final name = session == null
        ? raw
        : ref.read(sessionDisplayNameProvider(session)).trim();
    if (name.isEmpty) {
      return isGroup
          ? l10n?.notificationGroupNew ?? '群聊新消息'
          : l10n?.notificationNewMessage ?? '新消息';
    }
    return isGroup ? '${l10n?.notificationGroupPrefix ?? '群聊'} · $name' : name;
  }

  /// 本地化表（delegate 未挂时返回 null，调用方用中文回退）。
  AppLocalizations? _l10n(BuildContext context) {
    try {
      return AppLocalizations.of(context);
    } catch (_) {
      return null;
    }
  }

  /// 会话的本地头像图标（头像本体 type/id 有对应资源时）—— 通知大图标优先用它，
  /// 免得为了一个通知去联网下载；返回 Flutter asset key。
  String? _headAssetOf(ChatSession? session) {
    final type = session?.headType;
    final id = session?.headId;
    if (type == null || id == null || id <= 0) return null;
    return headIconAsset(type, id);
  }

  /// 自动登录：成功后进入会话页；失败/无凭据回登录页。
  Future<void> _tryAutoLogin() async {
    if (_autoLoginTried) return;
    _autoLoginTried = true;
    await ref.read(authProvider.notifier).autoLogin();
    // 自动登录失败 → 清除"待自动登录"标记，回退到登录页
    if (mounted && !ref.read(authProvider).isLoggedIn && _autoLoginAvailable) {
      setState(() => _autoLoginAvailable = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifySub?.cancel();
    _notifySub = null;
    _tapSub?.cancel();
    _tapSub = null;
    _readSub?.cancel();
    _readSub = null;
    _replySub?.cancel();
    _replySub = null;
    _links.dispose();
    _notifications?.dispose();
    _notifications = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 前后台切换同步保活：只在后台挂前台服务，回到前台立刻摘掉常驻通知
    _syncBackgroundService(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wasBackground = true;
    }
    // 回前台动作（重连 / 重新上锁）只在**确实进过后台**时执行。
    // 桌面端窗口聚焦也会上报 resumed（失焦是 inactive），若不加这个门闩，
    // 每次点回窗口都会被当成"回前台"而重连、刷新一遍会话。
    if (state == AppLifecycleState.resumed && _wasBackground) {
      _wasBackground = false;
      // 若 WS 断开则重连；活跃则强制心跳（防止账号在游戏端被标记离线）。
      ref.read(chatServiceProvider).ensureConnection();
      if (_lockEnabled && !_locked && mounted) {
        setState(() => _locked = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider);
    final themeMode = ref.watch(appThemeModeProvider);
    final accent = ref.watch(accentColorProvider);
    // 主题收口（AMOLED / 高对比 / 动态取色）：关掉或平台不支持时
    // dynamicSeed 为 null → 回落到用户手选的强调色，输出与改动前逐位一致。
    final dynamicSeed = ref.watch(dynamicColorSeedProvider).asData?.value;
    final amoled = ref.watch(appAmoledProvider);
    final contrast = ref.watch(appHighContrastProvider)
        ? AppContrast.high
        : AppContrast.standard;
    final loggedIn = auth.isLoggedIn || _autoLoginAvailable;
    final showLock = loggedIn && _lockEnabled && _locked;

    return MaterialApp(
      // 窗口/任务切换器标题取自 ARB（l10n）——3.47 起用 onGenerateTitle，
      // 因为 title 无法在无 context 时本地化。
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      // 深链要 push 固定页面（收藏/搜索/搭子）：这些是真正的页面路由。
      // 会话刻意不进路由栈，仍由 activeSessionProvider + MainShell 反应。
      navigatorKey: _navKey,
      // 状态恢复作用域：MainShell 用它记住“上次打开的会话”。
      restorationScopeId: 'mnchat',
      // 本地化：**必须用 material_ui 的 GlobalMaterialLocalizations.delegates**。
      // Material/Cupertino 从 SDK 拆出后它们各自一套类型：挂
      // flutter_localizations 的 delegate 不会让 material_ui 的 MaterialApp
      // 找到自己的 MaterialLocalizations（文本框长按菜单、日期选择器、语义朗读
      // 都会报「No MaterialLocalizations found」或回退英文）。
      // 这一个常量已覆盖 Material + Cupertino + Widgets 三套。
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      // 关闭 M3 的「拉伸」过滚指示器（见 [AppScrollBehavior]）。
      scrollBehavior: const AppScrollBehavior(),
      theme: buildAppTheme(
        Brightness.light,
        seedColor: dynamicSeed ?? accent,
        amoled: amoled,
        contrastLevel: contrast,
      ),
      darkTheme: buildAppTheme(
        Brightness.dark,
        seedColor: dynamicSeed ?? accent,
        amoled: amoled,
        contrastLevel: contrast,
      ),
      themeMode: switch (themeMode) {
        AppThemeMode.system => ThemeMode.system,
        AppThemeMode.light => ThemeMode.light,
        AppThemeMode.dark => ThemeMode.dark,
      },
      home: !loggedIn
          ? const LoginPage()
          : showLock
          ? LockPage(onUnlocked: () => setState(() => _locked = false))
          // 已登录或即将自动登录：直接进会话页，登录在后台完成
          : const MainShell(),
    );
  }
}
