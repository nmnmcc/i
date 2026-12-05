(
	Config(..)
	ConfigType
	config
	Method
	Port
	Number
	Methods
)

Config(M, P) = (method = M, port = P)
config = Config(method = "GET", port = 8080)
ConfigType = config

method = "GET"
Method = method
port = 8080
Port = port

number = True() |> (True()) { 1 } & (False()) { 2 }
Number = number

methods : { "GET" | "POST" } = "GET"
Methods = methods
