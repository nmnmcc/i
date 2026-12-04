//! Compile-time syntax macro programs and expansion.

// Functions are total (gate G9, check 3, of release 1.0): outside tests a
// panic, an `unwrap`, an `expect` or an `unreachable!` is an error. A place
// that keeps one has an `#[allow]` with its reason, and `scripts/checks shape`
// fails when the number of them goes up (scripts/check-shape-allows.json).
#![cfg_attr(
    not(test),
    deny(
        clippy::unwrap_used,
        clippy::expect_used,
        clippy::panic,
        clippy::unreachable
    )
)]

pub mod body_walk;
pub mod prepare;
pub mod run;
pub mod session;

pub mod body_engine;
pub mod call;
pub mod collections;
pub mod definition_world;
pub mod diagnostics;
pub mod item_phase;
pub mod module_order;
pub mod project;
pub mod registry;
pub mod validate;

pub mod typed;
