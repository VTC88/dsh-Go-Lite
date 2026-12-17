// About DSH Lite: app information, project/upstream repositories, the upstream
// author and personal profiles, then the brand mark, licence notice, slogan
// and unofficial-app disclaimer.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/app_info.dart';
import '../shell/brand_mark.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'settings_widgets.dart';

/// The installed version as the app shows it: `0.9.6 (10271234)`.
String installedVersionLabel() => AppInfo.displayVersion;

class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final version = installedVersionLabel();
    return AppPage.list(
      title: l10n.hubAbout,
      children: [
        SettingsSection(
          children: [
            SettingsTile(
              spot: Spots.version,
              value: Text(version, style: AppType.tabular(theme.textTheme.bodyMedium!)),
            ),
            SettingsTile(
              spot: Spots.licenses,
              onTap: () => showLicensePage(
                context: context,
                applicationName: AppInfo.name,
                applicationVersion: version,
                applicationIcon: const Padding(padding: EdgeInsets.all(12), child: BrandMark(size: 56, tile: true)),
                applicationLegalese: AppInfo.disclaimer,
              ),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.hubAboutProject,
          children: [
            _externalLink(
              context,
              'about-lite-repo',
              l10n.hubAboutLiteRepo,
              AppInfo.liteRepoUrl,
              AppInfo.liteRepoUrl,
            ),
            _externalLink(
              context,
              'about-upstream-repo',
              l10n.hubAboutUpstreamRepo,
              AppInfo.officialRepoUrl,
              AppInfo.officialRepoUrl,
            ),
          ],
        ),
        SettingsSection(
          title: l10n.hubAboutAuthor,
          children: [
            SettingsTile(key: const ValueKey('about-author-name'), title: AppInfo.author),
            _externalLink(
              context,
              'about-author-website',
              l10n.hubAboutWebsite,
              AppInfo.authorWebsiteHost,
              AppInfo.authorWebsiteUrl,
            ),
            _externalLink(
              context,
              'about-author-bilibili',
              l10n.hubAboutBilibili,
              AppInfo.authorBilibiliName,
              AppInfo.authorBilibiliUrl,
            ),
            _externalLink(context, 'about-author-x', l10n.hubAboutX, AppInfo.authorXHandle, AppInfo.authorXUrl),
            _externalLink(
              context,
              'about-author-github',
              l10n.hubAboutGithub,
              '@${AppInfo.author}',
              AppInfo.authorGithubUrl,
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
          child: Column(
            children: [
              BrandMark(size: 18, color: colors.textDisabled),
              const SizedBox(height: 10),
              Text(
                l10n.hubAboutLicense,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
              ),
              const SizedBox(height: 8),
              Text(
                AppInfo.slogan,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
              ),
              const SizedBox(height: 8),
              Text(
                AppInfo.disclaimer,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _externalLink(
    BuildContext context,
    String key,
    String title,
    String subtitle,
    String url,
  ) => Semantics(
    link: true,
    child: SettingsTile(
      key: ValueKey(key),
      title: title,
      subtitle: subtitle,
      trailing: Icon(AppIcons.openExternal, size: 18, color: DshColors.of(context).textTertiary),
      onTap: () => unawaited(_openExternalLink(context, Uri.parse(url))),
    ),
  );

  Future<void> _openExternalLink(BuildContext context, Uri url) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Fall back to copying when no browser opens.
    }
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: url.toString()));
    } catch (_) {
      copied = false;
    }
    if (messenger?.mounted ?? false) {
      messenger!.showSnackBar(
        SnackBar(content: Text(copied ? l10n.shellBrowserUrlCopied : l10n.stateBrowserOpenFailed)),
      );
    }
  }
}
