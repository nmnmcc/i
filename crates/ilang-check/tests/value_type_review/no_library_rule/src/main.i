(
	(Schema, make) = review/lib
)
user : Schema((String, Int), (String, Int)) = make(
	(s : String) -> (String, Int) { (s, 1) },
	(v : (String, Int)) -> String { v.0 },
)
UserSchema = user
x : UserSchema = user
