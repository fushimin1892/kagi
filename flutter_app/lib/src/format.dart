library;

const List<String> weekdayNames = ['日', '月', '火', '水', '木', '金', '土'];

String formatBytes(num? value) {
  if (value == null) return '-';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = value.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  if (i == 0) return '${v.toInt()} ${units[i]}';
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}

String formatDuration(int? milliseconds) {
  if (milliseconds == null) return '';
  final total = (milliseconds / 1000).round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

String dateKey(DateTime date) {
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '${date.year}-$m-$d';
}

DateTime parseDateKey(String key) {
  final parts = key.split('-');
  return DateTime(
    int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 1970,
    int.tryParse(parts.length > 1 ? parts[1] : '') ?? 1,
    int.tryParse(parts.length > 2 ? parts[2] : '') ?? 1,
  );
}

String japaneseDateFull(String key) {
  final d = parseDateKey(key);
  return '${d.year}年${d.month}月${d.day}日 (${weekdayNames[d.weekday % 7]})';
}

String monthLabel(int year, int month) => '$year年 $month月';

String relativeTime(int? epochMillis) {
  if (epochMillis == null || epochMillis == 0) return '';
  final diff = DateTime.now().millisecondsSinceEpoch - epochMillis;
  final minutes = diff ~/ 60000;
  if (minutes < 1) return 'たった今';
  if (minutes < 60) return '$minutes分前';
  final hours = minutes ~/ 60;
  if (hours < 24) return '$hours時間前';
  final days = hours ~/ 24;
  if (days < 7) return '$days日前';
  final d = DateTime.fromMillisecondsSinceEpoch(epochMillis);
  return '${d.year}/${d.month}/${d.day}';
}

String clockLabel(int? minutesOfDay) {
  if (minutesOfDay == null) return '';
  final h = (minutesOfDay ~/ 60).toString().padLeft(2, '0');
  final m = (minutesOfDay % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

int? parseClock(String? text) {
  if (text == null) return null;
  final normalized = text.trim().replaceAllMapped(
    RegExp('[０-９]'),
    (m) => String.fromCharCode(m.group(0)!.codeUnitAt(0) - 0xfee0),
  );
  if (normalized.isEmpty) return null;

  final match = RegExp(r'^(\d{1,2})\s*[:：]?\s*(\d{2})?$')
      .firstMatch(normalized);
  if (match == null) return null;
  final hours = int.parse(match.group(1)!);
  final minutes = match.group(2) == null ? 0 : int.parse(match.group(2)!);
  if (hours > 23 || minutes > 59) return null;
  return hours * 60 + minutes;
}

String expiryLabel(int? expiresAt) {
  if (expiresAt == null) return '無期限';
  final diff = expiresAt - DateTime.now().millisecondsSinceEpoch;
  if (diff <= 0) return '期限切れ';
  final hours = diff ~/ 3600000;
  if (hours < 1) {
    final minutes = diff ~/ 60000;
    return 'あと${minutes < 1 ? 1 : minutes}分';
  }
  if (hours < 48) return 'あと$hours時間';
  return 'あと${hours ~/ 24}日';
}
