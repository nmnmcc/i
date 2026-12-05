// spec: 4.1, 10.1, 10.3
// expect: compile-error E0318
@external("test:records/v1", "echo")
echo : ((name = String)) -> (name = String)
