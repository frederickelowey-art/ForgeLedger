"""Item icons (owner's ask, 1.56.0: the Grind spots tab's item columns), from Blizzard's item media for Forever.

Blizzard serves 56 px JPGs, which tkinter can't open, so Windows' own GDI+ (ctypes, nothing to install) turns each
into small PNGs once: icons/<file id>_<size>.png in the data folder. icons.json remembers per item its icon's file id
and, for gear, how it binds ("ON_EQUIP" / "ON_ACQUIRE"; Blizzard's API lacks some Forever items: None).
"""

from __future__ import annotations

import ctypes
import os
import threading
import time

from . import store

FILE = "icons.json"
SIZES = (36, 22)            # column headers, table rows
RETRY = 7 * 86400           # look again for an item without an icon after a week
_lock = threading.Lock()


def folder():
    p = store.data_dir() / "icons"
    p.mkdir(parents=True, exist_ok=True)
    return p


def load() -> dict:
    return store._load(FILE, {})


def path(file_id, size: int):
    return folder() / f"{int(file_id)}_{size}.png"


# icons that aren't an item's: raw gold, the combined gear columns, the kinds of source (file ids)
FIXED = {"coin": 133784, "boe": 135274, "bop": 132738, "mob": 133729, "vein": 134708, "herb": 134190,
         "chest": 134344, "fish": 133910, "skin": 135637, "item": 134431}


def due(item_id, known: dict, now: float | None = None) -> bool:
    hit = known.get(str(item_id))
    if not hit:
        return True
    if hit.get("icon"):
        return False
    return (now or time.time()) - hit.get("t", 0) > RETRY


def fetch(bz, items: dict[int, bool], on_batch=None) -> int:
    """Look up and convert the icons of {item id: is it gear}. -> how many were found. on_batch() after every few."""
    found = 0
    with _lock:
        known = load()
        for fid in FIXED.values():
            if not all(path(fid, s).exists() for s in SIZES):
                _download(bz, f"https://render.worldofwarcraft.com/forever-{bz.region}/icons/56/{fid}.jpg", fid)
        todo = [(i, gear) for i, gear in items.items() if due(i, known)]
        for n, (iid, gear) in enumerate(todo, 1):
            media = bz.get(f"/data/wow/media/item/{iid}", bz.static) or {}
            asset = next((a for a in media.get("assets") or [] if a.get("key") == "icon"), None)
            entry = {"icon": None, "t": int(time.time())}
            if asset and asset.get("value"):
                fid = asset.get("file_data_id") or os.path.basename(asset["value"]).split(".")[0]
                if str(fid).isdigit() and (all(path(fid, s).exists() for s in SIZES)
                                           or _download(bz, asset["value"], int(fid))):
                    entry["icon"] = int(fid)
                    found += 1
            if gear:
                it = bz.get(f"/data/wow/item/{iid}", bz.static) or {}
                entry["bind"] = ((it.get("preview_item") or {}).get("binding") or {}).get("type")
            known[str(iid)] = entry
            if n % 8 == 0 or n == len(todo):
                store._save(FILE, known)
                if on_batch:
                    on_batch()
    return found


def _download(bz, url: str, fid: int) -> bool:
    if not url.startswith("https://render.worldofwarcraft.com/"):
        return False
    status, body = bz._open(url, {}, None)
    if status != 200 or not body:
        return False
    src = folder() / f"{fid}.jpg"
    try:
        src.write_bytes(body)
        return all(convert(src, path(fid, s), s) for s in SIZES)
    finally:
        try:
            src.unlink()
        except OSError:
            pass


# ------------------------------------------------------------------ GDI+
class _GUID(ctypes.Structure):
    _fields_ = [("a", ctypes.c_uint32), ("b", ctypes.c_uint16), ("c", ctypes.c_uint16), ("d", ctypes.c_ubyte * 8)]


class _Startup(ctypes.Structure):
    _fields_ = [("version", ctypes.c_uint32), ("callback", ctypes.c_void_p),
                ("no_thread", ctypes.c_int), ("no_codecs", ctypes.c_int)]


_PNG = _GUID(0x557CF406, 0x1A04, 0x11D3, (ctypes.c_ubyte * 8)(0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E))
_gdip = None


def _gdi():
    global _gdip
    if _gdip is None:
        lib = ctypes.WinDLL("gdiplus")
        token = ctypes.c_size_t()
        if lib.GdiplusStartup(ctypes.byref(token), ctypes.byref(_Startup(1, None, 0, 0)), None):
            raise OSError("GDI+ didn't start")
        _gdip = lib
    return _gdip


def convert(src, dst, size: int) -> bool:
    """An icon JPG -> a size x size PNG, its dark rim cut off (as addons do). False if Windows can't read it."""
    g = _gdi()
    V = ctypes.c_void_p
    img, bmp, gr = V(), V(), V()
    if g.GdipLoadImageFromFile(ctypes.c_wchar_p(str(src)), ctypes.byref(img)):
        return False
    try:
        w, h = ctypes.c_uint(), ctypes.c_uint()
        g.GdipGetImageWidth(img, ctypes.byref(w))
        g.GdipGetImageHeight(img, ctypes.byref(h))
        if g.GdipCreateBitmapFromScan0(size, size, 0, 0x26200A, None, ctypes.byref(bmp)):
            return False
        try:
            g.GdipGetImageGraphicsContext(bmp, ctypes.byref(gr))
            g.GdipSetInterpolationMode(gr, 7)
            g.GdipSetPixelOffsetMode(gr, 4)
            cut = round(w.value * 0.07)
            bad = g.GdipDrawImageRectRectI(gr, img, 0, 0, size, size, cut, cut, w.value - 2 * cut, h.value - 2 * cut,
                                           2, None, None, None)
            g.GdipDeleteGraphics(gr)
            return not bad and not g.GdipSaveImageToFile(bmp, ctypes.c_wchar_p(str(dst)), ctypes.byref(_PNG), None)
        finally:
            g.GdipDisposeImage(bmp)
    finally:
        g.GdipDisposeImage(img)
