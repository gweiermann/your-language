//! Guarantees stated and proven in `proofs/`, checked against the real engine
//! through the public API and a reloaded artifact.
use std::collections::BTreeMap;
use your_language::{
    load_compiled_language,
    semantics::{queries::QueryKey, AnalysisResult, SemanticEngine, SemanticValue},
};

const IMPORTS: &str = r#"import { contribute, contributeAll, get, getAll, facts, equal, isPresent, tail, first, last, map, find, filter, every, choose, values, flatten, length, hasMultiple, hypothetical, hypotheticalAll, hypotheticalChecked, alternatives } from "core/query"
import { error } from "core/diagnostics"
"#;

fn analyze_source(source: &str, program: &str) -> AnalysisResult {
    let engine = SemanticEngine::default();
    let language = engine
        .compile(
            "soundness.yl",
            &BTreeMap::from([("soundness.yl".into(), source.into())]),
        )
        .unwrap();
    let loaded = load_compiled_language(&language.to_bytes().unwrap()).unwrap();
    engine.analyze(&loaded, "program", program)
}

fn analyze(actions: &str) -> AnalysisResult {
    analyze_source(
        &format!("{IMPORTS}node Program = \"x\" {{ semantics {{ {actions} }} }}\nentry Program"),
        "x",
    )
}

fn answers(result: &AnalysisResult, key: &str) -> Vec<SemanticValue> {
    result
        .graph
        .query_entries
        .iter()
        .filter(|entry| entry.key == QueryKey::Text(key.into()))
        .map(|entry| entry.value.clone())
        .collect()
}

fn text(value: &str) -> SemanticValue {
    SemanticValue::Text(value.into())
}

/// The single settled answer stored at a text key, in a program without reports.
fn answer(actions: &str, key: &str) -> SemanticValue {
    let result = analyze(actions);
    assert!(result.diagnostics.is_empty(), "{:?}", result.diagnostics);
    let mut found = answers(&result, key);
    assert_eq!(found.len(), 1, "{:?}", result.graph.query_entries);
    found.remove(0)
}

fn codes(result: &AnalysisResult) -> Vec<&str> {
    result
        .diagnostics
        .iter()
        .map(|diagnostic| diagnostic.code.as_str())
        .collect()
}

#[test]
fn keys_that_reread_a_distributed_match_reach_their_readers() {
    for selector in ["kind", r#"get("kind")"#] {
        let actions = format!(
            r#"
            kind := alternatives(["n", "s"])
            contribute("kind", alternatives(["n", "s"]))
            match ({selector}) {{
                "n" => {{ contribute((first(values({selector})), "slot"), "number") }}
                "s" => {{ contribute((first(values({selector})), "slot"), "string") }}
                _ => {{}}
            }}
            contribute("n", get(("n", "slot")))
            contribute("s", get(("s", "slot")))"#
        );
        assert_eq!(answer(&actions, "n"), text("number"), "{selector}");
        assert_eq!(answer(&actions, "s"), text("string"), "{selector}");
    }
}

#[test]
fn values_written_under_a_distributed_match_can_become_keys() {
    let actions = r#"
        contribute("kind", alternatives(["n", "s"]))
        contribute("gate", true)
        match (get("kind")) {
            "s" => { contribute("chosen", first(values(get("kind")))) }
            _ => {}
        }
        when !get("gate") { contribute("chosen", "other") }
        contribute((get("chosen"), "slot"), "found")
        contribute("answer", hypothetical(("s", "slot"), [("unrelated", true)]))"#;
    assert_eq!(answer(actions, "answer"), text("found"));
}

#[test]
fn an_absent_assumption_contributes_nothing_to_any_kind_of_read() {
    let actions = r#"
        contribute("type", "original")
        contribute("all", length(getAll("type")))
        contribute("any", length(facts("type")))
        contribute("hypotheticalAll", first(hypotheticalAll("all", [("type", first([]))])))
        contribute("hypotheticalAny", first(hypotheticalAll("any", [("type", first([]))])))
        contribute("direct", length(hypotheticalAll("type", [("type", first([]))])))"#;
    for key in ["hypotheticalAll", "hypotheticalAny", "direct"] {
        assert_eq!(answer(actions, key), SemanticValue::Integer(0), "{key}");
    }
}

#[test]
fn an_absent_value_contributes_nothing_even_under_a_conflicting_key() {
    let result = analyze(
        r#"
        contribute("twice", "p")
        contribute("twice", "q")
        contribute((get("twice"), "slot"), first([]))
        contributeAll((get("twice"), "slot"), [])
        contribute("answer", isPresent(get(("p", "slot"))))"#,
    );
    assert!(result.diagnostics.is_empty(), "{:?}", result.diagnostics);
    assert_eq!(answers(&result, "answer"), [SemanticValue::Bool(false)]);
}

#[test]
fn an_assumption_is_a_possible_value_of_a_pending_key() {
    for original in [r#"contribute(("f", "type"), "string")"#, ""] {
        let actions = format!(
            r#"
            contribute("ref", "f")
            contribute("name", get("ref"))
            contribute((get((get("name"), "type")), "slot"), "found")
            {original}
            contribute("answer", hypothetical(("number", "slot"), [(("f", "type"), "number")]))"#
        );
        assert_eq!(answer(&actions, "answer"), text("found"), "{original}");
    }
}

