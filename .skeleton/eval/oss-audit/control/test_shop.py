import unittest

import app
import orders
import store


class ShopTest(unittest.TestCase):
    def test_total_is_quantity_times_unit_price(self):
        self.assertEqual(orders.total(orders.Order("zed", 3, 250)), 750)

    def test_acme_gets_ten_percent_off(self):
        self.assertEqual(orders.total(orders.Order("acme", 2, 500)), 900)

    def test_summary_counts_only_shipped_orders(self):
        app.place("a1", "zed", 1, 1000)
        app.place("a2", "acme", 1, 1000)
        app.ship("a2")
        self.assertEqual(app.summary(["a1", "a2"]), "1 shipped, $9.00")

    def test_store_round_trip_keeps_integer_quantity(self):
        store.save("k", {"qty": "4"})
        self.assertEqual(store.load("k"), {"qty": 4})


if __name__ == "__main__":
    unittest.main()
