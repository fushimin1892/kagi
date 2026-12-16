library;

import 'package:flutter/material.dart';

import '../app_update.dart';
import '../theme.dart';
import '../session.dart';
import 'calendar_screen.dart';
import 'notes_screen.dart';
import 'settings_screen.dart';
import 'videos_screen.dart';
import '../lock_guard.dart';

// タブごとに色を決めて、いまどの画面にいるかを色でも分かるようにする
const _tabs = [
  (key: 'notes', label: 'メモ', icon: Icons.edit_note, hue: KagiHues.notes),
  (
    key: 'calendar',
    label: 'カレンダー',
    icon: Icons.calendar_month,
    hue: KagiHues.calendar,
  ),
  (
    key: 'videos',
    label: '動画',
    icon: Icons.movie_outlined,
    hue: KagiHues.videos,
  ),
  (
    key: 'settings',
    label: '設定',
    icon: Icons.settings_outlined,
    hue: KagiHues.settings,
  ),
];

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    // Android は開いたときに一度、署名つきの配布情報で新しい版を確かめる
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerUpdate());
  }

  Future<void> _offerUpdate() async {
    final release = await autoCheckApk();
    if (release == null || !mounted) return;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: !release.required,
      builder: (context) => AlertDialog(
        title: Text(release.required ? '安全のための更新があります' : '新しい版があります'),
        content: Text(
          release.required
              ? 'この版には守りの弱い点が見つかっています。データを守るため、今すぐ更新してください。'
                    '更新してもデータはそのまま残ります。'
              : '更新すると、守りの改善や不具合の直しが入ります。データはそのまま残ります。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('あとで'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('更新する'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final result = await LockGuard.during(() => installApkRelease(release));
    messenger.showSnackBar(SnackBar(content: Text(result.message)));
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    return Scaffold(
      backgroundColor: KagiColors.of(context).bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (session.showRootWarning) _rootWarning(context, session),
            Expanded(
              child: IndexedStack(
                index: _index,
                children: const [
                  NotesScreen(),
                  CalendarScreen(),
                  VideosScreen(),
                  SettingsScreen(),
                ],
              ),
            ),
          ],
        ),
      ),
      // 上に細い境界線を引き、画面の中身とタブの境目を分かりやすくする
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: KagiColors.of(context).line)),
        ),
        child: _navigationBar(context),
      ),
    );
  }

  Widget _rootWarning(BuildContext context, SessionController session) {
    final mailText = switch (session.rootWarningMailStatus) {
      'sent' => '管理者メールへ通知しました。',
      'dev' => 'メールが開発モードのため、実際のメールは送信されていません。',
      'failed' => '管理者メールへ通知できませんでした。',
      _ => '管理者へ通知しています。',
    };
    return Material(
      color: KagiColors.of(context).danger.withValues(alpha: 0.14),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: space(4), vertical: space(2)),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: KagiColors.of(context).danger,
            ),
            SizedBox(width: space(2)),
            Expanded(
              child: Text(
                'この端末は root 化の可能性があります。動画を開いている間は内容を読み取られるおそれがあります。$mailText',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            IconButton(
              tooltip: '閉じる',
              onPressed: session.dismissRootWarning,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }

  Widget _navigationBar(BuildContext context) {
    final hue = _tabs[_index].hue;
    final label = KagiHues.text(context, hue);
    return NavigationBar(
      selectedIndex: _index,
      onDestinationSelected: (i) => setState(() => _index = i),
      backgroundColor: KagiColors.of(context).panel,
      indicatorColor: hue.withValues(alpha: 0.18),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: label)
            : TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: KagiColors.of(context).textDim,
              ),
      ),
      surfaceTintColor: Colors.transparent,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      height: 64,
      destinations: _tabs
          .map(
            (t) => NavigationDestination(
              icon: Icon(t.icon, color: KagiColors.of(context).textDim),
              selectedIcon: Icon(t.icon, color: KagiHues.text(context, t.hue)),
              label: t.label,
            ),
          )
          .toList(),
    );
  }
}
