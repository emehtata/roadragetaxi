import subprocess
import sys
from datetime import datetime, timedelta
from types import SimpleNamespace

from theroadragetrip.shopper_crowds import MAX_PER_STORE, MAX_SHOPPERS, ShopperCrowds, cart_for


class Pedestrians:
    def __init__(self, buildings):
        self.pedestrians = []
        self.buildings = buildings
        self.next_id = 0

    def spawn_pedestrian_at_door(self, x, y):
        self.next_id += 1
        return SimpleNamespace(x=x, y=y, resident_id=self.next_id, cart=False)

    spawn_pedestrian_at = spawn_pedestrian_at_door

    def add_pedestrian(self, pedestrian):
        self.pedestrians.append(pedestrian)
        return True


def store(x, shop="supermarket"):
    points = [(x, 0.0), (x + 20, 0.0), (x + 20, 20.0), (x, 20.0)]
    return SimpleNamespace(shop_type=shop, points_m=points, bbox=(x, 0.0, x + 20, 20.0), entrances=[(x + 10, 0.0)])


def parking(x):
    return SimpleNamespace(kind="parking", points_m=[(x, -40.0), (x + 20, -40.0), (x + 20, -20.0), (x, -20.0)])


NOON = datetime(2026, 11, 14, 12, 0)


def run(crowds, now, position, times=1):
    # Shoppers appear only once the sliced scan has finished (1 ms per update), however many updates that takes.
    for _ in range(100000):
        if crowds._job is None and crowds._scanned == crowds.revision:
            break
        crowds._scan()
    for step in range(times):
        crowds.update(now + timedelta(seconds=30 * step), position)


def test_shoppers_only_near_store_with_parking():
    pedestrians = Pedestrians([store(0.0), store(500.0), store(1000.0, "clothes")])
    crowds = ShopperCrowds(pedestrians, [parking(0.0), parking(1000.0)])
    run(crowds, NOON, (10.0, 0.0))
    assert len(pedestrians.pedestrians) == MAX_PER_STORE
    pedestrians.pedestrians.clear()
    run(crowds, NOON + timedelta(hours=1), (510.0, 0.0))
    run(crowds, NOON + timedelta(hours=2), (1010.0, 0.0))
    assert pedestrians.pedestrians == []


def test_shopper_caps_per_store_and_map_once_scan_done():
    stores = [store(x * 30.0) for x in range(40)]
    pedestrians = Pedestrians(stores)
    crowds = ShopperCrowds(pedestrians, [parking(x * 30.0) for x in range(40)])
    crowds.spawn_radius_m = 1e9
    run(crowds, NOON, (0.0, 0.0), times=5)
    assert len(pedestrians.pedestrians) == MAX_SHOPPERS
    for entry in crowds.stores:
        assert len(entry.shoppers) <= MAX_PER_STORE
    leaver = pedestrians.pedestrians[0]
    leaver.x += 1000.0  # walked away: removed and replaced
    run(crowds, NOON + timedelta(minutes=10), (0.0, 0.0))
    assert leaver not in pedestrians.pedestrians and len(pedestrians.pedestrians) == MAX_SHOPPERS


def test_cart_deterministic_per_id():
    values = [cart_for(i) for i in range(200)]
    assert 70 < sum(values) < 130
    other = subprocess.run([sys.executable, "-c", "from theroadragetrip.shopper_crowds import cart_for;"
                            "print(''.join('1' if cart_for(i) else '0' for i in range(200)))"],
                           capture_output=True, text=True, check=True).stdout.strip()
    assert other == "".join("1" if v else "0" for v in values)
    from theroadragetrip.protocol import _pedestrian_to_dict
    assert "cart" not in _pedestrian_to_dict(SimpleNamespace(
        resident_id=1, x=0, y=0, heading=0, radius_m=0.4, color=(1, 1, 1), state="", animation_state="",
        animation_time=0, curse_timer=0, curse_text="", mood="", is_cyclist=False, cart=False))


def test_no_shoppers_at_night():
    pedestrians = Pedestrians([store(0.0)])
    crowds = ShopperCrowds(pedestrians, [parking(0.0)])
    run(crowds, datetime(2026, 11, 14, 23, 0), (10.0, 0.0))
    run(crowds, datetime(2026, 11, 15, 6, 59), (10.0, 0.0))
    assert pedestrians.pedestrians == []


def test_merge_rescan_within_tick_budget():
    import gc
    import time

    from theroadragetrip.shopper_crowds import PARKING_RANGE_M, _distance_to_polygon

    def tile(n):
        return [store(x * 60.0, "supermarket" if x % 2 else "clothes") for x in range(n * 200, n * 200 + 200)], \
            [parking(x * 60.0) for x in range(n * 200, n * 200 + 200)] \
            + [SimpleNamespace(kind="parking", points_m=[(x, 999.0), (x + 9, 999.0), (x + 9, 1009.0)])
               for x in range(n * 200, n * 200 + 1000)]

    gc.collect()
    gc.disable()  # a collector pause is not the scan

    def attempt():
        buildings, sceneries = tile(0)
        crowds = ShopperCrowds(Pedestrians(buildings), sceneries)
        crowds.spawn_radius_m = 1e9

        def settle(start):
            before, worst, step, shoppers = crowds.stores, [], 0, len(crowds.pedestrians.pedestrians)
            while crowds.stores == before and step < 2000:
                t = time.thread_time()
                crowds.update(start + timedelta(seconds=30 * step), (1e9, 0.0))
                worst, step = worst + [time.thread_time() - t], step + 1
                assert crowds.stores != before or len(crowds.pedestrians.pedestrians) == shoppers  # no shoppers mid-scan
            return worst

        first = settle(NOON)
        more_b, more_s = tile(1)
        buildings.extend(more_b)
        crowds.map_changed(sceneries + more_s)
        return crowds, buildings, first + settle(NOON + timedelta(hours=1))

    # No update over 4 ms. A busy machine adds the odd 5 ms of CPU time to one update, so two such
    # outliers are tolerated; the old single-call scan was seconds.
    crowds, buildings, times = attempt()
    assert max(times) < 0.02 and sum(t > 0.004 for t in times) <= 2
    expected = []
    for b in buildings:
        if b.shop_type != "supermarket":
            continue
        point = ((b.bbox[0] + b.bbox[2]) / 2, (b.bbox[1] + b.bbox[3]) / 2)
        lots = [s.points_m for s in crowds.sceneries
                if min(_distance_to_polygon(p, s.points_m) for p in (point, *b.points_m)) <= PARKING_RANGE_M]
        if lots:
            expected.append(point)
    gc.enable()
    assert [s.point for s in crowds.stores] == expected and len(expected) > 150
