from dataclasses import dataclass

import money

NEW = "new"
SHIPPED = "shipped"


@dataclass(frozen=True)
class Order:
    customer: str
    qty: int
    unit_cents: int


def total(order):
    price = order.qty * order.unit_cents
    if order.customer == "acme":
        return money.percent_off(price, 10)
    return price
