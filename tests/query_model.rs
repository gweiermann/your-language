//! Random programs whose results the Lean model in `proofs/` predicts.
//!
//! `proofs/Differential.lean` writes the programs. To compare more of them:
//!
//! ```sh
//! (cd proofs && lake exe differential 0 5000) > /tmp/programs.jsonl
//! QUERY_MODEL=/tmp/programs.jsonl cargo test --test query_model
//! ```
use serde::Deserialize;
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::atomic::{AtomicUsize, Ordering},
    thread,
};
use your_language::{
    diagnostic::Diagnostic,
    semantics::{queries::QueryKey, AnalysisResult, SemanticEngine, SemanticValue},
};

const PROGRAMS: &str = include_str!("fixtures/query-model.jsonl");

const PRELUDE: &str = r#"import { contribute, contributeAll, get, getAll, getEarlier, facts, equal, isPresent, tail, first, last, map, find, filter, every, choose, values, length, hasMultiple, hypothetical, hypotheticalAll, alternatives, contains, unique, concat } from "core/query"
operation follow(start, steps) = match (isPresent(steps[0])) { false => start, true => follow(get((start, "slot")), tail(steps)) }
operation join(parts) = match (isPresent(parts[0])) { false => "", true => concat([parts[0], join(tail(parts))]) }
"#;

/// One program and, per contribution in source order, its state and its facts.
#[derive(Deserialize)]
struct Program {
    seed: u64,
    actions: String,
    rules: Vec<(String, BTreeSet<String>)>,
}

fn show(value: &SemanticValue) -> String {
    let list = |values: &[SemanticValue]| values.iter().map(show).collect::<Vec<_>>().join(", ");
    match value {
        SemanticValue::Absent => "absent".into(),
        SemanticValue::Text(text) => format!("\"{text}\""),
        SemanticValue::Bool(value) => value.to_string(),
        SemanticValue::Integer(value) => value.to_string(),
        SemanticValue::Tuple(values) => format!("({})", list(values)),
        SemanticValue::List(values) => format!("[{}]", list(values)),
        SemanticValue::Alternatives { values, .. } => format!("{{{}}}", list(values)),
        value => panic!("not generated: {value:?}"),
    }
}

fn show_key(key: &QueryKey) -> String {
    match key {
        QueryKey::Text(text) => format!("\"{text}\""),
        QueryKey::Bool(value) => value.to_string(),
        QueryKey::Tuple(keys) => {
            let keys = keys.iter().map(show_key).collect::<Vec<_>>();
            format!("({})", keys.join(", "))
        }
        key => panic!("not generated: {key:?}"),
    }
}

fn analyze(actions: &str) -> Result<AnalysisResult, Vec<Diagnostic>> {
    let source =
        format!("{PRELUDE}node Program = \"x\" {{ semantics {{\n{actions}}} }}\nentry Program");
    let engine = SemanticEngine::default();
    let language = engine.compile("model.yl", &BTreeMap::from([("model.yl".into(), source)]))?;
    Ok(engine.analyze(&language, "program", "x"))
}

/// The same description of a result as in the model.
fn observed(result: &AnalysisResult) -> Vec<(String, BTreeSet<String>)> {
    result
        .graph
        .query_dependencies
        .iter()
        .map(|rule| {
            let state = match rule.state.as_str() {
                "pending" | "conflict" => "waiting",
                state => state,
            };
            let facts = result
                .graph
                .query_entries
                .iter()
                .filter(|entry| entry.producer == rule.producer)
                .map(|entry| format!("{} = {}", show_key(&entry.key), show(&entry.value)))
                .collect();
            (state.into(), facts)
        })
        .collect()
}

fn compare(program: &Program) -> Result<(), String> {
    let result = analyze(&program.actions).map_err(|errors| format!("rejected: {errors:#?}"))?;
    let failed = program
        .rules
        .iter()
        .filter(|(state, _)| state == "failed")
        .count();
    let expected = program
        .rules
        .iter()
        .map(|(state, facts)| {
            let state = if state == "failed" { "absent" } else { state };
            (state.to_string(), facts.clone())
        })
        .collect::<Vec<_>>();
    let actual = observed(&result);
    let failures = result
        .diagnostics
        .iter()
        .filter(|diagnostic| !["query.cycle", "query.conflict"].contains(&diagnostic.code.as_str()))
        .collect::<Vec<_>>();
    if actual == expected && failures.len() == failed {
        return Ok(());
    }
    let mut report = String::new();
    for (index, (expected, actual)) in expected.iter().zip(&actual).enumerate() {
        if expected != actual {
            report += &format!("rule {index}: model {expected:?}\n         engine {actual:?}\n");
        }
    }
    Err(format!(
        "{report}model failures: {failed}, engine: {failures:?}"
    ))
}

#[test]
fn the_engine_agrees_with_the_lean_model() {
    let source = match std::env::var("QUERY_MODEL") {
        Ok(path) => std::fs::read_to_string(path).unwrap(),
        Err(_) => PROGRAMS.into(),
    };
    let programs = source
        .lines()
        .map(|line| serde_json::from_str::<Program>(line).unwrap())
        .collect::<Vec<_>>();
    assert!(!programs.is_empty());
    let next = AtomicUsize::new(0);
    let workers = thread::available_parallelism().map_or(1, |count| count.get().min(8));
    let mismatches = thread::scope(|scope| {
        let workers = (0..workers)
            .map(|_| {
                scope.spawn(|| {
                    let mut found = vec![];
                    while let Some(program) = programs.get(next.fetch_add(1, Ordering::Relaxed)) {
                        if let Err(report) = compare(program) {
                            found.push((
                                program.actions.len(),
                                program.seed,
                                &program.actions,
                                report,
                            ));
                        }
                    }
                    found
                })
            })
            .collect::<Vec<_>>();
        let mut found = workers
            .into_iter()
            .flat_map(|worker| worker.join().unwrap())
            .collect::<Vec<_>>();
        found.sort();
        found
    });
    // The shortest program explains a mismatch best.
    for (_, seed, actions, report) in mismatches.iter().take(3) {
        eprintln!("seed {seed}\n{actions}\n{report}\n");
    }
    assert!(
        mismatches.is_empty(),
        "{} of {} programs differ, seeds {:?}",
        mismatches.len(),
        programs.len(),
        mismatches
            .iter()
            .map(|found| found.1)
            .take(20)
            .collect::<Vec<_>>()
    );
}
