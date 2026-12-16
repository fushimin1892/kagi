library;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'ui.dart';
import '../secret_clipboard.dart';

class RecoveryKeyCard extends StatefulWidget {
  const RecoveryKeyCard({
    super.key,
    required this.code,
    required this.onDone,
    this.doneLabel = '控えました',
    this.intro,
  });

  final String code;
  final VoidCallback onDone;
  final String doneLabel;
  final String? intro;

  @override
  State<RecoveryKeyCard> createState() => _RecoveryKeyCardState();
}

class _RecoveryKeyCardState extends State<RecoveryKeyCard> {
  bool _copied = false;
  bool _confirmed = false;

  Future<void> _copy() async {
    await copySecret(widget.code);
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.code.split('-');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        KagiBanner(
          widget.intro ?? 'この画面を閉じると二度と表示されません。いま紙に書くか、パスワード管理アプリに保存してください。',
          kind: BannerKind.warn,
        ),
        KagiCard(
          borderColor: KagiColors.of(context).warn,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const KagiSectionLabel('回復キー'),
              SizedBox(height: space(3)),
              Wrap(
                spacing: space(2),
                runSpacing: space(2),
                children: groups
                    .map(
                      (g) => Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: space(2.5),
                          vertical: space(2),
                        ),
                        decoration: BoxDecoration(
                          color: KagiColors.of(context).panel2,
                          borderRadius: BorderRadius.circular(KagiRadius.sm),
                        ),
                        child: Text(
                          g,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 17,
                            letterSpacing: 2,
                            fontWeight: FontWeight.w700,
                            color: KagiColors.of(context).text,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
              SizedBox(height: space(4)),
              KagiButton(
                label: _copied ? 'コピーしました' : 'コピーする',
                variant: KagiButtonVariant.ghost,
                onPressed: _copy,
              ),
            ],
          ),
        ),
        SizedBox(height: space(2)),
        Text(
          'パスワードを忘れたときは、メールアドレス（または ID）とこのキーでメモ・カレンダー・動画を取り戻せます。\n'
          'Kagi の管理者はこのキーを持っていないので、なくすと誰にも開けられません。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        SizedBox(height: space(5)),
        _ConfirmRow(
          value: _confirmed,
          onChanged: (v) => setState(() => _confirmed = v),
        ),
        SizedBox(height: space(4)),
        KagiButton(
          label: widget.doneLabel,
          onPressed: _confirmed ? widget.onDone : null,
        ),
      ],
    );
  }
}

class _ConfirmRow extends StatelessWidget {
  const _ConfirmRow({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      checked: value,
      button: true,
      label: '控えました。なくすとデータを取り出せなくなることも理解しました',
      excludeSemantics: true,
      // 中の InkWell の「押す」は excludeSemantics で隠れるので、ここで読み上げ側に渡す
      onTap: () => onChanged(!value),
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(KagiRadius.sm),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: space(2)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: value
                      ? KagiColors.of(context).accent
                      : Colors.transparent,
                  border: Border.all(
                    color: value
                        ? KagiColors.of(context).accent
                        : KagiColors.of(context).line,
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(KagiRadius.sm),
                ),
                alignment: Alignment.center,
                child: value
                    ? const Text(
                        '✓',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    : null,
              ),
              SizedBox(width: space(3)),
              Expanded(
                child: Text(
                  '控えました。なくすとデータを取り出せなくなることも理解しました',
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
