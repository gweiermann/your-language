use std::sync::OnceLock;
use your_language::{
    compile_language, load_compiled_language, semantics::SemanticEngine, CompiledLanguage,
};

fn language() -> &'static CompiledLanguage {
    static LANGUAGE: OnceLock<CompiledLanguage> = OnceLock::new();
    LANGUAGE.get_or_init(|| {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("examples/11-compound-types/typescript/definition/language.yl");
        let compiled = compile_language(path).unwrap();
        load_compiled_language(&compiled.to_bytes().unwrap()).unwrap()
    })
}

fn check(source: &str) -> your_language::semantics::AnalysisResult {
    let compiled = language();
    SemanticEngine::default().analyze(compiled, "functions.txt", source)
}

#[test]
fn typed_functions_arrows_and_function_values_compile_reload_and_check() {
    let result = check(
        r#"
        function identity(value: number): number { return value; }
        let output: number = identity(1);
        let transform = (value: string): string => value;
        let text: string = transform("hello");
        let action: (value: number) => number = identity;
        let next: number = action(2);
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
}

#[test]
fn calls_reject_wrong_argument_types_and_arity() {
    for (source, expected) in [
        (
            r#"function identity(value: number): number { return value; } identity("bad");"#,
            "not assignable",
        ),
        (
            "function identity(value: number): number { return value; } identity();",
            "Wrong number",
        ),
        (
            "function identity(value: number): number { return value; } identity(1, 2);",
            "Wrong number",
        ),
        ("let value = 1; value();", "not callable"),
    ] {
        let result = check(source);
        assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
        assert!(
            result
                .diagnostics
                .iter()
                .any(|item| item.message.contains(expected)),
            "{:#?}",
            result.diagnostics
        );
    }
}

#[test]
fn returns_are_checked_inside_function_blocks() {
    let result = check(r#"function invalid(value: number): string { return value; }"#);
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(
        result
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not assignable")),
        "{:#?}",
        result.diagnostics
    );
}

#[test]
fn optional_default_and_rest_parameters_have_call_contracts() {
    let result = check(
        r#"
        function optional(value?: string): void { }
        function defaults(value: number = 1): number { return value; }
        function rest(...values: number[]): number[] { return values; }
        optional(); optional("text"); defaults(); defaults(2); rest(); rest(1, 2, 3);
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
    let invalid = check("function rest(...values: number[]): void { } rest(1, false);");
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not assignable")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn generic_calls_infer_independently_and_accept_explicit_arguments() {
    let result = check(
        r#"
        function identity<T>(value: T): T { return value; }
        function first<T>(values: T[]): T { return values[0]; }
        let numeric: number = identity(1);
        let textual: string = identity("hello");
        let explicit: boolean = identity<boolean>(true);
        let element: number = first([1, 2, 3]);
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
    let invalid =
        check(r#"function identity<T>(value: T): T { return value; } identity<number>("wrong");"#);
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not assignable")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn generic_arrows_aliases_function_expressions_and_bare_arrows_are_callable() {
    let result = check(
        r#"
        const identity = <T>(value: T): T => value;
        const copy = identity;
        let numeric: number = copy(1);
        let textual: string = copy("hello");
        const transform = function(value: number): string { return "result"; };
        let text: string = transform(1);
        const bare: (value: boolean) => boolean = value => value;
        bare(true);
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
}

#[test]
fn overload_resolution_uses_public_signatures_and_rejects_unmatched_calls() {
    let result = check(
        r#"
        function convert(value: number): string;
        function convert(value: string): number;
        function convert(value: number | string): number | string { return value; }
        let text: string = convert(1);
        let numeric: number = convert("text");
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
    let invalid = check(
        r#"
        function convert(value: number): string;
        function convert(value: string): number;
        function convert(value: number | string): number | string { return value; }
        convert(true);
    "#,
    );
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("No overload")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn missing_returns_and_explicit_undefined_defaults_follow_parameter_contracts() {
    let valid = check(
        r#"
        function defaults(first: number = 1, second: string): string { return second; }
        defaults(undefined, "text");
        function optional(value?: string): void { }
        optional(undefined);
    "#,
    );
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid = check("function missing(): number { }");
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("ending return")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn classes_construct_instances_and_check_fields_methods_and_interfaces() {
    let result = check(
        r#"
        interface Named { name: string; }
        class Person implements Named {
            name: string;
            constructor(name: string) { this.name = name; }
            greet(prefix: string): string { return prefix + this.name; }
        }
        let person: Person = new Person("Ada");
        let name: string = person.name;
        let greeting: string = person.greet("Hello ");
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
    let invalid = check(
        r#"class Person { name: string = "Ada"; } let person = new Person(); person.name = 1;"#,
    );
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not assignable")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn generic_classes_static_members_and_structural_inheritance_check() {
    let result = check(
        r#"
        class Base { name: string = "base"; }
        class Derived extends Base { count: number = 1; }
        class Box<T> {
            value: T;
            constructor(value: T) { this.value = value; }
            getValue(): T { return this.value; }
        }
        class Factory {
            static label: string = "factory";
            value: number = 1;
        }
        let derived: Base = new Derived();
        let box: Box<number> = new Box<number>(1);
        let number: number = box.getValue();
        let label: string = Factory.label;
        let factory: Factory = new Factory();
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
}

#[test]
fn class_constructor_contracts_and_readonly_fields_are_enforced() {
    for (source, expected) in [
        (
            r#"class Person { constructor(name: string) { } } new Person(1);"#,
            "not assignable",
        ),
        (
            r#"class Readonly { readonly value: number = 1; } const item = new Readonly(); item.value = 2;"#,
            "not writable",
        ),
        (
            r#"interface Required { value: string; } class Missing implements Required { }"#,
            "does not implement",
        ),
    ] {
        let result = check(source);
        assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
        assert!(
            result
                .diagnostics
                .iter()
                .any(|item| item.message.contains(expected)),
            "{:#?}",
            result.diagnostics
        );
    }
}

#[test]
fn async_functions_and_arrows_check_awaited_results_and_public_promises() {
    let valid = check(
        r#"
        async function numeric(value: number): Promise<number> { return value; }
        async function nested(): Promise<number> { return await numeric(1); }
        const transform = async (value: string): Promise<string> => value;
        const anonymous = async function(): Promise<number> { return 1; };
        let promised: Promise<number> = nested();
        let text: Promise<string> = transform("hello");
        let other: Promise<number> = anonymous();
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid = check(r#"async function invalid(): Promise<string> { return 1; }"#);
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not assignable")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn user_type_predicates_narrow_arguments_in_both_branches() {
    let result = check(
        r#"
        function isString(value: unknown): value is string { return typeof value === "string"; }
        function inspect(value: string | number): string {
            if (isString(value)) { let text: string = value; return text; }
            else { let numeric: number = value; return "number"; }
        }
        let value: string = inspect(1);
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
    let invalid = check(r#"function invalid(value: number): value is string { return true; }"#);
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("predicate")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn callback_parameters_are_contextual_and_implicit_any_is_rejected() {
    let valid = check(
        r#"
        function apply(value: number, callback: (item: number) => string): string { return callback(value); }
        const result: string = apply(1, item => "number");
        const typed: (value: number) => number = value => value + 1;
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid = check("const untyped = value => value;");
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("implicitly")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn private_members_are_nominal_and_protected_members_work_in_subclasses() {
    let valid = check(
        r#"
        class Secret {
            private value: string = "secret";
            reveal(): string { return this.value; }
        }
        class Base { protected value: number = 1; }
        class Derived extends Base {
            read(): number { return this.value; }
        }
        const secret: Secret = new Secret();
        const value: string = secret.reveal();
        const derived: Base = new Derived();
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    for source in [
        "class Secret { private value: number = 1; } const secret = new Secret(); secret.value;",
        "class One { private value: number = 1; } class Two { private value: number = 1; } const value: One = new Two();",
        "class Base { protected value: number = 1; } const base = new Base(); base.value;",
    ] {
        let result = check(source);
        assert!(result.diagnostics.iter().any(|item| item.message.contains("accessible") || item.message.contains("private") || item.message.contains("protected")), "{:#?}", result.diagnostics);
    }
}

#[test]
fn generic_methods_and_generic_function_assignments_preserve_call_types() {
    let valid = check(
        r#"
        function identity<T>(value: T): T { return value; }
        const numeric: (value: number) => number = identity;
        const object = { identity<T>(value: T): T { return value; } };
        const text: string = object.identity("text");
        class Identity { value<T>(input: T): T { return input; } }
        const instance = new Identity();
        const number: number = instance.value(1);
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
}

#[test]
fn constructor_parameter_properties_inherited_constructors_and_super_check() {
    let valid = check(
        r#"
        class Base {
            constructor(public readonly value: number) { }
            read(): number { return this.value; }
        }
        class Derived extends Base {
            constructor(value: number) { super(value); }
            read(): number { return super.read(); }
        }
        class Inherited extends Base { }
        const derived = new Derived(1);
        const inherited = new Inherited(2);
        const value: number = inherited.value;
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
}

#[test]
fn authored_var_scope_policy_reuses_declarations_and_preserves_block_lexicals() {
    let directory =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("target/typescript-binding-policy");
    std::fs::create_dir_all(&directory).unwrap();
    let source = r#"
        import { createLexicalScope, connectReference } from "std/references"
        node Name = /[a-zA-Z]+/
        trivia Whitespace = /\s+/
        import { markVarScope, declareBinding } from "../../examples/11-compound-types/typescript/definition/bindings-policy"
        node Variable = kind: /var|let|const/ name: Name ";" {
            semantics { declareBinding(self, name, kind) }
        }
        node Reference = name: Name ";" { semantics { connectReference(self, name) } }
        node Block = "{" (Variable | Reference | Block)* "}" {
            semantics { createLexicalScope(self) }
        }
        node Program = (Variable | Reference | Block)* {
            semantics {
                boundary
                createLexicalScope(self)
                markVarScope(self)
                precedence { Variable > Reference }
            }
        }
        entry Program { trivia Whitespace }
    "#;
    let definition = directory.join("language.yl");
    std::fs::write(&definition, source).unwrap();
    let compiled = compile_language(definition).unwrap();
    let reloaded = load_compiled_language(&compiled.to_bytes().unwrap()).unwrap();
    let valid = SemanticEngine::default().analyze(
        &reloaded,
        "valid.txt",
        "{ var value; } value; var value; value;",
    );
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid =
        SemanticEngine::default().analyze(&reloaded, "invalid.txt", "let value; var value;");
    assert!(invalid
        .diagnostics
        .iter()
        .any(|item| item.message.contains("block scoped")));
}

#[test]
fn class_initialization_tracks_constructor_assignments_and_all_exit_paths() {
    let valid = check(
        r#"
        class Initialized {
            readonly value: number;
            optional?: string;
            asserted!: number;
            constructor(flag: boolean) {
                if (flag) { this.value = 1; }
                else { this.value = 2; }
            }
            getValue() { return this.value; }
        }
        const initialized = new Initialized(true);
        const value: number = initialized.getValue();
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    for (source, expected) in [
        ("class Missing { value: number; }", "no initializer"),
        ("class Missing { value: number; constructor(flag: boolean) { if (flag) { this.value = 1; } } }", "not definitely assigned"),
        ("class Missing { value: number; constructor(flag: boolean) { if (flag) { return; } this.value = 1; } }", "not definitely assigned"),
        ("class Missing { value: number; constructor() { const before = this.value; this.value = 1; } }", "before being assigned"),
    ] {
        let result = check(source);
        assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
        assert!(result.diagnostics.iter().any(|item| item.message.contains(expected)), "{:#?}", result.diagnostics);
    }
}

#[test]
fn recursive_classes_and_inferred_method_results_resolve_without_type_cycles() {
    let result = check(
        r#"
        class Link { next?: Link; value: number = 1; getValue() { return this.value; } }
        class Box<T> { constructor(public value: T) { } getValue() { return this.value; } }
        const link: Link = new Link();
        const number: number = link.getValue();
        const box: Box<string> = new Box<string>("text");
        const text: string = box.getValue();
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
}

#[test]
fn var_bindings_are_function_scoped_and_redeclarations_keep_the_original_type() {
    let valid = check(
        r#"
        function read(value: number): number {
            { var result: number = value; }
            var result: number;
            return result;
        }
        const value: number = read(1);
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    for source in [
        "function duplicate(value: number): number { let value = 1; return value; }",
        "var value: number = 1; var value: string = \"wrong\";",
    ] {
        let invalid = check(source);
        assert!(!invalid.diagnostics.is_empty(), "{source}");
        assert!(
            invalid
                .diagnostics
                .iter()
                .all(|item| !item.code.starts_with("parse.")),
            "{:#?}",
            invalid.diagnostics
        );
    }
}

#[test]
fn generic_callback_context_is_seeded_from_non_callback_arguments() {
    let valid = check(
        r#"
        function map<T, U>(values: T[], callback: (item: T) => U): U[] { return [callback(values[0])]; }
        const strings: string[] = map([1, 2], item => "number");
        const numbers: number[] = map([1, 2], item => item + 1);
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
}

#[test]
fn inferred_class_fields_and_static_receivers_do_not_create_query_cycles() {
    let valid = check(
        r#"
        class Values {
            first = 1;
            second = this.first + 1;
            static first = 2;
            static second = this.first + 1;
            getValue() { return this.second; }
            static getValue() { return this.second; }
        }
        const instance = new Values();
        const instanceValue: number = instance.getValue();
        const staticValue: number = Values.getValue();
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid = check("class Self { value = this.value; }");
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("own inferred type")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn inferred_partial_returns_include_undefined_but_bare_returns_remain_void() {
    let valid = check(
        r#"
        function maybe(flag: boolean) { if (flag) { return 1; } }
        function mixed(flag: boolean) { if (flag) { return 1; } return; }
        function bare() { return; }
        const maybeValue: number | undefined = maybe(true);
        const mixedValue: number | undefined = mixed(true);
        const empty: void = bare();
    "#,
    );
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid = check("function maybe(flag: boolean) { if (flag) { return 1; } } const value: number = maybe(false);");
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not assignable")),
        "{:#?}",
        invalid.diagnostics
    );
}

#[test]
fn function_local_declarations_precede_loop_and_compound_assignment_checks() {
    let result = check(
        r#"
        function total(): number {
            let value = 0;
            for (let index = 0; index < 3; index++) { value += index; }
            while (value < 5) { value++; }
            do { value += 1; } while (value < 6);
            let bits = 1;
            bits <<= 2;
            return value + bits;
        }
        const result: number = total();
    "#,
    );
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(result.diagnostics.is_empty(), "{:#?}", result.diagnostics);
}

#[test]
fn loop_control_cannot_cross_a_function_body_boundary() {
    let result = check("while (true) { function invalid(): void { break; } break; }");
    assert!(result.ast.is_some(), "{:#?}", result.diagnostics);
    assert!(
        result
            .diagnostics
            .iter()
            .any(|item| item.message.contains("enclosing loop")),
        "{:#?}",
        result.diagnostics
    );
    let valid = check("function valid(): void { while (true) { break; } }");
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
}

#[test]
fn audited_mutation_initialization_and_optional_access_regressions() {
    let bracket = check(include_str!(
        "../examples/11-compound-types/typescript/programs/class-literal-brackets.txt"
    ));
    assert!(bracket.ast.is_some(), "{:#?}", bracket.diagnostics);
    assert!(bracket.diagnostics.is_empty(), "{:#?}", bracket.diagnostics);
    let readonly_bracket = check(include_str!(
        "../examples/11-compound-types/typescript/programs/invalid-class-readonly-bracket.txt"
    ));
    assert!(
        readonly_bracket.ast.is_some(),
        "{:#?}",
        readonly_bracket.diagnostics
    );
    assert!(
        readonly_bracket
            .diagnostics
            .iter()
            .any(|item| item.message.contains("not writable")),
        "{:#?}",
        readonly_bracket.diagnostics
    );
    for (source, expected) in [
        (
            "class Box { private value: number = 1; } const box = new Box(); const value = box?.value;",
            "not accessible",
        ),
        ("let box: { value: number; }; box.value = 1;", "before being assigned"),
        (
            "let index: number; const values: number[] = [1]; values[index] = 2;",
            "before being assigned",
        ),
        ("let value: number; const box = { value };", "before being assigned"),
        (
            "function read(flag: boolean): number { let value: number; do { if (flag) { break; } value = 1; } while (false); return value; }",
            "before being assigned",
        ),
        ("while (true) { function invalid(): void { break; } break; }", "enclosing loop"),
        (
            "function change(box: { value: number; }): void { if (box.value === 1) { box.value = 2; const stale: 1 = box.value; } }",
            "not assignable",
        ),
        ("let value: 1 | 2 = 1; value++; const stale: 1 = value;", "not assignable"),
    ] {
        let result = check(source);
        assert!(result.ast.is_some(), "{source}: {:#?}", result.diagnostics);
        assert!(
            result.diagnostics.iter().any(|item| item.message.contains(expected)),
            "{source}: {:#?}",
            result.diagnostics
        );
    }
    for source in [
        "class Box { private value: number = 1; } const box = new Box(); const value = box?.[\"value\"];",
        "class Box { readonly value: number; constructor() { this.value = 1; } read(): number { return this.value; } } const value: number = new Box().read();",
        "function read(): number { let value: number; do { value = 1; } while (false); return value; }",
    ] {
        let result = check(source);
        assert!(result.ast.is_some(), "{source}: {:#?}", result.diagnostics);
        assert!(result.diagnostics.is_empty(), "{source}: {:#?}", result.diagnostics);
    }
}

#[test]
fn derived_constructors_require_super_on_reachable_paths_before_this() {
    let valid = check(include_str!(
        "../examples/11-compound-types/typescript/programs/class-super-order.txt"
    ));
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    for source in [
        "class Base { value:number=1; } class Derived extends Base { constructor() { const value=this.value; super(); } }",
        "class Base {} class Derived extends Base { constructor() {} }",
        "class Base {} class Derived extends Base { constructor(flag:boolean) { if(flag){super();} } }",
        "class Base {} class Derived extends Base { constructor(flag:boolean) { if(flag){return;} super(); } }",
        "class Base { constructor(value:number){} } class Derived extends Base { value:number=1; constructor(){super(this.value);} }",
        "class Base { read():number{return 1;} } class Derived extends Base { constructor(){const value=super.read(); super();} }",
        "class Base { read():number{return 1;} } class Derived extends Base { constructor(){const value=super[\"read\"](); super();} }",
        "class Base {} class Derived extends Base { constructor(){ return {}; } }",
        "class Base {} class Derived extends Base { constructor(){ throw 1; } }",
    ] {
        let invalid = check(source);
        assert!(invalid.ast.is_some(), "{source}: {:#?}", invalid.diagnostics);
        assert!(
            invalid.diagnostics.iter().any(|item| item.message.contains("must call super()")),
            "{source}: {:#?}",
            invalid.diagnostics
        );
    }
    let void_return =
        check("class Base {} class Derived extends Base { constructor(){ return super(); } }");
    assert!(void_return.ast.is_some(), "{:#?}", void_return.diagnostics);
    assert!(
        void_return
            .diagnostics
            .iter()
            .any(|item| item.message.contains("constructor return value")),
        "{:#?}",
        void_return.diagnostics
    );
    for source in [
        "class Base {} class Derived extends Base { constructor(){ const base = super; super(); } }",
        "class Base {} class Derived extends Base { constructor(){ (super)(); } }",
    ] {
        let invalid = check(source);
        assert!(invalid.ast.is_none(), "{source}: {:#?}", invalid.diagnostics);
        assert!(!invalid.diagnostics.is_empty(), "{source}");
    }
}

#[test]
fn constructor_this_checks_distinguish_deferred_bodies_and_parameter_initializers() {
    let valid = check("class Base {} class Derived extends Base {constructor(){ const current=()=>this; super(); }}");
    assert!(valid.ast.is_some(), "{:#?}", valid.diagnostics);
    assert!(valid.diagnostics.is_empty(), "{:#?}", valid.diagnostics);
    let invalid = check("class Base {value:number=1;} class Derived extends Base {constructor(value:number=this.value){super();}}");
    assert!(invalid.ast.is_some(), "{:#?}", invalid.diagnostics);
    assert!(
        invalid
            .diagnostics
            .iter()
            .any(|item| item.message.contains("must call super()")),
        "{:#?}",
        invalid.diagnostics
    );
    let nested_super = check("class Base {} class Derived extends Base {constructor(){ const invalid=()=>super(); super(); }}");
    assert!(
        nested_super.ast.is_some(),
        "{:#?}",
        nested_super.diagnostics
    );
    assert!(
        nested_super.diagnostics.iter().any(|item| item
            .message
            .contains("super() call requires a derived constructor")),
        "{:#?}",
        nested_super.diagnostics
    );
}
