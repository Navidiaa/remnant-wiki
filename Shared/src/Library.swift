import Foundation
import SQLite3

struct Entry: Identifiable, Hashable, Sendable {
  var id, kind, name, alias, source, edition: String
  var fields: [[String]]
  func value(_ key: String) -> String { fields.first { $0.first == key }?.last ?? "" }
  var evidence: String {
    fields.filter { $0[0] != "来源链接" }.map { $0.joined(separator: " · ") }.joined(separator: "\n")
  }
  var number: String { id.split(separator: ":").last.map(String.init) ?? "" }
  var equipmentFamily: String? {
    if ["武器", "饰品", "盾牌"].contains(kind) { return kind }
    guard kind == "物品", value("分类") == "装备" else { return nil }
    switch value("种类") {
    case "盾": return "盾牌"
    case "装饰品": return "饰品"
    case "剑", "刀", "斧", "锤", "枪", "杖": return "武器"
    default: return nil
    }
  }
  var equipment: Bool { equipmentFamily != nil }
}
struct TemplateSquad: Codable {
  let leader: String
  let members: [String]
  let role, evidence: String
}
final class Library {
  static let shared = Library()
  private var handle: OpaquePointer?
  private let queryLock = NSLock()
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  let columns = "e.id,e.kind,e.name,e.alias,e.source,e.fields,e.edition"
  lazy var templates: [String: [TemplateSquad]] = meta("templates") ?? [:]
  lazy var stages: [String: [Int]] = meta("stages") ?? [:]
  init() {
    guard let url = Bundle.main.url(forResource: "Guide", withExtension: "sqlite") else { return }
    let fm = FileManager.default
    let folder = URL.applicationSupportDirectory.appending(path: "RemnantReference")
    let cached = folder.appending(path: "LastGood.sqlite")
    func open(_ path: String) -> Bool {
      guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(handle)
        handle = nil
        return false
      }
      guard query("select name from sqlite_master where name='map_sheet'").count == 1,
        query("select value from metadata where key='version'").count == 1,
        !query("select id from entry limit 1").isEmpty
      else {
        sqlite3_close(handle)
        handle = nil
        return false
      }
      return true
    }
    if open(url.path) {
      // Keep a verified reference independently of app updates. Never copy user records.
      let version: String = meta("version") ?? "unknown"
      if UserDefaults.standard.string(forKey: "reference.cached.version") != version
        || !fm.fileExists(atPath: cached.path)
      {
        DispatchQueue.global(qos: .utility).async {
          do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let staging = folder.appending(path: UUID().uuidString + ".sqlite")
            try fm.copyItem(at: url, to: staging)
            if fm.fileExists(atPath: cached.path) {
              _ = try fm.replaceItemAt(cached, withItemAt: staging)
            } else {
              try fm.moveItem(at: staging, to: cached)
            }
            UserDefaults.standard.set(version, forKey: "reference.cached.version")
          } catch { NSLog("攻略资料缓存写入失败") }
        }
      }
    } else {
      _ = open(cached.path)
    }

  }
  func query(_ sql: String, _ args: [String] = []) -> [[String]] {
    // The shopping route planner and the UI both read this connection.
    // Hold the lock through statement finalization and copying column values.
    queryLock.lock()
    defer { queryLock.unlock() }
    guard let handle else { return [] }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    for (i, s) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), s, -1, transient) }
    var rows: [[String]] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      rows.append(
        (0..<sqlite3_column_count(stmt)).map {
          sqlite3_column_text(stmt, $0).map { String(cString: $0) } ?? ""
        })
    }
    return rows
  }
  func meta<T: Decodable>(_ key: String) -> T? {
    guard let raw = query("select value from metadata where key=?", [key]).first?.first else {
      return nil
    }
    return try? JSONDecoder().decode(T.self, from: Data(raw.utf8))
  }
  func decode(_ r: [String]) -> Entry {
    Entry(
      id: r[0], kind: r[1], name: r[2], alias: r[3], source: r[4], edition: r[6],
      fields: (try? JSONDecoder().decode([[String]].self, from: Data(r[5].utf8))) ?? [])
  }
  func get(_ id: String) -> Entry? {
    query("select \(columns) from entry e where e.id=?", [id]).first.map(decode)
  }
  static func normalizedSearch(_ term: String) -> String {
    term.precomposedStringWithCompatibilityMapping.lowercased().components(
      separatedBy: CharacterSet.alphanumerics.inverted
    ).joined().replacingOccurrences(of: "索巴尼", with: "索瓦尼")
  }

  lazy var weapons = WeaponCatalog(library: self)
  lazy var classes = ClassCatalog(library: self)

  func find(
    _ term: String, _ kind: String, _ limit: Int, restrict: Set<String>? = nil,
    filters: [String] = [], alphabetical: Bool = false, metric: String = "",
    groupMonsters: Bool = false
  ) -> [Entry] {
    let q = Self.normalizedSearch(term)
    var conditions: [String] = []
    var args: [String] = []
    let category = categoryClause(kind)
    if !category.sql.isEmpty {
      conditions.append(category.sql)
      args += category.args
    }
    if let ids = restrict {
      if ids.isEmpty { return [] }
      conditions.append("e.id in (" + ids.map { _ in "?" }.joined(separator: ",") + ")")
      args += ids
    }
    var order = alphabetical ? "e.name,e.id" : "e.sequence=0,e.sequence,e.name"
    if ["武器", "盾牌"].contains(kind),
      ["物理攻击", "术法攻击", "物理防御", "术法防御", "物理回避", "术法回避", "负重"].contains(metric)
    {
      order =
        "(select number from measure where entry=e.id and field='" + metric
        + "') DESC NULLS LAST,e.name"
    }
    if !q.isEmpty {
      conditions.append("(s.name like ? or s.alias like ? or s.body like ?)")
      args += Array(repeating: "%\(q)%", count: 3)
      order =
        "case when s.name=? then 0 when instr('|'||s.alias||'|','|'||?||'|')>0 then 1 when s.name like ? then 2 else 3 end,"
        + order
    }
    for f in filters where !f.isEmpty {
      conditions.append("e.fields like ?")
      args.append("%\(f)%")
    }
    if !q.isEmpty { args += [q, q, q + "%"] }
    let clause = conditions.isEmpty ? "" : " where " + conditions.joined(separator: " and ")
    let join = q.isEmpty ? "" : " join search s on e.id=s.id"
    return query(
      "select \(columns) from entry e" + join + clause + " order by " + order + " limit \(limit)",
      args
    ).map(decode)
  }
  func monsterConfigurations(_ name: String) -> [[String]] {
    query(
      """
      select e.id,coalesce((select s.place from spawn s where s.config=e.id
        order by s.place limit 1),'') from entry e
      where e.kind='怪物' and e.name=? order by cast(substr(e.id,9) as integer)
      """, [name])
  }

  lazy var monsterCounts = Dictionary(
    uniqueKeysWithValues:
      query("select name,count(*) from entry where kind='怪物' group by name").map {
        ($0[0], Int($0[1]) ?? 0)
      })
  private func categoryClause(_ k: String) -> (sql: String, args: [String]) {
    switch k {
    case "": return ("", [])
    case "素材": return ("e.kind='物品' and json_extract(e.fields,'$[0][1]')='素材'", [])
    case "道具": return ("e.kind='物品' and json_extract(e.fields,'$[0][1]') not in ('素材','装备')", [])
    case "装备":
      return (
        "(e.kind in ('武器','盾牌','饰品') or (e.kind='物品' and json_extract(e.fields,'$[0][1]')='装备'))",
        []
      )
    case "职业": return ("e.kind in ('常规职业','固定职业','职业档位','职业阶段','职业家族')", [])
    default: return ("e.kind=?", [k])
    }
  }
  lazy var categoryCounts: [String: Int] = {
    var values = Dictionary(
      uniqueKeysWithValues: query("select kind,count(*) from entry group by kind").map {
        ($0[0], Int($0[1]) ?? 0)
      })
    for k in ["素材", "道具", "装备", "职业"] {
      let c = categoryClause(k)
      values[k] =
        Int(query("select count(*) from entry e where " + c.sql, c.args).first?.first ?? "") ?? 0
    }
    return values
  }()
  func links(_ id: String) -> [[String]] {
    query(
      """
      select e.id,e.name,e.kind,edge.label,'out' from edge join entry e on e.id=edge.b where a=?
      union all select e.id,e.name,e.kind,edge.label,'in' from edge join entry e on e.id=edge.a where b=?
      order by 3,2
      """, [id, id])
  }
  var allKinds: [String] {
    query("select distinct kind from entry order by kind").compactMap(\.first)
  }
}
