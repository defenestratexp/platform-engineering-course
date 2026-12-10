from datetime import datetime, timedelta, timezone

from podreaper import PodInfo, select

NOW = datetime(2026, 12, 10, 12, 0, tzinfo=timezone.utc)


def pod(name, phase, minutes_ago, keep=False):
    finished = None if minutes_ago is None else NOW - timedelta(minutes=minutes_ago)
    return PodInfo(name, phase, finished, keep)


def test_selects_old_finished_pods():
    pods = [
        pod("old-ok", "Succeeded", 120),
        pod("old-failed", "Failed", 90),
        pod("young", "Succeeded", 5),
        pod("running", "Running", None),
        pod("kept", "Succeeded", 500, keep=True),
    ]
    assert select(pods, NOW, timedelta(hours=1)) == ["old-failed", "old-ok"]
