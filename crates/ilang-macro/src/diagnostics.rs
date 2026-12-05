//! Turns expansion failures into ordinary, source-located compiler diagnostics.
use crate::{body_engine::Error, session::Failure};
use ilang_host::syntax::DefinitionAbort;
use ilang_package::{Diagnostic, DiagnosticNote, SourceId};
use ilang_syntax::lisp::syntax::Syntax;
use ilang_syntax::span::Span;

pub fn body(source: SourceId, error: Error) -> Vec<Diagnostic> {
    let code = ilang_check::code::MACRO_RESERVED;
    match error {
        Error::Compile(diagnostics) | Error::Preparation(diagnostics) => diagnostics,
        Error::SameModule(span) => vec![Diagnostic::error(
            code,
            Some(source),
            span,
            "a macro cannot be used in the module that defines it",
        )],
        Error::InvalidItem(span, message) => {
            vec![Diagnostic::error(code, Some(source), span, message)]
        }
        Error::Depth(span) => vec![Diagnostic::error(
            code,
            Some(source),
            span,
            "macro expansion exceeds depth 256",
        )],
        Error::Conversion(error) => vec![Diagnostic::error(
            error.code.as_str(),
            Some(source),
            error.span,
            error.message,
        )],
        Error::Request { at, call, message } => {
            let (span, related) = place(source, call, &at);
            let mut diagnostic = Diagnostic::error(code, Some(source), span, message);
            diagnostic.related = related;
            vec![diagnostic]
        }
        Error::Resource {
            error,
            macro_name,
            invocation_span,
            ..
        } => vec![Diagnostic::error(
            code,
            Some(source),
            invocation_span,
            format!("macro `{macro_name}`: {error}"),
        )],
        Error::Run {
            failure,
            macro_name,
            invocation_span,
            ..
        } => {
            let mut related = Vec::new();
            let (location, span, message) = match failure {
                Failure::Call(message) => (source, invocation_span, message),
                Failure::Expansion(error) => {
                    let (span, notes) = place(source, invocation_span, &error.at);
                    related = notes;
                    (source, span, error.message)
                }
                Failure::Aborted(DefinitionAbort::Deferred { at }) => (
                    SourceId(at.scope().module),
                    at.span(),
                    "type definition query remained unresolved".into(),
                ),
                Failure::Aborted(
                    DefinitionAbort::CompileError { message, at }
                    | DefinitionAbort::MacroError { message, at },
                ) => (SourceId(at.scope().module), at.span(), message),
                Failure::Stopped(stop) => {
                    let message = if stop.message.is_none()
                        && (stop.trap.contains("stack") || stop.trap.contains("memory"))
                    {
                        format!("compiler resource failure: {stop}")
                    } else {
                        format!("macro stopped: {stop}")
                    };
                    (source, invocation_span, message)
                }
                Failure::Host(error) => (source, invocation_span, format!("{error:#}")),
            };
            let mut diagnostic = Diagnostic::error(
                if message.starts_with("E0546:") {
                    ilang_check::code::TYPE_RESOURCE_LIMIT
                } else {
                    code
                },
                Some(location),
                span,
                format!("macro `{macro_name}`: {message}"),
            );
            diagnostic.related = related;
            vec![diagnostic]
        }
    }
}

/// The place in `source` of a node of a macro's output. A node written in
/// `source` has its own place there. Any other node, from a template or made
/// by a run, has its span only in the file of its scope: it is reported at
/// the call, with the node as a note.
fn place(source: SourceId, call: Span, node: &Syntax) -> (Span, Vec<DiagnosticNote>) {
    let scope = node.scope();
    if scope.module == source.0 && scope.marks.is_empty() {
        return (node.span(), Vec::new());
    }
    let note = DiagnosticNote {
        source: SourceId(scope.module),
        span: node.span(),
        message: "expanded from this template".into(),
    };
    (call, vec![note])
}
