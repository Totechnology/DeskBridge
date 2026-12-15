package main

// USB HID order: Ctrl, Shift, Alt, GUI. The Mac applies the permutation
// exactly once and uses its inverse for the opposite direction.
var defaultMapping = [4]byte{0, 1, 3, 2}

func validMapping(m []int) bool {
	if len(m) != 4 {
		return false
	}
	mask := 0
	for _, v := range m {
		if v < 0 || v > 3 {
			return false
		}
		mask |= 1 << v
	}
	return mask == 15
}
func assignMapping(m [4]byte, src int, dst byte) [4]byte {
	for j, v := range m {
		if v == dst {
			m[src], m[j] = m[j], m[src]
			break
		}
	}
	return m
}
func physicalHID(vk, scan, flags uint32) uint16 {
	switch vk {
	case 0x10:
		vk = 0xa0
		if scan == 0x36 {
			vk++
		}
	case 0x11:
		vk = 0xa2 + (flags & 1)
	case 0x12:
		vk = 0xa4 + (flags & 1)
	}
	return vkToHID[vk]
}

type heldKeys [256]bool

func (k *heldKeys) mods() byte {
	var m byte
	for i := 0; i < 8; i++ {
		if k[224+i] {
			m |= 1 << (i % 4)
		}
	}
	return m
}
func (k *heldKeys) change(h uint16, down bool) byte {
	if h < 256 {
		k[h] = down
	}
	return k.mods()
}
func (k *heldKeys) release(send func(uint16, bool, byte)) {
	for i, held := range k {
		if held {
			h := uint16(i)
			send(h, false, k.change(h, false))
		}
	}
}
