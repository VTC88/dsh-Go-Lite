import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../ui_config/ui_config.dart' show UiHideItem, uiHiddenProvider;
import '../common/expand_reveal.dart';
import '../common/fade_in.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'empty_actions.dart';
import 'widgets/whale_tail.dart';

/// 一条建议:一枚带色底的线性小图标 + 标题 + 一行说明,点了把 [prompt] 填进输入条
/// 或执行自定义 [onTap]（ui.json / 插件 starter）。
class ChatSuggestion {
  const ChatSuggestion(
    this.icon,
    String label,
    String prompt, {
    this._detail,
    this.tint = SuggestionTint.blue,
    this.source,
    this.onTap,
  }) : _label = label,
       _prompt = prompt,
       _defaultIndex = null;

  const ChatSuggestion._default(this.icon, this._defaultIndex, this.tint)
    : _label = null,
      _prompt = null,
      _detail = null,
      source = null,
      onTap = null;

  final IconData icon;
  final SuggestionTint tint;
  final String? _label;
  final String? _prompt;
  final String? _detail;
  final int? _defaultIndex;

  /// Optional plugin title shown as a quiet provenance line on starter cards.
  final String? source;

  /// Optional custom action (ui.json / plugin starter); null fills [prompt].
  final VoidCallback? onTap;

  String get label =>
      _label ??
      switch (_defaultIndex) {
        0 => appL10n.viewSuggestWorkspace,
        1 => appL10n.viewSuggestWordCount,
        2 => appL10n.viewSuggestNode,
        _ => appL10n.viewSuggestGit,
      };

  /// One line under the title: what the suggestion will do.
  String? get detail => _defaultIndex == null
      ? _detail
      : switch (_defaultIndex) {
          0 => appL10n.viewSuggestWorkspaceHint,
          1 => appL10n.viewSuggestWordCountHint,
          2 => appL10n.viewSuggestNodeHint,
          _ => appL10n.viewSuggestGitHint,
        };

  String get prompt =>
      _prompt ??
      switch (_defaultIndex) {
        0 => appL10n.viewSuggestWorkspacePrompt,
        1 => appL10n.viewSuggestWordCountPrompt,
        2 => appL10n.viewSuggestNodePrompt,
        _ => appL10n.viewSuggestGitPrompt,
      };
}

const defaultSuggestions = <ChatSuggestion>[
  ChatSuggestion._default(AppIcons.folderOpen, 0, SuggestionTint.teal),
  ChatSuggestion._default(AppIcons.code, 1, SuggestionTint.violet),
  ChatSuggestion._default(AppIcons.terminal, 2, SuggestionTint.amber),
  ChatSuggestion._default(AppIcons.tip, 3, SuggestionTint.blue),
];

/// Tips about using DSH Go, one at a time under the suggestions. Each names
/// a gesture or entry the app really has (see the handlers it describes).
List<String> defaultTips() => [
  appL10n.viewTipSteer,
  appL10n.viewTipMidRun,
  appL10n.viewTipSlash,
  appL10n.viewTipMention,
  appL10n.viewTipReplyMenu,
  appL10n.viewTipEditResend,
  appL10n.viewTipQuote,
  appL10n.viewTipTitleDetails,
  appL10n.viewTipContextRing,
  appL10n.viewTipDrawerMenu,
  appL10n.viewTipSearch,
  appL10n.viewTipSettingsSearch,
  appL10n.viewTipModelHere,
  appL10n.viewTipQuickPanel,
  appL10n.viewTipFolderNewChat,
  appL10n.viewTipSwitchHost,
  appL10n.viewTipPasteImage,
  appL10n.viewTipLauncher,
  appL10n.viewTipActivityStrip,
  appL10n.viewTipImageZoom,
  appL10n.viewTipQueuedRecall,
  appL10n.viewTipKeyboard,
  appL10n.viewTipChartDrag,
  appL10n.viewTipCopyPath,
  appL10n.viewTipAnswerInline,
  appL10n.viewTipWallpaper,
];

