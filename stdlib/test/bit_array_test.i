(
	i/fail
	testlib = (test) = i/test
	i/core
	bit_array = i/bit_array
	result = i/result
	list = i/list
	string = i/string
	order = (Less, Equal, Greater) = i/order
)

// The error of `bit_array.slice` for these arguments.
slice_error = (from, at, take) {
	Error(
		bit_array.BitArrayError(
			operation = "slice",
			input = core.inspect((from, at, take)),
			reason = bit_array.Bounds(),
		),
	)
}

// The error of `bit_array.to_string` for these bits.
to_string_error = (bits, reason) {
	Error(
		bit_array.BitArrayError(
			operation = "to_string",
			input = core.inspect(bits),
			reason = reason,
		),
	)
}

test("bit_size_empty_test", () {
	assert(bit_array.bit_size(<<>>) == 0)
	()
})

test("bit_size_one_byte_test", () {
	assert(bit_array.bit_size(<<0>>) == 8)
	()
})

test("bit_size_32_bits_test", () {
	assert(bit_array.bit_size(<<-1:u(32)>>) == 32)
	()
})

test("bit_size_one_bit_test", () {
	assert(bit_array.bit_size(<<0:u1>>) == 1)
	()
})

test("bit_size_three_bits_test", () {
	assert(bit_array.bit_size(<<7:u3>>) == 3)
	()
})

test("bit_size_190_bits_test", () {
	assert(bit_array.bit_size(<<-1:u190>>) == 190)
	()
})

test("byte_size_empty_test", () {
	assert(bit_array.byte_size(<<>>) == 0)
	()
})

test("byte_size_five_bytes_test", () {
	assert(bit_array.byte_size(<<0, 1, 2, 3, 4>>) == 5)
	()
})

test("byte_size_unaligned_test", () {
	assert(bit_array.byte_size(<<1, 2, 3:u6>>) == 3)
	()
})

test("pad_to_bytes_empty_test", () {
	assert(bit_array.pad_to_bytes(<<>>) == <<>>)
	()
})

test("pad_to_bytes_one_byte_test", () {
	assert(bit_array.pad_to_bytes(<<0xAB>>) == <<0xAB>>)
	()
})

test("pad_to_bytes_two_bytes_test", () {
	assert(bit_array.pad_to_bytes(<<0xAB, 0x12>>) == <<0xAB, 0x12>>)
	()
})

test("pad_to_bytes_one_bit_test", () {
	assert(bit_array.pad_to_bytes(<<1:u1>>) == <<0x80>>)
	()
})

test("pad_to_bytes_seven_bits_test", () {
	assert(bit_array.pad_to_bytes(<<-1:u7>>) == <<0xFE>>)
	()
})

test("pad_to_bytes_unaligned_test", () {
	assert(bit_array.pad_to_bytes(<<0xAB, 0x12, 3:u3>>) == <<0xAB, 0x12, 0x60>>)
	()
})

test("pad_to_bytes_slice_test", () {
	<<a:bits(12), _:u4>> = <<0xAB, 0xFF>>
	assert(bit_array.pad_to_bytes(a) == <<0xAB, 0xF0>>)
	()
})

// https://github.com/gleam-lang/stdlib/issues/934
test("pad_to_bytes_crash_test", () {
	<<_:u3, rest:bits>> = <<0xAB, 0xB0>>
	assert(bit_array.pad_to_bytes(rest) == <<93, 128>>)
	()
})

test("not_equal_test", () {
	assert(bit_array.from_string("test") != bit_array.from_string("asdf"))
	()
})

test("append_strings_test", () {
	assert(
		bit_array.append(
			bit_array.from_string("Test"),
			bit_array.from_string(" Me"),
		) ==
			bit_array.from_string("Test Me"),
	)
	()
})

test("append_empty_test", () {
	assert(bit_array.append(<<1, 2>>, <<>>) == <<1, 2>>)
	()
})

test("append_bytes_test", () {
	assert(bit_array.append(<<1, 2>>, <<3, 4>>) == <<1, 2, 3, 4>>)
	()
})

