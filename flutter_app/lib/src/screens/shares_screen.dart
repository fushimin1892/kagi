library;

import 'package:flutter/material.dart';

import '../data.dart';
import '../format.dart';
import '../media.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import '../secret_clipboard.dart';

class SharesScreen extends StatefulWidget {
  const SharesScreen({super.key});

  @override
  State<SharesScreen> createState() => _SharesScreenState();
}

class _SharesScreenState extends State<SharesScreen> {
  List<ShareLink>? _items;
  String? _error;
  String? _copiedToken;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  Future<void> _load() async {
    final dek = SessionScope.of(context).dek;
    if (dek == null) return;
    setState(() => _error = null);
    try {
      final items = await Media.listShares(dek);
      if (mounted) setState(() => _items = items);
    } catch (err) {
      if (mounted) {
        setState(() {
          _error = '$err';
          _items = const [];
        });
      }
    }
  }

  String _videoName(String videoId) {
    final videos = DataScope.of(context).videos;
    for (final v in videos) {
      if (v.id == videoId) return v.name;
    }
    return '(削除した動画・このリンクを消すと見られなくなります)';
  }

  Future<void> _confirmRevoke(ShareLink share) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: KagiColors.of(context).panel,
        title: const Text('リンクを削除'),
        content: const Text('このリンクは開けなくなります。元に戻せません。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              '削除',
              style: TextStyle(color: KagiColors.of(context).danger),
            ),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final dek = SessionScope.of(context).dek;
    if (dek == null) return;
    try {
      await Media.revokeShare(dek, share.token);
      if (!mounted) return;
      setState(
        () => _items = _items!.where((s) => s.token != share.token).toList(),
      );
      DataScope.of(context).refreshVideos().ignore();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;

    return KagiScreen(
      children: [
        KagiTopBar(onBack: () => Navigator.of(context).pop(), title: '共有リンク'),
        KagiBanner(_error, kind: BannerKind.error),
        if (items == null)
          const KagiLoading()
        else if (items.isEmpty)
          const KagiEmpty(
            color: KagiHues.shares,
            icon: Icons.link,
            title: '共有リンクはありません',
            note: '動画を開いて「共有リンクを作る」から発行できます。',
          )
        else
          ...items.map(
            (share) => _ShareCard(
              share: share,
              videoName: share.videoIds.length > 1
                  ? '${_videoName(share.videoIds.first)} ほか ${share.videoIds.length - 1} 本'
                  : _videoName(share.videoId),
              copied: _copiedToken == share.token,
              onCopy: () async {
                // 共有リンクには復号の鍵が入っているので、時間がたてば消す
                await copySecret(share.url!);
                if (mounted) setState(() => _copiedToken = share.token);
              },
              onRevoke: () => _confirmRevoke(share),
            ),
          ),
        SizedBox(height: space(4)),
        KagiButton(
          label: '再読み込み',
          variant: KagiButtonVariant.quiet,
          onPressed: _load,
        ),
      ],
    );
  }
}

class _ShareCard extends StatelessWidget {
  const _ShareCard({
    required this.share,
    required this.videoName,
    required this.copied,
    required this.onCopy,
    required this.onRevoke,
  });

  final ShareLink share;
  final String videoName;
  final bool copied;
  final VoidCallback onCopy;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final left = share.maxViews == null
        ? '回数無制限'
        : '残り ${(share.maxViews! - share.views).clamp(0, share.maxViews!)} 回';

    return KagiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            videoName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (share.label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                share.label,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          SizedBox(height: space(2.5)),
          Wrap(
            spacing: space(2),
            runSpacing: space(2),
            children: [
              KagiPill(expiryLabel(share.expiresAt)),
              KagiPill(left),
              KagiPill(share.views > 0 ? '${share.views} 回閲覧' : '未閲覧'),
            ],
          ),
          SizedBox(height: space(3)),
          Text(
            '作成 ${relativeTime(share.createdAt)}'
            '${share.lastViewedAt != null ? ' · 最終閲覧 ${relativeTime(share.lastViewedAt)}' : ''}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          SizedBox(height: space(3)),
          if (share.url != null) ...[
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(space(3)),
              decoration: BoxDecoration(
                color: KagiColors.of(context).panel2,
                border: Border.all(color: KagiColors.of(context).line),
                borderRadius: BorderRadius.circular(KagiRadius.sm),
              ),
              child: Text(
                share.url!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: KagiColors.of(context).textDim,
                ),
              ),
            ),
            SizedBox(height: space(2)),
            Row(
              children: [
                TextButton(
                  onPressed: onCopy,
                  style: TextButton.styleFrom(
                    foregroundColor: KagiColors.of(context).accent,
                  ),
                  child: Text(
                    copied ? 'コピー済み' : 'リンクをコピー',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                TextButton(
                  onPressed: onRevoke,
                  style: TextButton.styleFrom(
                    foregroundColor: KagiColors.of(context).danger,
                  ),
                  child: const Text('削除', style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
          ] else ...[
            Text(
              '別の端末で作ったリンクのため、ここからは渡せません。渡すには作り直してください。',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: KagiColors.of(context).warn),
            ),
            TextButton(
              onPressed: onRevoke,
              style: TextButton.styleFrom(
                foregroundColor: KagiColors.of(context).danger,
              ),
              child: const Text('削除', style: TextStyle(fontSize: 13)),
            ),
          ],
        ],
      ),
    );
  }
}