/// 当前时间的来源(测试里固定它,让问候语可复现)。
@visibleForTesting
DateTime Function() chatClock = DateTime.now;

/// 问候语:按本地时间。
String greetingFor(DateTime now) {
  final h = now.hour;
  if (h >= 5 && h < 11) return appL10n.viewGreetingMorning;
  if (h >= 11 && h < 13) return appL10n.viewGreetingNoon;
  if (h >= 13 && h < 18) return appL10n.viewGreetingAfternoon;
  if (h >= 18 && h < 23) return appL10n.viewGreetingEvening;
  return appL10n.viewGreetingNight;
}

/// 新对话的空状态:居中偏上,一尾很淡的鲸尾 + 按时段的问候 + 一句短副标题,
/// 下面是几档控件(empty_actions.dart):
///
/// - 主操作至多一个,只在这一屏自己有出路时出现(连不上引擎:「重新连接」);
/// - 同一规格的安静胶囊:工作区胶囊,以及这次对话的选项(文件夹、预设、权限);
/// - 2×2 的建议卡片:带色底的小图标 + 标题 + 一行说明;
/// - 最下面一行小技巧,点一下换下一条。
///
/// 输入条才是这一屏的主角,这里只是安静地递几个起点。
class ChatEmptyState extends StatelessWidget {
  const ChatEmptyState({
    super.key,
    required this.connected,
    required this.onSuggestion,
    this.connecting = false,
    this.starting = false,
    this.tidying = false,
    this.onReconnect,
    this.idle,
    this.now,
    this.suggestions = defaultSuggestions,
    this.workspace,
    this.onWorkspace,
    this.options,
    this.tips,
    this.tipStart,
    this.hero,
    this.title,
    this.subtitle,
  });

  final bool connected;
  final bool connecting;

  /// The on-device engine is booting.
  final bool starting;

  /// Booting includes the one-time tidy of plugin files (RuntimeStatus.tidyingFiles).
  final bool tidying;

  /// The engine could not be reached: the one primary pill, 「重新连接」,
  /// where the workspace chip goes; the suggestions fold away.
  final VoidCallback? onReconnect;

  /// 本机 is down and won't come up by itself (not installed, or stopped
  /// with 打开 App 时自动启动 off): the subtitle says so and the one primary
  /// pill fixes it (「安装运行环境」 / 「启动引擎」).
  final ChatIdleAction? idle;
  final ValueChanged<ChatSuggestion> onSuggestion;

  /// The workspace the new conversation starts in (null: the default).
  final String? workspace;

  /// Switches [workspace].
  final VoidCallback? onWorkspace;

  /// The new conversation's options (folder, preset, permissions), one row of
  /// quiet chips under the workspace chip. Shown only while connected.
  final Widget? options;

  /// The tip line's tips; null = [defaultTips], empty = no tip line.
  final List<String>? tips;

  /// The first tip shown (tests); defaults to a random one.
  final int? tipStart;

  /// Another page's own head (an external agent's mark) in place of the
  /// default whale tail. Null: the whale tail.
  final Widget? hero;

  /// In place of the greeting (an agent's name).
  final String? title;

  /// In place of the subtitle in every state; empty shows none.
  final String? subtitle;

  /// 测试注入;默认取当前时间。
  final DateTime? now;
  final List<ChatSuggestion> suggestions;

  /// Same side margin and width cap as the header pills and the composer.
  static const sideMargin = AppSpace.floatInset;
  static const maxWidth = AppSpace.floatingWidth;

  /// Subtitle → the pill or chip under it.
  static const slotGap = 12.0;

  /// The workspace chip → the options row.
  static const optionsGap = 8.0;

  /// The pill or chips → the suggestions.
  static const suggestionsGap = 28.0;

