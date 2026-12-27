import Foundation

struct WeaponBranch: Identifiable {
  let id: String
  let source: String
  let target: String
}

struct ReferenceRow: Identifiable {
  let entry: Entry
  let caption: String
  let aliases: [String]
  var id: String { entry.id }

  init(_ entry: Entry, caption: String, aliases: [String] = []) {
    self.entry = entry
    self.caption = caption
    self.aliases = [entry.alias] + aliases
  }

  func searchRank(_ term: String) -> Int? {
    let name = Library.normalizedSearch(entry.name)
    let names = [name] + aliases.map(Library.normalizedSearch)
    if name == term { return 0 }
    if names.dropFirst().contains(term) { return 1 }
    if names.contains(where: { $0.hasPrefix(term) }) { return 2 }
    return names.contains(where: { $0.contains(term) }) ? 3 : nil
  }
}

struct WeaponCatalog {
  static let types = ["剑", "刀", "斧", "锤", "枪", "杖", "盾牌"]

  static func category(for entry: Entry) -> String {
    entry.equipmentFamily == "盾牌" ? "盾牌" : entry.value("种类")
  }
  let branches: [WeaponBranch]
  let outgoing: [String: [WeaponBranch]]
  let incoming: [String: [WeaponBranch]]
  let rows: [ReferenceRow]
  let entries: [String: Entry]

  init(library: Library) {
    let weapons = library.query(
      """
      select \(library.columns) from entry e
      where e.kind='物品' and e.edition='重制版解析'
        and exists (select 1 from json_each(e.fields) where value->>0='种类'
          and value->>1 in ('剑','刀','斧','锤','枪','杖','盾'))
      order by e.name,e.id
      """
    ).map(library.decode)
    let entries = Dictionary(uniqueKeysWithValues: weapons.map { ($0.id, $0) })
    self.entries = entries
    branches = library.query(
      """
      select r.id,original.b,result.b from entry r
      join edge original on original.a=r.id and original.label='强化前装备'
      join edge result on result.a=r.id and result.label='获得物品'
      where r.kind='配方' and r.id glob 'recipe:improve:*' and r.edition='重制版解析'
      order by cast(substr(r.id,16) as integer),r.id,original.b,result.b
      """
    ).compactMap { r in
      guard entries[r[1]] != nil, entries[r[2]] != nil else { return nil }
      return WeaponBranch(id: r[0], source: r[1], target: r[2])
    }
    let outgoing = Dictionary(grouping: branches, by: \.source)
    let incoming = Dictionary(grouping: branches, by: \.target)
    self.outgoing = outgoing
    self.incoming = incoming
    let aliases = Dictionary(grouping: library.query(
      """
      select g.b,e.name,e.alias from edge g join entry e on e.id=g.a
      where g.label='重制版同形态资料' and e.kind in ('武器','盾牌')
      """
    ), by: { $0[0] })
    rows = weapons.compactMap { entry in
      let parents = incoming[entry.id]?.count ?? 0
      let children = outgoing[entry.id]?.count ?? 0
      guard parents + children > 0 else { return nil }
      let counts = [Self.category(for: entry), parents > 0 ? "\(parents) 个来源" : "",
        children > 0 ? "\(children) 个派生" : ""].filter { !$0.isEmpty }
      return ReferenceRow(entry, caption: counts.joined(separator: " · "),
        aliases: (aliases[entry.id] ?? []).flatMap { [$0[1], $0[2]] })
    }
  }

  func results(query: String, type: String) -> [ReferenceRow] {
    let choices = rows.filter { type.isEmpty || Self.category(for: $0.entry) == type }
    return referenceMatches(choices, query: query)
  }
}

struct ClassCatalog {
  static let specialFamily = "class-family:0"
  let families: [ReferenceRow]
  let stages: [ReferenceRow]
  let members: [String: [ReferenceRow]]
  let parent: [String: ReferenceRow]

  init(library: Library) {
    let entries = library.query(
      """
      select \(library.columns) from entry e
      where e.kind in ('职业家族','职业阶段') and e.edition='重制版解析'
      order by cast(substr(e.id,instr(e.id,':')+1) as integer),e.id
      """
    ).map(library.decode)
    let phaseFamilies = Dictionary(uniqueKeysWithValues: library.query(
      "select a,b from edge where label='所属职业家族' and a glob 'class:*' and b glob 'class-family:*'"
    ).map { ($0[0], $0[1]) })
    let familyNames = Dictionary(uniqueKeysWithValues: entries.filter { $0.kind == "职业家族" }
      .map { ($0.id, $0.name) })
    let stages = entries.filter { $0.kind == "职业阶段" }.map { entry in
      let family = familyNames[phaseFamilies[entry.id] ?? ""] ?? ""
      let stage = entry.value("阶段")
      let caption = [family, entry.value("分类"), stage == "0" || stage.isEmpty ? "" : "阶段 " + stage]
        .filter { !$0.isEmpty }.joined(separator: " · ")
      return ReferenceRow(entry, caption: caption)
    }
    self.stages = stages
    let grouped = Dictionary(grouping: stages, by: { phaseFamilies[$0.id] ?? "" })
    let members = grouped.mapValues { rows in
      rows.sorted { first, second in
        let firstStage = Int(first.entry.value("阶段")) ?? 0
        let secondStage = Int(second.entry.value("阶段")) ?? 0
        if firstStage != secondStage { return firstStage < secondStage }
        return (Int(first.entry.number) ?? 0) < (Int(second.entry.number) ?? 0)
      }
    }
    self.members = members
    let families = entries.filter { $0.kind == "职业家族" }.map { entry in
      let count = members[entry.id]?.count ?? 0
      let caption = entry.id == Self.specialFamily
        ? "\(count) 项职业配置" : entry.value("系别") + " · \(count) 个阶段"
      return ReferenceRow(entry, caption: caption)
    }
    self.families = families
    let indexed = Dictionary(uniqueKeysWithValues: families.map { ($0.id, $0) })
    let linkedParents: [(String, ReferenceRow)] = phaseFamilies.compactMap { child, family in
      guard let row = indexed[family] else { return nil }
      return (child, row)
    }
    parent = Dictionary(uniqueKeysWithValues: linkedParents)
  }

  func results(query: String) -> [ReferenceRow] {
    referenceMatches(families + stages, query: query)
  }
}

private func referenceMatches(_ entries: [ReferenceRow], query: String) -> [ReferenceRow] {
  let term = Library.normalizedSearch(query)
  guard !term.isEmpty else { return entries }
  return entries.enumerated().compactMap { index, row in
    row.searchRank(term).map { (rank: $0, index: index, row: row) }
  }.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.row)
}
