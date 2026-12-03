short = (xs) { xs |> list.map(f) |> list.sum }

long = (xs) {
	xs
		|> list.map((x) { x * 2 })
		|> list.filter(int.is_even)
		|> list.fold(0, add)
}

compare = () {
	assert(
		{
			[1, 2, 3]
				|> set.from_list
				|> set.to_list
				|> list.sort(int.compare)
				|> list.reverse
		} ==
			[3, 2, 1],
	)
}
