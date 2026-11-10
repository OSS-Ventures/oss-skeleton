from dataclasses import dataclass

import money

NEW = "new"
SHIPPED = "shipped"
DISCOUNT_PERCENT = {"acme": 10}


@dataclass(frozen=True)
class Order:
    customer: str
    qty: int
    unit_cents: int


def total(order):
    price = order.qty * order.unit_cents
    return money.percent_off(price, DISCOUNT_PERCENT.get(order.customer, 0))
