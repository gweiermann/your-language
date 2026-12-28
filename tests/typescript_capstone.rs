//! End-to-end checks of the authored checker through the unchanged public API.
use std::{path::PathBuf, sync::OnceLock};
use your_language::{
    compile_language, load_compiled_language, semantics::SemanticEngine, CompiledLanguage,
};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("examples/11-compound-types/typescript")
}

fn language() -> &'static CompiledLanguage {
    static LANGUAGE: OnceLock<CompiledLanguage> = OnceLock::new();
    LANGUAGE.get_or_init(|| {
        if let Some(path) = std::env::var_os("YL_TYPESCRIPT_ARTIFACT") {
            return load_compiled_language(&std::fs::read(path).unwrap()).unwrap();
        }
        let compiled = compile_language(root().join("definition/language.yl")).unwrap();
        // All assertions exercise the source-free compiled representation.
        load_compiled_language(&compiled.to_bytes().unwrap()).unwrap()
    })
}

fn accepts(source: &str) {
    let result = SemanticEngine::default().analyze(language(), "case.txt", source);
    assert!(
        result.diagnostics.is_empty(),
        "{source}\n{:#?}",
        result.diagnostics
    );
}

fn rejects(source: &str, expected: &str) {
    let result = SemanticEngine::default().analyze(language(), "case.txt", source);
    assert!(
        result
            .diagnostics
            .iter()
            .any(|item| item.message.contains(expected)),
        "{source}\nExpected {expected:?}\n{:#?}",
        result.diagnostics
    );
    assert!(
        result
            .diagnostics
            .iter()
            .all(|item| !item.code.starts_with("parse.")),
        "Must reject semantically, not because the grammar is missing: {source}\n{:#?}",
        result.diagnostics
    );
}

#[test]
fn fixtures_are_checked_semantically_after_source_free_reload() {
    let compiled = language();
    let mut paths: Vec<_> = std::fs::read_dir(root().join("programs"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().and_then(|value| value.to_str()) == Some("txt"))
        .collect();
    paths.sort();
    let report = std::env::var_os("YL_TYPESCRIPT_REPORT");
    let mut cases = Vec::new();
    // Each analysis owns its query state. A small worker pool keeps this broad
    // fixture suite practical while sharing only the immutable reloaded artifact.
    std::thread::scope(|scope| {
        let (sender, receiver) = std::sync::mpsc::channel();
        for worker in 0..4 {
            let sender = sender.clone();
            let paths = &paths;
            std::thread::Builder::new()
                .name(format!("typescript-fixtures-{worker}"))
                .stack_size(8 * 1024 * 1024)
                .spawn_scoped(scope, move || {
                    for path in paths.iter().skip(worker).step_by(4) {
                        let source = std::fs::read_to_string(path).unwrap();
                        let result = SemanticEngine::default().analyze(
                            compiled,
                            &path.to_string_lossy(),
                            &source,
                        );
                        let name = path.file_name().unwrap().to_string_lossy();
                        let expected = !name.starts_with("invalid-");
                        let syntax_restriction = name == "invalid-types-reserved-name.txt";
                        let parsed = result.diagnostics.iter().all(|item| {
                            item.code == "query.diagnostic"
                                || (syntax_restriction && item.code.starts_with("parse."))
                        });
                        sender
                            .send(serde_json::json!({
                                "name": name,
                                "accepted": result.diagnostics.is_empty(),
                                "success": result.diagnostics.is_empty() == expected && parsed,
                                "diagnostics": result.diagnostics,
                            }))
                            .unwrap();
                    }
                })
                .unwrap();
        }
        drop(sender);
        for case in receiver {
            cases.push(case);
            if let Some(path) = &report {
                std::fs::write(path, serde_json::to_vec_pretty(&cases).unwrap()).unwrap();
            }
        }
    });
    cases.sort_by(|left, right| left["name"].as_str().cmp(&right["name"].as_str()));
    if let Some(path) = report {
        std::fs::write(path, serde_json::to_vec_pretty(&cases).unwrap()).unwrap();
    } else {
        let failures: Vec<_> = cases
            .iter()
            .filter(|case| case["success"] != true)
            .collect();
        assert!(failures.is_empty(), "{failures:#?}");
    }
}

#[test]
fn annotations_const_writes_and_mutable_properties_are_independent() {
    accepts("const box = { value: 1 }; box.value = 2;");
    rejects("const value = 1; value = 2;", "not writable");
    rejects("let value: number = \"wrong\";", "not assignable");
    rejects("let value = 1; value = \"wrong\";", "not assignable");
    rejects(
        "let box: { readonly value: number; } = { value: 1 }; box.value = 2;",
        "not writable",
    );
}

#[test]
fn unknown_is_restrictive_and_null_checks_are_strict() {
    accepts("let value: unknown = 1;");
    accepts("let value: any = \"one\"; let result: number = value;");
    rejects("let value: number = null;", "not assignable");
    rejects("let value: string = undefined;", "not assignable");
    rejects(
        "let value: unknown; let result: number = value;",
        "not assignable",
    );
}

#[test]
fn straight_line_flow_tracks_reassignment_without_changing_the_write_contract() {
    accepts("let value: string | number = 1; let first: number = value; value = \"next\"; let second: string = value;");
    rejects(
        "let value: string | number = 1; value = true;",
        "not assignable",
    );
}

#[test]
fn member_errors_keep_the_target_source_span() {
    let source = "let box = { value: 1 }; box.missing;";
    let result = SemanticEngine::default().analyze(language(), "case.txt", source);
    let diagnostic = result
        .diagnostics
        .iter()
        .find(|item| item.message.contains("does not exist"))
        .unwrap();
    assert_eq!(
        &source[diagnostic.primary.start..diagnostic.primary.end],
        "missing"
    );
}

#[test]
fn utility_arguments_enforce_resolved_constraints_after_reload() {
    for source in [
        "type Invalid = Pick<{ a: number; }, \"missing\">;",
        "type Invalid = Record<object, number>;",
        "type Invalid = Omit<{ a: number; }, object>;",
        "type Invalid = ReturnType<number>;",
        "type Invalid = Parameters<string>;",
        "type Invalid = InstanceType<number>;",
        "type Invalid = ConstructorParameters<string>;",
        "type Invalid = InstanceType<<T>(value: T) => T>;",
        "type Invalid = ReturnType<new <T>(value: T) => { value: T; }>;",
    ] {
        rejects(source, "Utility type argument does not satisfy");
    }
    accepts(include_str!(
        "../examples/11-compound-types/typescript/programs/types-utility-constraints.txt"
    ));
    accepts(include_str!(
        "../examples/11-compound-types/typescript/programs/types-utility-generic-constraints.txt"
    ));
}

#[test]
fn readonly_modifier_checks_syntax_instead_of_resolved_shape() {
    for source in [
        "type Invalid = readonly number;",
        "type ArrayAlias = number[]; type Invalid = readonly ArrayAlias;",
        "type Invalid = readonly (number[]);",
        "type Invalid = readonly Array<number>;",
    ] {
        rejects(source, "readonly type modifier requires");
    }
    accepts(include_str!(
        "../examples/11-compound-types/typescript/programs/types-readonly-modifiers.txt"
    ));
}
