import money

CURRENCY = "$"


def shipped_summary(rows):
    shipped = [row for row in rows if row["status"] == "shipped"]
    return "%d shipped, %s" % (len(shipped), money.fmt(sum(r["total"] for r in shipped)))
