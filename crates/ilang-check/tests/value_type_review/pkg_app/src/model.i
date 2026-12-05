(
	(Schema, make) = schema/api
)

(
	UserSchema
	user
)
user : Schema((String, Int), (String, Int)) = make(
	(s : String) -> (String, Int) { (s, 1) },
	(u : (String, Int)) -> String { u.0 },
)
UserSchema = user
