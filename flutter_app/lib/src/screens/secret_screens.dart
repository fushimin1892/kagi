library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../format.dart';
import '../secret_chat.dart';
import '../secret_image.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/ui.dart';
import '../secret_clipboard.dart';
import '../lock_guard.dart';

/// 合言葉で開く隠しページ。秘密のチャットの一覧
class SecretHomeScreen extends StatefulWidget {
  const SecretHomeScreen({super.key});

  @override
  State<SecretHomeScreen> createState() => _SecretHomeScreenState();
}

class _SecretHomeScreenState extends State<SecretHomeScreen> {
  final _vault = SecretVault.instance;
  String? _error;
  String? _info;
  bool _busy = false;
  bool _opened = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_opened) return;
    _opened = true;
    final session = SessionScope.of(context);
    final dek = session.dek;
    final userId = session.user?.id;
    if (dek == null || userId == null) return;
    _vault.addListener(_changed);
    _vault.open(userId, dek).then((_) => _vault.watch()).catchError((
      Object err,
    ) {
      if (mounted) setState(() => _error = 'この端末の秘密のチャットを開けませんでした（$err）');
    });
  }

  @override
  void dispose() {
    _vault.removeListener(_changed);
    _vault.unwatch();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<String?> _askName() => _ask(
    title: 'この会話での名前',
    note: '相手に見えるのはこの名前だけです（メールアドレスは見えません）。',
    initial: '匿名',
    maxLength: 30,
  );

  Future<String?> _ask({
    required String title,
    String? note,
    String initial = '',
    int? maxLength,
    bool obscure = false,
  }) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KagiColors.of(ctx).panel,
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (note != null) ...[
              Text(note, style: Theme.of(ctx).textTheme.bodySmall),
              SizedBox(height: space(3)),
            ],
            TextField(
              // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
              enableIMEPersonalizedLearning: false,
              controller: controller,
              autofocus: true,
              obscureText: obscure,
              maxLength: maxLength,
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    // 閉じる動きの間も入力欄が controller を使うので、動きが終わってから手放す
    Future<void>.delayed(const Duration(milliseconds: 500), controller.dispose);
    return value;
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await task();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createInvite() async {
    final name = await _askName();
    if (name == null || !mounted) return;
    await _run(() async {
      final invite = await _vault.createInvite(
        name.trim().isEmpty ? '匿名' : name.trim(),
      );
      if (mounted) _showCode(invite.code);
    });
  }

  // iPhone はボタンを押した直後でないとコピーさせないので、作ったあとはコードを見せて「コピー」を押してもらう。
  // コピーできないときも、コードを長押しして選べるようにしておく
  Future<void> _showCode(String code) => showDialog<void>(
    context: context,
    builder: (ctx) {
      String? note;
      return StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: KagiColors.of(ctx).panel,
          title: const Text('招待コード'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '相手に渡してください（24 時間・1 回だけ使えます）。',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              SizedBox(height: space(3)),
              SelectableText(
                code,
                style: const TextStyle(fontSize: 15, fontFamily: 'monospace'),
              ),
              if (note != null) ...[
                SizedBox(height: space(2)),
                Text(note!, style: Theme.of(ctx).textTheme.bodySmall),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('閉じる'),
            ),
            TextButton(
              onPressed: () async {
                final ok = await _copy(code);
                setLocal(
                  () => note = ok
                      ? 'コピーしました。'
                      : 'コピーできませんでした。上のコードを長押しして選び、コピーしてください。',
                );
              },
              child: const Text('コピー'),
            ),
          ],
        ),
      );
    },
  );

  Future<bool> _copy(String text) => copySecret(text);

  Future<void> _join() async {
    final code = await _ask(
      title: '招待コードで参加',
      note: '相手からもらった招待コード（K1- で始まるもの）を貼り付けてください。',
    );
    if (code == null || code.trim().isEmpty || !mounted) return;
    final name = await _askName();
    if (name == null || !mounted) return;
    await _run(() async {
      final chat = await _vault.join(
        code,
        name.trim().isEmpty ? '匿名' : name.trim(),
      );
      if (mounted) _openChat(chat);
    });
  }

  Future<void> _startById() async {
    final id = await _ask(
      title: 'ID で会話を始める',
      note: '相手のチャット ID（s で始まる 55 文字）を貼り付けてください。相手が承認すると話せます。',
    );
    if (id == null || id.trim().isEmpty || !mounted) return;
    final name = await _askName();
    if (name == null || !mounted) return;
    await _run(() async {
      final chat = await _vault.startById(
        id,
        name.trim().isEmpty ? '匿名' : name.trim(),
      );
      if (mounted) _openChat(chat);
    });
  }

  Future<void> _accept(SecretRequest request) async {
    final name = await _askName();
    if (name == null || !mounted) return;
    await _run(() async {
      final chat = await _vault.acceptRequest(
        request,
        name.trim().isEmpty ? '匿名' : name.trim(),
      );
      if (mounted) _openChat(chat);
    });
  }

  void _openChat(SecretChat chat) {
    Navigator.of(context)
        .push(KagiRoute(builder: (_) => SecretChatScreen(chat: chat)));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final chats = [..._vault.chats]
      ..sort((a, b) => b.lastAt.compareTo(a.lastAt));
    return KagiScreen(
      children: [
        KagiTopBar(onBack: () => Navigator.of(context).pop(), title: '秘密のチャット'),
        KagiBanner(_error, kind: BannerKind.error),
        KagiBanner(_info, kind: BannerKind.ok),
        // 自分のチャット ID（Session のように、これを教えるだけで会話を申し込んでもらえる）
        if (_vault.chatId != null)
          KagiCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('あなたのチャット ID', style: text.bodySmall),
                SizedBox(height: space(1.5)),
                SelectableText(
                  formatChatId(_vault.chatId!),
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 14,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: KagiColors.of(context).text,
                  ),
                ),
                SizedBox(height: space(2)),
                Text(
                  '教えた相手から、会話の申し込みが届きます（承認するまで話せません）。',
                  style: text.bodySmall,
                ),
                SizedBox(height: space(3)),
                KagiButton(
                  label: 'ID をコピー',
                  variant: KagiButtonVariant.ghost,
                  onPressed: () async {
                    final ok = await _copy(formatChatId(_vault.chatId!));
                    if (mounted) {
                      setState(
                        () => _info = ok
                            ? 'チャット ID をコピーしました。'
                            : 'コピーできませんでした。ID を長押しして選んでください。',
                      );
                    }
                  },
                ),
              ],
            ),
          ),
        KagiButton(
          label: 'ID で会話を始める',
          onPressed: _busy ? null : _startById,
          busy: _busy,
        ),
        SizedBox(height: space(3)),
        Row(
          children: [
            Expanded(
              child: KagiButton(
                label: '招待コードを作る',
                variant: KagiButtonVariant.ghost,
                onPressed: _busy ? null : _createInvite,
              ),
            ),
            SizedBox(width: space(3)),
            Expanded(
              child: KagiButton(
                label: 'コードで参加',
                variant: KagiButtonVariant.ghost,
                onPressed: _busy ? null : _join,
              ),
            ),
          ],
        ),
        if (_vault.requests.isNotEmpty) ...[
          SizedBox(height: space(5)),
          const KagiSectionLabel('会話の申し込み'),
          for (final request in _vault.requests)
            Padding(
              padding: EdgeInsets.only(bottom: space(2)),
              child: KagiCard(
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(request.peerName, style: text.titleMedium),
                          Text(
                            '${relativeTime(request.at)}・確認の絵文字 ${request.check}',
                            style: text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _vault.declineRequest(request),
                      child: Text(
                        '断る',
                        style: TextStyle(color: KagiColors.of(context).danger),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _accept(request),
                      child: const Text('承認'),
                    ),
                  ],
                ),
              ),
            ),
        ],
        if (_vault.invites.isNotEmpty) ...[
          SizedBox(height: space(5)),
          const KagiSectionLabel('相手の参加を待っている招待'),
          for (final invite in _vault.invites)
            Padding(
              padding: EdgeInsets.only(bottom: space(2)),
              child: KagiCard(
                onTap: () => _showCode(invite.code),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${invite.code.substring(0, 12)}…',
                            style: text.bodyLarge,
                          ),
                          Text(
                            '自分の名前: ${invite.myName}・${relativeTime(invite.createdAt)}',
                            style: text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'コピー',
                      icon: const Icon(Icons.copy_rounded),
                      onPressed: () async {
                        if (await _copy(invite.code)) {
                          if (mounted) setState(() => _info = '招待コードをコピーしました。');
                        } else if (mounted) {
                          _showCode(invite.code);
                        }
                      },
                    ),
                    IconButton(
                      tooltip: '取り消す',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => _vault.cancelInvite(invite),
                    ),
                  ],
                ),
              ),
            ),
        ],
        SizedBox(height: space(5)),
        const KagiSectionLabel('会話'),
        if (chats.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: space(6)),
            child: Text(
              'まだ会話はありません。\n自分の ID を相手に教えるか、相手の ID で会話を始めてください。',
              textAlign: TextAlign.center,
              style: text.bodyMedium,
            ),
          ),
        for (final chat in chats)
          Padding(
            padding: EdgeInsets.only(bottom: space(2)),
            child: KagiCard(
              onTap: () => _openChat(chat),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(chat.peerName, style: text.titleMedium),
                        SizedBox(height: space(1)),
                        Text(
                          chat.closed
                              ? '終了した会話'
                              : chat.waiting
                              ? '相手の承認を待っています'
                              : (chat.messages.isEmpty
                                    ? 'メッセージはまだありません'
                                    : chat.messages.last.text),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (chat.timer > 0)
                    Padding(
                      padding: EdgeInsets.only(left: space(2)),
                      child: Icon(
                        Icons.timer_outlined,
                        size: 18,
                        color: KagiColors.of(context).textDim,
                      ),
                    ),
                  if (chat.unread > 0)
                    Container(
                      margin: EdgeInsets.only(left: space(2)),
                      padding: EdgeInsets.symmetric(
                        horizontal: space(2),
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: KagiColors.of(context).accent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${chat.unread}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        SizedBox(height: space(5)),
        Text(
          '会話は端末どうしで暗号化され、サーバーは中身も相手も知りません。'
          '記録はこの端末だけに残り、ほかの端末には同期されません。ログアウトするとすべて消えます。',
          textAlign: TextAlign.center,
          style: text.bodySmall,
        ),
      ],
    );
  }
}

class SecretChatScreen extends StatefulWidget {
  const SecretChatScreen({super.key, required this.chat});

  final SecretChat chat;

  @override
  State<SecretChatScreen> createState() => _SecretChatScreenState();
}

class _SecretChatScreenState extends State<SecretChatScreen> {
  final _vault = SecretVault.instance;
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _sending = false;

  /// 画像を送っている途中の知らせ（例: 「画像を送っています 3 / 8」）。送っていなければ null
  String? _progress;
  double? _progressValue;
  String? _error;
  int _shown = 0;

  @override
  void initState() {
    super.initState();
    _vault.addListener(_changed);
    _vault.watch();
    _vault.markRead(widget.chat);
  }

  @override
  void dispose() {
    _vault.removeListener(_changed);
    _vault.unwatch();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!_vault.chats.contains(widget.chat)) {
      Navigator.of(context).pop();
      return;
    }
    _vault.markRead(widget.chat);
    setState(() {});
    if (widget.chat.messages.length != _shown) {
      _shown = widget.chat.messages.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _send() async {
    final t = _input.text;
    if (t.trim().isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await _vault.send(widget.chat, t);
      _input.clear();
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // ---- 添付（画像・URL） ----

  Future<void> _attach() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: KagiColors.of(context).panel,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('画像を送る'),
              subtitle: const Text('撮影場所などの情報は消してから送ります'),
              onTap: () => Navigator.pop(ctx, 'image'),
            ),
            ListTile(
              leading: const Icon(Icons.link),
              title: const Text('URL を送る'),
              onTap: () => Navigator.pop(ctx, 'url'),
            ),
          ],
        ),
      ),
    );
    if (v == 'image') await _sendImage();
    if (v == 'url') await _sendUrl();
  }

  Future<void> _sendImage() async {
    if (_sending) return;
    final XFile? file;
    try {
      file = await LockGuard.during(
        () => ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 2560,
          maxHeight: 2560,
        ),
      );
    } catch (err) {
      if (mounted) setState(() => _error = '画像を選べませんでした');
      return;
    }
    if (file == null) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    setState(() {
      _progress = '画像を整えています…';
      _progressValue = null;
    });
    try {
      final jpeg = await prepareSecretImage(await file.readAsBytes());
      await _vault.sendImage(
        widget.chat,
        jpeg,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _progress = '画像を送っています  $done / $total';
            _progressValue = total == 0 ? null : done / total;
          });
        },
      );
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _progress = null;
          _progressValue = null;
        });
      }
    }
  }

  Future<void> _sendUrl() async {
    final field = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KagiColors.of(ctx).panel,
        title: const Text('URL を送る'),
        content: TextField(
          // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
          enableIMEPersonalizedLearning: false,
          controller: field,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: 'https://'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, field.text),
            child: const Text('送る'),
          ),
        ],
      ),
    );
    // 閉じる動きの間も入力欄が controller を使うので、動きが終わってから手放す
    Future<void>.delayed(const Duration(milliseconds: 500), field.dispose);
    final t = (url ?? '').trim();
    if (t.isEmpty || !mounted) return;
    final uri = Uri.tryParse(t);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty) {
      setState(() => _error = 'https:// から始まる URL を入れてください');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await _vault.send(widget.chat, t);
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // ---- メッセージの操作 ----

  Future<void> _messageMenu(SecretMessage m) async {
    if (!m.mine || m.system || widget.chat.closed) return;
    final v = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: KagiColors.of(context).panel,
      builder: (ctx) => SafeArea(
        child: ListTile(
          leading: Icon(Icons.undo_rounded, color: KagiColors.of(ctx).danger),
          title: Text(
            '送信を取り消す',
            style: TextStyle(color: KagiColors.of(ctx).danger),
          ),
          subtitle: const Text('相手の端末からも消えます'),
          onTap: () => Navigator.pop(ctx, 'unsend'),
        ),
      ),
    );
    if (v != 'unsend') return;
    try {
      await _vault.unsend(widget.chat, m);
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  /// リンクは押すとすぐには開かず、行き先を見せてから開く（開くと、その先に IP アドレスが伝わるため）
  Future<void> _openLink(String url) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KagiColors.of(ctx).panel,
        title: const Text('外のページを開きますか？'),
        content: Text('$url\n\n開くと、そのページにあなたの IP アドレスが伝わります。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('開く'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await LockGuard.during(
        () => launchUrl(uri, mode: LaunchMode.externalApplication),
      );
    } catch (_) {
      if (mounted) setState(() => _error = 'ページを開けませんでした');
    }
  }

  Future<void> _openImage(SecretMessage m) async {
    final bytes = await _vault.imageOf(m);
    if (bytes == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
          ),
          body: Center(
            child: InteractiveViewer(
              maxScale: 5,
              child: Image.memory(bytes, gaplessPlayback: true),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickTimer() async {
    final v = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: KagiColors.of(context).panel,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                '自動で消える時間',
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
            for (final e in secretTimers.entries)
              ListTile(
                title: Text(e.value),
                trailing: widget.chat.timer == e.key
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(ctx, e.key),
              ),
          ],
        ),
      ),
    );
    if (v == null || v == widget.chat.timer) return;
    try {
      await _vault.setTimer(widget.chat, v);
    } catch (err) {
      if (mounted) setState(() => _error = '$err');
    }
  }

  Future<void> _showCheck() => showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: KagiColors.of(ctx).panel,
      title: const Text('暗号の確認'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.chat.check,
            style: const TextStyle(fontSize: 30),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: space(3)),
          Text(
            '相手の画面にも同じ絵文字が同じ順で出ていれば、二人の間に誰も入り込んでいません。'
            '会って見せ合うか、別の方法で確かめてください。',
            style: Theme.of(ctx).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('閉じる'),
        ),
      ],
    ),
  );

  Future<void> _remove() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: KagiColors.of(ctx).panel,
        title: const Text('会話を終える'),
        content: const Text('この端末の記録を消し、相手にも会話を終えたことを知らせます。元に戻せません。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              '終える',
              style: TextStyle(color: KagiColors.of(ctx).danger),
            ),
          ),
        ],
      ),
    );
    if (yes == true) await _vault.remove(widget.chat);
  }

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final colors = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: colors.bg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(space(5), space(2), space(2), 0),
                  child: KagiTopBar(
                    onBack: () => Navigator.of(context).pop(),
                    title: chat.peerName,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '自動で消える時間',
                          icon: Icon(
                            chat.timer > 0
                                ? Icons.timer_rounded
                                : Icons.timer_outlined,
                          ),
                          onPressed: chat.closed ? null : _pickTimer,
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'その他',
                          onSelected: (v) {
                            if (v == 'check') _showCheck();
                            if (v == 'remove') _remove();
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'check',
                              child: Text('暗号の確認（絵文字）'),
                            ),
                            PopupMenuItem(
                              value: 'remove',
                              child: Text('会話を終える'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: space(5)),
                  child: Text(
                    chat.timer > 0
                        ? '自分は「${chat.myName}」・メッセージは ${secretTimers[chat.timer]}で消えます'
                        : '自分は「${chat.myName}」・端末どうしで暗号化しています',
                    style: text.bodySmall,
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: EdgeInsets.all(space(4)),
                    itemCount: chat.messages.length,
                    itemBuilder: (_, i) => _Bubble(
                      message: chat.messages[i],
                      onLongPress: _messageMenu,
                      onOpenLink: _openLink,
                      onOpenImage: _openImage,
                      loadImage: _vault.imageOf,
                      cachedImage: _vault.cachedImage,
                    ),
                  ),
                ),
                if (_progress != null)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      space(5),
                      space(1),
                      space(5),
                      0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(_progress!, style: text.bodySmall),
                        SizedBox(height: space(1.5)),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: _progressValue,
                            minHeight: 4,
                            color: colors.accent,
                            backgroundColor: colors.panel2,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: space(4)),
                    child: KagiBanner(_error, kind: BannerKind.error),
                  ),
                if (chat.closed)
                  Padding(
                    padding: EdgeInsets.all(space(4)),
                    child: Text(
                      'この会話は終了しました。',
                      textAlign: TextAlign.center,
                      style: text.bodyMedium,
                    ),
                  )
                else if (chat.waiting)
                  Padding(
                    padding: EdgeInsets.all(space(4)),
                    child: Text(
                      '相手とつながるまで、メッセージは送れません（承認待ちなど）。',
                      textAlign: TextAlign.center,
                      style: text.bodyMedium,
                    ),
                  )
                else
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      space(4),
                      space(2),
                      space(2),
                      space(3),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        IconButton(
                          tooltip: '画像・URL を送る',
                          icon: Icon(
                            Icons.add_circle_outline,
                            color: colors.textDim,
                          ),
                          onPressed: _sending ? null : _attach,
                        ),
                        Expanded(
                          child: TextField(
                            // キーボードに打った言葉を覚えさせない（Android の Gboard などの学習・予測。変換はそのまま使える）
                            enableIMEPersonalizedLearning: false,
                            controller: _input,
                            minLines: 1,
                            maxLines: 5,
                            maxLength: maxSecretText,
                            decoration: const InputDecoration(
                              hintText: 'メッセージ',
                              counterText: '',
                            ),
                            onSubmitted: (_) => _send(),
                          ),
                        ),
                        IconButton(
                          tooltip: '送る',
                          icon: _sending
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(Icons.send_rounded, color: colors.accent),
                          onPressed: _sending ? null : _send,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final _urlPattern = RegExp(r'https?://[^\s<>"「」『』（）【】、。]+');

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.onLongPress,
    required this.onOpenLink,
    required this.onOpenImage,
    required this.loadImage,
    required this.cachedImage,
  });

  final SecretMessage message;
  final Future<Uint8List?> Function(SecretMessage) loadImage;

  /// 読み出し済みの画像（あれば待たずにすぐ出して、ちらつかせない）
  final Uint8List? Function(SecretMessage) cachedImage;
  final void Function(SecretMessage) onLongPress;
  final void Function(String) onOpenLink;
  final void Function(SecretMessage) onOpenImage;

  /// 文の中の URL だけ、押せるリンクにする
  List<InlineSpan> _spans(String text, Color color, Color linkColor) {
    final out = <InlineSpan>[];
    var at = 0;
    for (final m in _urlPattern.allMatches(text)) {
      if (m.start > at) out.add(TextSpan(text: text.substring(at, m.start)));
      final url = m.group(0)!;
      out.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: Semantics(
            link: true,
            label: url,
            child: GestureDetector(
              onTap: () => onOpenLink(url),
              child: Text(
                url,
                style: TextStyle(
                  color: linkColor,
                  fontSize: 15,
                  decoration: TextDecoration.underline,
                  decorationColor: linkColor,
                ),
              ),
            ),
          ),
        ),
      );
      at = m.end;
    }
    if (at < text.length) out.add(TextSpan(text: text.substring(at)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final colors = KagiColors.of(context);
    final text = Theme.of(context).textTheme;
    if (message.system) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: space(2)),
        child: Text(
          message.text,
          textAlign: TextAlign.center,
          style: text.bodySmall,
        ),
      );
    }
    final mine = message.mine;
    final time = DateTime.fromMillisecondsSinceEpoch(message.at);
    final hm =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    final fg = mine ? Colors.white : colors.text;
    final image = message.hasImage;
    // 文字は選べない・コピーできない（転送させない）。自分のメッセージは長押しで送信を取り消せる
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: mine ? () => onLongPress(message) : null,
        child: Container(
          margin: EdgeInsets.only(
            bottom: space(2),
            left: mine ? 48 : 0,
            right: mine ? 0 : 48,
          ),
          padding: image
              ? const EdgeInsets.all(4)
              : EdgeInsets.symmetric(horizontal: space(3), vertical: space(2)),
          decoration: BoxDecoration(
            color: mine ? colors.accent : colors.panel,
            border: mine ? null : Border.all(color: colors.line),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (image)
                Semantics(
                  image: true,
                  label: '画像（押すと大きく表示）',
                  child: GestureDetector(
                    onTap: () => onOpenImage(message),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(11),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 240,
                          maxHeight: 320,
                        ),
                        // 画像は別の置き場所から読み出して、端末の中で復号する
                        child: FutureBuilder<Uint8List?>(
                          future: loadImage(message),
                          initialData: cachedImage(message),
                          builder: (context, snap) {
                            final bytes = snap.data;
                            if (bytes == null) {
                              return Container(
                                width: 200,
                                height: 150,
                                color: Colors.black12,
                                alignment: Alignment.center,
                                child:
                                    snap.connectionState == ConnectionState.done
                                    ? Icon(
                                        Icons.broken_image_outlined,
                                        color: fg,
                                      )
                                    : const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                              );
                            }
                            // 吹き出しの大きさ（幅 240）に合わせて縮めて読み込む（元の大きさのまま読むとメモリを多く使う）
                            return Image.memory(
                              bytes,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              cacheWidth:
                                  (240 * MediaQuery.devicePixelRatioOf(context))
                                      .round(),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                )
              else
                Text.rich(
                  TextSpan(
                    children: _spans(
                      message.text,
                      fg,
                      mine ? Colors.white : colors.accent,
                    ),
                  ),
                  style: TextStyle(color: fg, fontSize: 15),
                ),
              Padding(
                padding: image
                    ? const EdgeInsets.fromLTRB(0, 4, 6, 2)
                    : const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (message.expiresAt != null || message.ttl > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.timer_outlined,
                          size: 12,
                          color: mine ? Colors.white70 : colors.textDim,
                        ),
                      ),
                    Text(
                      hm,
                      style: TextStyle(
                        fontSize: 11,
                        color: mine ? Colors.white70 : colors.textDim,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
