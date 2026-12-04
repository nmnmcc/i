//// Taking `Assert` failures.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#32-language-support-and-native-effects--lane-a.
(
	i/control
)

(
	catch
)

/// Gives `Error(failure)` for the first `Assert` failure in `body`.
catch = (body) {
	control.boundary((b) {
		Ok(body()) <- (
			Assert(
				fail = (failure) {
					control.suspend(b, (k) {
						control.cancel(k)
						Error(failure)
					})
				},
			),
		)
	})
}
