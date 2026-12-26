// SPDX-License-Identifier: GPL-3.0-or-later

// The checksum CRC-32 of ZIP and PNG files. It needs the remainders of all bytes, which are computed while the program
// compiles: '@' calls any function earlier, and the program has the result.

(
	crc32,
)

crc32 = (data : Bytes) -> Int {
	rest = arrays.fold(bytes.to_array(data), all_ones, (rest : Int, byte : Int) {
		math.bit_xor(math.shift_right(rest, 8), arrays.at(remainders, math.bit_and(math.bit_xor(rest, byte), 255)))
	})
	math.bit_xor(rest, all_ones)
}

all_ones = 4294967295

remainders = @remainders_of(256)

remainders_of = (count : Int) -> Array[Int] { arrays.map(arrays.range(0, count), (n : Int) { divided(n, 8) }) }

divided = (n : Int, steps : Int) -> Int {
	steps == 0 |> (#True()) { n } & (#False()) {
		half = math.shift_right(n, 1)
		divided(@if(math.bit_and(n, 1) == 1, math.bit_xor(half, 3988292384), half), steps - 1)
	}
}