test("append_unaligned_test", () {
	assert(bit_array.append(<<1, 2:u4>>, <<3>>) == <<1, 2:u4, 3>>)
	()
})

test("concat_single_test", () {
	assert(bit_array.concat([<<1, 2>>]) == <<1, 2>>)
	()
})

test("concat_multiple_test", () {
	assert(bit_array.concat([<<1, 2>>, <<3>>, <<4>>]) == <<1, 2, 3, 4>>)
	()
})

test("concat_unaligned_test", () {
	assert(
		bit_array.concat([<<-1:u(32)>>, <<0:u1>>, <<0:u(0)>>]) ==
			<<255, 255, 255, 255, 0:u1>>,
	)
	()
})

test("concat_complex_test", () {
	assert(
		bit_array.concat([<<-20:u6, 2>>, <<3:u4>>, <<7:u3>>, <<-1:u(64)>>]) ==
			<<176, 8, 255, 255, 255, 255, 255, 255, 255, 255, 31:u5>>,
	)
	()
})

test("concat_unaligned_2_test", () {
	assert(bit_array.concat([<<1, 2:u4>>, <<3>>]) == <<1, 2:u4, 3>>)
	()
})

test("concat_unaligned_3_test", () {
	assert(
		bit_array.concat([<<-1:u(32)>>, <<0:u1>>, <<0:u(0)>>]) ==
			<<255, 255, 255, 255, 0:u1>>,
	)
	()
})

test("concat_empty_list_test", () {
	assert(bit_array.concat([]) == <<>>)
	assert(bit_array.concat([<<>>, <<>>]) == <<>>)
	()
})

test("concat_bits_test", () {
	assert(bit_array.concat([<<1:u1>>, <<2:u2>>, <<255>>]) == <<223, 7:u3>>)
	assert(
		bit_array.concat([<<5:u3>>, <<5:u3>>, <<5:u3>>]) ==
			<<5:u3, 5:u3, 5:u3>>,
	)
	assert(
		bit_array.bit_size(bit_array.concat([<<0:u5>>, <<0:u5>>, <<0:u5>>])) ==
			15,
	)
	()
})

test("concat_slices_test", () {
	<<170, 85, 255>> |>
		(<<_:u3, middle:bits(13), rest:bits>>) {
			assert(
				bit_array.concat([middle, rest, middle]) ==
					<<middle:bits, rest:bits, middle:bits>>,
			)
			()
		}
		& (_) { panic("no match") }
})

test("concat_long_list_test", () {
	parts = list.repeat(<<1:u1>>, 10_000)
	assert(
		bit_array.bit_size(bit_array.concat(parts)) == 10_000,
	)
	assert(
		bit_array.concat(list.repeat(<<255>>, 3)) == <<255, 255, 255>>,
	)
	()
})

test("concat_complex_2_test", () {
	assert(
		bit_array.concat([<<-20:u6, 2>>, <<3:u4>>, <<7:u3>>, <<-1:u(64)>>]) ==
			<<176, 8, 255, 255, 255, 255, 255, 255, 255, 255, 31:u5>>,
	)
	()
})

test("slice_full_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"hello":utf8>>, 0, 5) }) ==
			Ok(<<"hello":utf8>>),
	)
	()
})

test("slice_empty_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"hello":utf8>>, 0, 0) }) ==
			Ok(<<"":utf8>>),
	)
	()
})

test("slice_middle_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"hello":utf8>>, 2, 2) }) ==
			Ok(<<"ll":utf8>>),
	)
	()
})

test("slice_negative_length_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"hello":utf8>>, 5, -2) }) ==
			Ok(<<"lo":utf8>>),
	)
	()
})

test("slice_empty_string_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"":utf8>>, 0, 0) }) ==
			Ok(<<"":utf8>>),
	)
	()
})

test("slice_out_of_bounds_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"hello":utf8>>, 6, 0) }) ==
			slice_error(<<"hello":utf8>>, 6, 0),
	)
	()
})

