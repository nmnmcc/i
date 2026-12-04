//// Pure, immutable SplitMix generators.
//// Pass the returned generator to the next draw. This is not a cryptographic
//// generator. Split and path streams can have equal outputs or states.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#iclock-and-irandom.
(
	i/core
	i/fail
)

(
	Generator
	RandomError(..)
	from_seed
	word
	int
	float
	split
	at_path
)

// History is stored newest first. Each step keeps the preceding draw index.
Split = (Int, Int)

Path = (Int, Int)
Step = Split | Path
State = (Int, Int)

/// A generator of the SplitMix algorithm. These are its exact steps; they fix
/// every value that this module gives.
///
/// Let W = 2^64. Shifts are unsigned, and
/// additions and multiplications reduce modulo W. M(x) applies xor-shift 33,
/// multiply by 0xff51afd7ed558ccd, xor-shift 33, multiply by
/// 0xc4ceb9fe1a85ec53, then xor-shift 33. V(x) applies xor-shift 30, multiply
/// by 0xbf58476d1ce4e5b9, xor-shift 27, multiply by 0x94d049bb133111eb, then
/// xor-shift 31. G(x) sets the low bit of V(x) to give z; if popcount(z xor (z
/// >> 1)) < 24, it gives z xor 0xaaaaaaaaaaaaaaaa, otherwise z.
///
/// `from_seed` reduces its arbitrary Int seed by Euclidean remainder modulo W
/// to n in 0..W-1. Seeds differing by W give the same generator. Its initial
/// state is (M(n), G(n + 0x9e3779b97f4a7c15)), with empty history and draw
/// index zero. A state (s, gamma) draws M(s + gamma), then becomes (s + gamma,
/// gamma). `word` gives this word in 0..W-1 and increments the draw index.
/// Native splitting gives continuation (s + 2*gamma, gamma) and child (M(s +
/// gamma), G(s + 2*gamma)).
///
/// The public derivations navigate this native split tree. Define fork(h) by
/// native-splitting h into (rest, a), then native-splitting rest into (_, b),
/// and returning the two children (a, b). Each bit 0 or 1 selects that fork
/// child, using the entire current state. Give the split step S(1) code 00 and
/// S(2) code 01. For a positive index i, give the path step P(i) code 1
/// followed by Elias gamma(i): put k-1 zeros before the k-bit binary
/// representation of i. Thus P(1) = 11, P(2) = 1010, and P(3) = 1011. These
/// codes are prefix-free.
///
/// `split` returns the generators reached by S(1) and S(2). `at_path` follows
/// P(i) for each successive list element. Each derivation appends the tagged
/// step and the previous draw index to the history and resets its draw index to
/// zero. Derivation after a draw therefore differs from derivation of its
/// input. Consecutive path components behave the same whether given in one
/// `at_path` call or several. `at_path(g, [])` is g. Path and split steps are
/// distinct, including for arbitrarily large Int indices; scheduling never
/// selects bits.
///
/// `int(g, below)` requires below > 0, including arbitrary-size bounds.
/// Otherwise it raises `InvalidBound(below)` without a draw. Use the least k
/// with W^k >= below, at least one. Draw k words in least-significant-first
/// order to form u. Let limit = W^k - (W^k % below). Reject u >= limit and draw
/// another group. Give u % below and the generator after every accepted and
/// rejected draw. This avoids modulo bias under the uniform word model. `float`
/// draws one word u and gives floor(u / 2^11) / 2^53 as a Float, with that
/// word's next generator. Its result is in [0, 1); at most 53 bits enter the
/// conversion.
///
/// `at_path(g, path)` requires every index to be strictly positive. Otherwise
/// it raises `InvalidPath(path)` without a draw or derivation, carrying the
/// whole supplied path.
Generator = (Int, State, List(Step), Int)

InvalidBound = (Int)
InvalidPath = (List(Int))
RandomError = InvalidBound | InvalidPath

word_size = () -> Int { 0x1_0000_0000_0000_0000 }

// SplitMix 0.1.3.1: mix64 is the MurmurHash3 finalizer; mixGamma uses
// mix64variant13. The mixer roles differ from Java's SplittableRandom.
// https://hackage-content.haskell.org/package/splitmix-0.1.3.1/docs/src/System.Random.SplitMix.html
mask = (x : Int) -> Int { core.bit_and(x, 0xffff_ffff_ffff_ffff) }

xor_shift = (x : Int, n : Int) -> Int {
	core.bit_xor(x, core.shift_right(x, n))
}

mix = (x : Int) -> Int {
	a = mask(
		xor_shift(mask(x), 33) * 0xff51afd7ed558ccd,
	)
	b = mask(xor_shift(a, 33) * 0xc4ceb9fe1a85ec53)
	xor_shift(b, 33)
}

variant = (x : Int) -> Int {
	a = mask(
		xor_shift(mask(x), 30) * 0xbf58476d1ce4e5b9,
	)
	b = mask(xor_shift(a, 27) * 0x94d049bb133111eb)
	xor_shift(b, 31)
}

