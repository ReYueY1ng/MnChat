# MnChat

迷你世界（Mini World）外部聊天客户端 — Flutter/Dart 实现。

支持 Linux 桌面、Windows 桌面与 Android；**不支持 Web**（已移除）。

## 功能

- **登录**：`login_v3` 协议（端口池随机负载均衡）+ WebSocket 心跳取 s2/s2t 令牌
- **好友聊天**：实时推送 + 离线历史拉取（buddysvr chat_query）
- **完整历史**：本地 SQLite 保留全部记录；会话内可加载更早、跳到某一天，重启恢复最新一页
- **失败重发**：发送失败进持久化发件箱，按指数退避自动重试（连接恢复即冲刷）
- **群聊**：实时推送 + 缓存历史
- **离线缓存**：Drift SQLite 本地持久化，登录开始就先恢复会话/好友/群，弱网首屏也有内容（多账号数据隔离）
- **头像与头像框**：网络头像 + 内存/磁盘 LRU 缓存（按用途独立配额）、静态与动画头像框
- **社交**：动态（发布/详情/通知）、家族、伙伴、称号、访客、黑名单
- **消息与资料**：邮件（msg_box）、玩家主页、二维码名片、富文本 / 表情；富媒体（图片/语音/卡片）可原样转发
- **通知**：Android 前台服务常驻通知 + 通知内联回复、Linux DBus 通知、Windows WinRT toast；按会话聚合、点击直达会话
- **已读回传**：好友走 `buddysvr.friend_check_newchat`、群走 `group_red_dot_info` 批量上报
- **红包**：接收 `send_red_packet` 后可在聊天卡里直接 `grab_red_packet` 领取
- **桌面集成**：系统托盘（关闭到托盘）
- **应用锁**：PIN 解锁
- **数据**：聊天记录导出 / 合并导入（JSON），可选口令加密（PBKDF2 + AES-256-GCM）；存储管理页可看占用、按保留期/会话清理并 VACUUM
- **排障**：轮转文件日志（自动脱敏）+ 全局异常捕获 + 一键导出诊断包
- **桌面效率**：Ctrl+F 全局搜索、Ctrl+K 快速切会话、多选复制/导出、剪贴板图片（含截图位图）直接粘贴
- **协议**：XXTEA + rotate-XOR 加密、LuaTable 响应解析、msgpack 编解码

## 技术栈

- Flutter 3.47.2（FVM，见 `.fvmrc`）
- Riverpod 3.x 状态管理
- Drift 离线存储（SQLite，schema v11；消息幂等索引 + 发件箱；备份含收藏/发件箱）
- Dio + `web_socket_channel` 通信
- `material_ui`（Flutter 官方从框架拆出的独立 Material 库）+ `flutter_chat_ui` 2.12.0

## 构建与检查

```sh
fvm flutter pub get
fvm flutter analyze      # 基线：0 error / 0 warning
fvm flutter test         # 基线：全部通过
fvm flutter run -d linux # 或： fvm flutter build apk
```

Linux 构建需要 `libnotify-dev`（Windows 通知插件在 Linux 侧也会编入）。

CI：`.github/workflows/quality.yml` 跑 analyze + test；`build_apk.yml` /
`build_linux.yml` / `build_windows.yml` 构建制品；推送 `v*` tag 由 `release.yml`
发布 GitHub Release（含 APK）。Flutter 版本同样取自 `.fvmrc`。

Termux 本地构建：`android/gradle.properties` 里 `android.aapt2FromMavenOverride`
与 `android.enableResourceOptimizations` 默认注释，需在 Termux 下自行取消注释
（官方 build-tools 是 x86_64，在 aarch64 上无法执行）。

## 安全模型

- **保存的账号密码**：AES-CBC + 随机 IV + HMAC-SHA256 认证标签加密后落盘，
  密钥由固定盐与账号 uin 派生。目标是「数据库文件被读取 / 备份泄露时密码不明文可见」。
- **应用锁 PIN**：加盐哈希存储，绝不保存明文。
- 明确的局限：这是客户端逆向项目，**能拿到源码的攻击者总能提取密钥**，
  因此不是防 root / 调试器的银行级安全。

## 已知限制

- 仅支持口令登录，不支持微信 / QQ 登录
- 平台：不支持 Web / iOS / macOS

