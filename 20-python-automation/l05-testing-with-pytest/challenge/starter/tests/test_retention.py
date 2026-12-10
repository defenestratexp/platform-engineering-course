from datetime import datetime, timezone

from retention import Policy, parse_name, plan


def test_parse_name():
    b = parse_name("gs://backups/db/orders-20261201T023000Z.dump")
    assert b is not None
    assert b.db == "orders"


def test_plan_keeps_something():
    b = parse_name("gs://backups/db/orders-20261201T023000Z.dump")
    keep, delete = plan([b], datetime(2026, 12, 10, tzinfo=timezone.utc), Policy())
    assert keep
