library;

import 'package:flutter/material.dart';

import '../data.dart';
import '../media.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import 'shares_screen.dart';
import '../secret_clipboard.dart';

const _expiryChoices = [
  (label: '1 時間', hours: 1),
  (label: '1 日', hours: 24),
  (label: '1 週間', hours: 24 * 7),
  (label: '無期限', hours: 0),
];

const _viewChoices = [
  (label: '1 回', value: 1),
  (label: '5 回', value: 5),
  (label: '10 回', value: 10),
  (label: '無制限', value: 0),
];

class ShareCreateScreen extends StatefulWidget {
  const ShareCreateScreen({super.key, this.video, this.videos = const []});

  final StoredVideo? video;

  final List<StoredVideo> videos;

  List<StoredVideo> get all => [?video, ...videos];

  @override
  State<ShareCreateScreen> createState() => _ShareCreateScreenState();
}

class _ShareCreateScreenState extends State<ShareCreateScreen> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _label = TextEditingController();

  int _expiry = 24;
  // 既定は 10 回。リンクが広まっても、見られる回数に限りがあるようにする
  int _maxViews = 10;
  bool _busy = false;
  bool _copied = false;
  String? _error;
  ShareLink? _result;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    _label.dispose();
    super.dispose();
  }

  bool get _mismatch =>
      _confirm.text.isNotEmpty && _confirm.text != _password.text;
  bool get _canSubmit =>
      _password.text.length >= 4 && _confirm.text == _password.text && !_busy;

  Future<void> _create() async {
    if (!_canSubmit) return;
    final dek = SessionScope.of(context).dek;
    if (dek == null) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final share = await Media.createShareMany(
        dek: dek,
        videos: widget.all,
        password: _password.text,
        expiresInHours: _expiry == 0 ? null : _expiry,
        maxViews: _maxViews == 0 ? null : _maxViews,
        label: _label.text.trim(),
      );
      if (mounted) {
        setState(() => _result = share);
        DataScope.of(context).refreshVideos().ignore();
      }
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    if (result != null) return _buildResult(result);

    return KagiScreen(
      children: [
        KagiTopBar(
          onBack: () => Navigator.of(context).pop(),
          title: '共有リンクを作る',
        ),
        Text(
          widget.all.length == 1
              ? widget.all.first.name
              : widget.all.map((v) => v.name).join('、'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        SizedBox(height: space(1)),
        Text(
          widget.all.length == 1
              ? 'この動画を、パスワードを知っている人だけが見られるリンクにします。'
              : '選んだ ${widget.all.length} 本を 1 つのリンクにまとめます。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        SizedBox(height: space(5)),
        KagiBanner(_error, kind: BannerKind.error),
        KagiField(
          label: '共有パスワード',
          hint: '相手に伝える合言葉（4 文字以上）',
          controller: _password,
          obscure: true,
          onChanged: (_) => setState(() {}),
        ),
        KagiField(
          label: '共有パスワード（確認）',
          hint: 'もう一度入力',
          controller: _confirm,
          obscure: true,
          errorText: _mismatch ? 'パスワードが一致しません' : null,
          onChanged: (_) => setState(() {}),
        ),
        const KagiSectionLabel('有効期限'),
        _Choices(
          options: _expiryChoices
              .map((c) => (label: c.label, value: c.hours))
              .toList(),
          value: _expiry,
          onChanged: (v) => setState(() => _expiry = v),
        ),
        SizedBox(height: space(4)),
        const KagiSectionLabel('閲覧できる回数'),
        _Choices(
          options: _viewChoices
              .map((c) => (label: c.label, value: c.value))
              .toList(),
          value: _maxViews,
          onChanged: (v) => setState(() => _maxViews = v),
        ),
        SizedBox(height: space(5)),
        KagiField(
          label: 'メモ（自分用・任意）',
          hint: '例: 母に送った分',
          helper: 'この文字列はサーバーからも見えます。中身が分かる名前は避けてください。',
          controller: _label,
          maxLength: 60,
        ),
        KagiButton(
          label: _busy ? '鍵を作っています…' : 'リンクを発行',
          onPressed: _canSubmit ? _create : null,
          busy: _busy,
        ),
      ],
    );
  }

  Widget _buildResult(ShareLink share) {
    final url = share.url ?? '';
    return KagiScreen(
      children: [
        KagiTopBar(onBack: () => Navigator.of(context).pop(), title: '共有リンク'),
        SizedBox(height: space(6)),
        Center(
          child: Column(
            children: [
              const KagiBadge(Icons.link, size: 56),
              SizedBox(height: space(3)),
              Text(
                'リンクを発行しました',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ],
          ),
        ),
        SizedBox(height: space(6)),
        const KagiSectionLabel('リンク'),
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(space(4)),
          margin: EdgeInsets.only(bottom: space(3)),
          decoration: BoxDecoration(
            color: KagiColors.of(context).panel2,
            border: Border.all(color: KagiColors.of(context).line),
            borderRadius: BorderRadius.circular(KagiRadius.md),
          ),
          child: SelectableText(
            url,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: KagiColors.of(context).text,
            ),
          ),
        ),
        KagiButton(
          label: _copied ? 'コピーしました' : 'リンクをコピー',
          onPressed: () async {
            // 共有リンクには復号の鍵が入っているので、時間がたてば消す
            await copySecret(url);
            if (mounted) setState(() => _copied = true);
          },
        ),
        SizedBox(height: space(5)),
        KagiCard(
          borderColor: KagiColors.of(context).warn.withValues(alpha: 0.35),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '渡し方に注意',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(color: KagiColors.of(context).warn),
              ),
              SizedBox(height: space(2)),
              Text(
                'リンクとパスワードは別々に渡してください。\n\n「#」より後ろは鍵の材料で、サーバーには送られません。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
        KagiCard(
          child: Text(
            'パスワード: ${_password.text}\n'
            '有効期限: ${_expiryChoices.firstWhere((c) => c.hours == _expiry).label}\n'
            '閲覧回数: ${_maxViews == 0 ? '無制限' : '$_maxViews 回まで'}',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        SizedBox(height: space(3)),
        KagiButton(
          label: '共有リンクの一覧へ',
          variant: KagiButtonVariant.ghost,
          onPressed: () => Navigator.of(context)
              .pushReplacement(KagiRoute(builder: (_) => const SharesScreen())),
        ),
        SizedBox(height: space(2)),
        KagiButton(
          label: '閉じる',
          variant: KagiButtonVariant.quiet,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

class _Choices extends StatelessWidget {
  const _Choices({
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<({String label, int value})> options;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: space(2),
      runSpacing: space(2),
      children: options.map((opt) {
        final active = opt.value == value;
        return InkWell(
          onTap: () => onChanged(opt.value),
          borderRadius: BorderRadius.circular(KagiRadius.pill),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: space(4),
              vertical: space(2.5),
            ),
            decoration: BoxDecoration(
              color: active
                  ? KagiColors.of(context).accent
                  : KagiColors.of(context).panel,
              border: Border.all(
                color: active
                    ? KagiColors.of(context).accent
                    : KagiColors.of(context).line,
              ),
              borderRadius: BorderRadius.circular(KagiRadius.pill),
            ),
            child: Text(
              opt.label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? Colors.white : KagiColors.of(context).textDim,
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}
