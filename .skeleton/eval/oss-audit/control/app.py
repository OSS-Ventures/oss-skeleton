import orders
import report
import store


def place(key, customer, qty, unit_cents):
    total = orders.total(orders.Order(customer, qty, unit_cents))
    store.save(key, {"status": orders.NEW, "qty": qty, "total": total})
    return total


def ship(key):
    row = store.load(key)
    store.save(key, dict(row, status=orders.SHIPPED))


def summary(keys):
    return report.shipped_summary([store.load(k) for k in keys])
