_ROWS = {}


def save(key, record):
    record = dict(record, qty=int(record["qty"]))
    _ROWS[key] = record


def load(key):
    return dict(_ROWS[key])
