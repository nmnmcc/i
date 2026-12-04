// spec: 7.1, 7.2
// expect: pass
// The part under a label of a constructor is any pattern.
Some(A) = (A)
None = ()
Option(A) = Some(A) | None
Box = (value = Option(Int), other = Int)
read = (b : Box) -> Int {
	b |> (Box(value = Some(n), ..)) { n } & (Box(value = None(), other = o)) { o }
}
main = () {
	assert(read(Box(value = Some(4), other = 0)) == 4)
	assert(read(Box(value = None(), other = 9)) == 9)
	()
}