test("slice_invalid_negative_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<"hello":utf8>>, 1, -2) }) ==
			slice_error(<<"hello":utf8>>, 1, -2),
	)
	()
})

test("slice_negative_start_test", () {
	assert(
		{
			e4_call_arg_0 = bit_array.from_string("hello")
			e4_call_arg_1 = -1
			e4_call_arg_2 = 1
			fail.catch(() {
				bit_array.slice(e4_call_arg_0, e4_call_arg_1, e4_call_arg_2)
			})
		} ==
			slice_error(<<"hello":utf8>>, -1, 1),
	)
	()
})

test("slice_length_too_long_test", () {
	assert(
		{
			e4_call_arg_0 = bit_array.from_string("hello")
			e4_call_arg_1 = 1
			e4_call_arg_2 = 6
			fail.catch(() {
				bit_array.slice(e4_call_arg_0, e4_call_arg_1, e4_call_arg_2)
			})
		} ==
			slice_error(<<"hello":utf8>>, 1, 6),
	)
	()
})

test("slice_chained_test", () {
	assert(
		{
			fail.catch(() {
				bit_array.from_string("ab") |> bit_array.slice(1, 1)
			})
				|> result.then((b) {
					fail.catch(() { b |> bit_array.slice(0, 1) })
				})
		} ==
			Ok(<<"b":utf8>>),
	)
	()
})

test("slice_unaligned_error_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<0, 1, 2:u7>>, 0, 3) }) ==
			slice_error(<<0, 1, 2:u7>>, 0, 3),
	)
	()
})

test("slice_large_error_test", () {
	assert(
		fail.catch(() {
			bit_array.slice(
				<<0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15>>,
				8,
				12,
			)
		}) ==
			slice_error(
				<<0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15>>,
				8,
				12,
			),
	)
	()
})

test("to_string_empty_test", () {
	assert(fail.catch(() { bit_array.to_string(<<>>) }) == Ok(""))
	()
})

test("to_string_empty_utf8_test", () {
	assert(fail.catch(() { bit_array.to_string(<<"":utf8>>) }) == Ok(""))
	()
})

test("to_string_hello_test", () {
	assert(
		fail.catch(() { bit_array.to_string(<<"Hello":utf8>>) }) == Ok("Hello"),
	)
	()
})

test("to_string_unicode_test", () {
	assert(fail.catch(() { bit_array.to_string(<<"ø":utf8>>) }) == Ok("ø"))
	()
})

test("to_string_invalid_test", () {
	assert(
		fail.catch(() { bit_array.to_string(<<255>>) }) ==
			to_string_error(<<255>>, bit_array.InvalidUtf8(offset = 0)),
	)
	()
})

test("to_string_unaligned_error_test", () {
	assert(
		fail.catch(() { bit_array.to_string(<<"ø":utf8, 2:u4>>) }) ==
			to_string_error(<<"ø":utf8, 2:u4>>, bit_array.Unaligned()),
	)
	()
})

test("to_string_offset_test", () {
	<<_:u3, x:bits>> = <<0:u3, "ø":utf8>>
	assert(fail.catch(() { bit_array.to_string(x) }) == Ok("ø"))
	()
})

test("is_utf8_empty_test", () {
	assert(bit_array.is_utf8(<<>>))
	()
})

test("is_utf8_empty_string_test", () {
	assert(bit_array.is_utf8(<<"":utf8>>))
	()
})

test("is_utf8_hello_test", () {
	assert(bit_array.is_utf8(<<"Hello":utf8>>))
	()
})

test("is_utf8_unicode_test", () {
	assert(bit_array.is_utf8(<<"ø":utf8>>))
	()
})

test("is_utf8_invalid_test", () {
	assert(
		core.not(bit_array.is_utf8(<<255>>)),
	)
	()
})

test("base64_encode_padded_test", () {
	assert(
		bit_array.base64_encode(<<255, 127, 254, 252>>, True()) == "/3/+/A==",
	)
	()
})

