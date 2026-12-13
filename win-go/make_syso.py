#!/usr/bin/env python3
"""
Generates a valid Windows x86-64 COFF .rsrc object file (.syso) embedding an .ico file
(RT_ICON + RT_GROUP_ICON) so `GOOS=windows GOARCH=amd64 go build` automatically embeds
the custom application icon into the resulting Windows PE32+ .exe binary.
"""
import struct
import sys

def version_resource():
    def wide(value):
        return (value+'\0').encode('utf-16le')
    def aligned(value):
        return value + bytes(-len(value) % 4)
    def block(key, value=b'', children=(), text=False):
        head = struct.pack('<HHH', 0, len(value)//(2 if text else 1), int(text)) + wide(key)
        data = aligned(head) + value
        for child in children:
            data = aligned(data) + child
        return struct.pack('<H', len(data)) + data[2:]
    values = dict(FileDescription="DeskBridge Windows",ProductName="DeskBridge",
                  FileVersion="1.6.3.0",ProductVersion="1.6.3")
    strings = block('040904B0', children=[block(k,wide(v),text=True) for k,v in values.items()], text=True)
    translation = block('Translation', struct.pack('<HH',0x0409,1200))
    ver = (1 << 16) | 6
    fixed = struct.pack('<13I',0xFEEF04BD,0x10000,ver,3<<16,ver,3<<16,63,0,0x40004,1,0,0,0)
    return block('VS_VERSION_INFO',fixed,[block('StringFileInfo',children=[strings],text=True),
                                           block('VarFileInfo',children=[translation],text=True)])

def build_rsrc_syso(ico_path: str, out_syso: str):
    with open(ico_path, "rb") as f:
        ico = f.read()

    reserved, ico_type, count = struct.unpack_from("<HHH", ico, 0)
    if reserved != 0 or ico_type != 1 or count == 0:
        raise ValueError("Invalid ICO file")

    icons = []
    grp_data = bytearray(struct.pack("<HHH", 0, 1, count))
    for i in range(count):
        w, h, color_cnt, res, planes, bpp, size, offset = struct.unpack_from("<BBBBHHII", ico, 6 + i * 16)
        img_bytes = ico[offset:offset + size]
        icon_id = i + 1
        icons.append((icon_id, img_bytes))
        grp_data.extend(struct.pack("<BBBBHHIH", w, h, color_cnt, res, planes, bpp, size, icon_id))

    # RT_ICON, RT_GROUP_ICON and RT_VERSION each use language 0x0409.
    def dir_size(n): return 16 + n * 8

    off_root = 0
    off_type3 = off_root + dir_size(3)
    off_type14 = off_type3 + dir_size(count)
    off_type16 = off_type14 + dir_size(1)
    off_langs = off_type16 + dir_size(1)
    off_data_entries = off_langs + (count + 2) * dir_size(1)
    off_blobs_start = off_data_entries + (count + 2) * 16

    rsrc = bytearray()
    relocs = []  # (offset_in_rsrc_of_rva_field)

    def pack_dir_header(n_id_entries):
        return struct.pack("<IIHHHH", 0, 0, 0, 0, 0, n_id_entries)

    # Root dir
    rsrc.extend(pack_dir_header(3))
    rsrc.extend(struct.pack("<II", 3, 0x80000000 | off_type3))
    rsrc.extend(struct.pack("<II", 14, 0x80000000 | off_type14))

    rsrc.extend(struct.pack("<II", 16, 0x80000000 | off_type16))

    # Type 3 (RT_ICON) dir
    rsrc.extend(pack_dir_header(count))
    for idx, (icon_id, _) in enumerate(icons):
        lang_off = off_langs + idx * dir_size(1)
        rsrc.extend(struct.pack("<II", icon_id, 0x80000000 | lang_off))

    # Type 14 (RT_GROUP_ICON) dir
    rsrc.extend(pack_dir_header(1))
    grp_lang_off = off_langs + count * dir_size(1)
    rsrc.extend(struct.pack("<II", 1, 0x80000000 | grp_lang_off))

    rsrc.extend(pack_dir_header(1))
    rsrc.extend(struct.pack("<II", 1, 0x80000000 | (off_langs + (count+1) * dir_size(1))))

    # Language dirs
    for idx in range(count + 2):
        rsrc.extend(pack_dir_header(1))
        de_off = off_data_entries + idx * 16
        rsrc.extend(struct.pack("<II", 0x0409, de_off))

    # Prepare aligned blobs
    blobs = [b for _, b in icons] + [bytes(grp_data), version_resource()]
    blob_offsets = []
    cur = off_blobs_start
    blob_buf = bytearray()
    for b in blobs:
        blob_offsets.append(cur)
        blob_buf.extend(b)
        cur += len(b)
        pad = (-cur) & 3
        if pad:
            blob_buf.extend(b"\x00" * pad)
            cur += pad

    # Data entries (each RVA field needs IMAGE_REL_AMD64_ADDR32NB = 3 against .rsrc symbol 0)
    for idx, b in enumerate(blobs):
        relocs.append(len(rsrc))
        rsrc.extend(struct.pack("<IIII", blob_offsets[idx], len(b), 0, 0))

    rsrc.extend(blob_buf)

    # Build COFF object file (AMD64, 1 section ".rsrc", 1 symbol ".rsrc")
    coff_header_size = 20
    sec_header_size = 40
    ptr_raw_data = coff_header_size + sec_header_size
    ptr_relocs = ptr_raw_data + len(rsrc)
    ptr_symtab = ptr_relocs + len(relocs) * 10

    coff = bytearray()
    # IMAGE_FILE_HEADER: Machine=0x8664 (AMD64), NumberOfSections=1, TimeDateStamp=0,
    # PointerToSymbolTable, NumberOfSymbols=1, SizeOfOptionalHeader=0, Characteristics=0
    coff.extend(struct.pack("<HHIIIHH", 0x8664, 1, 0, ptr_symtab, 1, 0, 0))

    # IMAGE_SECTION_HEADER: ".rsrc\0\0\0"
    # Characteristics: IMAGE_SCN_CNT_INITIALIZED_DATA (0x40) | IMAGE_SCN_MEM_READ (0x40000000)
    coff.extend(struct.pack(
        "<8sIIIIIIHHI",
        b".rsrc\x00\x00\x00",
        0,                  # VirtualSize
        0,                  # VirtualAddress
        len(rsrc),          # SizeOfRawData
        ptr_raw_data,       # PointerToRawData
        ptr_relocs,         # PointerToRelocations
        0,                  # PointerToLinenumbers
        len(relocs),        # NumberOfRelocations
        0,                  # NumberOfLinenumbers
        0x40000040          # Characteristics
    ))

    coff.extend(rsrc)

    # Relocations (10 bytes each): VirtualAddress, SymbolTableIndex=0, Type=3 (IMAGE_REL_AMD64_ADDR32NB)
    for r_off in relocs:
        coff.extend(struct.pack("<IIH", r_off, 0, 3))

    # Symbol table (18 bytes): ".rsrc\0\0\0", Value=0, SectionNumber=1, Type=0, StorageClass=3 (STATIC), NumberOfAuxSymbols=0
    coff.extend(struct.pack("<8sIhHBB", b".rsrc\x00\x00\x00", 0, 1, 0, 3, 0))
    # String table (4 bytes size = 4)
    coff.extend(struct.pack("<I", 4))

    with open(out_syso, "wb") as f:
        f.write(coff)
    print(f"Wrote {out_syso} ({len(coff)} bytes, {count} icon sizes embedded)")

if __name__ == "__main__":
    build_rsrc_syso(sys.argv[1], sys.argv[2])
