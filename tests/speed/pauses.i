// SPDX-License-Identifier: GPL-3.0-or-later

// Replaces one of 1,000,000 records at a time, 5,000,000 times, and prints the longest step in microseconds.

nanoseconds : () -> Int = @extern("speed_nanoseconds", plain = #True())

#Record = (id = Int, name = String)

count = 1000000

record = (id : Int) -> #Record { #Record(id = id, name = show(id)) }

longest = (records : Array[#Record], step : Int, before : Int, most : Int) -> Int {
	@if(step == count * 5, most, {
		changed = arrays.set(records, step * 7919 % count, record(step))
		now = nanoseconds()
		longest(changed, step + 1, now, math.max(most, now - before))
	})
}

main = () {
	records = arrays.init(count, record)
	print(show(longest(records, 0, nanoseconds(), 0) / 1000))
}
