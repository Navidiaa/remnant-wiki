import Foundation

enum ShopDirectory {
    static let purchasableFilter = "当前可购买"

    struct Offer: Identifiable {
        let shopID, itemID, name, alias: String
        let requiresTrade: Bool
        let price: Int?
        let tradeRequirements: String
        var id: String { itemID + (requiresTrade ? ":trade" : ":ordinary") }

        func matches(_ term: String) -> Bool {
            !term.isEmpty && Library.normalizedSearch(name + " " + alias).contains(term)
        }

        func canPurchase(in progress: MaterialSaveProgress?) -> Bool {
            guard !requiresTrade, let progress else { return false }
            return MaterialProgressRules.bundled.confirmedPurchaseMap(
                item: itemID, shop: shopID, requiresTradePoints: false, progress: progress) != nil
        }
    }

    static func tradeTerms(_ note: String) -> (price: Int?, requirements: String) {
        let parts = note.components(separatedBy: "；")
        let price = parts.first(where: { $0.hasPrefix("价格 ") })
            .flatMap { Int($0.dropFirst("价格 ".count)) }
        return (price, parts.first(where: { $0.hasPrefix("交易点：") }) ?? "")
    }

    static let offersByShop: [String: [Offer]] = {
        let rows = book.query("""
            select s.id,e.id,e.name,e.alias,g.label,coalesce(d.note,''),
                   coalesce((select f.value->>1 from json_each(e.fields) f
                             where f.value->>0='基础买价' limit 1),'')
            from edge g join entry s on s.id=g.a and s.kind='商店'
            join entry e on e.id=g.b left join relation_detail d using(a,b,label)
            where g.label in ('普通商品','交易解锁商品')
            order by s.id,g.label,e.name,e.id
            """)
        return Dictionary(grouping: rows.map { row in
            let trade = row[4] == "交易解锁商品"
            let terms = tradeTerms(row[5])
            return Offer(shopID: row[0], itemID: row[1], name: row[2], alias: row[3],
                         requiresTrade: trade, price: trade ? terms.price : Int(row[6]),
                         tradeRequirements: trade ? terms.requirements : "")
        }, by: \.shopID)
    }()
}
