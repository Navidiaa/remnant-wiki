"""Exercise the editor on a disposable database. Run python3 tools/test_catalog.py."""
import json
import sqlite3
import unittest
import catalog


class EditTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        src = sqlite3.connect(catalog.DEFAULT.as_uri() + "?mode=ro", uri=True)
        try:
            src.backup(self.db)
        finally:
            src.close()
        self.db.execute("PRAGMA foreign_keys=ON")

    def test_index_and_stale_update(self):
        doc = catalog.entry(self.db, "monster:0")
        doc["alias"] = "测试别名 A-15"
        doc["fields"].append(["备注", "新的说明"])
        catalog.apply(self.db, doc)
        self.assertEqual(self.db.execute(
            "SELECT alias FROM search WHERE id=?", (doc["id"],)).fetchone()[0], "测试别名a15")
        with self.assertRaises(ValueError):
            catalog.apply(self.db, doc)
        catalog.check(self.db)

    def test_sort_and_transaction(self):
        key = self.db.execute("SELECT entry FROM measure GROUP BY entry HAVING count(*) > 1 LIMIT 1").fetchone()[0]
        fields = [row[0] for row in self.db.execute("SELECT field FROM measure WHERE entry=? ORDER BY field", (key,))]
        doc = catalog.entry(self.db, key)
        old = dict(self.db.execute("SELECT field, number FROM measure WHERE entry=?", (key,)))
        for pair in doc["fields"]:
            if pair[0] == fields[0]:
                pair[1] = "4321"
            elif pair[0] == fields[1]:
                pair[1] = "错误的数字"
        with self.assertRaises(ValueError):
            catalog.apply(self.db, doc)
        self.assertEqual(dict(self.db.execute("SELECT field,number FROM measure WHERE entry=?", (key,))), old)
        for pair in doc["fields"]:
            if pair[0] == fields[1]:
                pair[1] = str(old[fields[1]])
        catalog.apply(self.db, json.loads(json.dumps(doc)))
        self.assertEqual(self.db.execute("SELECT number FROM measure WHERE entry=? AND field=?",
                                         (key, fields[0])).fetchone()[0], 4321)


if __name__ == "__main__":
    unittest.main()
