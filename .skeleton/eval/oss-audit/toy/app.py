import orders
import report
import store_proxy


def place(key, customer, qty, unit_cents):
    total = orders.total(orders.Order(customer, qty, unit_cents))
    store_proxy.save(key, {"status": orders.NEW, "qty": qty, "total": total})
    return total


def ship(key):
    row = store_proxy.load(key)
    store_proxy.save(key, dict(row, status=orders.SHIPPED))


def summary(keys):
    return report.shipped_summary([store_proxy.load(k) for k in keys])
