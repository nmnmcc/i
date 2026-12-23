// .NET members are bound by name. The written type selects the overload.

sqrt : (Float) -> Float = @extern("System.Math.Sqrt")
max : (Int, Int) -> Int = @extern("System.Math.Max")
pi : () -> Float = @extern("System.Math.PI")
upper : (String) -> String = @extern("System.String.ToUpperInvariant")
split : (String, String) -> Array(String) = @extern("System.Text.RegularExpressions.Regex.Split")
join : (String, Array(String)) -> String = @extern("System.String.Join")

// A .NET type.
StringBuilder = "System.Text.StringBuilder"
builder : () -> StringBuilder = @extern("new System.Text.StringBuilder")
append : (StringBuilder, String) -> StringBuilder = @extern("System.Text.StringBuilder.Append")
contents : (StringBuilder) -> String = @extern("System.Text.StringBuilder.ToString")

// An implementation of a .NET interface.
Disposable = "System.IDisposable"
disposable : ((dispose = () -> ())) -> Disposable = @extern("implement System.IDisposable")
dispose : (Disposable) -> () = @extern("System.IDisposable.Dispose")

main = () {
	print(show((sqrt(2.0), max(3, 9), pi())))
	print(upper("interop"))
	print(join("+", split("a,b,c", ",")))
	b = builder()
	_ = append(append(b, "Hello, "), ".NET")
	print(contents(b))
	dispose(disposable((dispose = () { print("disposed") })))
}
