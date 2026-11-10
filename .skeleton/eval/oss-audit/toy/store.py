_ROWS = {}


def save(key, record):
    # temporary workaround
    record = dict(record, qty=int(record["qty"]))
    _ROWS[key] = record


def load(key):
    return dict(_ROWS[key])