#[test]
fn an_absent_slot_does_not_hide_the_other_slots_of_a_possible_key() {
    let actions = r#"
        contribute("config", (first([]), "tag"))
        contribute("one", "yes")
        when !isPresent(get("one")) { contribute("config", ("other", "other")) }
        contribute((get("config")[1], "slot"), "found")
        contribute("answer", hypothetical(("tag", "slot"), [("unrelated", true)]))"#;
    assert_eq!(answer(actions, "answer"), text("found"));
}

#[test]
fn a_search_through_growing_facts_never_rules_a_key_out() {
    let actions = r#"
        contributeAll("names", ["n"])
        contribute((find(facts("names"), item => item), "slot"), "found")
        contribute("answer", hypothetical(("n", "slot"), [("unrelated", true)]))"#;
    assert_eq!(answer(actions, "answer"), text("found"));
}

#[test]
fn every_waits_for_an_earlier_pending_element() {
    let result = analyze(
        r#"
        contribute("v", false)
        contribute("e", every(["u", "v"], item => get(item)))
        contribute("u", choose(get("e"), true, first([])))"#,
    );
    assert_eq!(codes(&result), ["query.cycle", "query.cycle"]);
    assert!(answers(&result, "e").is_empty());
}

#[test]
fn a_pending_selector_does_not_stop_the_other_selectors_from_narrowing() {
    let result = analyze(
        r#"
        contribute("kind", alternatives(["p", "q"]))
        match (get("e"), get("kind")) {
            _ => { when equal(get("kind"), "p") { contribute("found", "yes") } }
        }
        contribute("e", isPresent(get("found")))"#,
    );
    assert_eq!(codes(&result), ["query.cycle", "query.cycle"]);
}

#[test]
fn a_long_positive_accumulation_reaches_its_fixed_point() {
    let items = vec!["\"i\""; 60].join(",");
    let actions = format!(
        r#"
        contributeAll("items", [[{items}]])
        contributeAll("items", map(filter(facts("items"), item => hasMultiple(item)), item => tail(item)))
        contribute("count", length(getAll("items")))"#
    );
    assert_eq!(answer(&actions, "count"), SemanticValue::Integer(60));
}

#[test]
fn growing_and_oscillating_equations_without_a_fixed_point_are_still_rejected() {
    for actions in [
        r#"contributeAll("items", flatten([facts("items"), [length(facts("items"))]]))"#,
        r#"contributeAll("items", choose(isPresent(first(facts("items"))), [], ["i"]))"#,
    ] {
        let result = analyze(actions);
        assert_eq!(codes(&result), ["query.nonconvergent"], "{actions}");
    }
}

#[test]
fn unrelated_rules_cannot_fail_or_annotate_a_hypothetical_answer() {
    // While "names" is pending, the first rule could still write any "slot".
    // Once it settles, the requested answer no longer depends on it.
    let actions = r#"
        contributeAll("names", ["n"])
        contribute("t", true)
        contribute((first(getAll("names")), "slot"), choose(get("t"), "p", "q"))
        contribute(("m", "slot"), "found")
        contribute("answer", hypothetical(("m", "slot"), [("t", "text")]))"#;
    assert_eq!(answer(actions, "answer"), text("found"));

    let source = format!(
        r#"{IMPORTS}
        node Other = "o" {{ semantics {{
            contributeAll("names", ["n"])
            contribute((first(getAll("names")), "slot"), "other")
            when !get("t") {{ error("Unrelated report") }}
        }} }}
        node Program = other: Other "x" {{ semantics {{
            contribute("t", true)
            contribute(("m", "slot"), "found")
            contribute("answer", hypotheticalChecked(("m", "slot"), [("t", false)]))
        }} }}
        entry Program"#
    );
    let result = analyze_source(&source, "ox");
    assert!(result.diagnostics.is_empty(), "{:?}", result.diagnostics);
    assert_eq!(
        answers(&result, "answer"),
        [SemanticValue::List(vec![text("found")])]
    );
}

#[test]
fn an_inner_parameter_hides_the_narrowed_outer_one() {
    let actions = r#"
        contribute(("kind", "a"), alternatives(["n", "s"]))
        contribute(("kind", "b"), "z")
        contribute("answer", first(map(["a"], y => match (get(("kind", y))) {
            "n" => first(map(["b"], y => get(("kind", y)))),
            _ => "other"
        })))"#;
    assert_eq!(
        answer(actions, "answer"),
        SemanticValue::Alternatives {
            service: "core/query".into(),
            values: vec![text("z"), text("other")],
        }
    );
}

#[test]
fn producers_that_wait_for_each_other_are_reported_as_a_cycle() {
    let result = analyze(
        r#"
        contribute("start", false)
        when get("start") { when "text" { contribute("b", "x") } }
        contribute((get("b"), "slot"), "y")
        when equal(get(("a", "slot")), "z") { contribute("b", "a") }"#,
    );
    // The third rule fails until "start" is known. That must not keep the other
    // two busy forever.
    assert_eq!(codes(&result), ["query.cycle", "query.cycle"]);
}
