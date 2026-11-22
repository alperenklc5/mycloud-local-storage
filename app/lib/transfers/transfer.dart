enum TransferKind { upload, download }

enum TransferStatus { queued, running, paused, done, failed, canceled }

/// One upload or download. Persisted to disk so the queue survives restarts.
class Transfer {
  final String id;
  final TransferKind kind;
  final String name;

  /// Upload: the source file. Download: the final destination file.
  String localPath;

  /// Upload: the target folder on the server. Download: the remote file path.
  final String remotePath;

  int size;
  int transferred;
  TransferStatus status;
  String? error;

  /// tus upload URL, kept so an interrupted upload resumes instead of restarting.
  String? uploadUrl;

  final DateTime createdAt;
  DateTime? finishedAt;

  // Runtime-only values, not persisted.
  double speed = 0; // bytes per second, smoothed
  int attempts = 0;

  Transfer({
    required this.id,
    required this.kind,
    required this.name,
    required this.localPath,
    required this.remotePath,
    required this.size,
    this.transferred = 0,
    this.status = TransferStatus.queued,
    this.error,
    this.uploadUrl,
    DateTime? createdAt,
    this.finishedAt,
  }) : createdAt = createdAt ?? DateTime.now();

  double get progress =>
      size <= 0 ? (status == TransferStatus.done ? 1 : 0) : transferred / size;

  Duration? get eta {
    if (status != TransferStatus.running || speed < 1) return null;
    return Duration(seconds: ((size - transferred) / speed).ceil());
  }

  bool get isActive =>
      status == TransferStatus.queued ||
      status == TransferStatus.running ||
      status == TransferStatus.paused ||
      status == TransferStatus.failed;

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'name': name,
    'localPath': localPath,
    'remotePath': remotePath,
    'size': size,
    'transferred': transferred,
    'status': status.name,
    'error': error,
    'uploadUrl': uploadUrl,
    'createdAt': createdAt.toIso8601String(),
    'finishedAt': finishedAt?.toIso8601String(),
  };

  factory Transfer.fromJson(Map<String, dynamic> j) {
    var status = TransferStatus.values.byName(j['status'] as String);
    // Anything that was running when the app closed goes back to the queue.
    if (status == TransferStatus.running) status = TransferStatus.queued;
    return Transfer(
      id: j['id'] as String,
      kind: TransferKind.values.byName(j['kind'] as String),
      name: j['name'] as String,
      localPath: j['localPath'] as String,
      remotePath: j['remotePath'] as String,
      size: (j['size'] as num).toInt(),
      transferred: (j['transferred'] as num).toInt(),
      status: status,
      error: j['error'] as String?,
      uploadUrl: j['uploadUrl'] as String?,
      createdAt: DateTime.parse(j['createdAt'] as String),
      finishedAt: j['finishedAt'] == null
          ? null
          : DateTime.parse(j['finishedAt'] as String),
    );
  }
}
