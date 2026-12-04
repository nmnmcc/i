// spec: 4.3
// expect: pass

// Members with different type constructors make a sum. Members of `Int` or of
// `String` are one member, and a type variable is not checked.
Up = ()
Down = (Int)
Dir = Up | Down
Code = 1 | 2 | Int
Maybe(A) = A | Up
Shape = (Int, Int) | (Int, Int, Int)
Thunk = { () -> Int } | Dir

main = () {
  d : Dir = Down(3)
  c : Code = 2
  m : Maybe(Int) = 4
  s : Shape = (1, 2, 3)
  t : Thunk = Up()
  r = d |> (Up()) { 0 } & (Down(n)) { n }
  z = s |> ((_, _)) { 0 } & ((_, _, k)) { k }
  u = t |> (Up()) { 1 } & (_) { 0 }
  k = m |> (Up()) { 0 } & (n : Int) { n }
  assert(r + c + k + z + u == 13)
}
