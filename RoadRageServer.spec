# -*- mode: python ; coding: utf-8 -*-
from PyInstaller.utils.hooks import collect_submodules

hiddenimports = []
hiddenimports += collect_submodules('theroadragetrip')


a = Analysis(
    ['road_rage_server.py'],
    pathex=['src'],
    binaries=[],
    datas=[('sample_osm.json.gz', '.'), ('src/theroadragetrip/img', 'theroadragetrip/img'), ('src/theroadragetrip/sounds', 'theroadragetrip/sounds'), ('src/theroadragetrip/assets', 'theroadragetrip/assets')],
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [('X utf8', None, 'OPTION')],
    exclude_binaries=True,
    name='RoadRageServer',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    console=True,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=['src/theroadragetrip/assets/road_rage_trip_taxi.ico'],
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=True,
    upx_exclude=[],
    name='RoadRageServer',
)