test("base64_encode_padded_5_bytes_test", () {
	assert(
		bit_array.base64_encode(<<255, 127, 254, 252, 100>>, True()) ==
			"/3/+/GQ=",
	)
	()
})

test("base64_encode_unpadded_test", () {
	assert(bit_array.base64_encode(<<255, 127, 254, 252>>, False()) == "/3/+/A")
	()
})

test("base64_encode_zeros_test", () {
	assert(bit_array.base64_encode(<<0, 0, 0>>, True()) == "AAAA")
	()
})

test("base64_encode_empty_test", () {
	assert(bit_array.base64_encode(<<>>, True()) == "")
	()
})

test("base64_encode_large_test", () {
	assert(
		{
			string.repeat("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", 1024 * 32)
				|> bit_array.from_string
				|> bit_array.base64_encode(True())
		} ==
			string.repeat(
				"QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFB",
				1024 * 32,
			),
	)
	()
})

test("base64_encode_unaligned_test", () {
	assert(bit_array.base64_encode(<<-1:u7>>, True()) == "/g==")
	()
})

test("base64_encode_unaligned_2_test", () {
	assert(bit_array.base64_encode(<<0xFA, 5:u3>>, True()) == "+qA=")
	()
})

test("base64_encode_unaligned_3_test", () {
	assert(
		bit_array.base64_encode(<<0xFA, 0xBC, 0x6D, 1:u1>>, True()) ==
			"+rxtgA==",
	)
	()
})

test("base64_decode_padded_test", () {
	assert(
		fail.catch(() { bit_array.base64_decode("/3/+/A==") }) ==
			Ok(<<255, 127, 254, 252>>),
	)
	()
})

test("base64_decode_unpadded_test", () {
	assert(
		fail.catch(() { bit_array.base64_decode("/3/+/A") }) ==
			Ok(<<255, 127, 254, 252>>),
	)
	()
})

test("base64_decode_zeros_test", () {
	assert(
		fail.catch(() { bit_array.base64_decode("AAAA") }) == Ok(<<0, 0, 0>>),
	)
	()
})

test("base64_decode_empty_test", () {
	assert(fail.catch(() { bit_array.base64_decode("") }) == Ok(<<>>))
	()
})

