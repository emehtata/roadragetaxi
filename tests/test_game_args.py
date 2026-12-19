def test_unwritable_log_file_falls_back_to_console(tmp_path):
    from theroadragetrip.game_args import configure_logging
    configure_logging(log_file=str(tmp_path / "missing-dir" / "server.log"))  # must not raise


def test_bisect_switches_default_off_and_turn_on(monkeypatch):
    import sys
    from theroadragetrip.config import load_config
    from theroadragetrip.game_args import parse_args

    config = load_config()
    monkeypatch.setattr(sys, "argv", ["x"])
    assert not parse_args(config).bisect_trains
    monkeypatch.setattr(sys, "argv", ["x", "--bisect-trains", "--bisect-npc-vehicles"])
    args = parse_args(config)
    assert args.bisect_trains and args.bisect_npc_vehicles and not args.bisect_protests
