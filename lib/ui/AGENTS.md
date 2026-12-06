# lib/ui

Score 12 (distinct domain): 56 top-level `.dart` files / 30,414 LOC (90 files recursive), 37 `*_page.dart` libraries. Distinct from `lib/core` (services/models) and `lib/state` (provider graph) — pages own only local view state and project providers.

## OVERVIEW
App UI layer: `MainShell` is the entry widget imported by `main.dart` (`show MainShell`), plus one screen per file (`*_page.dart`). Only two subdirectories — shared page-agnostic widgets in `widgets/` (own AGENTS.md) and tokens/theme in `theme/` (own AGENTS.md).

## WHERE TO LOOK
| Task | Location |
|------|----------|
| Entry shell, 3 tabs (会话/好友/动态), responsive rail vs bar | `home_shell.dart` (`MainShell`, 505 LOC) |
| Chat screen | `chat_page.dart` (2,047) + parts `chat_page_composer` / `chat_page_bubbles` (693) / `chat_page_message_row` / `chat_page_actions`; multi-select state lives in `chat_selection_controller.dart` |
| Own / other player profile | `profile_page.dart` (450) + parts `profile_page_state_base` (565) / `_state_actions` (278) / `_widgets` (579) / `_widgets_compact` (290); `player_home_page.dart` (23) delegates to `ProfilePage(targetUin:)` |
| Session list + sort | `session_list_page.dart` (674) |
| Social graph: friends / family / partner / requests / relations | `friends_page.dart` (45) + `friends_page_state` (864) + `friends_page_list` (268); `family_page.dart` (529), `partner_page.dart`, `friend_request_page.dart` (493), `relation_page.dart` |
| Mail / message centre | `mail_page.dart` (declares `MailPage`, `MailDetailPage`, `MailSelection`) + parts `mail_page_state` (1,249) / `_widgets` / `_detail`; navigation/filter state in `mail_navigation_controller.dart` |
| Dynamics feed / detail / publish | `dynamics_page.dart` (445), `dynamics_detail_page.dart` (63) + parts `dynamics_detail_state` (1038) / `dynamics_detail_post` (490) / `dynamics_detail_comments` (578), `publish_dynamics_page.dart` (724), `dynamics_topic_page.dart` (362) |
| Settings — top level is the account card + 5 `SettingsNavTile` entries + logout only | `settings_page.dart` + `settings_account/_general/_notification/_privacy/_about_page.dart`; `theme_settings_page.dart` (384) is pushed from `settings_general_page.dart` |
| Auth / lock | `login_page.dart`, `lock_page.dart` |
| Groups, visitors, QR, blacklist, sign-in, data, bubbles | `group_detail_page.dart` (727), `visitor_list_page.dart`, `my_qr_page.dart`, `blacklist_page.dart`, `social_sign_page.dart`, `data_page.dart`, `bubble_page.dart`, `quit_group_page.dart` |

## CONVENTIONS
- Chat text goes through `widgets/app_l10n.dart`'s `l10nOf(context)` with a Chinese fallback; `test/l10n_hardcoded_test.dart` fails on a bare CJK display literal. Add new strings to both `lib/l10n/app_zh.arb` and `app_en.arb`, then `flutter gen-l10n`.
- Settings is two levels: `settings_page.dart` is only the account card + 5 group entries + logout; each entry pushes a `settings_*_page.dart` sub-page (shared row widgets live in `widgets/settings_tiles.dart` — `SettingsSectionHeader` / `SettingsNavTile` / `SettingsSwitchTile` / `SettingsInfoTile` / `showSettingsToast`). Put a new setting in the matching sub-page, never back on the top level.
- One screen per file with `_page.dart` suffix; one public `XxxPage` widget per file; private helper widgets are `_PascalCase` in the same file.
- When a page outgrows ~600 lines, split it with `part` / `part of` — the library and its public symbols (including test-locator keys and `MailSelection`) stay identical, so no importer changes. Split today: `chat_page` (4 parts), `dynamics_detail_page` (3), `mail_page` (3), `profile_page` (4), `friends_page` (2); `widgets/avatar_edit_dialog.dart` uses the same pattern.
- Opening/closing a chat never happens by navigation — mutate `activeSessionProvider.notifier` (`open` / `close`) and let `MainShell` react.
- Chat state is preserved by `MainShell._chatInstance`, keyed `ValueKey(sessionKeyOf(type, id))` (format defined in `core/models/session_key.dart`); `IndexedStack` swaps list vs chat on narrow widths.
- Responsive checks come from `theme/app_tokens.dart` (`isCompactWidth`, `adaptiveDensity`, `usesRailLayout`, `composeTextScaler`), not raw `MediaQuery` arithmetic. `usesRailLayout(windowWidth)` is the ONE rail-vs-bottom-bar decision — `home_shell.dart` and `session_list_page.dart` must both call it (a page-local copy made the session list show a second account entry in the AppBar whenever the shell had a rail). Escaping the OS font scale is also a bug: compose an in-app scale with `composeTextScaler(MediaQuery.textScalerOf(context), v)` instead of `copyWith(textScaler: ...)`.
- Clamp content width with `AppSizes.narrowContent` (760) for single-column settings/detail/profile pages and `AppSizes.listContent` (1000) for list pages; never hard-code widths.
- 服务端昵称带富文本标记（`[i][color][b]顾念`）与反斜杠转义（`我\n的轨迹`）。**不走富文本的地方必须先过 `plainNickname`**（`core/models/nickname.dart`）：AppBar 标题、各种名牌、确认弹窗、列表行、赠送面板标题都算。需要富文本的地方用 `RichTextView`（内部会做转义归一），`AvatarView` 内部已自带清洗。
  这个坑反复出现——同一屏里头卡渲染正常、标题却是 `[i][color][b]顾念`。排查方式：`grep -n "'\$name" lib/ui` 与 `grep -rn 'Text(\(widget\.\)\?name' lib/ui`，逐个看是不是人昵称。已知修过：主页 AppBar / 名牌、赠送面板标题、删除好友确认框（两处）、好友选择器与群成员选择器、家族成员列表。

## ANTI-PATTERNS
- **Never start the foreground keep-alive service from `MainShell`** — it only stops it. Starting on foreground entry shows a permanent notification the user explicitly rejected; start/stop belongs to the app lifecycle callbacks.
- Clearing a session must also null `MainShell._chatInstance`; otherwise the wide chat panel keeps showing the previous conversation with only the selection highlight gone, and the user cannot tell it closed.
- Don't reintroduce a divergent "mini" other-player profile view. `PlayerHomePage` is a 23-line delegate over `ProfilePage(targetUin:)` kept only because many callers already pass `targetUin`.
- Preserve `MainShell._conversations` filtering: friends appear in the session list only when `lastMessage != null`, groups always. Loosening it changes the session tab's meaning.
- Put shared components in `widgets/` (has its own AGENTS.md) or tokens in `theme/`, not alongside the pages.
