// SPDX-License-Identifier: GPL-3.0-or-later

// The checksum CRC-32 of ZIP and PNG files. It needs the remainders of all bytes, which are computed while the program
// compiles: '@' calls any function earlier, and the program has the result.

(
	crc32,
)

// crc32 returns the CRC-32 of 'data', as ZIP and PNG files have it.
crc32 = (data : Bytes) -> Int {
	last = arrays.fold(bytes.to_array(data), inverting_mask, (before, byte) {
		math.bit_xor(math.shift_right(before, 8), arrays.at(remainders, math.bit_and(math.bit_xor(before, byte), 255)))
	})
	math.bit_xor(last, inverting_mask)
}

// inverting_mask inverts the remainder before and after the data.
inverting_mask = 4294967295

// polynomial is the polynomial of CRC-32, with its bits reversed.
polynomial = 3988292384

// remainders holds the remainder of every byte, computed while the program compiles.
remainders = @remainders_of(256)

remainders_of = (count : Int) -> Array[Int] { arrays.init(count, (byte) { remainder(byte, 8) }) }

// remainder returns what is left of 'value' after dividing 'bits' of its bits away by the polynomial.
remainder = (value : Int, bits : Int) -> Int {
	@if(bits == 0, value, {
		half = math.shift_right(value, 1)
		remainder(@if(math.bit_and(value, 1) == 1, math.bit_xor(half, polynomial), half), bits - 1)
	})
}
