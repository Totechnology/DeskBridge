package main

import "testing"

func TestPhysicalModifiers(t *testing.T) {
	var k heldKeys
	for _, v := range [][4]uint32{
		{0x10, 0x2a, 0, 225}, {0x10, 0x36, 0, 229}, {0x11, 0, 0, 224}, {0x11, 0, 1, 228}, {0x12, 0, 0, 226}, {0x12, 0, 1, 230}, {0x5b, 0, 0, 227}, {0x5c, 0, 0, 231},
	} {
		if physicalHID(v[0], v[1], v[2]) != uint16(v[3]) {
			t.Fatal(v)
		}
	}
	for i, v := range []uint32{0xa2, 0xa0, 0xa4, 0x5b, 0xa3, 0xa1, 0xa5, 0x5c} {
		if physicalHID(v, 0, 0) != uint16(i+224) {
			t.Fatal(v)
		}
	}
	if k.change(226, true) != 4 || k.change(225, true) != 6 || k.change(229, true) != 6 || k.change(225, false) != 6 || k.change(6, true) != 6 || k.change(6, false) != 6 {
		t.Fatal("Alt+Shift+C")
	}
	if k.change(224, true)&5 != 5 {
		t.Fatal("physical recovery shortcut")
	}
	var count int
	k.release(func(h uint16, down bool, m byte) {
		count++
		if down || m != k.mods() {
			t.Fatal("bad release")
		}
	})
	if count != 3 || k.mods() != 0 {
		t.Fatal("stuck keys")
	}
	for i := uint32(0); i < 12; i++ {
		if physicalHID(112+i, 0, 0) != uint16(58+i) {
			t.Fatal(i)
		}
	}
}
func TestMappingSwap(t *testing.T) {
	if validMapping([]int{1, 1, 3, 0}) || validMapping([]int{1, 2, 3, 5}) || !validMapping([]int{0, 1, 3, 2}) {
		t.Fatal("mapping validation")
	}
	if assignMapping(defaultMapping, 0, 3) != [4]byte{3, 1, 0, 2} {
		t.Fatal("swap")
	}
}
