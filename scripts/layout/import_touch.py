#!/usr/bin/env python3
"""Merge only DmGamepad touch settings between two explicitly staged plist copies."""
import argparse
import math
import os
from pathlib import Path
import plistlib
import re
import secrets
import stat
from xml.parsers.expat import ExpatError


class Invalid(ValueError):
    pass


class UniqueKeys(dict):
    def __setitem__(self, key, value):
        if key in self:
            raise Invalid("Повторяющийся ключ в plist.")
        super().__setitem__(key, value)


def integer(value, allowed):
    return type(value) in (int, float) and value in allowed


# NSStringFromCGPoint as read by DmGamepad.m. Only finite coordinates in [0, 1].
NUMBER = r'([+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?)'
POINT = re.compile(r'\{\s*' + NUMBER + r',\s*' + NUMBER + r'\}', re.ASCII)


def position(value):
    match = isinstance(value, str) and POINT.fullmatch(value)
    return bool(match) and all(0 <= v <= 1 and math.isfinite(v) for v in map(float, match.groups()))


FIELDS = {
    'DmPadLayout': lambda v: integer(v, (0, 1, 2)),  # legacy 0/1 and Tap
    'DmPadSwapFace': lambda v: type(v) is bool or integer(v, (0, 1)),
    'DmPadShow': lambda v: isinstance(v, list) and len(v) == 4 and all(integer(i, (0, 1)) for i in v),
    'DmPadScale': lambda v: integer(v, (80, 100, 120)),
    'DmPadOpacity': lambda v: integer(v, (25, 50, 75, 100)),
    'DmMenuPosition': position,
}


def read_copy(folder, name):
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(name, flags, dir_fd=folder), 'rb') as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise Invalid('Нужны отдельные обычные копии plist.')
        data = f.read()
    obj = plistlib.loads(data, dict_type=UniqueKeys)
    if not isinstance(obj, dict):
        raise Invalid("В корне plist нужен словарь.")
    for key, check in FIELDS.items():
        if key in obj and not check(obj[key]):
            raise Invalid("Недопустимое значение " + key)
    return obj, plistlib.FMT_BINARY if data.startswith(b'bplist00') else plistlib.FMT_XML


def write_new(folder, name, data):
    tmp = '.touch-' + secrets.token_hex(16) + '.plist'
    fd = os.open(tmp, os.O_CREAT | os.O_WRONLY | os.O_EXCL, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, 'wb') as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        # Publish only a complete file, and never replace an existing path.
        os.link(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
    finally:
        os.unlink(tmp, dir_fd=folder)


def merge(copies, source, game, output, fill_missing=False):
    for name in (source, game, output):
        if Path(name).name != name or Path(name).suffix.lower() != '.plist':
            raise Invalid('Укажите имена копий .plist без путей.')
    if len({s.casefold() for s in (source, game, output)}) != 3:
        raise Invalid('Нужны три разных имени.')
    path = Path(copies).absolute()
    if any(p.casefold() in ('library', 'preferences', 'containers', 'byhost', '..') for p in path.parts):
        raise Invalid('Не читайте рабочие настройки. Используйте отдельную папку с копиями.')
    if not path.is_dir() or path.resolve(strict=True) != path:
        raise Invalid('Нужна папка копий без символьных ссылок.')
    folder = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        src, _ = read_copy(folder, source)
        dst, fmt = read_copy(folder, game)
        touch = {k: src[k] for k in FIELDS if k in src}
        if not touch:
            raise Invalid('В источнике нет сенсорных настроек.')
        if fill_missing:
            touch = {k:v for k,v in touch.items() if k not in dst}
        result = {**dst, **touch}
        payload = plistlib.dumps(result, fmt=fmt, sort_keys=False)
        write_new(folder, output, payload)
        return len(touch)
    finally:
        os.close(folder)


def main():
    parser = argparse.ArgumentParser(description='Импорт сенсорных настроек из копии plist в новую копию игры. Исходные файлы сохраняются.')
    parser.add_argument('--copies', required=True, help='Отдельная папка с копиями')
    parser.add_argument('--fill-missing', action='store_true', help='Сохранить приоритет явно заданных полей игры')
    for key in ('source', 'game', 'output'):
        parser.add_argument(key, metavar=key+'.plist')
    args = parser.parse_args()
    try:
        count = merge(**vars(args))
    except FileExistsError:
        parser.error('Результат уже существует. Выберите новое имя.')
    except Invalid as error:
        parser.error(str(error))
    except (OSError, ValueError, TypeError, OverflowError, ExpatError, plistlib.InvalidFileException):
        parser.error('Не удалось прочитать копии plist или создать результат.')
    print('Перенесено сенсорных полей', count)


if __name__ == '__main__':
    main()
