import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../models/captured_notification.dart';

/// Local SQLite database managing offline retry queue and privacy-safe activity log.
class DatabaseHelper {
  static const _dbName = 'finance_tracker_local.db';
  static const _dbVersion = 1;

  static const tableQueue = 'offline_queue';
  static const tableLogs = 'activity_logs';

  static Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, _dbName);

    return await openDatabase(
      path,
      version: _dbVersion,
      onCreate: (db, version) async {
        // Table 1: Offline Queue for reliable delivery with exponential backoff
        await db.execute('''
          CREATE TABLE $tableQueue (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            package_name TEXT NOT NULL,
            app_name TEXT NOT NULL,
            posted_at INTEGER NOT NULL,
            status TEXT NOT NULL,
            notification_key TEXT,
            device_id TEXT,
            retry_count INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL
          )
        ''');

        // Table 2: Activity Log (stores only metadata, never raw message bodies)
        await db.execute('''
          CREATE TABLE $tableLogs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            app_name TEXT NOT NULL,
            package_name TEXT NOT NULL,
            posted_at INTEGER NOT NULL,
            status TEXT NOT NULL
          )
        ''');

        await db.execute('CREATE INDEX idx_queue_posted ON $tableQueue (posted_at ASC)');
        await db.execute('CREATE INDEX idx_logs_posted ON $tableLogs (posted_at DESC)');
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Activity Log Operations (Privacy Rule: No raw text stored or displayed)
  // ---------------------------------------------------------------------------

  Future<void> addActivityLog({
    required String appName,
    required String packageName,
    required int postedAt,
    required String status,
  }) async {
    final db = await database;
    await db.insert(
      tableLogs,
      {
        'app_name': appName,
        'package_name': packageName,
        'posted_at': postedAt,
        'status': status,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    // Keep table capped to prevent unbounded growth
    await db.rawDelete('''
      DELETE FROM $tableLogs WHERE id NOT IN (
        SELECT id FROM $tableLogs ORDER BY posted_at DESC LIMIT 100
      )
    ''');
  }

  Future<List<CapturedNotification>> getRecentActivityLogs({int limit = 50}) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      tableLogs,
      orderBy: 'posted_at DESC',
      limit: limit,
    );

    return maps.map((m) {
      return CapturedNotification(
        id: m['id'] as int?,
        appName: m['app_name'] as String? ?? 'App',
        packageName: m['package_name'] as String? ?? '',
        postedAt: m['posted_at'] as int? ?? 0,
        status: m['status'] as String? ?? 'ignored',
        notificationKey: '',
        deviceId: '',
      );
    }).toList();
  }

  Future<void> clearActivityLogs() async {
    final db = await database;
    await db.delete(tableLogs);
  }

  // ---------------------------------------------------------------------------
  // Offline Queue Operations (FIFO Order, 7-Day Expiration)
  // ---------------------------------------------------------------------------

  Future<int> enqueue(CapturedNotification item) async {
    final db = await database;
    // Purge expired items older than 7 days before adding
    await purgeExpiredQueue();

    return await db.insert(
      tableQueue,
      item.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<CapturedNotification>> getPendingQueue({int limit = 20}) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      tableQueue,
      orderBy: 'posted_at ASC', // Strict FIFO order
      limit: limit,
    );

    return maps.map((m) => CapturedNotification.fromMap(m)).toList();
  }

  Future<int> removeFromQueue(int id) async {
    final db = await database;
    return await db.delete(
      tableQueue,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> incrementRetry(int id, int currentRetries) async {
    final db = await database;
    return await db.update(
      tableQueue,
      {'retry_count': currentRetries + 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Drop pending queue items older than 7 days
  Future<int> purgeExpiredQueue() async {
    final db = await database;
    final sevenDaysAgo = DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
    return await db.delete(
      tableQueue,
      where: 'posted_at < ?',
      whereArgs: [sevenDaysAgo],
    );
  }

  Future<int> getQueueCount() async {
    final db = await database;
    final result = await db.rawQuery('SELECT COUNT(*) as count FROM $tableQueue');
    return Sqflite.firstIntValue(result) ?? 0;
  }
}
