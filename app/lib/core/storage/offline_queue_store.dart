import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../features/workouts/domain/session_draft.dart';

/// Durable, file-backed FIFO queue of workout sessions that are not yet
/// acknowledged by the API.
///
/// The queue holds non-secret workout data, so it lives in the app support
/// directory (not secure storage). Every mutation is serialized through
/// [_withLock] and written atomically (temp file + rename).
class OfflineQueueStore {
  OfflineQueueStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directoryProvider;

  static const String _fileName = 'ascend_pending_sessions.json';

  Future<void> _lock = Future<void>.value();

  Future<T> _withLock<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _lock = _lock.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<File> _file() async {
    final Directory base = await _directoryProvider();
    final Directory dir = Directory(
      '${base.path}${Platform.pathSeparator}offline',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  Future<List<SessionDraft>> _readUnsafe() async {
    try {
      final File file = await _file();
      if (!await file.exists()) return <SessionDraft>[];
      final dynamic decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return <SessionDraft>[];
      final List<SessionDraft> drafts = <SessionDraft>[];
      for (final dynamic item in decoded) {
        if (item is Map) {
          final SessionDraft? draft = SessionDraft.fromJson(
            item.cast<String, dynamic>(),
          );
          if (draft != null) drafts.add(draft);
        }
      }
      return drafts;
    } catch (_) {
      // A corrupt queue must never block logging. Start a fresh queue.
      return <SessionDraft>[];
    }
  }

  Future<void> _writeUnsafe(List<SessionDraft> drafts) async {
    final File file = await _file();
    final File tmp = File('${file.path}.tmp');
    final String encoded = jsonEncode(
      drafts.map((SessionDraft d) => d.toJson()).toList(growable: false),
    );
    await tmp.writeAsString(encoded, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  Future<List<SessionDraft>> readAll() => _withLock(_readUnsafe);

  /// Adds a draft to the end of the queue. A draft with the same
  /// [SessionDraft.clientSessionId] is not added twice.
  Future<void> enqueue(SessionDraft draft) {
    return _withLock(() async {
      final List<SessionDraft> drafts = await _readUnsafe();
      final bool exists = drafts.any(
        (SessionDraft d) => d.clientSessionId == draft.clientSessionId,
      );
      if (!exists) {
        drafts.add(draft);
        await _writeUnsafe(drafts);
      }
    });
  }

  Future<void> remove(String clientSessionId) {
    return _withLock(() async {
      final List<SessionDraft> drafts = await _readUnsafe();
      final int before = drafts.length;
      drafts.removeWhere((SessionDraft d) => d.clientSessionId == clientSessionId);
      if (drafts.length != before) {
        await _writeUnsafe(drafts);
      }
    });
  }

  Future<void> clear() => _withLock(() => _writeUnsafe(<SessionDraft>[]));
}