popcount = (x : Int, count : Int) -> Int {
	{ x == 0 } |>
		(True()) { count }
		& (False()) { popcount(core.bit_and(x, x - 1), count + 1) }
}

mix_gamma = (x : Int) -> Int {
	z = core.bit_or(variant(x), 1)
	{ popcount(xor_shift(z, 1), 0) < 24 } |>
		(True()) { core.bit_xor(z, 0xaaaaaaaaaaaaaaaa) }
		& (False()) { z }
}

/// Normalizes any seed modulo 2^64; seeds differing by 2^64 are equal.
from_seed = (seed : Int) -> Generator {
	n = mask(seed)
	Generator(n, State(mix(n), mix_gamma(n + 0x9e3779b97f4a7c15)), [], 0)
}

/// One unsigned 64-bit word and the next generator.
word = (g : Generator) -> (Int, Generator) {
	Generator(seed, State(s, gamma), history, draws) = g
	next = mask(s + gamma)
	(mix(next), Generator(seed, State(next, gamma), history, draws + 1))
}

// The least positive power of 2^64 that covers the bound.
space_for = (below : Int, space : Int) -> Int {
	{ space >= below } |>
		(True()) { space }
		& (False()) { space_for(below, space * word_size()) }
}

// Words are assembled least significant first. Thread every rejected draw.
word_group = (g : Generator, space : Int, scale : Int, value : Int) -> (
	Int,
	Generator,
) {
	{ scale == space } |>
		(True()) { (value, g) }
		& (False()) {
			(u, next) = word(g)
			word_group(next, space, scale * word_size(), value + u * scale)
		}
}

bounded = (g : Generator, below : Int, space : Int, limit : Int) -> (
	Int,
	Generator,
) {
	(u, next) = word_group(g, space, 1, 0)
	{ u < limit } |>
		(True()) { (u % below, next) }
		& (False()) { bounded(next, below, space, limit) }
}

/// A value in [0, below), with rejection to avoid modulo bias.
/// InvalidBound carries a nonpositive bound, without drawing a word.
int = (g : Generator, below : Int) -> (Int, Generator) {
	{ below > 0 } |>
		(True()) {
			space = space_for(below, word_size())
			bounded(g, below, space, space - space % below)
		}
		& (False()) { fail.raise(InvalidBound(below)) }
}

/// A Float in [0, 1), using the high 53 bits of one word.
float = (g : Generator) -> (Float, Generator) {
	(u, next) = word(g)
	(core.to_float(core.shift_right(u, 11)) /. 9007199254740992.0, next)
}

native_split = (h : State) -> (State, State) {
	State(s, gamma) = h
	a = mask(s + gamma)
	b = mask(a + gamma)
	(State(b, gamma), State(mix(a), mix_gamma(b)))
}

// An edge selects a new child, never the parent's continuation stream.
edge = (h : State, bit : Int) -> State {
	(rest, a) = native_split(h)
	{ bit == 0 } |>
		(True()) { a }
		& (False()) {
			(_, b) = native_split(rest)
			b
		}
}

/// Two tagged streams, at split-tree codes 00 and 01.
split = (g : Generator) -> (Generator, Generator) {
	Generator(seed, state, history, draws) = g
	h = edge(state, 0)
	(
		Generator(seed, edge(h, 0), [Split(1, draws), ..history], 0),
		Generator(seed, edge(h, 1), [Split(2, draws), ..history], 0),
	)
}

valid_path = (path : List(Int)) -> Bool {
	path |> ([]) { True() } & ([i, ..rest]) { i > 0 && valid_path(rest) }
}

// Produce the positive index's binary digits in most-significant-first order.
binary = (n : Int, bits : List(Int), length : Int) -> (List(Int), Int) {
	{ n == 0 } |>
		(True()) { (bits, length) }
		& (False()) { binary(n / 2, [n % 2, ..bits], length + 1) }
}

zeros = (h : State, count : Int) -> State {
	{ count == 0 } |>
		(True()) { h }
		& (False()) { zeros(edge(h, 0), count - 1) }
}

follow = (h : State, bits : List(Int)) -> State {
	bits |> ([]) { h } & ([bit, ..rest]) { follow(edge(h, bit), rest) }
}

derive_path = (g : Generator, path : List(Int)) -> Generator {
	path |>
		([]) { g }
		& ([i, ..rest]) {
			Generator(seed, state, history, draws) = g
			(bits, length) = binary(i, [], 0)
			h = follow(
				zeros(edge(state, 1), length - 1),
				bits,
			)
			derive_path(
				Generator(seed, h, [Path(i, draws), ..history], 0),
				rest,
			)
		}
}

/// Derives positive path indices. Empty paths preserve the complete generator.
/// InvalidPath carries the whole supplied path, without deriving or drawing.
at_path = (g : Generator, path : List(Int)) -> Generator {
	valid_path(path) |>
		(True()) { derive_path(g, path) }
		& (False()) { fail.raise(InvalidPath(path)) }
}
