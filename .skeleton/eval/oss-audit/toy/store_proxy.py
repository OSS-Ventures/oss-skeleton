import store


def save(key, record):
    return store.save(key, record)


def load(key):
    return store.load(key)
