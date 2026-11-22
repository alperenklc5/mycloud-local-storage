String formatBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final digits = i == 0 || v >= 100 ? 0 : 1;
  return '${v.toStringAsFixed(digits)} ${units[i]}';
}

String formatSpeed(double bytesPerSecond) => '${formatBytes(bytesPerSecond)}/s';

/// "2 sa 5 dk", "3 dk 10 sn", "12 sn"
String formatEta(Duration d) {
  if (d.inHours > 0) return '${d.inHours} sa ${d.inMinutes % 60} dk';
  if (d.inMinutes > 0) return '${d.inMinutes} dk ${d.inSeconds % 60} sn';
  return '${d.inSeconds} sn';
}

String formatDate(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.day)}.${two(t.month)}.${t.year} ${two(t.hour)}:${two(t.minute)}';
}