test("base64_decode_invalid_test", () {
	assert(
		fail.catch(() { bit_array.base64_decode(")!") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = ")!",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	()
})

test("base64_decode_invalid_padding_test", () {
	assert(
		fail.catch(() { bit_array.base64_decode("=AAA") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "=AAA",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	()
})

test("base64_url_encode_padded_test", () {
	assert(
		bit_array.base64_url_encode(<<255, 127, 254, 252>>, True()) ==
			"_3_-_A==",
	)
	()
})

test("base64_url_encode_unpadded_test", () {
	assert(
		bit_array.base64_url_encode(<<255, 127, 254, 252>>, False()) ==
			"_3_-_A",
	)
	()
})

test("base64_url_encode_zeros_test", () {
	assert(bit_array.base64_url_encode(<<0, 0, 0>>, True()) == "AAAA")
	()
})

test("base64_url_encode_empty_test", () {
	assert(bit_array.base64_url_encode(<<>>, True()) == "")
	()
})

test("base64_url_decode_padded_test", () {
	assert(
		fail.catch(() { bit_array.base64_url_decode("_3_-_A==") }) ==
			Ok(<<255, 127, 254, 252>>),
	)
	()
})

test("base64_url_decode_unpadded_test", () {
	assert(
		fail.catch(() { bit_array.base64_url_decode("_3_-_A") }) ==
			Ok(<<255, 127, 254, 252>>),
	)
	()
})

test("base64_url_decode_zeros_test", () {
	assert(
		fail.catch(() { bit_array.base64_url_decode("AAAA") }) ==
			Ok(<<0, 0, 0>>),
	)
	()
})

test("base64_url_decode_empty_test", () {
	assert(fail.catch(() { bit_array.base64_url_decode("") }) == Ok(<<>>))
	()
})

test("base64_url_decode_invalid_test", () {
	assert(
		fail.catch(() { bit_array.base64_url_decode(")!") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_url_decode",
					input = ")!",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	()
})

test("base64_decode_crash_regression_1_test", () {
	assert(
		fail.catch(() {
			bit_array.base64_decode(
				"aGktdGhlcmU.uWUWvrAleKQ2jsWcU97H-RPJ5qRRcE_s",
			)
		}) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "aGktdGhlcmU.uWUWvrAleKQ2jsWcU97H-RPJ5qRRcE_s",
					reason = bit_array.BadEncoding(offset = 11),
				),
			),
	)
	()
})

test("base16_encode_empty_test", () {
	assert(bit_array.base16_encode(<<"":utf8>>) == "")
	()
})

test("base16_encode_f_test", () {
	assert(bit_array.base16_encode(<<"f":utf8>>) == "66")
	()
})

test("base16_encode_fo_test", () {
	assert(bit_array.base16_encode(<<"fo":utf8>>) == "666F")
	()
})

test("base16_encode_foo_test", () {
	assert(bit_array.base16_encode(<<"foo":utf8>>) == "666F6F")
	()
})

test("base16_encode_foob_test", () {
	assert(bit_array.base16_encode(<<"foob":utf8>>) == "666F6F62")
	()
})

test("base16_encode_fooba_test", () {
	assert(bit_array.base16_encode(<<"fooba":utf8>>) == "666F6F6261")
	()
})

test("base16_encode_foobar_test", () {
	assert(bit_array.base16_encode(<<"foobar":utf8>>) == "666F6F626172")
	()
})

test("base16_encode_binary_test", () {
	assert(
		bit_array.base16_encode(<<161, 178, 195, 212, 229, 246, 120, 145>>) ==
			"A1B2C3D4E5F67891",
	)
	()
})

test("base16_encode_unaligned_7_test", () {
	assert(bit_array.base16_encode(<<-1:u7>>) == "FE")
	()
})

test("base16_encode_unaligned_3_test", () {
	assert(bit_array.base16_encode(<<0xFA, 5:u3>>) == "FAA0")
	()
})

test("base16_encode_unaligned_4_test", () {
	assert(bit_array.base16_encode(<<0xFA, 5:u4>>) == "FA50")
	()
})

test("base16_encode_unaligned_1_test", () {
	assert(bit_array.base16_encode(<<0xFA, 0xBC, 0x6D, 1:u1>>) == "FABC6D80")
	()
})

test("base16_decode_empty_test", () {
	assert(fail.catch(() { bit_array.base16_decode("") }) == Ok(<<>>))
	()
})

test("base16_decode_f_test", () {
	assert(fail.catch(() { bit_array.base16_decode("66") }) == Ok(<<"f":utf8>>))
	()
})

test("base16_decode_fo_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("666F") }) == Ok(<<"fo":utf8>>),
	)
	()
})

test("base16_decode_foo_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("666F6F") }) ==
			Ok(<<"foo":utf8>>),
	)
	()
})

test("base16_decode_foob_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("666F6F62") }) ==
			Ok(<<"foob":utf8>>),
	)
	()
})

test("base16_decode_fooba_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("666F6F6261") }) ==
			Ok(<<"fooba":utf8>>),
	)
	()
})

test("base16_decode_foobar_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("666F6F626172") }) ==
			Ok(<<"foobar":utf8>>),
	)
	()
})

test("base16_decode_binary_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("A1B2C3D4E5F67891") }) ==
			Ok(<<161, 178, 195, 212, 229, 246, 120, 145>>),
	)
	()
})