  /// The suggestions → the tip line.
  static const tipGap = 6.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final baseGreeting = theme.textTheme.displaySmall!.copyWith(color: theme.colorScheme.onSurface);
    final retry = connected ? null : onReconnect;
    final idle = connected || retry != null ? null : this.idle;
    final subtitle =
        this.subtitle ??
        (connected
            ? l10n.viewEmptySubtitle
            : retry != null
            ? l10n.commonEngineUnreachable
            : idle != null
            ? idle.message
            : starting
            ? (tidying ? l10n.phoneEngineTidyingFilesEllipsis : l10n.viewEmptyStarting)
            : connecting
            ? l10n.viewEmptyConnecting
            : l10n.viewEmptyDisconnected);

    var order = 0;
    Widget enter(Widget child) => FadeSlideIn(index: order++, child: child);
    final tipList = tips ?? defaultTips();

    // One slot under the subtitle: the primary pill or the workspace chip,
    // the same height, swapped in place.
    final Widget? slot = retry != null
        ? EmptyPrimaryPill(key: const ValueKey('reconnect'), label: l10n.viewEmptyReconnect, onTap: retry)
        : idle != null && idle.label != null && idle.onTap != null
        ? EmptyPrimaryPill(key: ValueKey(idle.label), label: idle.label!, onTap: idle.onTap!)
        : workspace != null && connected
        ? ConstrainedBox(
            key: const ValueKey('workspace'),
            constraints: const BoxConstraints(maxWidth: 280),
            child: QuietChip(
              icon: AppIcons.workspace,
              label: l10n.viewEmptyWorkspace(workspace!),
              trailing: onWorkspace == null ? null : AppIcons.expand,
              onTap: onWorkspace,
              onTapHint: l10n.viewEmptySwitchWorkspace,
            ),
          )
        : null;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: sideMargin),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: maxWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hero case final own?)
                enter(
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Align(alignment: Alignment.center, child: own),
                  ),
                )
              else
                enter(
                  Consumer(
                    builder: (context, ref, _) {
                      final hide = ref.watch(uiHiddenProvider(UiHideItem.whaleTail));
                      if (hide) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Align(
                          alignment: Alignment.center,
                          child: WhaleTail(
                            still: true,
                            height: 40,
                            color: whaleColorFor(theme.brightness).withValues(alpha: 0.4),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              enter(
                Text(
                  title ?? greetingFor(now ?? chatClock()),
                  textAlign: TextAlign.center,
                  style: baseGreeting,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                enter(
                  AnimatedSwitcher(
                    duration: AppMotion.of(context, AppMotion.quick),
                    child: Text(
                      subtitle,
                      key: ValueKey(subtitle),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(color: dsh.textTertiary),
                    ),
                  ),
                ),
              ],
              if (slot != null) ...[
                const SizedBox(height: slotGap),
                enter(
                  Align(
                    alignment: Alignment.center,
                    child: AnimatedSwitcher(
                      duration: AppMotion.of(context, AppMotion.quick),
                      child: slot,
                    ),
                  ),
                ),
              ],
              if (connected && options != null) ...[
                const SizedBox(height: optionsGap),
                // A setup item has no fill: its glyph sits 8 inside its tap area.
                enter(Align(alignment: Alignment.center, child: options!)),
              ],
              if (suggestions.isNotEmpty || tipList.isNotEmpty)
                ExpandReveal(
                  open: retry == null && idle == null,
                  child: Padding(
                    padding: const EdgeInsets.only(top: suggestionsGap),
                    child: _suggestionsBlock(order, tipList),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _suggestionsBlock(int order, List<String> tipList) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (suggestions.isNotEmpty)
        SuggestionCards(suggestions: suggestions, enabled: connected, onSuggestion: onSuggestion, firstIndex: order),
      if (connected && tipList.isNotEmpty) ...[
        const SizedBox(height: tipGap),
        FadeSlideIn(
          index: order + suggestions.length,
          child: TipLine(tips: tipList, start: tipStart),
        ),
      ],
    ],
  );
}

/// [ChatEmptyState.idle]: what the subtitle says and the pill under it.
class ChatIdleAction {
  const ChatIdleAction({required this.message, this.label, this.onTap});

  final String message;
  final String? label;
  final VoidCallback? onTap;
}
