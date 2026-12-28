use std::collections::BTreeMap;
use your_language::semantics::{queries::QueryKey, SemanticEngine, SemanticValue};

#[test]
fn authored_lazy_recursive_generic_types_compare_coinductively_after_artifact_reload() {
    let source = r#"
import { contribute, isPresent } from "core/query"
import { structType, fieldType, parameterType, listType, numberType, stringType, isIdenticalTo } from "./typing"
import { namedType, defineNamedType, resolveNamedType, recursiveIsAssignableTo, recursivePropertyType } from "./recursive"
symbol first
symbol second
symbol treeA
symbol treeB
symbol cyclic
symbol parameter
node Program = "x" { semantics {
    defineNamedType(first, [parameter], structType([fieldType("value",parameterType(parameter)),fieldType("next",namedType(first,[parameterType(parameter)]),true)]))
    defineNamedType(second, [parameter], structType([fieldType("value",parameterType(parameter)),fieldType("next",namedType(second,[parameterType(parameter)]),true)]))
    defineNamedType(treeA, [], structType([("value",numberType()),("children",listType(namedType(treeA)))]))
    defineNamedType(treeB, [], structType([("value",numberType()),("children",listType(namedType(treeB)))]))
    defineNamedType(cyclic, [], namedType(cyclic))
    contribute("sameRecursiveShape",recursiveIsAssignableTo(namedType(first,[numberType()]),namedType(second,[numberType()])))
    contribute("differentRecursiveValue",recursiveIsAssignableTo(namedType(first,[numberType()]),namedType(second,[stringType()])))
    contribute("treeRecursiveArray",recursiveIsAssignableTo(namedType(treeA),namedType(treeB)))
    contribute("finiteLeaf",recursiveIsAssignableTo(structType([("value",numberType())]),namedType(first,[numberType()])))
    contribute("wrongLeaf",recursiveIsAssignableTo(structType([("value",stringType())]),namedType(first,[numberType()])))
    contribute("property",isIdenticalTo(recursivePropertyType(namedType(first,[numberType()]),"value"),numberType()))
    contribute("cyclicAliasResolves",isPresent(resolveNamedType(namedType(cyclic))))
    contribute("cyclicAliasAssignable",recursiveIsAssignableTo(namedType(cyclic),stringType()))
} }
entry Program
"#;
    let engine = SemanticEngine::default();
    let compiled = engine
        .compile(
            "language.yl",
            &BTreeMap::from([
                ("language.yl".into(), source.into()),
                (
                    "typing.yl".into(),
                    include_str!("../examples/11-compound-types/typescript/definition/typing.yl")
                        .into(),
                ),
                (
                    "recursive.yl".into(),
                    include_str!(
                        "../examples/11-compound-types/typescript/definition/recursive.yl"
                    )
                    .into(),
                ),
            ]),
        )
        .unwrap();
    let loaded = engine.load(&compiled.to_bytes().unwrap()).unwrap();
    let result = engine.analyze(&loaded, "input", "x");
    assert!(result.diagnostics.is_empty(), "{:?}", result.diagnostics);
    for (name, expected) in [
        ("sameRecursiveShape", true),
        ("differentRecursiveValue", false),
        ("treeRecursiveArray", true),
        ("finiteLeaf", true),
        ("wrongLeaf", false),
        ("property", true),
        ("cyclicAliasResolves", false),
        ("cyclicAliasAssignable", false),
    ] {
        let observed = result
            .graph
            .query_entries
            .iter()
            .find(|entry| entry.key == QueryKey::Text(name.into()))
            .map(|entry| &entry.value);
        assert_eq!(observed, Some(&SemanticValue::Bool(expected)), "{name}");
    }
}