test("base16_decode_invalid_test", () {
	// Not a hex string
	assert(
		fail.catch(() { bit_array.base16_decode("?") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base16_decode",
					input = "?",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	()
})

test("decode_error_reasons_test", () {
	assert(
		fail.catch(() { bit_array.base16_decode("fz") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base16_decode",
					input = "fz",
					reason = bit_array.BadEncoding(offset = 1),
				),
			),
	)
	assert(
		fail.catch(() { bit_array.base64_decode("=") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "=",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
})

test("base16_decode_lowercase_test", () {
	// Lowercase hex
	assert(
		fail.catch(() { bit_array.base16_decode("a1b2c3d4e5f67891") }) ==
			Ok(<<161, 178, 195, 212, 229, 246, 120, 145>>),
	)
	()
})

test("inspect_empty_test", () {
	assert(core.inspect(<<>>) == "<<>>")
	()
})

test("inspect_single_byte_test", () {
	assert(core.inspect(<<80>>) == "<<80>>")
	()
})

test("inspect_multiple_bytes_test", () {
	assert(core.inspect(<<0, 20, 0x20, 255>>) == "<<0, 20, 32, 255>>")
	()
})

test("inspect_unaligned_test", () {
	assert(core.inspect(<<4:u5>>) == "<<4:u5>>")
	()
})

test("inspect_unaligned_2_test", () {
	assert(core.inspect(<<100, 5:u3>>) == "<<100, 5:u3>>")
	()
})

test("inspect_unaligned_3_test", () {
	assert(core.inspect(<<5:u3, 11:u4, 1:u2>>) == "<<182, 1:u1>>")
	()
})

test("compare_equal_test", () {
	assert(bit_array.compare(<<4:u5>>, <<4:u5>>) == Equal())
	()
})

test("compare_gt_test", () {
	assert(bit_array.compare(<<4:u5, 3:u3>>, <<4:u5, 2:u3>>) == Greater())
	()
})

test("compare_lt_test", () {
	assert(bit_array.compare(<<4:u5, 3:u3>>, <<4:u5, 4:u3>>) == Less())
	()
})

test("compare_equal_with_zero_test", () {
	assert(
		bit_array.compare(<<4:u5, 3:u3, 0:u(0)>>, <<4:u5, 3:u3, 0:u(0)>>) ==
			Equal(),
	)
	()
})

test("compare_different_sizes_gt_test", () {
	assert(
		bit_array.compare(<<0:u2, 3:u4, 0:u(0)>>, <<0:u2, 3:u3, 0:u(0)>>) ==
			Greater(),
	)
	()
})

test("compare_different_values_lt_test", () {
	// first is: <<33, 1:u1>>
	// second is: <<35>>
	assert(
		bit_array.compare(<<4:u5, 3:u4, 0:u(0)>>, <<4:u5, 3:u3, 0:u(0)>>) ==
			Less(),
	)
	()
})

test("compare_lt_5_bits_test", () {
	assert(bit_array.compare(<<3:u5>>, <<4:u5>>) == Less())
	()
})

test("compare_lt_7_bits_test", () {
	assert(bit_array.compare(<<3:u7>>, <<4:u7>>) == Less())
	()
})

test("compare_gt_5_bits_test", () {
	assert(bit_array.compare(<<5:u5>>, <<4:u5>>) == Greater())
	()
})

test("compare_longer_gt_test", () {
	assert(bit_array.compare(<<4:u8>>, <<4:u5>>) == Greater())
	()
})

test("compare_shorter_lt_test", () {
	assert(bit_array.compare(<<4:u5>>, <<4:u8>>) == Less())
	()
})

test("compare_zero_shorter_lt_test", () {
	assert(bit_array.compare(<<0:u5>>, <<0:u8>>) == Less())
	()
})

test("compare_zero_equal_test", () {
	assert(bit_array.compare(<<0:u5>>, <<0:u5>>) == Equal())
	()
})

test("compare_zero_longer_gt_test", () {
	assert(bit_array.compare(<<0:u2>>, <<0:u1>>) == Greater())
	()
})

test("starts_with_empty_empty_test", () {
	assert(bit_array.starts_with(<<>>, <<>>))
	()
})

test("starts_with_nonempty_empty_test", () {
	assert(bit_array.starts_with(<<0>>, <<>>))
	()
})

test("starts_with_empty_nonempty_test", () {
	assert(
		core.not(bit_array.starts_with(<<>>, <<0>>)),
	)
	()
})

test("starts_with_single_byte_test", () {
	assert(bit_array.starts_with(<<0, 1, 2>>, <<0>>))
	()
})

test("starts_with_two_bytes_test", () {
	assert(bit_array.starts_with(<<0, 1, 2>>, <<0, 1>>))
	()
})

test("starts_with_full_match_test", () {
	assert(bit_array.starts_with(<<0, 1, 2>>, <<0, 1, 2>>))
	()
})

test("starts_with_longer_prefix_test", () {
	assert(
		core.not(bit_array.starts_with(<<0, 1, 2>>, <<0, 1, 2, 3>>)),
	)
	()
})

test("starts_with_wrong_prefix_test", () {
	assert(
		core.not(bit_array.starts_with(<<0, 1, 2>>, <<1>>)),
	)
	()
})

test("starts_with_one_bit_test", () {
	assert(bit_array.starts_with(<<1:u1>>, <<1:u1>>))
	()
})

test("starts_with_one_bit_empty_test", () {
	assert(bit_array.starts_with(<<1:u1>>, <<>>))
	()
})

test("starts_with_one_bit_longer_test", () {
	assert(
		core.not(bit_array.starts_with(<<1:u1>>, <<1:u2>>)),
	)
	()
})

test("starts_with_long_test", () {
	assert(bit_array.starts_with(<<-1:u127>>, <<-1:u33>>))
	()
})

test("starts_with_long_longer_test", () {
	assert(
		core.not(bit_array.starts_with(<<-1:u127>>, <<-1:u(128)>>)),
	)
	()
})

test("starts_with_different_values_test", () {
	assert(
		core.not(bit_array.starts_with(<<0:u127>>, <<1:u127>>)),
	)
	()
})

test("starts_with_partial_byte_match_test", () {
	assert(bit_array.starts_with(<<0xFF, 0x81>>, <<0xFF, 1:u1>>))
	()
})

test("starts_with_partial_byte_no_match_test", () {
	assert(
		core.not(bit_array.starts_with(<<0xFF, 0x81>>, <<0xFF, 0:u1>>)),
	)
	()
})

// Tests for functions that are new in std, or that changed from the old
// library.
test("base64_round_trip_test", () {
	check = (bytes : BitArray) {
		assert(
			{
				e4_call_arg_0 = bit_array.base64_encode(bytes, True())
				fail.catch(() { bit_array.base64_decode(e4_call_arg_0) })
			} ==
				Ok(bytes),
		)
		assert(
			{
				e4_call_arg_0 = bit_array.base64_encode(bytes, False())
				fail.catch(() { bit_array.base64_decode(e4_call_arg_0) })
			} ==
				Ok(bytes),
		)
		assert(
			{
				e4_call_arg_0 = bit_array.base64_url_encode(bytes, True())
				fail.catch(() { bit_array.base64_url_decode(e4_call_arg_0) })
			} ==
				Ok(bytes),
		)
	}
	check(<<>>)
	check(<<0>>)
	check(<<255, 254>>)
	check(<<1, 2, 3>>)
	check(<<251, 255, 191, 0, 1>>)
	check(
		bit_array.concat(
			list.map(list.range(0, 255), (i) { <<i>> }),
		),
	)
})

test("base64_rfc4648_test", () {
	// The test vectors of RFC 4648, section 10.
	assert(bit_array.base64_encode(<<"":utf8>>, True()) == "")
	assert(bit_array.base64_encode(<<"f":utf8>>, True()) == "Zg==")
	assert(bit_array.base64_encode(<<"fo":utf8>>, True()) == "Zm8=")
	assert(bit_array.base64_encode(<<"foo":utf8>>, True()) == "Zm9v")
	assert(bit_array.base64_encode(<<"foob":utf8>>, True()) == "Zm9vYg==")
	assert(bit_array.base64_encode(<<"fooba":utf8>>, True()) == "Zm9vYmE=")
	assert(bit_array.base64_encode(<<"foobar":utf8>>, True()) == "Zm9vYmFy")
	assert(
		fail.catch(() { bit_array.base64_decode("Zm9vYmE=") }) ==
			Ok(<<"fooba":utf8>>),
	)
	assert(
		fail.catch(() { bit_array.base64_decode("Zm9vYmE") }) ==
			Ok(<<"fooba":utf8>>),
	)
})

test("base64_invalid_test", () {
	assert(
		fail.catch(() { bit_array.base64_decode("Z") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "Z",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	assert(
		fail.catch(() { bit_array.base64_decode("Zm9v!") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "Zm9v!",
					reason = bit_array.BadEncoding(offset = 4),
				),
			),
	)
	assert(
		fail.catch(() { bit_array.base64_decode("Zm=v") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "Zm=v",
					reason = bit_array.BadEncoding(offset = 2),
				),
			),
	)
	assert(
		fail.catch(() { bit_array.base64_decode("-_8") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base64_decode",
					input = "-_8",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	assert(
		fail.catch(() { bit_array.base64_url_decode("-_8") }) ==
			Ok(<<251, 255>>),
	)
})

test("base64_long_test", () {
	bytes = bit_array.concat(list.repeat(<<1, 2, 3>>, 30_000))
	encoded = bit_array.base64_encode(bytes, True())
	assert(string.byte_size(encoded) == 120_000)
	assert(fail.catch(() { bit_array.base64_decode(encoded) }) == Ok(bytes))
})

test("base16_more_test", () {
	assert(bit_array.base16_encode(<<255, 1, 171>>) == "FF01AB")
	assert(
		fail.catch(() { bit_array.base16_decode("ff01Ab") }) ==
			Ok(<<255, 1, 171>>),
	)
	assert(
		fail.catch(() { bit_array.base16_decode("f") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base16_decode",
					input = "f",
					reason = bit_array.BadEncoding(offset = 1),
				),
			),
	)
	assert(
		fail.catch(() { bit_array.base16_decode("zz") }) ==
			Error(
				bit_array.BitArrayError(
					operation = "base16_decode",
					input = "zz",
					reason = bit_array.BadEncoding(offset = 0),
				),
			),
	)
	assert(bit_array.base16_encode(<<15:u4>>) == "F0")
})

test("concat_many_test", () {
	bits = bit_array.concat(list.repeat(<<1:u1>>, 10_000))
	assert(bit_array.bit_size(bits) == 10_000)
	assert(bit_array.byte_size(bits) == 1250)
})

test("slice_negative_take_test", () {
	assert(
		fail.catch(() { bit_array.slice(<<1, 2, 3, 4>>, 3, -2) }) ==
			Ok(<<2, 3>>),
	)
	assert(
		fail.catch(() { bit_array.slice(<<1, 2, 3, 4>>, 1, -2) }) ==
			slice_error(<<1, 2, 3, 4>>, 1, -2),
	)
})

test("to_string_invalid_utf8_offset_test", () {
	// An overlong form, a surrogate, a code point above U+10FFFF, a lone
	// continuation byte, and a sequence that ends too soon.
	list.each([
		(<<104, 192, 175>>, 1),
		(<<104, 105, 237, 160, 128>>, 2),
		(<<244, 144, 128, 128>>, 0),
		(<<"ø":utf8, 128>>, 2),
		(<<"ok":utf8, 226, 130>>, 2),
	], (case) {
		(bits, offset) = case
		assert(
			fail.catch(() { bit_array.to_string(bits) }) ==
				to_string_error(bits, bit_array.InvalidUtf8(offset = offset)),
		)
	})
})

test("base64_encode_default_padding_test", () {
	assert(bit_array.base64_encode(<<"hi":utf8>>) == "aGk=")
	assert(bit_array.base64_url_encode(<<255, 254>>) == "__4=")
	assert(bit_array.base64_url_encode(<<255, 254>>, False()) == "__4")
})
