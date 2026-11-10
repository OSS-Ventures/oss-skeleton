import report


def percent_off(amount, percent):
    return amount - amount * percent // 100


def fmt(cents):
    return "%s%d.%02d" % (report.CURRENCY, cents // 100, cents % 100)
