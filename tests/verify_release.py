#!/usr/bin/env python3
"""Validate both packages on a macOS build host without mounting or launching them."""
import plistlib
import struct
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
mac = root / 'mac/dist'
win = root / 'win/dist'
dmg = mac / 'DeskBridge-1.6.3-arm64.dmg'
app = mac / 'DeskBridge.app'
exe = win / 'DeskBridgeWin-1.6.3.exe'
setup = win / 'DeskBridgeWin-Setup-1.6.3.exe'


def check_pe(path):
    data = path.read_bytes()
    def u32(offset):
        return struct.unpack_from('<I', data, offset)[0]
    def u16(offset):
        return struct.unpack_from('<H', data, offset)[0]
    pe = u32(60)
    assert data[pe:pe+4] == b'PE\0\0' and u16(pe+4) == 0x8664
    opt = pe+24
    assert u16(opt) == 0x20b and u16(opt+68) == 2
    sections = opt + u16(pe+20)
    def offset(rva):
        for i in range(u16(pe+6)):
            section = sections+i*40
            virtual = u32(section+12)
            if virtual <= rva < virtual+u32(section+16):
                return u32(section+20)+rva-virtual
        raise ValueError("Missing section")
    base = offset(u32(opt+128))
    def child(table, key):
        pos = base+table
        for j in range(u16(pos+12)+u16(pos+14)):
            entry = pos+16+j*8
            if u32(entry) == key:
                return u32(entry+4) & 0x7fffffff
        raise ValueError("Missing resource")
    child(0,3)
    child(0,14)
    entry = base+child(child(child(0,16),1),0x409)
    start = offset(u32(entry))
    version = data[start:start+u32(entry+4)]
    assert version[6:36].decode("utf-16le").rstrip('\0') == "VS_VERSION_INFO"
    assert struct.unpack_from('<6I', version,40) == (0xFEEF04BD,0x10000,0x10006,196608,0x10006,196608)
    assert '1.6.3'.encode('utf-16le') in version
    print('PASS Windows GUI x64, icons and product version 1.6.3', path.name)
    return data


payload = check_pe(exe)
installer = check_pe(setup)
assert payload in installer and payload == (win/'DeskBridgeWin.exe').read_bytes()
assert payload == (root/'win-go/installer/payload/DeskBridgeWin.exe').read_bytes()
print('PASS the installer embeds the exact portable executable')
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info['CFBundleShortVersionString'] == '1.6.3' and info['CFBundleVersion'] == '163'
binary = app/'Contents/MacOS/DeskBridge'
assert subprocess.check_output(['lipo', '-archs', binary]).strip() == b'arm64'
assert info['LSMinimumSystemVersion'] == '14.0'
print('PASS Mac arm64, version 1.6.3 build 163, minimum OS 14.0')
subprocess.run(['codesign','--verify','--strict','--deep',app],check=True)
subprocess.run(['hdiutil','verify',dmg],check=True,stdout=subprocess.DEVNULL)
with tempfile.TemporaryDirectory() as directory:
    image = Path(directory)/'verify.cdr'
    subprocess.run(['hdiutil','convert',dmg,'-format','UDTO','-o',image],check=True,stdout=subprocess.DEVNULL)
    raw = image.read_bytes()
    assert b'/Applications' in raw
    for f in app.rglob('*'):
        if f.is_file():
            assert f.read_bytes() in raw, f
print('PASS ad-hoc signature, DMG checksum, application contents and Applications link')
