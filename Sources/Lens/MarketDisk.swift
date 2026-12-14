import Foundation
import SQLite3

// One serialized SQLite connection. Encoding and writes run off the UI thread.
final class MarketDisk {
  private let db: OpaquePointer
  private let queue = DispatchQueue(label: "Lens.MarketDisk", qos: .utility)
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  static func standard() -> MarketDisk? {
    guard
      let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first
    else { return nil }
    let dir = base.appendingPathComponent("LimitLens Float", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return MarketDisk(path: dir.appendingPathComponent("market.sqlite").path)
  }
  init?(path: String) {
    var handle: OpaquePointer?
    guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      return nil
    }
    db = handle
    let schema = """
      PRAGMA journal_mode=WAL;
      PRAGMA synchronous=NORMAL;
      CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, payload BLOB NOT NULL, saved INTEGER NOT NULL);
      DELETE FROM cache WHERE saved < strftime('%s','now') - 2592000;
      """
    guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else { return nil }
  }
  deinit { sqlite3_close(db) }
  func read<T: Decodable>(_ key: String) -> T? {
    queue.sync {
      var statement: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "SELECT payload FROM cache WHERE key=?", -1, &statement, nil)
          == SQLITE_OK
      else { return nil }
      defer { sqlite3_finalize(statement) }
      sqlite3_bind_text(statement, 1, key, -1, transient)
      guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0)
      else { return nil }
      return try? JSONDecoder().decode(
        T.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
    }
  }
  func save<T: Encodable>(_ key: String, _ value: T) {
    queue.async { [self] in
      guard let data = try? JSONEncoder().encode(value) else { return }
      var statement: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "INSERT OR REPLACE INTO cache VALUES(?,?,strftime('%s','now'))", -1, &statement, nil)
          == SQLITE_OK
      else { return }
      defer { sqlite3_finalize(statement) }
      sqlite3_bind_text(statement, 1, key, -1, transient)
      _ = data.withUnsafeBytes {
        sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(data.count), transient)
      }
      if sqlite3_step(statement) != SQLITE_DONE {
        NSLog("LimitLens cache write failed: %d", sqlite3_errcode(db))
      }
    }
  }
  func flush() { queue.sync {} }
}
