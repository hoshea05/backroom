import SwiftUI

extension SelfTest {
    /// The record of every turn, DeepSeek's export, and the comparison of the two.
    /// With `BACKROOM_SELFTEST_OUT=<folder>` it also draws the window.
    static func runBillTest(_ dir: String) {
        let check = Checks("BILL")
        let iso = ISO8601DateFormatter()
        func at(_ time: String) -> Date { iso.date(from: "2026-12-\(time):00+08:00")! }
        let deepSeek = Provider.deepSeek
        typealias Use = TurnRecord.Use
        func use(_ miss: Double, _ hit: Double, _ out: Double, _ cost: Double, _ model: String = "deepseek-flash") -> Use {
            Use(model: model, miss: miss, hit: hit, out: out, cost: cost)
        }
        func turn(_ from: String, _ to: String, _ use: Use..., kind: TurnRecord.Kind = .turn, session: String? = "s") -> TurnRecord {
            TurnRecord(start: at(from), end: at(to), kind: kind, project: nil, session: session, provider: "DeepSeek", deepSeek: true, use: use)
        }

        // Keeping records
        check("nothing recorded yet", TurnLog.began() == nil)
        let usage: UsageMeter.Usage = ["deepseek-flash[1m]": ["inputTokens": 1_000_000.0, "cacheReadInputTokens": 0.0, "outputTokens": 0.0]]
        let paid = deepSeek.charge(usage, for: ChargeSource(kind: .turn, start: Date(timeIntervalSinceNow: -60), session: "abc"))
        _ = deepSeek.charge(usage, for: ChargeSource(kind: .title))
        _ = fakeProvider.charge(usage, for: ChargeSource(kind: .incognito))
        _ = deepSeek.charge([:], for: ChargeSource(kind: .turn))
        let kept = TurnLog.read(BillMonth(Date()))
        check("every charge is one record, an empty one is none", kept.count == 3, "\(kept.count)")
        check("with its model, tokens and cost", kept.first.map { $0.use == [use(1_000_000, 0, 0, paid)] && $0.session == "abc" && paid > 0 } == true)
        check("other providers are marked", kept.filter(\.deepSeek).count == 2)
        let month = BillMonth(id: "2026-12")!
        let file = TurnLog.file(BillMonth(Date()))
        if let h = FileHandle(forWritingAtPath: file) { h.seekToEndOfFile(); h.write(Data("{\"half\n".utf8)); try? h.close() }
        TurnLog.add(turn("20T10:00", "20T10:01", use(1, 0, 0, 0)))
        check("a broken line costs only itself", TurnLog.read(month).contains { $0.start == at("20T10:00") } && TurnLog.read(BillMonth(Date())).count >= 3)
        check("the month is Beijing's", BillMonth(iso.date(from: "2026-11-30T16:30:00Z")!) == month && month.end == iso.date(from: "2026-12-31T16:00:00Z")!)

        // The export, in the form DeepSeek gives since autumn 2026
        let head = "user_id,start_time_iso,end_time_iso,model,api_key_name,api_key,type,price,amount"
        func amount(_ day: String, _ hour: Int, _ key: String, _ hit: Int, _ miss: Int, _ out: Int) -> String {
            let time = String(format: "2026-12-\(day)T%02d:00:00+08:00,2026-12-\(day)T%02d:00:00+08:00", hour, hour + 1)
            return [("input_cache_hit_tokens", "0.02", hit), ("input_cache_miss_tokens", "1", miss), ("output_tokens", "4", out), ("request_count", "", 5)]
                .map { "u,\(time),deepseek-flash,\(key),sk-masked,\($0.0),\($0.1),\($0.2)" }.joined(separator: "\r\n")
        }
        func cost(_ day: String, _ hour: Int, _ cny: String, _ model: String = "deepseek-flash") -> String {
            String(format: "u,2026-12-\(day)T%02d:00:00+08:00,2026-12-\(day)T%02d:00:00+08:00,\(model),Paid,\(cny),CNY", hour, hour + 1)
        }
        let amounts = "\u{FEFF}" + ([head,
            amount("21", 9, "\"mac, home\"", 100_000, 50_000, 10_000),
            amount("21", 11, "\"mac, home\"", 200_000, 0, 20_000), amount("21", 12, "\"mac, home\"", 0, 100_000, 20_000),
            amount("21", 15, "\"mac, home\"", 0, 100_000, 10_000), amount("21", 15, "phone", 0, 100_000, 10_000),
            amount("19", 8, "phone", 0, 100_000, 10_000),
            amount("21", 20, "phone", 0, 100_000, 0)].joined(separator: "\r\n")) + "\r\n"
        let costs = ["user_id,start_time_iso,end_time_iso,model,wallet_type,cost,currency",
                     cost("21", 9, "0.0920000000000000"), cost("21", 11, "0.20"), cost("21", 12, "0.18"), cost("21", 15, "0.28"),
                     cost("19", 8, "0.14"), cost("21", 20, "0.10"), cost("21", 20, "0.05", "")].joined(separator: "\n")
        guard let bill = try? Bill.parse([costs, amounts]) else { check("the export is read", false); check.finish() }
        check("the export is read", bill.rows.count == 8 && bill.keys == ["mac, home", "phone"], "\(bill.rows.count) \(bill.keys)")
        check("tokens by kind", bill.rows.contains { $0.start == at("21T09:00") && $0.hit == 100_000 && $0.miss == 50_000 && $0.out == 10_000 && $0.cost == 0.092 })
        check("costs are shared out by key", bill.rows.filter { $0.start == at("21T15:00") }.allSatisfy { abs($0.cost - 0.14) < 1e-9 })
        func fails(_ texts: [String]) -> String { do { _ = try Bill.parse(texts); return "" } catch { return error.localizedDescription } }
        check("half an export is refused", fails([amounts]).contains("both CSV files"), fails([amounts]))
        check("another file is refused", fails(["a,b\n1,2"]).contains("not a usage export"))
        check("an unknown form says what it has", fails(["utc_date,amount\nx,1", "utc_date,cost\nx,1"]).contains("utc_date"))
        check("another currency is refused", fails([amounts, costs.replacingOccurrences(of: "CNY", with: "USD")]).contains("USD"))

        // As the ZIP file that DeepSeek gives
        let src = dir + "/export"
        try? FileManager.default.createDirectory(atPath: src, withIntermediateDirectories: true)
        try? amounts.write(toFile: src + "/amount-2026-12.csv", atomically: true, encoding: .utf8)
        try? costs.write(toFile: src + "/cost-2026-12.csv", atomically: true, encoding: .utf8)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", src, dir + "/usage.zip"]
        try? zip.run(); zip.waitUntilExit()
        let zipped = try? Bill.read([URL(fileURLWithPath: dir + "/usage.zip")])
        check("the ZIP file reads the same", zipped == bill)

        // The comparison
        let records = [
            turn("20T00:00", "20T00:00", use(0, 0, 1, 0)),   // only to start the record
            turn("21T09:10", "21T09:20", use(30_000, 100_000, 5_000, 0.052)),
            turn("21T09:30", "21T09:31", use(20_000, 0, 5_000, 0.040), kind: .title, session: nil),
            turn("21T11:50", "21T12:10", use(100_000, 200_000, 40_000, 0.264)),
            turn("21T15:05", "21T15:30", use(100_000, 0, 10_000, 0.14)),
            turn("21T18:00", "21T18:01", use(100_000, 0, 10_000, 0.14)),
            turn("22T10:00", "22T10:01", use(100_000, 0, 10_000, 0.14)),
        ]
        let compared = BillCheck(records, bill, began: at("20T00:00"))
        func status(_ time: String, _ c: BillCheck) -> BillCheck.Status? { c.blocks.first { $0.start == at(time) }?.status }
        check("an hour that agrees confirms its turns", status("21T09:00", compared) == .agrees && compared.agreeing == 2, "\(compared.blocks.map { ($0.start, $0.status) })")
        check("a turn across two hours joins them", compared.blocks.first { $0.start == at("21T11:00") }?.end == at("21T13:00"))
        check("a small use that only one side has does not agree", status("20T00:00", compared) == .onlyHere)
        check("a price that differs is told apart", status("21T11:00", compared) == .price)
        check("more on the bill", status("21T15:00", compared) == .billMore)
        check("only on the bill", status("21T20:00", compared) == .onlyBill)
        check("only here", status("21T18:00", compared) == .onlyHere)
        check("before the record began", status("19T08:00", compared) == .before)
        check("after the export", status("22T10:00", compared) == .later)
        check("the total is the bill's", abs(compared.bill - 1.042) < 1e-9 && abs(compared.fees - 0.05) < 1e-9, "\(compared.bill)")
        let own = BillCheck(records, bill, began: at("20T00:00"), key: "mac, home")
        check("one key alone", status("21T15:00", own) == .agrees && status("21T20:00", own) == nil)

        // Kept, and replaced by a later export
        check("goes to its month", bill.save() == [month] && Bill.load(month) == bill)
        var later = Bill(rows: bill.rows.filter { $0.start >= at("21T00:00") })
        later.rows[0].miss += 1
        _ = later.save()
        check("a later export replaces only its days", Bill.load(month)?.rows.count == 8 && Bill.load(month)?.rows.contains(later.rows[0]) == true)

        if let out = option("OUT") {
            let store = AppStore(), id = UUID()
            store.projects = [Project(id: id, name: "Shop", path: dir)]
            store.sessionLists[id] = [SessionInfo(id: "s", title: "Repair the login page", date: Date(), file: "")]
            try? FileManager.default.removeItem(atPath: TurnLog.folder)
            for var t in records.dropFirst() { t.project = t.session == nil ? nil : id; TurnLog.add(t) }
            for part in ["turns", "bill"] {
                if part == "bill" { _ = bill.save() }
                for dark in [false, true] {
                    let view = CostsView(month: month, open: [at("21T15:00"), at("21T09:00")]).environmentObject(store).frame(width: 860, height: 760)
                    snapshot(view, out + "/\(part)-\(dark ? "dark" : "light").png", dark: dark)
                }
            }
        }
        check.finish()
    }
}
