from types import SimpleNamespace

from theroadragetrip import map_chunks, static_world
from theroadragetrip.osm.models import Building


def _rows(buildings):
    world = SimpleNamespace(ways=[], railways=[], waters=[], buildings=buildings, scenery_objects=[])
    return map_chunks.ChunkIndex(world, size=500.0).message("0_0")


def _box(x0, y0, x1, y1, **kw):
    return Building([(x0, y0), (x1, y0), (x1, y1), (x0, y1)], bbox=(x0, y0, x1, y1),
                    center_m=((x0 + x1) / 2, (y0 + y1) / 2), **kw)


def test_outline_with_parts_not_drawn():
    outline = _box(10, 10, 30, 30, building_type="apartments", height_m=12.0)
    part = _box(10, 10, 30, 20, height_m=30.0)
    rows = _rows([outline, part])
    assert rows["buildings"] == [[list(p) for p in part.points_m]]
    assert len(rows["building_styles"]) == 1 and rows["building_styles"][0][2] == 30.0
    assert outline.points_m  # collision keeps the outline


def test_outline_without_parts_kept():
    assert len(_rows([_box(10, 10, 30, 30, building_type="apartments")])["buildings"]) == 1


def test_part_colour_still_inherited():
    outline = _box(10, 10, 30, 30, building_type="yes", name="Test Valko Building")
    part = _box(10, 10, 30, 20, height_m=30.0)
    rows = _rows([outline, part])
    assert len(rows["buildings"]) == 1
    assert rows["building_styles"][0][4] == static_world.building_style(part)[4]
    assert part.colour_name == "Test Valko Building"


def test_outline_with_parts_keeps_shop_hours_and_yard_rows():
    shop = _box(10, 10, 30, 30, building_type="retail", opening_hours="Mo-Su 08:00-21:00", shop_type="supermarket")
    house = _box(100, 100, 114, 110, building_type="house")
    parts = [_box(10, 10, 30, 20, height_m=20.0), _box(100, 100, 107, 110, height_m=9.0)]
    rows = _rows([shop, house, *parts])
    assert len(rows["buildings"]) == 2 and shop.has_parts and house.has_parts  # only the parts are drawn
    assert [h[0] for h in rows["shop_hours"]] == [-1] and rows["shop_hours"][0][1] == ("Mo-Su 08:00-21:00",)
    assert len(rows["holiday_yards"]) == 1
